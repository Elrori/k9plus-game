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
    def test_audio_profile_status(self):
        raw=bytearray(128);raw[0]=1;raw[1]=2;raw[12:16]=b'4GBA'
        struct.pack_into('<I',raw,30,0x6b0a0004)
        struct.pack_into('<4I',raw,96,123,1000,2048,7)
        class Board:
            def request(self,cmd):return 0,raw
        info=gba.info(Board())
        self.assertEqual([info[n] for n in ('profile_stalls','profile_cycles','audio_samples','audio_underruns')],
                         [123,1000,2048,7])
        self.assertFalse(info['miss_profile_supported'])
        struct.pack_into('<I',raw,30,0x6b0af008)
        struct.pack_into('<4I',raw,112,11,22,33,44)
        info=gba.info(Board())
        self.assertTrue(info['miss_profile_supported'])
        self.assertEqual([info[n] for n in ('profile_map','profile_token','profile_transfer','profile_fill')],[11,22,33,44])
        for build in (0x6b0ac009,0x6b0af009,0x6b0a0009):
            struct.pack_into('<I',raw,30,build)
            self.assertTrue(gba.info(Board())['miss_profile_supported'])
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
    def test_paged_load_fragmented_file_read_only(self):
        import fat32
        image=fat32.format_image(8192,part_lba=64,spc=1)
        def read(lba):return bytes(image[lba*512:(lba+1)*512])
        def write(blocks):
            for lba,data in blocks:image[lba*512:(lba+1)*512]=data
        volume=fat32.Fat32(read,write);directory=volume.mkdir('rom')
        data=bytes(self.valid())+bytes(range(256))*4
        entry=volume.write_native('Paged.gba',data,directory)
        chain=volume.chain(entry.cluster);other=volume._allocate(1)[0]
        write([(volume.cluster_lba(other),read(volume.cluster_lba(chain[1])))])
        volume.put(chain[0],other);volume.put(other,chain[2]);volume.put(chain[1],0);volume.flush_fat()
        original=bytes(image)
        class Board:
            def __init__(self):self.table=bytearray();self.started=False
            def sd_read(self,lba):return read(lba)
            def request(self,cmd,a=0,b=0,payload=b'',**kwargs):
                if cmd==0x70:
                    status=bytearray(128);status[0]=1;status[12:16]=b'4GBA';status[71]=1;return 0,bytes(status)
                if cmd==0x21:
                    self.table.extend(payload);return 0,struct.pack('<I',len(self.table))
                if cmd==0x52:return 0,struct.pack('<I',a)+bytes(self.table[a-0x700000:a-0x700000+b])
                if cmd==0x22:self.started=True
                return 0,b''
        board=Board()
        with patch.object(gba.k,'progress_bar',return_value=lambda *args:None):gba.load_sd(board,'Paged.gba')
        self.assertTrue(board.started);self.assertEqual(bytes(image),original)
        self.assertEqual(struct.unpack('<III',board.table),tuple(volume.cluster_lba(c) for c in [chain[0],other,chain[2]]))
    def test_validate_32mib_paged(self):
        gba.validate_rom(self.valid()+bytes(0x2000000-192),0x2000000)
        with self.assertRaisesRegex(ValueError,'32 MiB'):gba.validate_rom(self.valid()+bytes(0x2000001-192),0x2000000)
    def test_cli_native_launch_from_other_core(self):
        class Board:
            def __init__(self):self.closed=False
            def close(self):self.closed=True
        board=Board()
        with patch.object(gba.k,'K9Game',return_value=board), \
             patch.object(gba,'native_shell',return_value=True), \
             patch.object(gba,'info',side_effect=AssertionError('GBA diagnostics before switch')), \
             patch.object(gba,'load_sd') as launch, \
             patch.object(sys,'argv',['gba.py','load-sd','Test.gba']):
            gba.main()
        launch.assert_called_once_with(board,'Test.gba')
        self.assertTrue(board.closed)
    def test_cli_legacy_launch_still_checks_firmware(self):
        board=unittest.mock.Mock()
        with patch.object(gba.k,'K9Game',return_value=board), \
             patch.object(gba,'native_shell',return_value=False), \
             patch.object(gba,'info',side_effect=RuntimeError('wrong firmware')), \
             patch.object(gba,'load_sd') as launch, \
             patch.object(sys,'argv',['gba.py','load-sd','Test.gba']):
            with self.assertRaisesRegex(RuntimeError,'wrong firmware'):gba.main()
        launch.assert_not_called();board.close.assert_called_once()

if __name__=='__main__':unittest.main()
