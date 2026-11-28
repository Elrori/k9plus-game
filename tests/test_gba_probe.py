"""Offline tests for the read-only GBA storage probe/reference FAT map."""
from __future__ import annotations

from dataclasses import replace
import pathlib
import struct
import sys
import unittest
from types import SimpleNamespace

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "host"))
import fat32
import gba_probe as probe
import k9game as k


class ProbeTests(unittest.TestCase):
    def setUp(self):
        self.image = fat32.format_image(8192, part_lba=64, spc=1)
        self.writes = 0

        def read(lba):
            return bytes(self.image[lba * 512:(lba + 1) * 512])

        def write(blocks):
            self.writes += len(blocks)
            for lba, data in blocks:
                self.image[lba * 512:(lba + 1) * 512] = data

        self.read = read
        self.volume = fat32.Fat32(read, write)
        directory = self.volume.mkdir()
        self.entry = self.volume.write_native("Probe.gba", bytes(range(256)) * 7, directory)

    def test_fragmented_map_and_boundaries(self):
        v = self.volume
        original = v.chain(self.entry.cluster)
        other = v._allocate(1)[0]
        v._write([(v.cluster_lba(other), self.read(v.cluster_lba(original[1])))])
        v.put(original[0], other)
        v.put(other, original[2])
        v.put(original[1], 0)
        v.flush_fat()
        before = bytes(self.image)
        mapping = probe.build_rom_map(fat32.Fat32(self.read, probe._deny_write), self.entry)
        self.assertEqual(mapping.sectors, 4)
        self.assertEqual(mapping.lba(1), v.cluster_lba(other))
        actual = b"".join(self.read(mapping.lba(i)) for i in range(mapping.sectors))
        self.assertEqual(actual[:self.entry.size], bytes(range(256)) * 7)
        self.assertEqual(bytes(self.image), before)
        for index in (-1, mapping.sectors):
            with self.assertRaises(ValueError):
                mapping.lba(index)

    def test_short_and_cyclic_fat_chain(self):
        for next_cluster in (fat32.EOC, self.entry.cluster, 0, 0x0FFFFFF7):
            self.volume.put(self.entry.cluster, next_cluster)
            self.volume.flush_fat()
            with self.assertRaises(fat32.FatError):
                probe.build_rom_map(fat32.Fat32(self.read, probe._deny_write), self.entry)

    def test_size_limit(self):
        for size in (0, probe.MAX_ROM_BYTES + 1):
            entry_bytes = bytearray(self.entry.slot.entry)
            struct.pack_into("<I", entry_bytes, 28, size)
            entry = replace(self.entry, slot=replace(self.entry.slot, entry=bytes(entry_bytes)))
            with self.assertRaises(ValueError):
                probe.build_rom_map(self.volume, entry)

    def test_complete_probe_never_writes(self):
        before = bytes(self.image)
        volume = self.volume
        calls = []
        read = self.read

        class Board:
            target = (k.DEFAULT_FPGA_IP, k.PORT)
            bind = "169.254.1.2"

            def status(self):
                calls.append("status")
                return SimpleNamespace(sd_ready=True, menu_on=True, state=1,
                                       build_id=123, game_count=1)

            def sd_read(self, lba):
                calls.append(("read", lba))
                return read(lba)

            def sd_write_blocks(self, _):
                raise AssertionError("probe must never write")

        result = probe.probe(Board(), 17)
        self.assertTrue(result["read_only"])
        self.assertEqual(result["filename"], "Probe.gba")
        self.assertEqual(result["sd_512_round_trip"]["samples"], 17)
        self.assertEqual(bytes(self.image), before)
        self.assertTrue(any(isinstance(call, tuple) for call in calls))

    def test_running_board_rejected_without_reads(self):
        board = SimpleNamespace(status=lambda: SimpleNamespace(
            sd_ready=True, menu_on=False, state=2))
        with self.assertRaises(k.K9Error):
            probe.probe(board, 3)

    def test_percentile(self):
        self.assertEqual(probe.summarize_ms(list(range(1, 21)))["p95_ms"], 19)
        self.assertEqual(probe.summarize_ms([2])["median_ms"], 2)

    def test_large_clusters_and_partial_final_cluster(self):
        for spc in (8, 128):
            with self.subTest(spc=spc):
                class Volume:
                    cluster_bytes = 512 * spc
                    clusters = 100

                    def cluster_lba(self, cluster):
                        return 1000 + (cluster - 2) * spc

                    def get(self, cluster):
                        return {2: 9, 9: fat32.EOC}[cluster]

                volume = Volume()
                volume.spc = spc
                entry = SimpleNamespace(is_dir=False, size=volume.cluster_bytes + 13, cluster=2)
                mapping = probe.build_rom_map(volume, entry)
                self.assertEqual(mapping.lba(spc - 1), 1000 + spc - 1)
                self.assertEqual(mapping.lba(spc), 1000 + 7 * spc)
                self.assertEqual(mapping.sectors, spc + 1)
                with self.assertRaises(ValueError):
                    mapping.lba(spc + 1)

    def test_exact_32mib_limit(self):
        class Volume:
            spc = 1
            cluster_bytes = 512
            clusters = 65536

            def cluster_lba(self, cluster):
                return 2048 + cluster - 2

            def get(self, cluster):
                return cluster + 1

        entry = SimpleNamespace(is_dir=False, size=probe.MAX_ROM_BYTES, cluster=2)
        mapping = probe.build_rom_map(Volume(), entry)
        self.assertEqual(len(mapping.cluster_lbas), 65536)
        self.assertEqual(mapping.lba(65535), 2048 + 65535)
        with self.assertRaises(ValueError):
            mapping.lba(65536)


if __name__ == "__main__":
    unittest.main()
