"""Retest an EXISTING diagnostic SAV without stale first-allocation journals."""
import argparse
import hashlib
import json
from pathlib import Path
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'host'))
import gba
import k9game as k
from board_gba_native import NAME, mailbox, wait_saved, inspect_save

OUT = ROOT / 'build/gba/speed_acceptance'


def card_state(board):
    volume, directory = k.native_volume(board)
    entries = {}
    for entry in volume.entries(directory):
        if entry.is_dir or entry.name in ('.', '..'): continue
        chain = volume.chain(entry.cluster)
        item = dict(size=entry.size, entry=entry.slot.entry.hex(), chain=chain)
        if entry.name.lower().endswith('.sav'):
            item['sha256'] = hashlib.sha256(volume.read_entry(entry)).hexdigest()
        entries[entry.name] = item
    return dict(mbr=hashlib.sha256(board.sd_read(0)).hexdigest(), entries=entries)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('phase', choices=['exercise', 'restore'])
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    path = OUT / 'save_clock_regression.json'
    board = k.K9Game()
    try:
        board.send(k.CMD_MENU, 1)
        state = gba.info(board)
        if state['rom_size']: wait_saved(board)
        record = json.loads((ROOT / 'build/gba/native_acceptance/preflight.json').read_text())
        inspect_save(board, record)  # Verify existing allocation, FAT mirrors, identity and body CRC.
        if args.phase == 'exercise':
            if path.exists(): raise RuntimeError('Refusing to overwrite regression baseline')
            baseline = card_state(board)
            volume, directory = k.native_volume(board)
            raw = volume.read_entry(volume.lookup(record['save_name'], directory))
            (OUT / 'diagnostic_save.before.bin').write_bytes(raw)
            result = dict(baseline=baseline)
        else:
            result = json.loads(path.read_text())
            baseline = result['baseline']
        gba.native_start(board, NAME)
        time.sleep(2); board.send(k.CMD_MENU, 1); wait_saved(board)
        before = mailbox(board); time.sleep(.2)
        if mailbox(board) != before: raise RuntimeError('ESC did not freeze CPU')
        if args.phase == 'restore':
            previous = result['exercise']['after']
            if before['boots'] != (previous['boots'] + 1) % 256 or before['presses'] != previous['presses']:
                raise RuntimeError('JTAG restore mismatch')
        board.request(k.CMD_MENU, 0)
        for _ in range(18): board.pad(1); time.sleep(1/60)
        board.pad(0); time.sleep(.25); board.send(k.CMD_MENU, 1); final = wait_saved(board)
        after = mailbox(board)
        if after['boots'] != before['boots'] or after['presses'] != (before['presses'] + 1) % 256:
            raise RuntimeError('Resume/input retention failed')
        snapshots = inspect_save(board, record)
        latest = max(snapshots, key=lambda s: s['generation'])
        if latest['generation'] != final['save_generation'] or latest['mailbox'] != after['hex']:
            raise RuntimeError('Committed data differs from battery RAM')
        current = card_state(board)
        # Only the pre-existing diagnostic save CONTENT may change.
        current['entries'][record['save_name']]['sha256'] = baseline['entries'][record['save_name']]['sha256']
        if current != baseline: raise RuntimeError('Protected card data changed')
        result[args.phase] = dict(before=before, after=after, state=final, snapshots=snapshots)
        path.write_text(json.dumps(result, indent=2) + '\n')
        print('GBA_SPEED_SAVE_'+args.phase.upper()+'_PASS', json.dumps(result[args.phase]), flush=True)
    finally:
        board.pad(0); board.close()


if __name__ == '__main__': main()
