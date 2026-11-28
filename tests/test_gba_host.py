"""Offline checks; no network, SD, Flash or ROM distribution."""
import pathlib
import sys
import unittest
import struct
import tempfile
from unittest.mock import patch
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]/'host'))
import gba

class GbaHostTests(unittest.TestCase):
    @staticmethod
    def valid():
        data=bytearray(192);data[0xb2]=0x96
        data[0xbd]=(-sum(data[0xa0:0xbd])-0x19)&255
        return data
    def test_header(self):
        gba.validate_rom(self.valid())
    def test_zip_disguised_as_gba(self):
        with self.assertRaisesRegex(ValueError,'ZIP'):gba.validate_rom(b'PK\x03\x04'+bytes(256))
    def test_checksum(self):
        data=self.valid();data[0xa0]^=1
        with self.assertRaisesRegex(ValueError,'header'):gba.validate_rom(data)
    def test_oversize(self):
        data=self.valid()+bytes(0x780001-192)
        with self.assertRaisesRegex(ValueError,'7.5'):gba.validate_rom(data)
    def test_short(self):
        with self.assertRaises(ValueError):gba.validate_rom(bytes(191))
    def test_read_alignment(self):
        with self.assertRaises(ValueError):gba.read_mem(None,1,4)
    def test_read_address_echo(self):
        class Board:
            def request(self,*args):return 0,struct.pack('<I',4)+bytes(4)
        with self.assertRaisesRegex(RuntimeError,'memory read'):gba.read_mem(Board(),0,4)
    def test_read_chunks(self):
        class Board:
            def request(self,cmd,addr,count):return 0,struct.pack('<I',addr)+bytes([addr//1024])*count
        self.assertEqual(gba.read_mem(Board(),0,2048),bytes(1024)+bytes([1])*1024)
    def test_read_progress(self):
        class Board:
            def request(self,cmd,addr,count):return 0,struct.pack('<I',addr)+bytes(count)
        updates=[]
        gba.read_mem(Board(),0,2048,lambda done,total:updates.append((done,total)))
        self.assertEqual(updates,[(1024,2048),(2048,2048)])
    def test_load_no_progress_fails(self):
        class Board:
            def request(self,cmd,*args,**kwargs):
                return (0,struct.pack('<I',0)) if cmd==0x21 else (0,b'')
        with tempfile.TemporaryDirectory() as tmp:
            path=pathlib.Path(tmp)/'test.gba';path.write_bytes(self.valid())
            with patch.object(gba.k,'progress_bar',return_value=lambda *args:None):
                with self.assertRaisesRegex(RuntimeError,'no progress'):
                    gba.load(Board(),path)

if __name__=='__main__':unittest.main()
