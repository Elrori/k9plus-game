"""Explicit read-only SD cache board acceptance using the original diagnostic.

Requires /rom/K9 Cache32 Diagnostic.gba prepared separately through guarded FAT
allocation. This test only changes volatile FPGA state, never SD/Flash contents.
"""
import argparse
import json
from pathlib import Path
import struct
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'host'))
import gba
import k9game as k


def progress(label):
    previous = -1
    def update(done, total):
        nonlocal previous
        step = done * 10 // max(total, 1)
        if step != previous:
            print(label, f'{done}/{total}', flush=True)
            previous = step
    return update


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--timeout', type=float, default=300)
    parser.add_argument('--stress', type=int, default=16)
    args = parser.parse_args()
    out = ROOT / 'build/gba/board_cache'
    out.mkdir(parents=True, exist_ok=True)
    k.progress_bar = progress
    board = k.K9Game()
    record = {}
    try:
        gba.load_sd(board, 'K9 Cache32 Diagnostic.gba')
        start = time.monotonic()
        while True:
            status = gba.info(board)
            if status['fault'] or not status['running']:
                raise AssertionError(status)
            frame = gba.read_frame(board)
            if frame.getpixel((120, 80)) == (0, 255, 0):
                frame.save(out / 'pass.png')
                break
            if frame.getpixel((120, 80)) == (255, 0, 0):
                frame.save(out / 'failure.png')
                raise AssertionError('Diagnostic reported incorrect ROM data')
            if time.monotonic() - start > args.timeout:
                raise TimeoutError(status)
            print('GBA_CACHE32_PROGRESS', json.dumps(status), flush=True)
            time.sleep(3)
        record['status_before_stop'] = status
        record['elapsed_seconds'] = time.monotonic() - start
        board.request(0x30, 1)
        time.sleep(.06)
        mailbox = struct.unpack('<7I', gba.read_mem(board, 0x780000, 28))
        expected = (65536 - 8) * 3
        if mailbox[:4] != (0x4750394b, expected, 0, 1):
            raise AssertionError(f'Diagnostic mailbox: {mailbox}')
        record['mailbox'] = list(mailbox)
        print('GBA_CACHE32_ADDRESS_BOARD_PASS', mailbox, flush=True)
        # Deliberately stop while a page miss has paused the core, then restart
        # with the same map. The outstanding physical SD read must drain safely.
        paused_stops = 0
        for cycle in range(args.stress):
            result, _ = board.request(0x22)
            if result:
                raise AssertionError('Restart refused')
            deadline = time.monotonic() + 1
            while True:
                current = gba.info(board)
                if current['fault']:
                    raise AssertionError(current)
                if current['paused'] or time.monotonic() > deadline:
                    paused_stops += int(current['paused'])
                    break
            board.request(0x30, 1)
            time.sleep(.02)
            stopped = gba.info(board)
            if stopped['running'] or stopped['fault']:
                raise AssertionError(stopped)
            print('GBA_CACHE_STOP_RESTART_PASS', cycle, flush=True)
        if args.stress and not paused_stops:
            raise AssertionError('Stress never observed an active cache pause')
        record['stop_restart_cycles'] = args.stress
        record['observed_paused_stops'] = paused_stops
        result, _ = board.request(0x22)
        if result:
            raise AssertionError('Final restart refused')
        record['final_status'] = gba.info(board)
        (out / 'result.json').write_text(json.dumps(record, indent=2))
        print('GBA_CACHE_BOARD_PASS', json.dumps(record), flush=True)
    finally:
        board.pad(0)
        board.close()


if __name__ == '__main__':
    main()
