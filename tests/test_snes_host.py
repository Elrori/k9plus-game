import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / 'host'))
import snes


def cartridge(hi=False, copier=False, chip=0):
    data = bytearray(65536 if hi else 32768)
    base = 0xffc0 if hi else 0x7fc0
    data[base+21:base+26] = bytes([0x21 if hi else 0x20, chip, 6 if hi else 5, 1, 2 if hi else 1])
    data[base+28:base+32] = bytes.fromhex('cb ed 34 12')
    data[base+60:base+62] = bytes.fromhex('00 80')
    return bytes(512 if copier else 0) + data


class SnesTests(unittest.TestCase):
    def test_lo_hi_and_copier(self):
        for hi in (False, True):
            for copier in (False, True):
                meta = snes.inspect_rom(cartridge(hi, copier))
                self.assertEqual(meta['mapper'], 'HiROM' if hi else 'LoROM')
                self.assertEqual(meta['copier'], copier)
                self.assertEqual(meta['pal'], hi)
                self.assertEqual(meta['ram_bytes'], 2048)

    def test_reject_enhancement(self):
        for chip in (3, 0x13, 0x34, 0xf5):
            with self.assertRaisesRegex(ValueError, 'enhancement'):
                snes.inspect_rom(cartridge(chip=chip))

    def test_reject_wrong_map_and_truncation(self):
        data = bytearray(cartridge()); data[0x7fd5] = 0x25
        with self.assertRaises(ValueError):
            snes.inspect_rom(data)
        with self.assertRaises(ValueError):
            snes.inspect_rom(cartridge()[:-1])


if __name__ == '__main__':
    unittest.main()
