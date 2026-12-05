"""Read-only GBA storage feasibility probe; NOT a GBA loader.

Measures Ethernet round trips and existing firmware SD sector round trips.
The latter include UDP/firmware overhead, not pure card latency. No SD/Flash
writes, initialization, menu switching, ROM loading or reboots are issued.
"""
from __future__ import annotations

import argparse
from dataclasses import dataclass
import json
import math
import random
import statistics
import time

import fat32
import k9game as k

MAX_ROM_BYTES = 32 * 1024 * 1024


@dataclass(frozen=True)
class RomMap:
    size: int
    sectors_per_cluster: int
    cluster_lbas: tuple[int, ...]

    @property
    def sectors(self) -> int:
        return (self.size + 511) // 512

    def lba(self, sector: int) -> int:
        if not 0 <= sector < self.sectors:
            raise ValueError("ROM sector outside file")
        cluster, offset = divmod(sector, self.sectors_per_cluster)
        return self.cluster_lbas[cluster] + offset


def build_rom_map(volume: fat32.Fat32, entry: fat32.FileEntry) -> RomMap:
    """Bounded FAT walk, preserving arbitrary fragmentation without writes.

    This is a software reference for a future loader's SDRAM cluster table.
    It deliberately accepts any extension so existing .nes/.gb files can be
    benchmarked without uploading artificial files onto a user's card.
    """
    if entry.is_dir or not 0 < entry.size <= MAX_ROM_BYTES:
        raise ValueError("expected a nonempty ROM of at most 32 MiB")
    required = math.ceil(entry.size / volume.cluster_bytes)
    cluster = entry.cluster
    seen: set[int] = set()
    lbas: list[int] = []
    for index in range(required):
        if not 2 <= cluster <= volume.clusters + 1 or cluster in seen:
            raise fat32.FatError("invalid, truncated or cyclic ROM FAT chain")
        seen.add(cluster)
        lbas.append(volume.cluster_lba(cluster))
        if index + 1 < required:
            cluster = volume.get(cluster)
    return RomMap(entry.size, volume.spc, tuple(lbas))


def summarize_ms(samples: list[float]) -> dict[str, float | int]:
    if not samples:
        raise ValueError("no timing samples")
    ordered = sorted(samples)
    return {
        "samples": len(samples),
        "min_ms": ordered[0],
        "median_ms": statistics.median(ordered),
        "p95_ms": ordered[math.ceil(0.95 * len(ordered)) - 1],
        "max_ms": ordered[-1],
    }


def _deny_write(_):
    raise RuntimeError("read-only probe: SD writes are forbidden")


def _idle_menu(board: k.K9Game) -> k.Status:
    status = board.status()
    if not status.sd_ready or not status.menu_on or status.state != 1:
        # The public status encodes menu as 1; no state-changing commands
        # are used to force a running/loading board into a measurable state.
        raise k.K9Error("probe requires an idle menu and initialized SD card")
    return status


def probe(board: k.K9Game, samples: int, filename: str | None = None) -> dict:
    before = _idle_menu(board)
    if not 1 <= samples <= 4096:
        raise ValueError("samples must be between 1 and 4096")
    volume = fat32.Fat32(board.sd_read, _deny_write)
    directory = volume.lookup("rom")
    if directory is None or not directory.is_dir:
        raise k.K9Error("no /rom directory; the probe never creates one")
    entries = [e for e in volume.entries(directory.cluster) if not e.is_dir and
               e.name.lower().endswith((".nes", ".gb", ".gbc", ".gba"))]
    if filename is not None:
        entries = [e for e in entries if e.name.casefold() == filename.casefold()]
    if not entries:
        raise k.K9Error("no matching existing ROM to measure")
    entry = max(entries, key=lambda e: e.size)
    mapping = build_rom_map(volume, entry)
    ping_times, read_times = [], []
    generator = random.Random(0x474241)
    # Mount/map traffic has completed before timing. Interleave ping/SD reads
    # to expose jitter; repeat reads must return the same contents.
    checksums: dict[int, int] = {}
    previous_sector = 0
    import zlib
    for index in range(samples):
        start = time.perf_counter()
        status = _idle_menu(board)
        ping_times.append((time.perf_counter() - start) * 1000)
        if status.build_id != before.build_id:
            raise k.K9Error("firmware changed during probe")
        # Every other read repeats the previous sector, guaranteeing actual
        # consistency checks rather than relying on a random collision.
        sector = generator.randrange(mapping.sectors) if index % 2 == 0 else previous_sector
        previous_sector = sector
        lba = mapping.lba(sector)
        start = time.perf_counter()
        data = board.sd_read(lba)
        read_times.append((time.perf_counter() - start) * 1000)
        checksum = zlib.crc32(data)
        if lba in checksums and checksums[lba] != checksum:
            raise k.K9Error(f"read data changed at LBA {lba}; stop other clients")
        checksums[lba] = checksum
    after = _idle_menu(board)
    if before.build_id != after.build_id or before.game_count != after.game_count:
        raise k.K9Error("board/library changed during probe")
    return {
        "read_only": True,
        "firmware": f"{before.build_id:08x}",
        "target": board.target[0],
        "bind": board.bind,
        "filename": entry.name,
        "bytes": entry.size,
        "sectors_per_cluster": mapping.sectors_per_cluster,
        "cluster_table_bytes": 4 * len(mapping.cluster_lbas),
        "extents": 1 + sum(b != a + mapping.sectors_per_cluster for a, b in
                              zip(mapping.cluster_lbas, mapping.cluster_lbas[1:])),
        "ping_round_trip": summarize_ms(ping_times),
        "sd_512_round_trip": summarize_ms(read_times),
        "sectors_checked": len(checksums),
        "repeat_reads": samples - len(checksums),
        "scope": "UDP + firmware + CMD17; NOT raw SD latency or GBA performance",
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bind")
    parser.add_argument("--ip", help="Legacy UDP target; otherwise auto-detect ESP USB")
    parser.add_argument("--port", help="ESP USB port, e.g. COM7")
    parser.add_argument("--samples", type=int, default=48)
    parser.add_argument("--file", help="existing /rom filename, never uploaded")
    args = parser.parse_args()
    board = k.K9Game(bind=args.bind, ip=args.ip, port=args.port)
    try:
        print(json.dumps(probe(board, args.samples, args.file), ensure_ascii=False, indent=2))
    finally:
        board.close()


if __name__ == "__main__":
    main()
