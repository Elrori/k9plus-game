#!/usr/bin/env python3
"""Host tool for K9+ via ESP USB/SPI, with legacy UDP port 50100 support.

Examples
  python host/k9game.py status
  python host/k9game.py load "Super Mario Bros.nes"      # upload & run, no SD needed
  python host/k9game.py pad                               # keyboard controller window
  python host/k9game.py sd-write roms/                    # copy original files into /rom
  python host/k9game.py sd-delete "Game.nes"              # remove one /rom file
  python host/k9game.py screenshot shot.png
  python host/k9game.py phase-scan                        # calibrate SDRAM clock phase

The PC talks to the board from the network adapter given by --bind (default:
the first 169.254.x.x address, which is what Windows assigns to a direct cable).
"""
from __future__ import annotations

import argparse
import ipaddress
import os
import pathlib
import socket
import struct
import sys
import time
import zlib
from k9serial import SerialTransport, detect_port
from dataclasses import dataclass

PORT = 50100
MAGIC = b"K9G"
DEFAULT_FPGA_IP = "169.254.75.57"

CMD_PING = 0x01
CMD_PAD = 0x02
CMD_SD_INIT = 0x10
CMD_SD_READ = 0x11
CMD_SD_WRITE = 0x12
CMD_LIB_RELOAD = 0x13
CMD_LOAD_BEGIN = 0x20
CMD_LOAD_DATA = 0x21
CMD_LOAD_END = 0x22
CMD_MENU = 0x30
CMD_SELECT = 0x31
CMD_RESET = 0x32
CMD_SETTINGS = 0x33
CMD_FL_ID = 0x60
CMD_FL_ERASE = 0x61
CMD_FL_PROG = 0x62
CMD_FL_READ = 0x63
CMD_REBOOT = 0x64
CMD_FL_UNPROT = 0x65

# Flash layout: the NES core boots from 0; other cores live in fixed slots.
SLOTS = {"nes": 0x000000, "gb": 0x400000, "gba": 0x800000, "snes": 0xC00000}
TYPE_NES, TYPE_GB, TYPE_GBC = 1, 2, 3
CMD_FB_READ = 0x40
CMD_TEXT_READ = 0x41
CMD_BIST = 0x50
CMD_PHASE = 0x51
CMD_MEM_READ = 0x52

# 12-bit button word (NESTang SNES layout)
BTN_A, BTN_B, BTN_SELECT, BTN_START = 0x001, 0x002, 0x004, 0x008
BTN_UP, BTN_DOWN, BTN_LEFT, BTN_RIGHT = 0x010, 0x020, 0x040, 0x080
BTN_TURBO_A, BTN_TURBO_B = 0x100, 0x200

STATE_NAMES = {0: "boot", 1: "menu", 2: "game", 3: "loading"}

LIB_MAGIC = b"K9NESLIB"
LIB_VERSION = 1
ENTRY_SIZE = 64
NAME_LEN = 48


class K9Error(RuntimeError):
    pass


@dataclass
class Status:
    state: int
    sd_ready: bool
    sd_hc: bool
    sd_err: bool
    sd_err_code: int
    game_count: int
    cursor: int
    current_game: int
    lib_valid: bool
    loader_done: bool
    loader_fail: bool
    load_error: bool
    mapper_flags: int
    phase: int
    joy1: int
    joy2: int
    rx_good: int
    rx_bad: int
    build_id: int
    uptime: int
    menu_on: bool
    sdram_busy: bool
    keys: int

    @classmethod
    def parse(cls, body: bytes) -> "Status":
        if len(body) < 48 or body[0] != 1:
            raise K9Error("bad status block")
        mapper_flags = struct.unpack_from("<Q", body, 12)[0]
        return cls(
            state=body[1],
            sd_ready=bool(body[2] & 1), sd_hc=bool(body[2] & 2), sd_err=bool(body[2] & 4),
            sd_err_code=body[3],
            game_count=struct.unpack_from("<H", body, 4)[0],
            cursor=struct.unpack_from("<H", body, 6)[0],
            current_game=struct.unpack_from("<H", body, 8)[0],
            lib_valid=bool(body[10] & 1),
            loader_done=bool(body[11] & 1), loader_fail=bool(body[11] & 2),
            load_error=bool(body[11] & 4),
            mapper_flags=mapper_flags,
            phase=struct.unpack_from("<h", body, 20)[0],
            joy1=struct.unpack_from("<H", body, 22)[0],
            joy2=struct.unpack_from("<H", body, 24)[0],
            rx_good=struct.unpack_from("<H", body, 26)[0],
            rx_bad=struct.unpack_from("<H", body, 28)[0],
            build_id=struct.unpack_from("<I", body, 30)[0],
            uptime=struct.unpack_from("<I", body, 34)[0],
            menu_on=bool(body[38] & 1), sdram_busy=bool(body[38] & 2),
            keys=body[39],
        )

    def describe(self) -> str:
        mapper = self.mapper_flags & 0xFF
        game = "none" if self.current_game == 0xFFFF else str(self.current_game)
        lines = [
            f"state      : {STATE_NAMES.get(self.state, self.state)}"
            f"{'  (menu shown)' if self.menu_on else ''}",
            f"build      : {self.build_id:08x} ({time.strftime('%Y-%m-%d %H:%M:%S', time.localtime(self.build_id))})"
            f"   uptime {self.uptime} s",
            f"sd card    : {'ready' if self.sd_ready else 'not ready'}"
            f"{' SDHC' if self.sd_hc else ''}{f'  error 0x{self.sd_err_code:02x}' if self.sd_err else ''}",
            f"library    : {'valid' if self.lib_valid else 'none'}, {self.game_count} games, "
            f"cursor {self.cursor}, running {game}",
            f"loader     : done={int(self.loader_done)} fail={int(self.loader_fail)} "
            f"error={int(self.load_error)} mapper={mapper}",
            f"sdram phase: {self.phase} steps",
            f"joypads    : {self.joy1:03x} {self.joy2:03x}   keys {self.keys:x}",
            f"packets    : good {self.rx_good}  bad {self.rx_bad}",
        ]
        return "\n".join(lines)


def guess_bind_address() -> str:
    """Pick the local address of the direct cable to the board."""
    candidates = []
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            candidates.append(info[4][0])
    except OSError:
        pass
    for address in candidates:
        if address.startswith("169.254."):
            return address
    return "0.0.0.0"


