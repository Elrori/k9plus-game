"""Framed USB Serial/JTAG transport. K9G packets stay byte-for-byte unchanged."""
from __future__ import annotations
import binascii
import json
import socket
import struct
import time

MAGIC = b'K9U1'
MAX_PACKET = 1472


def encode(kind: int, seq: int, payload: bytes = b'') -> bytes:
    if len(payload) > MAX_PACKET:
        raise ValueError('K9 packet exceeds 1472 bytes')
    frame = MAGIC + struct.pack('<BBHH', kind, 0, seq, len(payload)) + payload
    return frame + struct.pack('<H', binascii.crc_hqx(frame, 0xffff))


class Decoder:
    def __init__(self):
        self.buffer = bytearray()
        self.errors = 0

    def feed(self, data: bytes):
        self.buffer.extend(data)
        frames = []
        while len(self.buffer) >= 4:
            start = self.buffer.find(MAGIC)
            if start < 0:
                del self.buffer[:-3]
                break
            if start:
                del self.buffer[:start]
            if len(self.buffer) < 10:
                break
            kind, flags, seq, size = struct.unpack_from('<BBHH', self.buffer, 4)
            if size > MAX_PACKET or flags:
                self.errors += 1
                del self.buffer[0]
                continue
            total = size + 12
            if len(self.buffer) < total:
                break
            frame = bytes(self.buffer[:total])
            if binascii.crc_hqx(frame[:-2], 0xffff) != struct.unpack_from('<H', frame, total-2)[0]:
                self.errors += 1
                del self.buffer[0]
                continue
            del self.buffer[:total]
            frames.append((kind, seq, frame[10:-2]))
        return frames


def detect_port() -> str | None:
    try:
        from serial.tools import list_ports
    except ImportError:
        return None
    matches = [p.device for p in list_ports.comports() if p.vid == 0x303a and p.pid == 0x1001]
    if len(matches) > 1:
        raise OSError('Multiple ESP USB devices: select an explicit COM port')
    return matches[0] if matches else None


class SerialTransport:
    """The small datagram socket interface used by the existing game center."""
    def __init__(self, port: str):
        try:
            import serial
        except ImportError as exc:
            raise OSError('USB support requires: python -m pip install pyserial') from exc
        self.port = port
        self.timeout = .3
        self.decoder = Decoder()
        self.pending = []
        self.serial = serial.Serial(port=None, baudrate=921600, timeout=.05, write_timeout=2)
        # Native USB baud rate is advisory. Avoid DTR/RTS reset/boot sequences.
        self.serial.dtr = False
        self.serial.rts = False
        self.serial.port = port
        self.serial.open()
        try:
            self.info = self.gateway_info()
        except Exception:
            self.serial.close()
            raise

    def _write(self, frame):
        written = self.serial.write(frame)
        if written != len(frame):
            raise OSError('Incomplete USB frame write')

    def gateway_info(self):
        seq = 0xfffe
        deadline = time.monotonic() + 2
        next_probe = 0
        while time.monotonic() < deadline:
            if time.monotonic() >= next_probe:
                self._write(encode(0, seq))
                next_probe = time.monotonic() + .25
            self._read()
            for i, (kind, got, data) in enumerate(self.pending):
                if kind == 4 and got == seq:
                    self.pending.pop(i)
                    return json.loads(data)
        raise OSError(f'{self.port}: K9 SPI gateway did not respond; check ESP firmware')

    def _read(self):
        timeout = .02 if self.timeout != 0 else 0
        # pyserial reconfigures the Windows COM port even for the same timeout.
        # Doing that on every read issues CDC line-coding control transfers
        # during bulk traffic; the C3 can mix their bytes into the RX stream.
        if self.serial.timeout != timeout:
            self.serial.timeout = timeout
        self.pending.extend(self.decoder.feed(self.serial.read(max(1, self.serial.in_waiting))))

    def sendto(self, data, target):
        self._write(encode(1, struct.unpack_from('<H', data, 4)[0], data))
        return len(data)

    def send_many(self, packets):
        self._write(b''.join(encode(1, struct.unpack_from('<H', data, 4)[0], data) for data in packets))

    def recvfrom(self, size):
        deadline = time.monotonic() + (self.timeout or 0)
        while True:
            while self.pending:
                kind, seq, payload = self.pending.pop(0)
                if kind == 2:
                    if len(payload) > size:
                        raise OSError('Receive buffer would truncate K9 packet')
                    return payload, (self.port, 0)
                if kind == 5:
                    if payload == b'\x02':
                        # FPGA may be loading a 32 MiB ROM. Ordinary request
                        # timeout/retry handles queue backpressure safely.
                        continue
                    raise OSError(f'ESP gateway error {payload.hex()} for sequence {seq}')
            self._read()
            if self.pending:
                continue
            if time.monotonic() >= deadline:
                if self.timeout == 0:
                    raise BlockingIOError
                raise socket.timeout

    def settimeout(self, value):
        self.timeout = value

    def setblocking(self, value):
        self.timeout = .3 if value else 0

    def close(self):
        self.serial.close()
