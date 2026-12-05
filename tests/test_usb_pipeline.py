"""Exercise response ordering, missing reads and write retry identity offline."""
from pathlib import Path
import socket
import struct
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'host'))
import k9game as k
from k9serial import SerialTransport


class MemoryTransport(SerialTransport):
    def __init__(self, drop=False):
        self.sent = []
        self.replies = []
        self.drop = drop
        self.timeout = 1

    def send_many(self, packets):
        for packet in packets:
            self.sendto(packet, None)
        self.replies.reverse()

    def sendto(self, packet, target):
        self.sent.append(packet)
        if self.drop:
            self.drop = False
            return len(packet)
        cmd, seq, _, lba, _ = struct.unpack_from('<BHHII', packet, 3)
        body = struct.pack('<I', lba)
        if cmd == k.CMD_SD_READ:
            body += bytes([lba & 255]) * 512
        self.replies.append(b'K9G' + struct.pack('<BHBB', cmd | 128, seq, 0, 0) + body)
        return len(packet)

    def recvfrom(self, size):
        if not self.replies:
            raise socket.timeout()
        return self.replies.pop(0), ('COM-test', 0)


def board(drop=False):
    b = k.K9Game.__new__(k.K9Game)
    b.sock = MemoryTransport(drop)
    b.seq = 65533
    b.timeout = .1
    b.bind = 'COM-test'
    b.target = ('COM-test', 0)
    return b


class PipelineTests(unittest.TestCase):
    def test_out_of_order_reads_and_sequence_wrap(self):
        b = board()
        self.assertEqual(b.sd_read_blocks([7, 3, 12, 1, 5]),
                         [bytes([v]) * 512 for v in [7, 3, 12, 1, 5]])
        self.assertEqual([struct.unpack_from('<H', p, 4)[0] for p in b.sock.sent],
                         [65534, 65535, 0, 1, 2])

    def test_missing_read_reconciled_without_losing_order(self):
        b = board(drop=True)
        self.assertEqual(b.sd_read_blocks([9, 2, 4]),
                         [bytes([v]) * 512 for v in [9, 2, 4]])
        self.assertEqual(len(b.sock.sent), 4)
        self.assertEqual(b.sock.sent[0], b.sock.sent[-1])

    def test_missing_oldest_read_bounds_replay_distance(self):
        b = board(drop=True)
        b.sd_read_blocks(list(range(24)))
        first = b.sock.sent[0]
        retry = b.sock.sent.index(first, 1)
        self.assertEqual(retry, 4)
        self.assertEqual(len(b.sock.sent), 25)

    def test_missing_oldest_write_bounds_replay_distance(self):
        b = board(drop=True)
        # Model expiry only when the transport has drained all later replies.
        with patch('k9game.time.monotonic', side_effect=lambda: next(ticks) * .01):
            ticks = iter(range(1000))
            b.sd_write_blocks([(i, bytes([i]) * 512) for i in range(24)])
        first = b.sock.sent[0]
        self.assertEqual(b.sock.sent.index(first, 1), 4)
        self.assertEqual(len(b.sock.sent), 25)

    def test_serial_write_retry_reuses_identical_request(self):
        b = board(drop=True)
        with patch('k9game.time.monotonic', side_effect=[0, 1]), \
             patch.object(b, 'recv_reply', side_effect=[TimeoutError, (65534, 0, b'')]):
            b.sd_write_blocks([(30, bytes(512))])
        self.assertEqual(len(b.sock.sent), 2)
        self.assertEqual(b.sock.sent[0], b.sock.sent[1])

    def test_validation_precedes_any_writes(self):
        b = board()
        for blocks, window in [([(1, bytes(511))], 4), ([], 0), ([], 5)]:
            with self.assertRaises(ValueError):
                b.sd_write_blocks(blocks, window=window)
        with self.assertRaises(ValueError):
            b.read_many(k.CMD_SD_WRITE, [(0, 0)])
        with self.assertRaises(ValueError):
            b.read_many(k.CMD_SD_READ, [], window=0)
        self.assertEqual(b.sock.sent, [])

    def test_wrong_sector_reply_rejected(self):
        b = board()
        with patch.object(b, 'read_many', return_value=[(0, struct.pack('<I', 99)+bytes(512))]):
            with self.assertRaises(k.K9Error):
                b.sd_read_blocks([1])


if __name__ == '__main__':
    unittest.main()
