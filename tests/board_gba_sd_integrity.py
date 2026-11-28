"""Read-only MBR, /rom allocation/entry and complete SAV hash guard."""
import argparse
import hashlib
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'host'))
import gba
import k9game as k


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('mode', choices=['snapshot', 'verify'])
    parser.add_argument('record', type=Path)
    args = parser.parse_args()
    if args.mode == 'snapshot' and args.record.exists():
        raise RuntimeError('Refusing to overwrite integrity baseline')
    board = k.K9Game()
    try:
        status = board.status()
        state = gba.info(board)
        if not status.menu_on or state['dirty'] or state['save_active'] or state['save_error']:
            raise RuntimeError('Open menu and finish verified saves first')
        volume, directory = k.native_volume(board)
        def deny(*args, **kwargs):
            raise RuntimeError('Integrity check is strictly read-only')
        volume._write = deny
        result = dict(mbr_sha256=hashlib.sha256(board.sd_read(0)).hexdigest(), files={})
        occupied = set()
        for entry in volume.entries(directory):
            if entry.name in ('.', '..') or entry.is_dir:
                continue
            chain = list(volume.chain(entry.cluster))
            if occupied.intersection(chain):
                raise RuntimeError('Overlapping file allocation')
            occupied.update(chain)
            item = dict(size=entry.size, entry_hex=entry.slot.entry.hex(), chain=chain)
            if entry.name.lower().endswith('.sav'):
                item['sha256'] = hashlib.sha256(volume.read_entry(entry)).hexdigest()
            result['files'][entry.name] = item
        if args.mode == 'snapshot':
            args.record.parent.mkdir(parents=True, exist_ok=True)
            args.record.write_text(json.dumps(result, indent=2) + '\n')
        elif result != json.loads(args.record.read_text()):
            raise RuntimeError('SD identity/allocation/save changed; baseline preserved for inspection')
        print('GBA_SD_INTEGRITY_PASS', args.mode, len(result['files']), flush=True)
    finally:
        board.close()


if __name__ == '__main__':
    main()