class K9Game:
    def __init__(self, bind: str | None = None, ip: str | None = None, timeout: float = 0.3,
                 port: str | None = None):
        self.timeout = timeout
        self.seq = int.from_bytes(os.urandom(2), 'little')
        ip = ip or os.environ.get("K9GAME_IP")
        port = port or os.environ.get("K9GAME_PORT")
        if ip and (ip.upper().startswith('COM') or ip.startswith('serial:')):
            port, ip = ip.removeprefix('serial:'), None
        if not port and (not ip or ip == 'auto'):
            port = detect_port()
        if port:
            if port == 'auto':
                port = detect_port()
            if not port:
                raise K9Error('No ESP32 USB Serial/JTAG device found')
            self.bind, self.target = port, (port, 0)
            self.sock = SerialTransport(port)
            return
        if ip == 'auto':
            ip = None
        self.bind = bind or os.environ.get("K9GAME_BIND") or guess_bind_address()
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 1 << 20)
        self.sock.bind((self.bind, 0))
        self.timeout = timeout
        if ip:
            self.target = (ip, PORT)
        else:
            self.target = (self._default_target(), PORT)

    def _default_target(self) -> str:
        # Unicast when the FPGA is on our subnet (no ARP problems), else broadcast.
        try:
            local = ipaddress.ip_address(self.bind)
            fpga = ipaddress.ip_address(DEFAULT_FPGA_IP)
            if local in ipaddress.ip_network("169.254.0.0/16") and fpga in ipaddress.ip_network("169.254.0.0/16"):
                return DEFAULT_FPGA_IP
        except ValueError:
            pass
        return "255.255.255.255"

    def close(self) -> None:
        self.sock.close()

    def _next_seq(self) -> int:
        self.seq = (self.seq + 1) & 0xFFFF
        return self.seq

    @staticmethod
    def packet(cmd: int, seq: int, arg0: int = 0, arg1: int = 0, payload: bytes = b"") -> bytes:
        return MAGIC + struct.pack("<BHHII", cmd, seq, 0, arg0 & 0xFFFFFFFF, arg1 & 0xFFFFFFFF) + payload

    def send(self, cmd: int, arg0: int = 0, arg1: int = 0, payload: bytes = b"") -> int:
        seq = self._next_seq()
        self.sock.sendto(self.packet(cmd, seq, arg0, arg1, payload), self.target)
        return seq

    def _drain(self) -> None:
        self.sock.setblocking(False)
        try:
            while True:
                self.sock.recvfrom(4096)
        except (BlockingIOError, OSError):
            pass
        finally:
            self.sock.setblocking(True)

    def recv_reply(self, cmd: int, seqs: set[int] | int, timeout: float) -> tuple[int, int, bytes]:
        if isinstance(seqs, int):
            seqs = {seqs}
        deadline = time.monotonic() + timeout
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError
            self.sock.settimeout(remaining)
            try:
                data, _ = self.sock.recvfrom(4096)
            except socket.timeout:
                raise TimeoutError from None
            if len(data) < 8 or data[:3] != MAGIC or data[3] != (cmd | 0x80):
                continue
            seq = struct.unpack_from("<H", data, 4)[0]
            if seq in seqs:
                return seq, data[6], data[8:]

    def request(self, cmd: int, arg0: int = 0, arg1: int = 0, payload: bytes = b"",
                timeout: float | None = None, retries: int = 5) -> tuple[int, bytes]:
        timeout = self.timeout if timeout is None else timeout
        last = None
        serial_seq = None
        for _ in range(retries):
            if isinstance(self.sock, SerialTransport) and serial_seq is not None:
                seq = serial_seq
                self.sock.sendto(self.packet(cmd, seq, arg0, arg1, payload), self.target)
            else:
                seq = self.send(cmd, arg0, arg1, payload)
                serial_seq = seq
            try:
                _, result, body = self.recv_reply(cmd, seq, timeout)
                return result, body
            except TimeoutError as exc:
                last = exc
        raise K9Error(f"no reply to command 0x{cmd:02x} from {self.target[0]} via {self.bind}") from last

    # ------------------------------------------------------------------
    def status(self) -> Status:
        _, body = self.request(CMD_PING)
        return Status.parse(body)

    def pad(self, joy1: int, joy2: int = 0) -> None:
        self.send(CMD_PAD, (joy1 & 0xFFF) | ((joy2 & 0xFFF) << 16), 0)

    def sd_read(self, lba: int) -> bytes:
        result, body = self.request(CMD_SD_READ, lba, timeout=1.0)
        if result != 0 or len(body) < 4 + 512:
            raise K9Error(f"SD read of LBA {lba} failed (code 0x{result:02x})")
        return body[4:4 + 512]

    def read_many(self, cmd: int, arguments: list[tuple[int, int]], window: int = 4):
        """Pipeline read-only requests without changing the FPGA command set."""
        if cmd not in (CMD_SD_READ, CMD_FL_READ):
            raise ValueError('Only non-mutating reads may use this pipeline')
        if not 1 <= window <= 4:
            raise ValueError('Read window must be 1..4')
        if not isinstance(self.sock, SerialTransport):
            return [self.request(cmd, a, b, timeout=1) for a, b in arguments]
        results = [None] * len(arguments)
        pending = {}
        next_index = 0
        attempts = {}
        while next_index < len(arguments) or pending:
            packets = []
            # Keep even the oldest missing reply inside ESP replay history.
            oldest = min(pending.values(), default=next_index)
            while next_index < len(arguments) and next_index - oldest < window:
                seq = self._next_seq()
                pending[seq] = next_index
                attempts[seq] = 0
                packets.append(self.packet(cmd, seq, *arguments[next_index]))
                next_index += 1
            if packets:
                self.sock.send_many(packets)
            try:
                seq, code, body = self.recv_reply(cmd, set(pending), .25)
            except TimeoutError:
                retries = []
                for seq, i in pending.items():
                    if attempts[seq] >= 4:
                        raise K9Error(f'Read command 0x{cmd:02x} timed out at {arguments[i]}')
                    attempts[seq] += 1
                    retries.append(self.packet(cmd, seq, *arguments[i]))
                self.sock.send_many(retries)
                continue
            results[pending.pop(seq)] = (code, body)
            del attempts[seq]
        return results

    def sd_read_blocks(self, lbas: list[int]) -> list[bytes]:
        replies = self.read_many(CMD_SD_READ, [(lba, 0) for lba in lbas])
        blocks = []
        for lba, (code, body) in zip(lbas, replies):
            if code or len(body) != 516 or struct.unpack_from('<I', body)[0] != lba:
                raise K9Error(f'SD read failed or wrong sector returned: {lba}')
            blocks.append(body[4:])
        return blocks

    def sd_init(self) -> Status:
        _, body = self.request(CMD_SD_INIT, timeout=5.0, retries=2)
        return Status.parse(body)

    def lib_reload(self) -> Status:
        _, body = self.request(CMD_LIB_RELOAD, timeout=5.0, retries=2)
        return Status.parse(body)

    def sd_write_blocks(self, blocks: list[tuple[int, bytes]], window: int = 4,
                        progress=None) -> None:
        """Write (lba, 512 bytes) blocks with a sliding window and retries."""
        if not 1 <= window <= 4 or any(len(data) != 512 for _, data in blocks):
            raise ValueError('SD writes require 512-byte sectors and window 1..4')
        pending: dict[int, tuple[int, bytes, float, int]] = {}
        queue = list(reversed(blocks))
        serial = isinstance(self.sock, SerialTransport)
        issued = []
        done = 0
        total = len(blocks)
        while queue or pending:
            # Completed later requests still occupy the window until the oldest
            # reply arrives. Otherwise a lost reply can outlive ESP's 8 entries
            # and a same-sequence retry could execute the sector write again.
            while issued and issued[0] not in pending:
                issued.pop(0)
            batch = []
            while queue and (len(issued) if serial else len(pending)) < window:
                lba, data = queue.pop()
                if isinstance(self.sock, SerialTransport):
                    seq = self._next_seq()
                    batch.append(self.packet(CMD_SD_WRITE, seq, lba, 0, data))
                    issued.append(seq)
                else:
                    seq = self.send(CMD_SD_WRITE, lba, 0, data)
                pending[seq] = (lba, data, time.monotonic(), 0)
            if batch:
                self.sock.send_many(batch)
            try:
                seq, result, _ = self.recv_reply(CMD_SD_WRITE, set(pending), 0.5)
            except TimeoutError:
                now = time.monotonic()
                for seq, (lba, data, sent, tries) in list(pending.items()):
                    if now - sent > 0.5:
                        del pending[seq]
                        if tries >= 8:
                            raise K9Error(f"SD write of LBA {lba} timed out")
                        if isinstance(self.sock, SerialTransport):
                            new = seq
                            self.sock.sendto(self.packet(CMD_SD_WRITE, seq, lba, 0, data), self.target)
                        else:
                            new = self.send(CMD_SD_WRITE, lba, 0, data)
                        pending[new] = (lba, data, now, tries + 1)
                continue
            lba, data, _, tries = pending.pop(seq)
            if result != 0:
                raise K9Error(f"SD write of LBA {lba} failed (code 0x{result:02x})")
            done += 1
            if progress:
                progress(done, total)

    def load_rom(self, rom: bytes, progress=None) -> tuple[int, bytes]:
        result, _ = self.request(CMD_LOAD_BEGIN, len(rom))
        if result != 0:
            raise K9Error("LOAD_BEGIN rejected")
        chunk = 1024
        offset = 0
        while offset < len(rom):
            data = rom[offset:offset + chunk]
            result, body = self.request(CMD_LOAD_DATA, offset, len(data), data, timeout=0.3, retries=8)
            expect = struct.unpack_from("<I", body, 0)[0] if len(body) >= 4 else -1
            if result == 0:
                offset = expect
            elif result == 1:
                offset = expect          # FPGA asks us to resend from here
            else:
                raise K9Error(f"LOAD_DATA failed (code {result})")
            if progress:
                progress(offset, len(rom))
        result, body = self.request(CMD_LOAD_END, timeout=0.5)
        return result, body

    def fb_lines(self, y: int, count: int) -> bytes:
        result, body = self.request(CMD_FB_READ, (y & 0xFF) | (count << 8), timeout=0.5)
        if result != 0 or len(body) < 4 + 256 * count:
            raise K9Error("framebuffer read failed")
        return body[4:4 + 256 * count]

    def text_ram(self) -> bytes:
        data = b""
        for offset in (0, 1024):
            result, body = self.request(CMD_TEXT_READ, offset | (1024 << 16), timeout=0.5)
            if result != 0:
                raise K9Error("text read failed")
            data += body[4:4 + 1024]
        return data

    def mem_read(self, addr: int, length: int) -> bytes:
        out = b""
        while length > 0:
            n = min(length, 1024)
            result, body = self.request(CMD_MEM_READ, addr, n, timeout=1.0)
            if result != 0:
                raise K9Error("memory read failed")
            out += body[4:4 + n]
            addr += n
            length -= n
        return out

    def bist(self, count: int = 0, full: bool = False, seed: int = 0) -> tuple[int, int, int, int, int]:
        result, body = self.request(CMD_BIST, count, (1 if full else 0) | ((seed & 0xFF) << 8),
                                    timeout=3.0, retries=1)
        errors, first = struct.unpack_from("<II", body, 0)
        expected, got = body[8], body[9]
        phase = struct.unpack_from("<h", body, 10)[0]
        return errors, first, expected, got, phase

    def phase_step(self, steps: int) -> int:
        _, body = self.request(CMD_PHASE, steps & 0xFFFF, timeout=1.0, retries=1)
        return struct.unpack_from("<h", body, 0)[0]


