"""Measure CPU throughput, ESC retention, and F5 on the original diagnostic.

Only /rom/K9 Save CPU Diagnostic.gba is run. Menu entry writes its ordinary
FAT save file. Results are not an original-GBA speed calibration; in particular
the PPU frame counter must never be used as proof of CPU instruction speed.
"""
import json
from pathlib import Path
import statistics
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'host'))
import gba
import k9game as k
from board_gba_native import NAME, mailbox, wait_saved


def main():
    board = k.K9Game()
    try:
        gba.native_start(board, NAME)
        samples = []
        for index in range(3):
            time.sleep(.7)
            board.send(k.CMD_MENU, 1)
            state = wait_saved(board)
            sample = mailbox(board)
            if not sample['loops'] or state['fault']:
                raise RuntimeError((state, sample))
            samples.append(sample)
            print('GBA_CPU_THROUGHPUT_SAMPLE', index, json.dumps(sample), flush=True)
            if index < 2:
                board.request(k.CMD_MENU, 0)
        before = samples[-1]
        board.request(k.CMD_RESET, timeout=3, retries=1)
        board.request(k.CMD_MENU, 0)
        time.sleep(.8)
        board.send(k.CMD_MENU, 1)
        state = wait_saved(board)
        after = mailbox(board)
        if (after['boots'] != (before['boots'] + 1) % 256 or
                after['presses'] != before['presses'] or not after['frames']):
            raise RuntimeError(f'F5 reset/retention failure: {before} -> {after}')
        old = json.loads((ROOT / 'build/gba/perf_old.json').read_text())
        median = statistics.median(s['loops'] for s in samples)
        result = dict(firmware=state, samples=samples, loops_per_visible_frame=median,
                      old_loops_per_visible_frame=old['loops_per_visible_frame'],
                      same_rom_resident_throughput_ratio=median / old['loops_per_visible_frame'],
                      f5_before=before, f5_after=after,
                      original_gba_speed_certified=False)
        path = ROOT / 'build/gba/native_acceptance/performance.json'
        path.write_text(json.dumps(result, indent=2) + '\n')
        print('GBA_CPU_PERFORMANCE_F5_BOARD_PASS', json.dumps(result), flush=True)
    finally:
        board.pad(0)
        board.close()


if __name__ == '__main__':
    main()
