"""Time native ROM launch and whole-core progress; never infer CPU speed from PPU."""
import argparse
import json
from pathlib import Path
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'host'))
import gba
import k9game as k


def wait_saved(board):
    deadline = time.monotonic() + 45
    while time.monotonic() < deadline:
        try: state = gba.info(board)
        except k.K9Error as exc:
            if 'no reply' not in str(exc): raise
            continue
        if state['save_error'] or state['fault']: raise RuntimeError(state)
        if (state['paused'] or not state['rom_size']) and not state['save_active'] and not state['dirty']: return state
        time.sleep(.05)
    raise RuntimeError('Save/pause timed out')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--rom', default='pokemon-emerald-cn.gba')
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--seconds', type=int, default=20)
    parser.add_argument('--relaunch', action='store_true')
    parser.add_argument('--warmup', type=float, default=0, help='Run before the measured window')
    parser.add_argument('--start', action='store_true', help='Briefly press Start after warmup')
    args = parser.parse_args()
    if not 1 <= args.seconds <= 55 or args.warmup < 0:
        parser.error('Use a 1..55 second window (32-bit cycle counter wraps at 64.4s) and nonnegative warmup')
    board = k.K9Game(bind='169.254.172.8', ip='169.254.75.57')
    try:
        board.pad(0); board.send(k.CMD_MENU, 1); wait_saved(board)
        result = {}
        if args.relaunch:
            board.lib_reload(); volume, directory = k.native_volume(board)
            entries = [e for e in volume.entries(directory) if not e.is_dir and
                       not e.slot.entry[11] & 6 and e.size >= 16 and
                       Path(e.name).suffix.lower() in ('.nes', '.gb', '.gbc', '.gba')][:512]
            index = next(i for i, e in enumerate(entries) if e.name == args.rom)
            start = time.monotonic(); board.send(k.CMD_SELECT, index)
            time.sleep(.1)
            while time.monotonic() - start < 180:
                try: status = board.status()
                except k.K9Error as exc:
                    if 'no reply' not in str(exc): raise
                    continue
                if status.load_error: raise RuntimeError('Launch failed')
                if status.loader_done and status.state == 2 and status.current_game == index: break
                time.sleep(.025)
            else: raise RuntimeError('Launch timed out')
            result['select_to_running_seconds'] = time.monotonic() - start
            print('LAUNCH_SECONDS', result['select_to_running_seconds'], flush=True)
        else: board.request(k.CMD_MENU, 0)
        if args.warmup: time.sleep(args.warmup)
        if args.start:
            for _ in range(10): board.pad(8); time.sleep(1/60)
            board.pad(0); time.sleep(3)
        samples = []; start = time.monotonic()
        while time.monotonic() - start < args.seconds:
            samples.append(dict(seconds=time.monotonic()-start, status=gba.info(board)))
            time.sleep(.25)
        board.send(k.CMD_MENU, 1); final = wait_saved(board)
        elapsed = samples[-1]['seconds'] - samples[0]['seconds']
        a, b = samples[0]['status'], samples[-1]['status']
        result.update(samples=samples, final=final, elapsed_seconds=elapsed,
                      ppu_frames_per_second=((b['frames']-a['frames']) & 0xffffffff)/elapsed,
                      misses_per_second=((b['misses']-a['misses']) & 0xffffffff)/elapsed,
                      original_speed_certified=False)
        if int(b['build'], 16) >= 0x6b0a0004:
            delta = lambda field: (b[field] - a[field]) & 0xffffffff
            cycles = delta('profile_cycles')
            result.update(stall_fraction=delta('profile_stalls') / cycles if cycles else None,
                          stall_seconds=delta('profile_stalls') / (200_000_000 / 3),
                          measured_clock_hz=cycles / elapsed,
                          audio_samples_per_second=delta('audio_samples') / elapsed,
                          audio_underruns=delta('audio_underruns'))
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(result, indent=2), encoding='utf-8')
        print('GBA_LATENCY_BOARD_PASS', json.dumps({key:value for key,value in result.items() if key!='samples'}), flush=True)
    finally: board.close()


if __name__ == '__main__': main()