# ----------------------------------------------------------------------
# ROM handling and SD library image
# ----------------------------------------------------------------------
def read_nes(path: pathlib.Path) -> bytes:
    data = path.read_bytes()
    if len(data) < 16 or data[:4] != b"NES\x1a":
        raise K9Error(f"{path.name}: not an iNES file")
    header = bytearray(data[:16])
    body = data[16:]
    if header[6] & 0x04:                       # trainer: the core does not support it
        body = body[512:]
        header[6] &= ~0x04
    prg = header[4] * 16384
    chr_ = header[5] * 8192
    if prg > 512 * 1024 or chr_ > 512 * 1024:
        raise K9Error(f"{path.name}: PRG {prg // 1024} KB / CHR {chr_ // 1024} KB exceeds 512 KB")
    if len(body) < prg + chr_:
        raise K9Error(f"{path.name}: file is truncated")
    return bytes(header) + body[:prg + chr_]


def display_name(path: pathlib.Path) -> str:
    name = path.stem
    out = []
    for ch in name:
        out.append(ch if 0x20 <= ord(ch) < 0x7F else "?")
    return "".join(out)[:NAME_LEN]


def read_gb(path: pathlib.Path) -> tuple[bytes, int]:
    data = path.read_bytes()
    if len(data) < 0x150 or data[0x104:0x108] != bytes.fromhex("ceed6666"):
        raise K9Error(f"{path.name}: not a Game Boy ROM")
    if len(data) > 8 * 1024 * 1024:
        raise K9Error(f"{path.name}: larger than 8 MB")
    return data, TYPE_GBC if data[0x143] & 0x80 else TYPE_GB


