"""Minimal FAT32 support for placing K9NES.LIB on an SD card sector by sector.

The FPGA finds the game library as the file K9NES.LIB in the root directory
of the first FAT32 partition and reads it as one contiguous run of sectors,
so this module only ever allocates a single contiguous cluster run.  It works
through two callbacks (read one sector, write a list of sectors), which lets
the same code operate on the board's card over Ethernet or on an image file.

Write order keeps the volume consistent if interrupted: file data, FAT chain
(all FAT copies), directory entry, then the old chain is released.
"""
from __future__ import annotations

import struct
import time
from dataclasses import dataclass
from typing import Callable

SECTOR = 512
FREE = 0
EOC = 0x0FFFFFFF


class FatError(RuntimeError):
    pass


@dataclass
class DirSlot:
    lba: int
    offset: int
    entry: bytes


def short_name(name: str) -> bytes:
    base, _, ext = name.upper().partition(".")
    if not (1 <= len(base) <= 8 and len(ext) <= 3):
        raise FatError(f"{name}: not an 8.3 file name")
    return base.ljust(8).encode("ascii") + ext.ljust(3).encode("ascii")


def fat_time(t: float | None = None) -> tuple[int, int]:
    lt = time.localtime(t)
    date = ((lt.tm_year - 1980) << 9) | (lt.tm_mon << 5) | lt.tm_mday
    tod = (lt.tm_hour << 11) | (lt.tm_min << 5) | (lt.tm_sec // 2)
    return tod, date


class Fat32:
    def __init__(self, read: Callable[[int], bytes],
                 write: Callable[[list[tuple[int, bytes]]], None]):
        self._read = read
        self._write = write
        self._fat_cache: dict[int, bytearray] = {}
        self._dirty: set[int] = set()
        self._mount()

    # ------------------------------------------------------------------
    def _mount(self) -> None:
        lba0 = self._read(0)
        if lba0[510:512] != b"\x55\xaa":
            raise FatError("no MBR / boot sector signature in LBA 0")
        if lba0[82:87] == b"FAT32":
            self.part_lba = 0
            vbr = lba0
        else:
            self.part_lba = None
            for i in range(4):
                entry = lba0[446 + 16 * i:462 + 16 * i]
                if entry[4] in (0x0B, 0x0C):
                    self.part_lba = struct.unpack_from("<I", entry, 8)[0]
                    break
            if self.part_lba is None:
                raise FatError("no FAT32 partition in the MBR")
            vbr = self._read(self.part_lba)
        if vbr[82:87] != b"FAT32" or vbr[510:512] != b"\x55\xaa":
            raise FatError("partition is not FAT32")
        bps, self.spc, self.reserved, self.nfats = struct.unpack_from("<HBHB", vbr, 11)
        if bps != SECTOR:
            raise FatError(f"unsupported sector size {bps}")
        total16 = struct.unpack_from("<H", vbr, 19)[0]
        total32 = struct.unpack_from("<I", vbr, 32)[0]
        self.total = total32 or total16
        self.fat_size = struct.unpack_from("<I", vbr, 36)[0]
        self.root_cluster = struct.unpack_from("<I", vbr, 44)[0]
        self.fsinfo = struct.unpack_from("<H", vbr, 48)[0]
        self.fat_lba = self.part_lba + self.reserved
        self.data_lba = self.fat_lba + self.nfats * self.fat_size
        self.clusters = (self.total - self.reserved - self.nfats * self.fat_size) // self.spc
        self.cluster_bytes = self.spc * SECTOR

    def cluster_lba(self, cluster: int) -> int:
        return self.data_lba + (cluster - 2) * self.spc

    # ------------------------------------------------------------------ FAT
    def _fat_sector(self, index: int) -> bytearray:
        if index not in self._fat_cache:
            self._fat_cache[index] = bytearray(self._read(self.fat_lba + index))
        return self._fat_cache[index]

    def get(self, cluster: int) -> int:
        sec = self._fat_sector(cluster // 128)
        return struct.unpack_from("<I", sec, (cluster % 128) * 4)[0] & 0x0FFFFFFF

    def put(self, cluster: int, value: int) -> None:
        sec = self._fat_sector(cluster // 128)
        off = (cluster % 128) * 4
        old = struct.unpack_from("<I", sec, off)[0]
        struct.pack_into("<I", sec, off, (old & 0xF0000000) | (value & 0x0FFFFFFF))
        self._dirty.add(cluster // 128)

    def flush_fat(self) -> None:
        blocks = []
        for index in sorted(self._dirty):
            for copy in range(self.nfats):
                blocks.append((self.fat_lba + copy * self.fat_size + index,
                               bytes(self._fat_cache[index])))
        if blocks:
            self._write(blocks)
        self._dirty.clear()

    def chain(self, first: int) -> list[int]:
        out = []
        cluster = first
        while 2 <= cluster < 0x0FFFFFF8:
            out.append(cluster)
            if len(out) > self.clusters:
                raise FatError("FAT chain loop")
            cluster = self.get(cluster)
        return out

    def find_free_run(self, count: int, hint: int = 2) -> int:
        """First cluster of a run of `count` free clusters."""
        last = self.clusters + 1
        hint = hint if 2 <= hint <= last else 2
        for start_at in (hint, 2):
            run_start, run_len = None, 0
            cluster = start_at
            while cluster <= last:
                if self.get(cluster) == FREE:
                    if run_start is None:
                        run_start, run_len = cluster, 0
                    run_len += 1
                    if run_len == count:
                        return run_start
                else:
                    run_start, run_len = None, 0
                cluster += 1
        raise FatError(f"no contiguous run of {count} free clusters")

    # ------------------------------------------------------------------ directory
    def root_slots(self) -> list[DirSlot]:
        """Directory entries of the first root-directory cluster (what the FPGA scans)."""
        out = []
        base = self.cluster_lba(self.root_cluster)
        for s in range(self.spc):
            data = self._read(base + s)
            for i in range(16):
                out.append(DirSlot(base + s, i * 32, data[i * 32:(i + 1) * 32]))
        return out

    def find(self, name: str) -> DirSlot | None:
        want = short_name(name)
        for slot in self.root_slots():
            if slot.entry[0] == 0:
                return None
            if slot.entry[0] != 0xE5 and slot.entry[11] != 0x0F and slot.entry[:11] == want:
                return slot
        return None

    def _free_slot(self) -> DirSlot:
        for slot in self.root_slots():
            if slot.entry[0] in (0x00, 0xE5):
                return slot
        raise FatError("no free entry in the first root directory cluster")

    def _write_entry(self, slot: DirSlot, entry: bytes) -> None:
        sector = bytearray(self._read(slot.lba))
        sector[slot.offset:slot.offset + 32] = entry
        self._write([(slot.lba, bytes(sector))])

    def file_info(self, name: str) -> tuple[int, int, bool] | None:
        """(first cluster, size, contiguous) of a root-directory file."""
        slot = self.find(name)
        if slot is None:
            return None
        first = (struct.unpack_from("<H", slot.entry, 20)[0] << 16) | struct.unpack_from("<H", slot.entry, 26)[0]
        size = struct.unpack_from("<I", slot.entry, 28)[0]
        chain = self.chain(first) if first else []
        contiguous = all(b == a + 1 for a, b in zip(chain, chain[1:]))
        return first, size, contiguous

    # ------------------------------------------------------------------ write
    def write_file(self, name: str, data: bytes,
                   write_data: Callable[[list[tuple[int, bytes]]], None] | None = None) -> int:
        """Create or replace a contiguous root-directory file; returns its first LBA."""
        write_data = write_data or self._write
        count = max(1, -(-len(data) // self.cluster_bytes))
        old = self.find(name)
        old_chain = []
        if old is not None:
            first = (struct.unpack_from("<H", old.entry, 20)[0] << 16) | struct.unpack_from("<H", old.entry, 26)[0]
            old_chain = self.chain(first) if first else []
        slot = old or self._free_slot()

        info = self._read(self.part_lba + self.fsinfo)
        hint = struct.unpack_from("<I", info, 492)[0]
        first = self.find_free_run(count, hint if hint != 0xFFFFFFFF else 2)

        lba = self.cluster_lba(first)
        padded = data + bytes(count * self.cluster_bytes - len(data))
        write_data([(lba + i, padded[i * SECTOR:(i + 1) * SECTOR])
                    for i in range(count * self.spc)])

        for i in range(count):
            self.put(first + i, first + i + 1 if i + 1 < count else EOC)
        self.flush_fat()

        tod, date = fat_time()
        entry = bytearray(32)
        entry[:11] = short_name(name)
        entry[11] = 0x20                                  # archive
        struct.pack_into("<BBHHH", entry, 12, 0, 0, tod, date, date)
        struct.pack_into("<H", entry, 20, first >> 16)
        struct.pack_into("<HH", entry, 22, tod, date)
        struct.pack_into("<H", entry, 26, first & 0xFFFF)
        struct.pack_into("<I", entry, 28, len(data))
        self._write_entry(slot, bytes(entry))

        for cluster in old_chain:
            self.put(cluster, FREE)
        self.flush_fat()

        info = bytearray(self._read(self.part_lba + self.fsinfo))
        if info[0:4] == b"RRaA" and info[484:488] == b"rrAa":
            free = struct.unpack_from("<I", info, 488)[0]
            if free != 0xFFFFFFFF:
                struct.pack_into("<I", info, 488, max(0, free - count + len(old_chain)))
            struct.pack_into("<I", info, 492, first + count)
            self._write([(self.part_lba + self.fsinfo, bytes(info))])
        return lba


def format_image(sectors: int, part_lba: int = 2048, spc: int = 8) -> bytearray:
    """A small MBR + FAT32 image for tests (not a general mkfs)."""
    img = bytearray(sectors * SECTOR)
    part_sectors = sectors - part_lba
    reserved, nfats = 32, 2
    clusters_guess = part_sectors // spc
    fat_size = -(-(clusters_guess + 2) * 4 // SECTOR)
    mbr = bytearray(SECTOR)
    struct.pack_into("<B3sB3sII", mbr, 446, 0, b"\0\0\0", 0x0C, b"\0\0\0", part_lba, part_sectors)
    mbr[510:512] = b"\x55\xaa"
    img[0:SECTOR] = mbr
    vbr = bytearray(SECTOR)
    vbr[0:3] = b"\xeb\x58\x90"
    vbr[3:11] = b"K9TEST  "
    struct.pack_into("<HBHBHHBHHHII", vbr, 11, SECTOR, spc, reserved, nfats, 0, 0, 0xF8, 0, 63, 255,
                     part_lba, part_sectors)
    struct.pack_into("<IHHIHH", vbr, 36, fat_size, 0, 0, 2, 1, 6)
    vbr[66] = 0x29
    vbr[71:82] = b"NO NAME    "
    vbr[82:90] = b"FAT32   "
    vbr[510:512] = b"\x55\xaa"
    img[part_lba * SECTOR:(part_lba + 1) * SECTOR] = vbr
    info = bytearray(SECTOR)
    info[0:4] = b"RRaA"
    info[484:488] = b"rrAa"
    struct.pack_into("<II", info, 488, clusters_guess - 1, 3)
    info[510:512] = b"\x55\xaa"
    img[(part_lba + 1) * SECTOR:(part_lba + 2) * SECTOR] = info
    for copy in range(nfats):
        fat = (part_lba + reserved + copy * fat_size) * SECTOR
        struct.pack_into("<III", img, fat, 0x0FFFFFF8, 0x0FFFFFFF, EOC)   # root = cluster 2
    return img
