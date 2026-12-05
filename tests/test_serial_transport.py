import binascii
from pathlib import Path
import random
import struct
import sys
import unittest
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'host'))
from k9serial import Decoder, encode, MAX_PACKET, SerialTransport

class SerialFramingTests(unittest.TestCase):
    def test_reads_do_not_reconfigure_com_port_during_bulk_traffic(self):
        class Port:
            def __init__(self):
                self.value = .05
                self.changes = []
                self.in_waiting = 0
            @property
            def timeout(self): return self.value
            @timeout.setter
            def timeout(self, value):
                self.changes.append(value)
                self.value = value
            def read(self, size): return b''
        transport = SerialTransport.__new__(SerialTransport)
        transport.serial = Port()
        transport.timeout = .3
        transport.decoder = Decoder()
        transport.pending = []
        for _ in range(100): transport._read()
        self.assertEqual(transport.serial.changes, [.02])
        transport.setblocking(False)
        transport._read(); transport._read()
        transport.setblocking(True)
        transport._read(); transport._read()
        self.assertEqual(transport.serial.changes, [.02, 0, .02])

    def test_fragmentation_noise_and_concatenation(self):
        rng=random.Random(9217)
        packets=[(2,i,bytes(rng.randrange(256) for _ in range(n)))
                 for i,n in enumerate([0,8,56,524,1036,MAX_PACKET])]
        wire=b'ROM boot log\r\n'+b''.join(encode(*p) for p in packets)
        d=Decoder();got=[]
        while wire:
            n=rng.randrange(1,80);got.extend(d.feed(wire[:n]));wire=wire[n:]
        self.assertEqual(got,packets)

    def test_crc_and_oversize_resynchronization(self):
        bad=bytearray(encode(1,4,b'payload'));bad[11]^=1
        oversized=b'K9U1'+struct.pack('<BBHH',1,0,9,65535)
        good=encode(2,5,b'good')
        d=Decoder()
        self.assertEqual(d.feed(bytes(bad)+oversized+good),[(2,5,b'good')])
        self.assertEqual(d.errors,2)

    def test_crc_known_vector(self):
        self.assertEqual(binascii.crc_hqx(b'123456789',0xffff),0x29b1)

    def test_exact_max_and_reject_truncation(self):
        d=Decoder();frame=encode(1,65535,bytes(MAX_PACKET))
        self.assertEqual(d.feed(frame[:-1]),[])
        self.assertEqual(d.feed(frame[-1:]),[(1,65535,bytes(MAX_PACKET))])
        with self.assertRaises(ValueError):encode(1,0,bytes(MAX_PACKET+1))

if __name__=='__main__':unittest.main()
