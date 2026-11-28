"""Explicit native GBA import acceptance; keeps all existing card files."""
import argparse
import hashlib
import json
from pathlib import Path
import sys
import time
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'host'))
import gba
import k9game as k


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('rom', type=Path)
    parser.add_argument('--bind', required=True)
    parser.add_argument('--ip', required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--launch', action='store_true')
    args = parser.parse_args()
    source_hash = hashlib.sha256(args.rom.read_bytes()).hexdigest()
    payload = gba.read_rom_file(args.rom)
    board = k.K9Game(bind=args.bind, ip=args.ip)
    def progress(label):
        last = -1
        def update(done, total):
            nonlocal last
            step = done * 20 // max(total, 1)
            if step != last:
                print(f'{label}: {done}/{total} ({done * 100 // max(total, 1)}%)', flush=True)
                last = step
        return update
    k.progress_bar = progress
    try:
        board.pad(0); board.send(k.CMD_MENU, 1); board.lib_reload()
        volume, directory = k.native_volume(board)
        assert volume.lookup(args.rom.name, directory) is None, 'Target exists; refusing overwrite'
        mbr = board.sd_read(0)
        entries = [e for e in volume.entries(directory) if e.name not in ('.', '..')]
        identities = {e.name: (e.cluster, e.size, e.slot.entry) for e in entries}
        protected = {c for e in entries for c in volume.chain(e.cluster)}
        saves = {e.name: hashlib.sha256(volume.read_entry(e)).hexdigest()
                 for e in entries if e.name.lower().endswith('.sav')}
        k.cmd_sd_add(board, SimpleNamespace(roms=[str(args.rom)], replace=False, verify=True))
        volume, directory = k.native_volume(board)
        for name, identity in identities.items():
            entry = volume.lookup(name, directory)
            assert entry is not None and (entry.cluster, entry.size, entry.slot.entry) == identity, name
        for name, digest in saves.items():
            assert hashlib.sha256(volume.read_entry(volume.lookup(name, directory))).hexdigest() == digest, name
        entry = volume.lookup(args.rom.name, directory)
        assert entry is not None and entry.size == len(payload)
        assert not protected.intersection(volume.chain(entry.cluster)), 'Overlapping existing allocation'
        assert board.sd_read(0) == mbr, 'MBR changed'
        assert hashlib.sha256(args.rom.read_bytes()).hexdigest() == source_hash, 'Source changed'
        result = dict(name=args.rom.name, bytes=entry.size,
                      source_sha256=source_hash, rom_sha256=hashlib.sha256(payload).hexdigest(),
                      verified_all_bytes=True, existing_entries_preserved=len(identities),
                      saves_preserved=saves, allocation_disjoint=True, mbr_unchanged=True)
        if args.launch:
            gba.native_start(board, args.rom.name)
            time.sleep(8)
            first = gba.info(board)
            time.sleep(2)
            second = gba.info(board)
            assert not first['fault'] and not second['fault']
            assert second['frames'] > first['frames'], 'Core not advancing'
            board.send(k.CMD_MENU, 1)
            deadline = time.monotonic() + 40
            while time.monotonic() < deadline:
                state = gba.info(board)
                assert not state['save_error'], state
                if state['paused'] and not state['dirty'] and not state['save_active']: break
                time.sleep(.1)
            else: raise AssertionError('Pause/save did not finish')
            result.update(first=first, second=second, final=state)
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(result, indent=2), encoding='utf-8')
        print('GBA_ARCHIVE_IMPORT_BOARD_PASS', json.dumps(result), flush=True)
    finally:
        board.close()


if __name__ == '__main__':
    main()
