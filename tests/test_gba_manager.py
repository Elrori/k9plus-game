"""Native GBA import/delete/list regressions, using an in-memory FAT card."""
from pathlib import Path
import queue
import struct
import sys
import tempfile
from types import SimpleNamespace
import unittest
import zipfile
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'host'))
import fat32
import gba
import k9game as k
from k9gui import BoardWorker


def valid_rom():
    data = bytearray(1024)
    data[0xb2] = 0x96
    data[0xbd] = (-sum(data[0xa0:0xbd]) - 0x19) & 255
    return bytes(data)


class MemoryBoard:
    def __init__(self):
        self.image = fat32.format_image(8192, part_lba=64, spc=1)
        self.sent = []

    def sd_read(self, lba):
        return bytes(self.image[lba * 512:(lba + 1) * 512])

    def sd_read_blocks(self, lbas):
        return [self.sd_read(lba) for lba in lbas]

    def sd_write_blocks(self, blocks, **kwargs):
        for lba, block in blocks:
            assert lba != 0 and len(block) == 512
            self.image[lba * 512:(lba + 1) * 512] = block

    def request(self, *args, **kwargs):
        data = bytearray(48)
        data[0] = 1
        data[32] = 1
        data[44] = 2
        return 0, bytes(data)

    def status(self):
        return SimpleNamespace(sd_ready=True, game_count=0)

    def lib_reload(self):
        return self.status()

    def send(self, *args):
        self.sent.append(args)

    def volume(self):
        return fat32.Fat32(self.sd_read, self.sd_write_blocks)


