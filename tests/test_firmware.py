"""Offline firmware deployment safety tests; never access real hardware."""
from contextlib import ExitStack
import json
from pathlib import Path
import struct
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'host'))
import firmware as f
import k9game as k


class FakeBoard:
    def __init__(self):
        self.slots = {address: bytearray([0x37]) * 0x30000 for address in k.SLOTS.values()}
        self.build = 1
        self.menu = True
        self.commands = []
        self.bad_id = False
        self.fail_program = False
        self.raw_marker = bytes(4)

    def status(self):
        return SimpleNamespace(sd_ready=False, build_id=self.build, menu_on=self.menu)

    def pad(self, value):
        self.commands.append(('pad', value))

    def request(self, cmd, arg0=0, arg1=0, payload=b'', **kw):
        self.commands.append((cmd, arg0))
        if cmd == k.CMD_PING:
            raw = bytearray(48); raw[0] = 1; raw[38] = int(self.menu)
            raw[12:16] = self.raw_marker
            struct.pack_into('<I', raw, 30, self.build)
            return 0, raw
        if cmd == k.CMD_FL_ID:
            return 0, bytes.fromhex('001820c2' if not self.bad_id else '00ffffff')
        if cmd == k.CMD_FL_UNPROT:
            return 0, b''
        if cmd == k.CMD_REBOOT:
            self.build = {'gb': 2, 'gba': 3, 'nes': 1}[next(n for n, a in k.SLOTS.items() if a == arg0)]
            return 0, b''
        base = next(a for a in k.SLOTS.values() if a <= arg0 < a + 0x30000)
        offset = arg0 - base
        if cmd == k.CMD_FL_READ:
            return 0, bytes(4) + self.slots[base][offset:offset + arg1]
        if cmd == k.CMD_FL_ERASE:
            self.slots[base][offset:offset + 65536] = bytes([255]) * 65536
            return 0, b''
        if cmd == k.CMD_FL_PROG:
            if self.fail_program:
                return 1, b''
            assert len(payload) == 256
            self.slots[base][offset:offset + 256] = payload
            return 0, b''
        raise AssertionError(cmd)


class FirmwareTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.images = []
        for number, (name, address) in enumerate(k.SLOTS.items(), 1):
            data = bytes([255]) * 48 + f.SYNC + bytes([number]) * (0x10001 - 52)
            bit = b'7a50tfgg484' + data
            (self.root / (name + '.bin')).write_bytes(data)
            (self.root / (name + '.bit')).write_bytes(bit)
            self.images.append(dict(slot=name, address=address, build=f'{number:08x}',
                                    bit=name + '.bit', bin=name + '.bin',
                                    bit_sha256=f.sha(bit), bin_sha256=f.sha(data)))
        self.record = dict(name='test', board='K9+ XC7A50T-FGG484 + XI050CD', flash_jedec='c22018', images=self.images)
        self.manifest = self.root / 'release.json'
        self.save_manifest()

    def save_manifest(self):
        self.manifest.write_text(json.dumps(self.record))

    def release(self):
        return f.load_release(self.manifest, self.root)

    def test_valid_release(self):
        _, images = self.release()
        self.assertEqual(set(images), set(k.SLOTS))
        self.assertEqual(images['gba']['erased_bytes'], 0x20000)

    def test_bootstrap_uses_selected_release_bit(self):
        bit = self.root / 'nes.bit'
        with patch.object(f, 'run_process') as run:
            f.bootstrap_jtag(sys.executable, lambda line: None, bit)
        self.assertEqual(run.call_args.kwargs['env']['K9_BOOTSTRAP_BIT'], str(bit.resolve()))

    def test_default_bootstrap_ignores_inherited_override(self):
        with patch.dict('os.environ', {'K9_BOOTSTRAP_BIT': 'unvalidated.bit'}), patch.object(f, 'run_process') as run:
            f.bootstrap_jtag(sys.executable, lambda line: None)
        self.assertNotIn('K9_BOOTSTRAP_BIT', run.call_args.kwargs['env'])

    def test_hash_mismatch(self):
        (self.root / 'gba.bin').write_bytes(b'bad')
        with self.assertRaisesRegex(ValueError, 'hash mismatch'):
            self.release()

    def test_stale_bin_even_with_correct_hash(self):
        data = (self.root / 'gba.bin').read_bytes() + b'bad'
        (self.root / 'gba.bin').write_bytes(data)
        self.images[2]['bin_sha256'] = f.sha(data); self.save_manifest()
        with self.assertRaisesRegex(ValueError, 'stale'):
            self.release()

    def test_wrong_slot(self):
        self.images[2]['address'] = 0; self.save_manifest()
        with self.assertRaisesRegex(ValueError, 'slot'):
            self.release()

    def test_incomplete_release(self):
        self.images.pop(); self.save_manifest()
        with self.assertRaisesRegex(ValueError, 'must contain'):
            self.release()

    def test_path_escape(self):
        self.images[0]['bit'] = '../unsafe.bit'; self.save_manifest()
        with self.assertRaisesRegex(ValueError, 'escapes'):
            self.release()

    def test_oversized_image(self):
        data = bytes(0x280001)
        (self.root / 'nes.bin').write_bytes(data)
        self.images[0]['bin_sha256'] = f.sha(data); self.save_manifest()
        with self.assertRaisesRegex(ValueError, 'protected'):
            self.release()

    def test_skip_identical_no_erase(self):
        _, images = self.release(); image = images['gba']; board = FakeBoard()
        before = image['bin_data'] + bytes([0x31]) * (0x30000 - len(image['bin_data']))
        board.slots[image['address']][:] = before
        with patch.object(f, 'SLOT_BYTES', 0x30000):
            result = f.write_slot(board, image, before)
        self.assertFalse(result['changed'])
        self.assertFalse(any(c[0] in (k.CMD_FL_ERASE, k.CMD_FL_PROG) for c in board.commands))

    def test_write_preserves_tail_and_checks_padding(self):
        _, images = self.release(); image = images['gba']; board = FakeBoard()
        before = bytes(board.slots[image['address']])
        with patch.object(f, 'SLOT_BYTES', 0x30000):
            result = f.write_slot(board, image, before)
        self.assertEqual(result['erased_bytes'], 0x20000)
        self.assertEqual(board.slots[image['address']][0x20000:], before[0x20000:])
        erase = [c[1] for c in board.commands if c[0] == k.CMD_FL_ERASE]
        self.assertEqual(erase, [image['address'], image['address'] + 0x10000])

    def test_changed_backup_refuses_erase(self):
        _, images = self.release(); board = FakeBoard()
        with patch.object(f, 'SLOT_BYTES', 0x30000), self.assertRaisesRegex(RuntimeError, 'changed after backup'):
            f.write_slot(board, images['gba'], bytes(0x30000))
        self.assertFalse(any(c[0] == k.CMD_FL_ERASE for c in board.commands))

    def test_full_workflow_backup_before_erase_boot_order(self):
        release = self.release(); board = FakeBoard()
        with patch.object(f, 'load_release', return_value=release), patch.object(f, 'SLOT_BYTES', 0x30000), patch.object(f.time, 'sleep'):
            out = f.deploy(board, manifest=self.manifest, output=self.root / 'run', log=lambda s: None)
        report = json.loads((out / 'report.json').read_text())
        self.assertTrue(report['completed']); self.assertTrue(report['sd_unchanged'])
        self.assertEqual([r['slot'] for r in report['boots']], ['gb', 'gba', 'nes'])
        self.assertEqual(len(report['backups']), 3)
        first_erase = next(i for i, c in enumerate(board.commands) if c[0] == k.CMD_FL_ERASE)
        self.assertGreaterEqual(sum(c[0] == k.CMD_FL_READ for c in board.commands[:first_erase]), 6 * 0x30000 // 512)
        self.assertEqual(board.build, 1)

    def test_program_error_preserves_backups_stops_later_slots(self):
        release = self.release(); board = FakeBoard(); board.fail_program = True
        with patch.object(f, 'load_release', return_value=release), patch.object(f, 'SLOT_BYTES', 0x30000):
            with self.assertRaisesRegex(RuntimeError, 'program failed'):
                f.deploy(board, manifest=self.manifest, output=self.root / 'failed', log=lambda s: None)
        report = json.loads((self.root / 'failed/report.json').read_text())
        self.assertFalse(report['completed']); self.assertEqual(len(report['backups']), 3)
        self.assertTrue(all(c[1] >= k.SLOTS['gb'] and c[1] < k.SLOTS['gba'] for c in board.commands if c[0] == k.CMD_FL_ERASE))
        self.assertFalse(any(c[0] == k.CMD_REBOOT for c in board.commands))

    def test_running_game_refused_even_with_bootstrap(self):
        board = FakeBoard(); board.menu = False
        with patch.object(f, 'load_release', return_value=self.release()), patch.object(f, 'bootstrap_jtag') as bootstrap:
            with self.assertRaisesRegex(RuntimeError, '游戏内保存'):
                f.deploy(board, bootstrap=True, manifest=self.manifest, output=self.root / 'unsafe', log=lambda s: None)
        bootstrap.assert_not_called()
        self.assertFalse(any(c[0] == k.CMD_FL_ERASE for c in board.commands))

    def test_gba_fault_refused(self):
        board = FakeBoard(); board.raw_marker = b'4GBA'
        import gba
        with patch.object(gba, 'info', return_value=dict(fault=False, save_error=7)):
            with self.assertRaisesRegex(RuntimeError, '拒绝'):
                f.require_safe_menu(board)

    def test_wrong_flash_refused(self):
        board = FakeBoard(); board.bad_id = True
        with self.assertRaisesRegex(RuntimeError, 'Unexpected Flash'):
            f.flash_id(board)

    def test_no_sd_card_supported(self):
        self.assertEqual(f.sd_snapshot(FakeBoard()), dict(present=False))


if __name__ == '__main__':
    unittest.main()