def read_rom(path: pathlib.Path) -> tuple[bytes, int]:
    if path.suffix.lower() in (".sfc", ".smc"):
        import snes
        try:
            return snes.read_rom(path), 5
        except ValueError as exc:
            raise K9Error(f"{path.name}: {exc}") from exc
    if path.suffix.lower() in (".gb", ".gbc"):
        return read_gb(path)
    return read_nes(path), TYPE_NES


def build_library(roms: list[pathlib.Path], label: str = "K9+ NES") -> tuple[bytes, list[str]]:
    entries = []
    skipped = []
    for path in roms:
        try:
            entries.append((display_name(path),) + read_rom(path))
        except K9Error as exc:
            skipped.append(str(exc))
    entries.sort(key=lambda item: item[0].lower())
    count = len(entries)
    dir_sectors = max(1, (count * ENTRY_SIZE + 511) // 512)
    data_lba = 2 + dir_sectors           # LBA 1: boot request written by the cores
    directory = bytearray(dir_sectors * 512)
    blobs = []
    lba = data_lba
    for i, (name, rom, kind) in enumerate(entries):
        entry = bytearray(ENTRY_SIZE)
        raw = name.encode("ascii", "replace")[:NAME_LEN]
        entry[:len(raw)] = raw
        struct.pack_into("<IIIB", entry, NAME_LEN, lba, len(rom), zlib.crc32(rom), kind)
        directory[i * ENTRY_SIZE:(i + 1) * ENTRY_SIZE] = entry
        padded = rom + bytes((-len(rom)) % 512)
        blobs.append(padded)
        lba += len(padded) // 512
    header = bytearray(512)
    header[:8] = LIB_MAGIC
    struct.pack_into("<IIIIII", header, 8, LIB_VERSION, count, 2, dir_sectors, data_lba, lba)
    struct.pack_into("<I", header, 32, 1)                 # boot request sector
    raw_label = label.encode("ascii", "replace")[:32]
    header[64:64 + len(raw_label)] = raw_label
    image = bytes(header) + bytes(512) + bytes(directory) + b"".join(blobs)
    return image, skipped


def collect_roms(items: list[str], include_gba: bool = False) -> list[pathlib.Path]:
    roms = []
    extensions=(".nes", ".gb", ".gbc", ".gba", ".sfc", ".smc") if include_gba else (".nes", ".gb", ".gbc", ".sfc", ".smc")
    for item in items:
        path = pathlib.Path(item)
        if path.is_dir():
            roms.extend(sorted(p for p in path.rglob("*") if p.is_file() and p.suffix.lower() in extensions))
        elif path.exists():
            roms.append(path)
        else:
            raise K9Error(f"{item}: not found")
    return roms


# ----------------------------------------------------------------------
# Screenshot
# ----------------------------------------------------------------------
NES_PALETTE = [
    0x545454, 0x001e74, 0x081090, 0x300088, 0x440064, 0x5c0030, 0x540400, 0x3c1800,
    0x202a00, 0x083a00, 0x004000, 0x003c00, 0x00323c, 0x000000, 0x000000, 0x000000,
    0x989698, 0x084cc4, 0x3032ec, 0x5c1ee4, 0x8814b0, 0xa01464, 0x982220, 0x783c00,
    0x545a00, 0x287200, 0x087c00, 0x007628, 0x006678, 0x000000, 0x000000, 0x000000,
    0xeceeec, 0x4c9aec, 0x787cec, 0xb062ec, 0xe454ec, 0xec58b4, 0xec6a64, 0xd48820,
    0xa0aa00, 0x74c400, 0x4cd020, 0x38cc6c, 0x38b4cc, 0x3c3c3c, 0x000000, 0x000000,
    0xeceeec, 0xa8ccec, 0xbcbcec, 0xd4b2ec, 0xecaeec, 0xecaed4, 0xecb4b0, 0xe4c490,
    0xccd278, 0xb4de78, 0xa8e290, 0x98e2b4, 0xa0d6e4, 0xa0a2a0, 0x000000, 0x000000,
]
MENU_BG, MENU_FG, HL_BG, HL_FG = 0x101c3c, 0xe8e8e8, 0xf0a020, 0x101010


def load_font() -> list[int]:
    path = pathlib.Path(__file__).resolve().parents[1] / "rtl" / "font8x8.mem"
    return [int(line, 16) for line in path.read_text().split()]


def compose_screenshot(fb: bytes, text: bytes, menu_on: bool, scale_full: bool = True):
    from PIL import Image
    img = Image.new("RGB", (1280, 720))
    px = img.load()
    font = load_font() if menu_on else None
    for cy in range(720):
        yy = (cy * 224) // 720 + 8
        row, fy = cy // 24, (cy % 24) // 3
        for cx in range(160, 1120):
            if menu_on:
                col, fx = (cx - 160) // 24, ((cx - 160) % 24) // 3
                ch = text[(row << 6) | col]
                bit = (font[((ch & 0x7F) << 3) | fy] >> fx) & 1
                hl = ch & 0x80
                rgb = (HL_FG if hl else MENU_FG) if bit else (HL_BG if hl else MENU_BG)
            else:
                xx = ((cx - 160) * 256) // 960
                rgb = NES_PALETTE[fb[yy * 256 + xx] & 0x3F]
            px[cx, cy] = ((rgb >> 16) & 0xFF, (rgb >> 8) & 0xFF, rgb & 0xFF)
    return img


# ----------------------------------------------------------------------
# Keyboard controller (tkinter, no extra packages)
# ----------------------------------------------------------------------
KEYMAP = {
    "Up": BTN_UP, "Down": BTN_DOWN, "Left": BTN_LEFT, "Right": BTN_RIGHT,
    "x": BTN_A, "X": BTN_A, "z": BTN_B, "Z": BTN_B,
    "s": BTN_TURBO_A, "S": BTN_TURBO_A, "a": BTN_TURBO_B, "A": BTN_TURBO_B,
    "Return": BTN_START, "Shift_R": BTN_SELECT, "space": BTN_SELECT,
    "w": BTN_UP, "W": BTN_UP,
}


def run_pad(k9: K9Game) -> None:
    import tkinter as tk

    held: set[str] = set()
    state = {"joy": 0}
    root = tk.Tk()
    root.title("K9+ NES controller")
    info = tk.Label(root, justify="left", font=("Consolas", 11), text=(
        "Keep this window focused.\n\n"
        "  Arrows      D-pad\n"
        "  X / Z       A / B\n"
        "  S / A       turbo A / turbo B\n"
        "  Enter       START\n"
        "  Space/RShift SELECT\n"
        "  Esc         open menu   F5  reset game\n"
        "  SELECT+START (hold 0.5 s) also opens the menu\n"))
    info.pack(padx=16, pady=12)
    status = tk.Label(root, font=("Consolas", 11), fg="#225")
    status.pack(padx=16, pady=(0, 12))

    def update_joy():
        joy = 0
        for key in held:
            joy |= KEYMAP.get(key, 0)
        state["joy"] = joy

    def on_press(event):
        if event.keysym == "Escape":
            k9.send(CMD_MENU, 1)
            return
        if event.keysym == "F5":
            k9.send(CMD_RESET)
            return
        held.add(event.keysym)
        update_joy()

    def on_release(event):
        held.discard(event.keysym)
        update_joy()

    def on_focus_out(_event):
        held.clear()
        update_joy()

    def tick():
        k9.pad(state["joy"])
        status.config(text=f"buttons {state['joy']:03x}  ->  {k9.target[0]}")
        root.after(16, tick)

    root.bind("<KeyPress>", on_press)
    root.bind("<KeyRelease>", on_release)
    root.bind("<FocusOut>", on_focus_out)
    tick()
    root.mainloop()
    k9.pad(0)


# ----------------------------------------------------------------------
def progress_bar(label: str):
    start = time.monotonic()

    def show(done: int, total: int) -> None:
        if total <= 0:
            return
        pct = done * 100 // total
        rate = done / max(1e-3, time.monotonic() - start)
        sys.stdout.write(f"\r{label}: {pct:3d}% ({done}/{total}, {rate:.0f}/s)")
        sys.stdout.flush()
        if done >= total:
            sys.stdout.write("\n")
    return show


def cmd_status(k9: K9Game, args) -> None:
    target = k9.target[0] if isinstance(k9.sock, SerialTransport) else f"{k9.target[0]}:{PORT}"
    print(f"talking to {target} from {k9.bind}")
    print(k9.status().describe())


def cmd_load(k9: K9Game, args) -> None:
    rom = read_nes(pathlib.Path(args.rom))
    print(f"uploading {args.rom} ({len(rom)} bytes, mapper {(rom[6] >> 4) | (rom[7] & 0xF0)})")
    result, body = k9.load_rom(rom, progress_bar("upload"))
    if result != 0:
        raise K9Error("loader rejected the ROM (bad header or unsupported format)")
    print("running")
    if args.pad:
        run_pad(k9)


def cmd_pad(k9: K9Game, args) -> None:
    run_pad(k9)


def cmd_sd_image(k9: K9Game | None, args) -> None:
    roms = collect_roms(args.roms)
    image, skipped = build_library(roms, args.label)
    for message in skipped:
        print("skip:", message)
    pathlib.Path(args.output).write_bytes(image)
    count = struct.unpack_from("<I", image, 12)[0]
    print(f"wrote {args.output}: {count} games, {len(image) // 512} sectors "
          f"({len(image) / 1048576:.1f} MB)")


def cmd_sd_write(k9: K9Game, args) -> None:
    if not args.raw and not args.legacy:
        return cmd_sd_add(k9, args)
    roms = collect_roms(args.roms)
    image, skipped = build_library(roms, args.label)
    for message in skipped:
        print("skip:", message)
    count = struct.unpack_from("<I", image, 12)[0]
    sectors = len(image) // 512
    print(f"library: {count} games, {sectors} sectors ({len(image) / 1048576:.1f} MB)")
    status = k9.status()
    if not status.sd_ready:
        status = k9.sd_init()
        if not status.sd_ready:
            raise K9Error(f"SD card not ready (code 0x{status.sd_err_code:02x})")
    first = k9.sd_read(0)
    if not args.raw:
        import fat32
        try:
            vol = fat32.Fat32(k9.sd_read, lambda blocks: k9.sd_write_blocks(blocks))
        except fat32.FatError as exc:
            raise K9Error(f"{exc}; use --raw to dedicate the whole card to the library")
        print(f"FAT32 volume at LBA {vol.part_lba}, {vol.cluster_bytes // 1024} KB clusters; "
              f"writing K9NES.LIB (existing files are kept)")
        lba = vol.write_file("K9NES.LIB", image,
                             lambda blocks: k9.sd_write_blocks(blocks, progress=progress_bar("write")))
        ranges = [(lba + i, image[i * 512:(i + 1) * 512]) for i in range(sectors)]
    else:
        if first[:8] != LIB_MAGIC and first[510:512] == b"\x55\xaa" and not args.force:
            raise K9Error("--raw overwrites the partition table and every file on the card; "
                          "add --force to confirm")
        blocks = [(lba, image[lba * 512:(lba + 1) * 512]) for lba in range(1, sectors)]
        k9.sd_write_blocks(blocks, progress=progress_bar("write"))
        k9.sd_write_blocks([(0, image[:512])])
        ranges = [(i, image[i * 512:(i + 1) * 512]) for i in range(sectors)]
    if args.verify:
        show = progress_bar("verify")
        for n, (lba, data) in enumerate(ranges):
            if k9.sd_read(lba) != data:
                raise K9Error(f"verify failed at LBA {lba}")
            show(n + 1, len(ranges))
    status = k9.lib_reload()
    print(f"board reports {status.game_count} games (library {'valid' if status.lib_valid else 'INVALID'})")


def native_volume(k9: K9Game, create: bool = False):
    import fat32
    status = k9.status()
    if not status.sd_ready and not k9.sd_init().sd_ready:
        raise K9Error("SD card is not ready")
    try:
        vol = fat32.Fat32(k9.sd_read, k9.sd_write_blocks)
        if create:
            directory = vol.mkdir("rom")
        else:
            entry = vol.lookup("rom")
            if entry is None or not entry.is_dir:
                raise K9Error("no /rom directory on the FAT32 card")
            directory = entry.cluster
        return vol, directory
    except fat32.FatError as exc:
        raise K9Error(str(exc)) from exc


def cmd_sd_add(k9: K9Game, args) -> None:
    import fat32
    paths = collect_roms(args.roms, include_gba=True)
    if not paths:
        raise K9Error("no .nes/.gb/.gbc/.gba/.sfc/.smc files found")
    # Validate the complete batch before the first card write. Never silently
    # flatten two different source paths to the same destination filename.
    names = set()
    for path in paths:
        if path.name.casefold() in names:
            raise K9Error(f"duplicate destination filename: {path.name}")
        names.add(path.name.casefold())
        if path.suffix.lower() not in (".nes", ".gb", ".gbc", ".gba", ".sfc", ".smc"):
            raise K9Error(f"{path.name}: unsupported file extension")
        if path.suffix.lower()=='.gba':
            import gba
            gba.read_rom_file(path)
        else:read_rom(path)
        if path.suffix.lower() in (".gb", ".gbc") and path.stat().st_size > 4 * 1024 * 1024:
            raise K9Error(f"{path.name}: board supports at most 4 MB GB/GBC ROMs")
    # Finish any outstanding card load, then keep the user in the menu.
    k9.send(CMD_MENU, 1)
    k9.lib_reload()
    vol, directory = native_volume(k9, create=True)
    try:
        for path in paths:
            old = vol.lookup(path.name, directory)
            if old and not args.replace:
                raise K9Error(f"{path.name}: already exists; use --replace to overwrite")
        for path in paths:
            # Re-read one validated file at a time; folder imports must not
            # retain an entire library of decompressed GBA ROMs in memory.
            data = gba.read_rom_file(path) if path.suffix.lower() == '.gba' else path.read_bytes()
            print(f"/rom/{path.name}: {len(data)} bytes")
            entry = vol.write_native(path.name, data, directory, replace=args.replace,
                                     write_data=lambda blocks: k9.sd_write_blocks(blocks, progress=progress_bar("write")))
            if args.verify:
                show = progress_bar("verify")
                remaining, offset = len(data), 0
                for cluster in vol.chain(entry.cluster):
                    count = min(vol.spc, (remaining + 511) // 512)
                    if not count:
                        break
                    lbas = [vol.cluster_lba(cluster) + sector for sector in range(count)]
                    for block in k9.sd_read_blocks(lbas):
                        n = min(512, remaining)
                        if block[:n] != data[offset:offset + n]:
                            raise K9Error(f"verification failed: {path.name}, offset {offset}")
                        remaining -= n; offset += n
                        show(offset, len(data))
                if remaining:
                    raise K9Error(f"verification failed: truncated chain for {path.name}")
        # The FPGA can create this on first cross-core launch too; provisioning
        # here avoids a FAT allocation during the first transition.
        if vol.lookup("K9BOOT.REQ") is None:
            vol.write_file("K9BOOT.REQ", bytes(512))
    except fat32.FatError as exc:
        raise K9Error(str(exc)) from exc
    finally:
        status = k9.lib_reload()
    print(f"Copied {len(paths)} original files; board reports {status.game_count} games.")


def cmd_sd_delete(k9: K9Game, args) -> None:
    import fat32
    k9.send(CMD_MENU, 1)
    k9.lib_reload()
    vol, directory = native_volume(k9)
    try:
        names = list(dict.fromkeys(args.names))
        for name in names:
            if pathlib.PureWindowsPath(name).name != name or pathlib.PurePosixPath(name).name != name:
                raise K9Error("provide a filename in /rom, not a path")
            if pathlib.Path(name).suffix.lower() not in (".nes", ".gb", ".gbc", ".gba", ".sfc", ".smc"):
                raise K9Error("only .nes/.gb/.gbc/.gba/.sfc/.smc files may be deleted")
            entry = vol.lookup(name, directory)
            if entry is None:
                raise K9Error(f"{name}: not found")
            if entry.is_dir or entry.slot.entry[11] & 1:
                raise K9Error(f"{name}: cannot delete a directory or read-only file")
            if entry.cluster:
                vol.chain(entry.cluster)
        for name in names:
            vol.remove(name, directory)
            print(f"Deleted /rom/{name}")
    except fat32.FatError as exc:
        raise K9Error(str(exc)) from exc
    finally:
        k9.lib_reload()


def cmd_sd_read(k9: K9Game, args) -> None:
    data = k9.sd_read(args.lba)
    for offset in range(0, 512, 16):
        row = data[offset:offset + 16]
        text = "".join(chr(b) if 32 <= b < 127 else "." for b in row)
        print(f"{offset:03x}: {row.hex(' ')}  {text}")


def cmd_list(k9: K9Game, args) -> None:
    _, body = k9.request(CMD_PING)
    if body[44] & 2:
        vol, directory = native_volume(k9)
        entries = [e for e in vol.entries(directory) if not e.is_dir and
                   not e.slot.entry[11] & 0x06 and pathlib.Path(e.name).suffix.lower() in (".nes", ".gb", ".gbc", ".sfc", ".smc") and e.size >= 16]
        for index, entry in enumerate(entries[:512]):
            print(f"{index:5d}  {entry.name:<48}  {entry.size:8d} B  cluster {entry.cluster}")
        if len(entries) > 512:
            print("warning: only the first 512 files appear in the FPGA menu")
        return
    base = struct.unpack_from("<I", body, 40)[0]
    header = k9.sd_read(base)
    if header[:8] != LIB_MAGIC:
        raise K9Error("no K9 game library on the SD card")
    count, dir_lba = struct.unpack_from("<II", header, 12)
    dir_lba += base
    for sector in range((count + 7) // 8):
        data = k9.sd_read(dir_lba + sector)
        for i in range(8):
            index = sector * 8 + i
            if index >= count:
                break
            entry = data[i * 64:(i + 1) * 64]
            name = entry[:48].split(b"\0")[0].decode("ascii", "replace")
            lba, size = struct.unpack_from("<II", entry, 48)
            print(f"{index:5d}  {name:<48}  {size:8d} B  @LBA {lba}")


def cmd_select(k9: K9Game, args) -> None:
    k9.send(CMD_SELECT, args.index)
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        time.sleep(0.2)
        status = k9.status()
        if status.state != 3:
            break
    print(status.describe())


def cmd_menu(k9: K9Game, args) -> None:
    k9.send(CMD_MENU, 0 if args.close else 1)


def cmd_settings(k9: K9Game, args) -> None:
    aspects = {"4:3": 0, "square": 1, "16:9": 2}
    _, body = k9.request(CMD_SETTINGS, aspects[args.aspect] | (4 if args.scanlines == "on" else 0))
    print(f"aspect {args.aspect}, scanlines {args.scanlines}")


def cmd_reset(k9: K9Game, args) -> None:
    k9.request(CMD_RESET)


def cmd_screenshot(k9: K9Game, args) -> None:
    status = k9.status()
    fb = b"".join(k9.fb_lines(y, 4) for y in range(0, 240, 4))
    text = k9.text_ram()
    if status.mapper_flags >> 32 == 0x534e4553 and not status.menu_on:
        from PIL import Image
        pixels = bytes(c for v in fb[:256*224] for c in ((v>>4)*85, ((v>>2)&3)*85, (v&3)*85))
        game = Image.frombytes('RGB', (256,224), pixels).resize((768,672), Image.Resampling.NEAREST)
        img = Image.new('RGB', (1280,720)); img.paste(game, (256,24))
    else:
        img = compose_screenshot(fb, text, status.menu_on)
    img.save(args.output)
    print(f"saved {args.output} (menu {'on' if status.menu_on else 'off'}, "
          f"state {STATE_NAMES.get(status.state, status.state)})")


def cmd_bist(k9: K9Game, args) -> None:
    errors, first, expected, got, phase = k9.bist(args.count, args.full, args.seed)
    if errors:
        print(f"SDRAM self test: {errors} errors, first at 0x{first:06x} "
              f"(expected {expected:02x}, got {got:02x}), phase {phase}")
    else:
        print(f"SDRAM self test passed, phase {phase}")


def cmd_phase(k9: K9Game, args) -> None:
    print(f"phase now {k9.phase_step(args.steps)} steps")


def cmd_phase_scan(k9: K9Game, args) -> None:
    """Sweep the SDRAM pin clock through one period and pick a safe phase.

    Only the command setup/hold violation shows up as a narrow error band:
    after the SDRAM stops driving, the undriven DQ lines keep the last value,
    which hides the end of the read window.  The read hold margin grows as the
    SDRAM clock moves earlier, so the chosen phase sits 0.3 period before the
    error band (default 270 deg is about there on the K9+).
    """
    period = 8 * 56          # CLKOUT2 divide 8, 56 fine steps per VCO period
    step = args.step
    start = k9.phase_step(0)
    results = []
    for i in range(0, period, step):
        errors, *_ = k9.bist(args.count, False, i & 0xFF)
        results.append((k9.phase_step(0), errors))
        sys.stdout.write(f"\rphase {results[-1][0]:5d}: {errors:7d} errors   ")
        sys.stdout.flush()
        k9.phase_step(step)
    print()
    line = "".join("." if e == 0 else "X" for _, e in results)
    print(f"scan ({step} steps = {step * 26} ps per char, start {start}): {line}")
    flags = [e != 0 for _, e in results]
    n = len(flags)
    if not any(flags):
        target = start
        print("no error band found; keeping the start phase")
    elif all(flags):
        raise K9Error("every phase fails: check the SDRAM wiring/clock")
    else:
        # first failing position after a passing one = start of the error band
        band = next(i for i in range(n) if flags[i] and not flags[i - 1])
        target = results[band][0] - int(0.3 * period)
        print(f"error band starts at {results[band][0]}; choosing {target}")
    now = k9.phase_step(0)
    k9.phase_step(target - now)
    errors, *_ = k9.bist(0, True, 0x33)
    print(f"phase {k9.phase_step(0)}: full 8 MB test {errors} errors "
          f"(the loaded game was erased; reload it)")


def parse_slot(text: str) -> int:
    return SLOTS[text] if text in SLOTS else int(text, 0)


def cmd_flash_id(k9: K9Game, args) -> None:
    _, body = k9.request(CMD_FL_ID, timeout=1.0)
    status, mfr = body[0], body[1:4][::-1]
    print(f"JEDEC id {mfr.hex()}  status register {status:02x}")


def cmd_flash_write(k9: K9Game, args) -> None:
    """Write a core image (Vivado .bin) to a flash slot, then verify."""
    data = pathlib.Path(args.file).read_bytes()
    addr = parse_slot(args.slot)
    if addr == 0 and not args.force:
        raise K9Error("slot 0 holds the boot core; add --force to overwrite it")
    if addr % 0x10000:
        raise K9Error("slot address must be 64 KB aligned")
    k9.request(CMD_FL_UNPROT, timeout=2.0)
    blocks = -(-len(data) // 0x10000)
    show = progress_bar("erase")
    for b in range(blocks):
        result, _ = k9.request(CMD_FL_ERASE, addr + b * 0x10000, timeout=5.0, retries=2)
        if result:
            raise K9Error(f"erase failed at {addr + b * 0x10000:#x}")
        show(b + 1, blocks)
    pages = [(i, data[i:i + 256].ljust(256, b"\xff")) for i in range(0, len(data), 256)]
    pages = [(i, d) for i, d in pages if d != b"\xff" * 256]
    show = progress_bar("program")
    for n, (off, page) in enumerate(pages):
        result, _ = k9.request(CMD_FL_PROG, addr + off, 0, page, timeout=1.0)
        if result:
            raise K9Error(f"program failed at {addr + off:#x}")
        show(n + 1, len(pages))
    show = progress_bar("verify")
    total = -(-len(data) // 512)
    for n in range(total):
        _, body = k9.request(CMD_FL_READ, addr + n * 512, 512, timeout=1.0)
        want = data[n * 512:(n + 1) * 512]
        if body[4:4 + len(want)] != want:
            raise K9Error(f"verify failed at {addr + n * 512:#x}")
        show(n + 1, total)
    print(f"{args.file} written to flash {addr:#x}")


def cmd_reboot(k9: K9Game, args) -> None:
    k9.request(CMD_REBOOT, parse_slot(args.slot), timeout=1.0)
    print("rebooting")


def cmd_mem_read(k9: K9Game, args) -> None:
    data = k9.mem_read(args.addr, args.length)
    if args.output:
        pathlib.Path(args.output).write_bytes(data)
    else:
        for offset in range(0, len(data), 16):
            print(f"{args.addr + offset:06x}: {data[offset:offset + 16].hex(' ')}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--bind", help="local IPv4 address of the adapter wired to the board")
    parser.add_argument("--port", help="ESP32 USB port, e.g. COM7 (auto-detected by default)")
    parser.add_argument("--ip", help="board IP (default 169.254.75.57, or broadcast)")
    sub = parser.add_subparsers(dest="command", required=True)

    sub.add_parser("status", help="show board status").set_defaults(func=cmd_status)
    p = sub.add_parser("load", help="upload a .nes file over Ethernet and run it")
    p.add_argument("rom")
    p.add_argument("--pad", action="store_true", help="open the keyboard controller afterwards")
    p.set_defaults(func=cmd_load)
    sub.add_parser("pad", help="keyboard controller window").set_defaults(func=cmd_pad)
    def gui(_board, _args):
        import k9gui
        k9gui.main()
    sub.add_parser("gui", help="open the integrated desktop ROM manager and keyboard pad").set_defaults(func=gui, offline=True)
    p = sub.add_parser("sd-write", aliases=["sd-add"], help="copy original .nes/.gb/.gbc/.gba/.sfc/.smc files into /rom (keeps other games)")
    p.add_argument("roms", nargs="+", help="ROM files or directories (recursive, flattened into /rom)")
    p.add_argument("--replace", action="store_true", help="replace same-name files; default refuses overwriting")
    p.add_argument("--legacy", action="store_true", help="write the old K9NES.LIB instead of original files")
    p.add_argument("--label", default="K9+ NES")
    p.add_argument("--verify", action="store_true")
    p.add_argument("--raw", action="store_true", help="write to LBA 0, dedicating the whole card")
    p.add_argument("--force", action="store_true", help="with --raw: overwrite an existing filesystem")
    p.set_defaults(func=cmd_sd_write)
    p = sub.add_parser("sd-delete", aliases=["sd-rm"], help="delete explicitly named ROM files from /rom")
    p.add_argument("names", nargs="+", help="exact filenames including extension (no wildcards)")
    p.set_defaults(func=cmd_sd_delete)
    p = sub.add_parser("sd-image", help="build a raw library image file (for dd / Win32DiskImager)")
    p.add_argument("roms", nargs="+")
    p.add_argument("-o", "--output", default="k9nes_library.img")
    p.add_argument("--label", default="K9+ NES")
    p.set_defaults(func=cmd_sd_image, offline=True)
    p = sub.add_parser("sd-read", help="hex dump one SD block")
    p.add_argument("lba", type=lambda s: int(s, 0))
    p.set_defaults(func=cmd_sd_read)
    sub.add_parser("list", help="list the games in the SD library").set_defaults(func=cmd_list)
    p = sub.add_parser("select", help="start game N from the SD library")
    p.add_argument("index", type=int)
    p.set_defaults(func=cmd_select)
    p = sub.add_parser("menu", help="open (or --close) the menu")
    p.add_argument("--close", action="store_true")
    p.set_defaults(func=cmd_menu)
    sub.add_parser("reset", help="reset the running game").set_defaults(func=cmd_reset)
    p = sub.add_parser("settings", help="display settings")
    p.add_argument("--aspect", choices=["4:3", "square", "16:9"], default="4:3")
    p.add_argument("--scanlines", choices=["on", "off"], default="off")
    p.set_defaults(func=cmd_settings)
    p = sub.add_parser("screenshot", help="save the current screen as PNG")
    p.add_argument("output", nargs="?", default="k9nes_screen.png")
    p.set_defaults(func=cmd_screenshot)
    p = sub.add_parser("bist", help="SDRAM self test (the running game restarts)")
    p.add_argument("--count", type=int, default=0, help="bytes to test (default 512K)")
    p.add_argument("--full", action="store_true", help="test all 8 MB (destroys the loaded game)")
    p.add_argument("--seed", type=int, default=1)
    p.set_defaults(func=cmd_bist)
    p = sub.add_parser("phase", help="shift the SDRAM clock phase by N fine steps")
    p.add_argument("steps", type=int)
    p.set_defaults(func=cmd_phase)
    p = sub.add_parser("phase-scan", help="find and select the best SDRAM clock phase")
    p.add_argument("--step", type=int, default=8)
    p.add_argument("--count", type=int, default=32768)
    p.set_defaults(func=cmd_phase_scan)
    sub.add_parser("flash-id", help="show the SPI flash id").set_defaults(func=cmd_flash_id)
    p = sub.add_parser("flash-write", help="write a core .bin into a flash slot (nes, gb or address)")
    p.add_argument("file")
    p.add_argument("--slot", default="gb")
    p.add_argument("--force", action="store_true", help="allow overwriting slot 0 (boot core)")
    p.set_defaults(func=cmd_flash_write)
    p = sub.add_parser("reboot", help="warm boot into a flash slot")
    p.add_argument("--slot", default="nes")
    p.set_defaults(func=cmd_reboot)
    p = sub.add_parser("mem-read", help="read NES SDRAM bytes (the game restarts)")
    p.add_argument("addr", type=lambda s: int(s, 0))
    p.add_argument("length", type=lambda s: int(s, 0))
    p.add_argument("-o", "--output")
    p.set_defaults(func=cmd_mem_read)

    args = parser.parse_args(argv)
    if getattr(args, "offline", False):
        args.func(None, args)
        return 0
    k9 = K9Game(args.bind, args.ip, port=args.port)
    try:
        args.func(k9, args)
    except (K9Error, OSError, ValueError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    finally:
        k9.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