class GbaManagerTests(unittest.TestCase):
    def test_pipelined_verify_checks_partial_final_sector(self):
        board = MemoryBoard()
        data = valid_rom() + b'partial sector tail'
        with tempfile.TemporaryDirectory() as tmp, patch.object(k, 'progress_bar', return_value=lambda *a: None):
            path = Path(tmp) / 'partial.gba'
            path.write_bytes(data)
            original = board.sd_read_blocks
            calls = []
            def read_blocks(lbas):
                calls.extend(lbas)
                return original(lbas)
            board.sd_read_blocks = read_blocks
            k.cmd_sd_add(board, SimpleNamespace(roms=[tmp], replace=False, verify=True))
            self.assertEqual(len(calls), 3)
            vol = board.volume()
            self.assertEqual(vol.read_entry(vol.lookup(path.name, vol.lookup('rom').cluster)), data)

    def test_pipelined_verify_detects_corrupt_last_byte(self):
        board = MemoryBoard()
        data = valid_rom() + b'partial sector tail'
        original = board.sd_read_blocks
        reads = 0
        def corrupt(lbas):
            nonlocal reads
            result = original(lbas)
            for i, block in enumerate(result):
                reads += 1
                if reads == 3:
                    bad = bytearray(block)
                    bad[len(data) % 512 - 1] ^= 1
                    result[i] = bytes(bad)
            return result
        board.sd_read_blocks = corrupt
        with tempfile.TemporaryDirectory() as tmp, patch.object(k, 'progress_bar', return_value=lambda *a: None):
            (Path(tmp) / 'corrupt.gba').write_bytes(data)
            with self.assertRaisesRegex(k.K9Error, 'verification failed'):
                k.cmd_sd_add(board, SimpleNamespace(roms=[tmp], replace=False, verify=True))

    def test_folder_collection_keeps_legacy_default(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / 'sub').mkdir()
            for name in ('one.nes', 'two.GBA', 'sub/three.gb', 'ignore.txt'):
                (root / name).write_bytes(b'x')
            self.assertEqual({p.name for p in k.collect_roms([tmp])}, {'one.nes', 'three.gb'})
            self.assertEqual({p.name for p in k.collect_roms([tmp], include_gba=True)},
                             {'one.nes', 'two.GBA', 'three.gb'})

    def test_add_creates_rom_and_delete_preserves_existing_files(self):
        board = MemoryBoard()
        vol = board.volume()
        vol.write_native('Keep.txt', b'user data', vol.root_cluster)
        mbr = board.sd_read(0)
        with tempfile.TemporaryDirectory() as tmp, patch.object(k, 'progress_bar', return_value=lambda *a: None):
            path = Path(tmp) / '中文 diagnostic.GBA'
            path.write_bytes(valid_rom())
            args = SimpleNamespace(roms=[tmp], replace=False, verify=True)
            k.cmd_sd_add(board, args)
            vol = board.volume(); directory = vol.lookup('rom').cluster
            self.assertEqual(vol.read_entry(vol.lookup(path.name, directory)), valid_rom())
            self.assertEqual(vol.read_entry(vol.lookup('Keep.txt')), b'user data')
            before = bytes(board.image)
            with self.assertRaisesRegex(k.K9Error, 'already exists'):
                k.cmd_sd_add(board, args)
            self.assertEqual(bytes(board.image), before)
            k.cmd_sd_delete(board, SimpleNamespace(names=[path.name]))
            vol = board.volume()
            self.assertIsNone(vol.lookup(path.name, directory))
            self.assertEqual(vol.read_entry(vol.lookup('Keep.txt')), b'user data')
            self.assertEqual(board.sd_read(0), mbr)

    def test_invalid_batch_never_writes_card(self):
        for invalid in (b'PK\x03\x04' + bytes(256), bytes(1024)):
            board = MemoryBoard(); before = bytes(board.image)
            with tempfile.TemporaryDirectory() as tmp:
                path = Path(tmp) / 'bad.gba'; path.write_bytes(invalid)
                with self.assertRaises(ValueError):
                    k.cmd_sd_add(board, SimpleNamespace(roms=[tmp], replace=False, verify=True))
            self.assertEqual(bytes(board.image), before)

    def test_missing_rom_list_is_empty_read_only(self):
        board = MemoryBoard(); before = bytes(board.image)
        with patch.object(gba, 'info', return_value={'paging_supported': True}):
            self.assertEqual(gba.sd_games(board), [])
        self.assertEqual(bytes(board.image), before)

    def test_disguised_zip_imports_raw_rom_and_ignores_macos_metadata(self):
        board = MemoryBoard(); mbr = board.sd_read(0)
        with tempfile.TemporaryDirectory() as tmp, patch.object(k, 'progress_bar', return_value=lambda *a: None):
            path = Path(tmp) / 'pokemon-emerald-cn.gba'
            with zipfile.ZipFile(path, 'w', zipfile.ZIP_DEFLATED) as archive:
                archive.writestr('folder/game.gba', valid_rom())
                archive.writestr('__MACOSX/folder/._game.gba', b'metadata')
            original = path.read_bytes()
            k.cmd_sd_add(board, SimpleNamespace(roms=[tmp], replace=False, verify=True))
            volume = board.volume(); directory = volume.lookup('rom').cluster
            entry = volume.lookup(path.name, directory)
            self.assertEqual(entry.size, len(valid_rom()))
            self.assertEqual(volume.read_entry(entry), valid_rom())
            self.assertEqual(path.read_bytes(), original)
            self.assertEqual(board.sd_read(0), mbr)

    def test_ambiguous_or_invalid_archive_never_writes_card(self):
        for entries in ({'one.gba': valid_rom(), 'two.gba': valid_rom()},
                        {'readme.txt': b'no ROM'}, {'game.gba': bytes(1024)}):
            board = MemoryBoard(); before = bytes(board.image)
            with tempfile.TemporaryDirectory() as tmp:
                path = Path(tmp) / 'archive.gba'
                with zipfile.ZipFile(path, 'w') as archive:
                    for name, data in entries.items(): archive.writestr(name, data)
                with self.assertRaises(ValueError):
                    k.cmd_sd_add(board, SimpleNamespace(roms=[tmp], replace=False, verify=True))
            self.assertEqual(bytes(board.image), before)

    def test_archive_size_limit_is_checked_before_decompression(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'large.gba'
            with zipfile.ZipFile(path, 'w', zipfile.ZIP_DEFLATED) as archive:
                archive.writestr('game.gba', valid_rom() + bytes(1024))
            with patch.object(zipfile.ZipFile, 'open', side_effect=AssertionError('decompression started')):
                with self.assertRaisesRegex(ValueError, 'exceeds'):
                    gba.read_rom_file(path, max_size=1024)

    def test_corrupt_archive_crc_never_writes_card(self):
        board = MemoryBoard(); before = bytes(board.image)
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'corrupt.gba'
            with zipfile.ZipFile(path, 'w', zipfile.ZIP_STORED) as archive:
                archive.writestr('game.gba', valid_rom())
            raw = bytearray(path.read_bytes()); raw[raw.index(valid_rom())] ^= 1
            path.write_bytes(raw)
            with self.assertRaisesRegex(ValueError, 'CRC'):
                k.cmd_sd_add(board, SimpleNamespace(roms=[tmp], replace=False, verify=True))
        self.assertEqual(bytes(board.image), before)

    def test_native_load_compares_extracted_bytes_with_existing_rom(self):
        board = MemoryBoard(); volume = board.volume(); directory = volume.mkdir('rom')
        volume.write_native('archive.gba', valid_rom(), directory)
        before = bytes(board.image)
        with tempfile.TemporaryDirectory() as tmp, patch.object(gba, 'native_shell', return_value=True), \
             patch.object(gba, 'native_start') as start:
            path = Path(tmp) / 'archive.gba'
            with zipfile.ZipFile(path, 'w', zipfile.ZIP_DEFLATED) as archive:
                archive.writestr('game.gba', valid_rom())
            gba.load(board, path)
            start.assert_called_once_with(board, path.name)
        self.assertEqual(bytes(board.image), before)

    def test_native_gui_indices_never_select_gba_as_nes(self):
        board = MemoryBoard(); vol = board.volume(); directory = vol.mkdir('rom')
        for name in ('one.nes', 'middle.gba', 'two.gbc'):
            vol.write_native(name, valid_rom(), directory)
        events = queue.Queue(); worker = BoardWorker(events); worker.board = board
        worker.refresh()
        games = next(value[0] for event, value in list(events.queue) if event == 'library')
        self.assertEqual([(i, n) for i, n, _, _ in games],
                         [(0, 'one.nes'), (1, 'two.gbc'), (512, 'middle.gba')])
        with self.assertRaises(k.K9Error):
            worker.execute('start', 512)
        self.assertEqual(board.sent, [])

    def test_legacy_gui_index_above_511_still_works(self):
        board = MemoryBoard()
        board.status = lambda: SimpleNamespace(load_error=False, current_game=512,
                                              loader_done=True, state=2)
        worker = BoardWorker(queue.Queue()); worker.board = board
        worker.execute('start', 512)
        self.assertEqual(board.sent, [(k.CMD_SELECT, 512)])

    def test_formal_gui_preserves_real_gba_index(self):
        board = MemoryBoard(); original = board.request
        def formal(*args, **kwargs):
            result, raw = original(*args, **kwargs)
            data = bytearray(raw); data[46:48] = b'G4'
            return result, bytes(data)
        board.request = formal
        vol = board.volume(); directory = vol.mkdir('rom')
        for name in ('one.nes', 'middle.gba', 'two.gbc'):
            vol.write_native(name, valid_rom(), directory)
        events = queue.Queue(); worker = BoardWorker(events); worker.board = board
        worker.refresh()
        games = next(value[0] for event, value in list(events.queue) if event == 'library')
        self.assertEqual([(i, n) for i, n, _, _ in games],
                         [(0, 'one.nes'), (1, 'middle.gba'), (2, 'two.gbc')])
        self.assertEqual(worker.gba_indices, set())

    def test_formal_gba_resume_never_restarts_loader(self):
        board = MemoryBoard(); calls = []
        board.request = lambda *args, **kwargs: (calls.append(args) or (0, b''))
        worker = BoardWorker(queue.Queue()); worker.board = board
        worker.gba_mode = worker.native_gba = True
        worker.execute('resume', None)
        self.assertEqual(calls, [(k.CMD_MENU, 0)])


if __name__ == '__main__':
    unittest.main()
