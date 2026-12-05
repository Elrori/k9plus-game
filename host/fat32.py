"""Sector-based FAT32 access for native ROM files and legacy K9NES.LIB.

Native files support fragmented FAT chains, long UTF-16 names and directory
growth. The legacy write_file() path retains contiguous K9NES.LIB support.
Two callbacks (read sector, write sectors) work over Ethernet or an image.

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


@dataclass
class FileEntry:
    name: str
    slot: DirSlot
    lfn_slots: list[DirSlot]

    @property
    def cluster(self) -> int:
        e = self.slot.entry
        return ((struct.unpack_from("<H", e, 20)[0] << 16) |
                struct.unpack_from("<H", e, 26)[0]) & 0x0FFFFFFF

    @property
    def size(self) -> int:
        return struct.unpack_from("<I", self.slot.entry, 28)[0]

    @property
    def is_dir(self) -> bool:
        return bool(self.slot.entry[11] & 0x10)


def lfn_checksum(alias: bytes) -> int:
    value = 0
    for byte in alias:
        value = (((value & 1) << 7) | (value >> 1)) + byte
        value &= 255
    return value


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
        if self.spc not in (1, 2, 4, 8, 16, 32, 64, 128):
            raise FatError(f"invalid sectors per cluster: {self.spc}")
        total16 = struct.unpack_from("<H", vbr, 19)[0]
        total32 = struct.unpack_from("<I", vbr, 32)[0]
        self.total = total32 or total16
        self.fat_size = struct.unpack_from("<I", vbr, 36)[0]
        flags = struct.unpack_from("<H", vbr, 40)[0]
        if flags & 0x80:
            raise FatError("non-mirrored FAT32 volumes are not supported")
        self.root_cluster = struct.unpack_from("<I", vbr, 44)[0]
        self.fsinfo = struct.unpack_from("<H", vbr, 48)[0]
        self.fat_lba = self.part_lba + self.reserved
        self.data_lba = self.fat_lba + self.nfats * self.fat_size
        self.clusters = (self.total - self.reserved - self.nfats * self.fat_size) // self.spc
        self.cluster_bytes = self.spc * SECTOR
        if (self.spc not in (1, 2, 4, 8, 16, 32, 64, 128) or
                self.nfats not in (1, 2) or not self.reserved or not self.fat_size or
                not 2 <= self.root_cluster <= self.clusters + 1 or
                (self.clusters + 2) * 4 > self.fat_size * SECTOR):
            raise FatError("invalid FAT32 geometry")

    def cluster_lba(self, cluster: int) -> int:
        if not 2 <= cluster <= self.clusters + 1:
            raise FatError(f"cluster out of range: {cluster:#x}")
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
        seen = set()
        cluster = first
        while cluster < 0x0FFFFFF8:
            if not 2 <= cluster <= self.clusters + 1 or cluster in seen:
                raise FatError("invalid or cyclic FAT chain")
            seen.add(cluster)
            out.append(cluster)
            cluster = self.get(cluster)
        return out

    def directory_slots(self, first: int) -> list[DirSlot]:
        out = []
        for cluster in self.chain(first):
            base = self.cluster_lba(cluster)
            for s in range(self.spc):
                data = self._read(base + s)
                out.extend(DirSlot(base + s, i * 32, data[i * 32:(i + 1) * 32])
                           for i in range(16))
        return out

    def entries(self, first: int | None = None) -> list[FileEntry]:
        out, pending = [], []
        for slot in self.directory_slots(first or self.root_cluster):
            e = slot.entry
            if e[0] == 0:
                break
            if e[0] == 0xE5:
                pending = []
                continue
            if e[11] == 0x0F:
                if e[0] & 0x40:
                    pending = []
                pending.append(slot)
                continue
            if e[11] & 8:
                pending = []
                continue
            base = e[:8].decode("ascii", "replace").rstrip()
            ext = e[8:11].decode("ascii", "replace").rstrip()
            name = base + ("." + ext if ext else "")
            valid = (bool(pending) and pending[0].entry[0] == (0x40 | len(pending)) and
                     all(p.entry[0] == (len(pending) - i | (0x40 if i == 0 else 0))
                         and p.entry[13] == lfn_checksum(e[:11]) and p.entry[12] == 0
                         and p.entry[26:28] == b"\0\0" for i, p in enumerate(pending)))
            if valid:
                raw = b"".join(p.entry[1:11] + p.entry[14:26] + p.entry[28:32]
                               for p in reversed(pending))
                units = [raw[i:i + 2] for i in range(0, len(raw), 2)]
                end = next((i for i, u in enumerate(units) if u in (b"\0\0", b"\xff\xff")), len(units))
                name = b"".join(units[:end]).decode("utf-16le", "replace")
            out.append(FileEntry(name, slot, pending if valid else []))
            pending = []
        return out

    def lookup(self, name: str, first: int | None = None) -> FileEntry | None:
        return next((e for e in self.entries(first) if e.name.casefold() == name.casefold()), None)

    def read_entry(self, entry: FileEntry) -> bytes:
        if entry.is_dir:
            raise FatError(f"{entry.name}: is a directory")
        chain = self.chain(entry.cluster) if entry.cluster else []
        if len(chain) * self.cluster_bytes < entry.size:
            raise FatError(f"{entry.name}: truncated FAT chain")
        lbas = [self.cluster_lba(c) + s for c in chain for s in range(self.spc)]
        board = getattr(self._read, '__self__', None)
        if board is not None and callable(getattr(board, 'sd_read_blocks', None)):
            return b''.join(board.sd_read_blocks(lbas))[:entry.size]
        return b"".join(self._read(lba) for lba in lbas)[:entry.size]

    def _allocate(self, count: int) -> list[int]:
        # Fragmentation is normal on cards populated with an ordinary file copy.
        result = []
        for c in range(2, self.clusters + 2):
            if self.get(c) == FREE:
                result.append(c)
                if len(result) == count:
                    return result
        raise FatError(f"not enough free space for {count} clusters")

    def _link(self, chain: list[int]) -> None:
        for i, c in enumerate(chain):
            self.put(c, chain[i + 1] if i + 1 < len(chain) else EOC)
        self.flush_fat()

    def _fsinfo_unknown(self) -> None:
        # Both the primary and standard backup FSInfo are hints, never allocation authority.
        vbr = self._read(self.part_lba)
        backup = struct.unpack_from("<H", vbr, 50)[0]
        locations = {self.fsinfo}
        if backup not in (0, 0xFFFF):
            locations.add(backup + self.fsinfo)
        for offset in locations:
            if not 0 < offset < self.reserved:
                continue
            info = bytearray(self._read(self.part_lba + offset))
            if info[:4] == b"RRaA" and info[484:488] == b"rrAa":
                info[488:496] = b"\xff" * 8
                self._write([(self.part_lba + offset, bytes(info))])

    def _slots(self, first: int, count: int) -> list[DirSlot]:
        slots = self.directory_slots(first)
        run, ended = [], False
        for index, slot in enumerate(slots):
            ended |= slot.entry[0] == 0
            if ended or slot.entry[0] == 0xE5:
                run.append(slot)
                if len(run) == count:
                    # Advancing past a 0x00 end marker must not resurrect stale
                    # entries in previously unused directory bytes.
                    if ended and index + 1 < len(slots):
                        following = slots[index + 1]
                        self._write_entry(following, bytes(32))
                    return run
            else:
                run = []
        old = self.chain(first)
        more = self._allocate(max(1, -(-(count - len(run)) // (self.spc * 16))))
        self._write([(self.cluster_lba(c) + s, bytes(SECTOR)) for c in more for s in range(self.spc)])
        self._link(more)
        self.put(old[-1], more[0])
        self.flush_fat()
        self._fsinfo_unknown()
        for c in more:
            for s in range(self.spc):
                run.extend(DirSlot(self.cluster_lba(c) + s, i * 32, bytes(32)) for i in range(16))
        return run[:count]

    def mkdir(self, name: str = "rom") -> int:
        existing = self.lookup(name)
        if existing:
            if not existing.is_dir:
                raise FatError(f"{name}: not a directory")
            return existing.cluster
        alias = short_name(name)
        slot = self._slots(self.root_cluster, 1)[0]
        cluster = self._allocate(1)[0]
        data = bytearray(self.cluster_bytes)
        for offset, label, target in ((0, b".          ", cluster), (32, b"..         ", 0)):
            data[offset:offset + 11] = label
            data[offset + 11] = 0x10
            struct.pack_into("<H", data, offset + 20, target >> 16)
            struct.pack_into("<H", data, offset + 26, target & 0xFFFF)
        self._write([(self.cluster_lba(cluster) + s, bytes(data[s * SECTOR:(s + 1) * SECTOR]))
                     for s in range(self.spc)])
        self._link([cluster])
        e = bytearray(32)
        e[:11], e[11] = alias, 0x10
        struct.pack_into("<H", e, 20, cluster >> 16)
        struct.pack_into("<H", e, 26, cluster & 0xFFFF)
        self._write_entry(slot, bytes(e))
        self._fsinfo_unknown()
        return cluster

    def remove(self, name: str, first: int) -> None:
        entry = self.lookup(name, first)
        if entry is None:
            raise FatError(f"{name}: not found")
        if entry.is_dir:
            raise FatError(f"{name}: refusing to delete a directory")
        if entry.slot.entry[11] & 1:
            raise FatError(f"{name}: read-only file")
        chain = self.chain(entry.cluster) if entry.cluster else []
        # Unpublish before freeing; interrupted deletion cannot leave a dangling file.
        for slot in [entry.slot] + entry.lfn_slots:
            self._write_entry(slot, b"\xe5" + slot.entry[1:])
        for c in chain:
            self.put(c, FREE)
        self.flush_fat()
        self._fsinfo_unknown()

    def write_native(self, name: str, data: bytes, first: int, *, replace: bool = False,
                     write_data=None) -> FileEntry:
        if (not name or name in (".", "..") or name[-1] in " ." or
                any(ord(c) < 32 or c in '"*/:<>?\\|' for c in name)):
            raise FatError(f"{name!r}: invalid FAT filename")
        raw = name.encode("utf-16le")
        if len(raw) > 510:
            raise FatError("filename exceeds 255 UTF-16 units")
        entries = self.entries(first)
        old = self.lookup(name, first)
        if old and (not replace or old.is_dir or old.slot.entry[11] & 1):
            raise FatError(f"{name}: already exists, is read-only, or is a directory (use --replace for a file)")
        old_chain = self.chain(old.cluster) if old and old.cluster else []
        aliases = {e.slot.entry[:11] for e in entries}
        stem, _, ext = name.rpartition(".")
        if not stem:
            stem, ext = name, ""
        clean = lambda s: "".join(c for c in s.upper() if c.isascii() and (c.isalnum() or c in "_-$!#%&'()@^`{}~"))
        base, suffix = clean(stem) or "ROM", clean(ext)[:3]
        alias = None
        for n in range(1, 1000000):
            tail = "~" + str(n)
            candidate = (base[:8 - len(tail)] + tail).ljust(8).encode() + suffix.ljust(3).encode()
            if candidate not in aliases:
                alias = candidate
                break
        if alias is None:
            raise FatError("no free short filename alias")
        units = [raw[i:i + 2] for i in range(0, len(raw), 2)]
        nlfn = -(-len(units) // 13)
        units += [b"\0\0"] + [b"\xff\xff"] * 13
        slots = self._slots(first, nlfn + 1)
        chain = self._allocate(max(1, -(-len(data) // self.cluster_bytes)))
        padded = data + bytes(len(chain) * self.cluster_bytes - len(data))
        blocks = [(self.cluster_lba(c) + s, padded[(i * self.spc + s) * SECTOR:(i * self.spc + s + 1) * SECTOR])
                  for i, c in enumerate(chain) for s in range(self.spc)]
        (write_data or self._write)(blocks)
        self._link(chain)
        checksum = lfn_checksum(alias)
        for i, slot in enumerate(slots[:-1]):
            ordinal = nlfn - i
            e = bytearray(32)
            e[0], e[11], e[13] = ordinal | (0x40 if i == 0 else 0), 0x0F, checksum
            chunk = b"".join(units[(ordinal - 1) * 13:ordinal * 13])
            e[1:11], e[14:26], e[28:32] = chunk[:10], chunk[10:22], chunk[22:26]
            self._write_entry(slot, bytes(e))
        e = bytearray(32)
        e[:11], e[11] = alias, 0x20
        tod, date = fat_time()
        struct.pack_into("<HH", e, 22, tod, date)
        struct.pack_into("<H", e, 20, chain[0] >> 16)
        struct.pack_into("<H", e, 26, chain[0] & 0xFFFF)
        struct.pack_into("<I", e, 28, len(data))
        # Publish new data before deleting the previous version.
        self._write_entry(slots[-1], bytes(e))
        if old:
            for slot in [old.slot] + old.lfn_slots:
                self._write_entry(slot, b"\xe5" + slot.entry[1:])
            for c in old_chain:
                self.put(c, FREE)
            self.flush_fat()
        self._fsinfo_unknown()
        return FileEntry(name, DirSlot(slots[-1].lba, slots[-1].offset, bytes(e)), slots[:-1])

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
        """All root-directory clusters, including ordinary Windows extensions."""
        return self.directory_slots(self.root_cluster)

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
        return self._slots(self.root_cluster, 1)[0]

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
