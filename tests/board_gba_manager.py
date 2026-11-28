"""Explicit isolated GBA import/delete test on the existing NES firmware.
Protects pre-existing file sectors, journals FAT writes, and refuses overwrite.
"""
import hashlib
import json
from pathlib import Path
import struct
import sys
import tempfile
from types import SimpleNamespace

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'host'))
import k9game as k


def main():
    board = k.K9Game()
    name = 'K9 GUI GBA Transfer Test.gba'
    out = ROOT / 'build/gba'
    journal_path = out / 'manager_test.before.bin'
    created = False
    try:
        if board.request(k.CMD_PING)[1][12:16] == b'4GBA':
            raise RuntimeError('Boot the existing NES firmware first')
        board.send(k.CMD_MENU, 1)
        volume, directory = k.native_volume(board)
        if volume.lookup(name, directory) or journal_path.exists():
            raise RuntimeError('Reserved test name or journal already exists; review before retrying')
        protected = set()
        def inventory(first, prefix=''):
            result = []
            for entry in volume.entries(first):
                if entry.name in ('.', '..'):
                    continue
                path = prefix + '/' + entry.name
                result.append((path, entry.cluster, entry.size, entry.is_dir))
                if entry.is_dir:
                    result.extend(inventory(entry.cluster, path))
                elif entry.cluster:
                    protected.update(volume.cluster_lba(c) + s for c in volume.chain(entry.cluster)
                                     for s in range(volume.spc))
            return result
        original = inventory(volume.root_cluster)
        mbr = board.sd_read(0)
        writer = board.sd_write_blocks
        written = set()
        with journal_path.open('xb') as journal:
            def guard(blocks, **kwargs):
                for lba, data in blocks:
                    if (lba == 0 or lba in protected or len(data) != 512 or
                            not volume.part_lba <= lba < volume.part_lba + volume.total):
                        raise RuntimeError('Unsafe SD write rejected')
                    if lba not in written:
                        journal.write(struct.pack('<I', lba) + board.sd_read(lba))
                        written.add(lba)
                journal.flush()
                return writer(blocks, **kwargs)
            board.sd_write_blocks = guard
            with tempfile.TemporaryDirectory() as tmp:
                path = Path(tmp) / name
                data = (ROOT / 'build/gba/input_demo/input.gba').read_bytes()
                path.write_bytes(data)
                k.cmd_sd_add(board, SimpleNamespace(roms=[tmp], replace=False, verify=True))
                created = True
                mounted, current = k.native_volume(board)
                assert mounted.read_entry(mounted.lookup(name, current)) == data
                from k9gui import BoardWorker
                import queue
                events = queue.Queue(); worker = BoardWorker(events); worker.board = board
                worker.refresh()
                games = next(value[0] for event, value in list(events.queue) if event == 'library')
                assert any(n == name and kind == 'GBA' and index >= 512 for index, n, kind, size in games)
                print('GBA_NATIVE_IMPORT_GUI_LIST_PASS', flush=True)
                k.cmd_sd_delete(board, SimpleNamespace(names=[name]))
                created = False
                volume, current = k.native_volume(board)
                assert volume.lookup(name, current) is None
                assert sorted(inventory(volume.root_cluster)) == sorted(original)
                assert board.sd_read(0) == mbr
                result = dict(test_file=name, bytes=len(data), sha256=hashlib.sha256(data).hexdigest(),
                              imported_verified_deleted=True, protected_sectors=len(protected),
                              written_sectors=len(written), mbr_unchanged=True,
                              original_file_inventory_unchanged=True)
                (out / 'manager_board_result.json').write_text(json.dumps(result, indent=2))
                print('GBA_NATIVE_MANAGER_BOARD_PASS', json.dumps(result), flush=True)
    finally:
        if created:
            print('NOTE: isolated test file remains; no user file was overwritten', name, flush=True)
        board.close()


if __name__ == '__main__':
    main()
