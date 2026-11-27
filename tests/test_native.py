"""Native /rom FAT32 tests and deliberately fragmented FPGA fixture."""
from __future__ import annotations

import pathlib
import struct
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "host"))
import fat32
from gen_test_image import make_rom
from test_fat32 import volume, SEVEN_ZIP


def main():
    img = fat32.format_image(131072, part_lba=2048, spc=1)
    v = volume(img)
    # Fill and extend the root directory; /rom must not live in cluster one.
    for i in range(18):
        v.write_native(f"Keep original {i}.txt", bytes([i]) * 71, v.root_cluster)
    root_before = {e.name: v.read_entry(e) for e in v.entries()}
    directory = v.mkdir()
    names = ["Super Mario Bros (World).nes", "口袋妖怪 水晶.gbc", "Mixed Case.gb"]
    for i, name in enumerate(names):
        data = bytes(range(256)) * (i + 5)
        entry = v.write_native(name, data, directory)
        assert volume(img).read_entry(volume(img).lookup(name, directory)) == data
    try:
        v.write_native(names[0], b"no", directory)
        raise AssertionError("replacement needs explicit permission")
    except fat32.FatError:
        pass
    v.write_native(names[0], b"new" * 413, directory, replace=True)
    assert len([e for e in v.entries(directory) if e.name == names[0]]) == 1
    assert v.read_entry(v.lookup(names[0], directory)) == b"new" * 413
    v.remove(names[1], directory)
    assert v.lookup(names[1], directory) is None
    assert all(volume(img).read_entry(volume(img).lookup(n)) == data for n, data in root_before.items())
    for name in ("../oops.nes", "bad/rom.nes", "bad?.nes", "trailing."):
        try:
            v.write_native(name, b"bad", directory)
            raise AssertionError(name)
        except fat32.FatError:
            pass
    # A failure during data upload must leave the previous file intact.
    def fail(_):
        raise OSError("simulated cable loss")
    try:
        v.write_native(names[0], b"x" * 3000, directory, replace=True, write_data=fail)
    except OSError:
        pass
    assert volume(img).read_entry(volume(img).lookup(names[0], directory)) == b"new" * 413
    if SEVEN_ZIP.exists():
        with tempfile.TemporaryDirectory() as tmp:
            path = pathlib.Path(tmp) / "native.img"
            path.write_bytes(img[2048 * 512:])
            dest = pathlib.Path(tmp) / "extract"
            subprocess.run([str(SEVEN_ZIP), "x", "-tFAT", "-y", f"-o{dest}", str(path)], capture_output=True, check=True)
            assert (dest / "rom" / names[0]).read_bytes() == b"new" * 413
            assert (dest / "rom" / names[2]).read_bytes() == bytes(range(256)) * 7
    # Create a compact image for cycle-level SD SPI simulation.
    img = fat32.format_image(8192, part_lba=64, spc=1)
    v = volume(img)
    # Force the /rom entry beyond the first root cluster.
    for i in range(16):
        v.write_file(f"KEEP{i:02}.TXT", bytes([i]) * 3)
    directory = v.mkdir()
    for i in range(26):
        v.write_native(f"Page game {i:02}.nes", make_rom(i, 1, 0), directory)
    rom = make_rom(3, 1, 1)
    header = bytearray(rom[:16]); header[6] |= 4
    trainer = bytes(header) + b"T" * 512 + rom[16:]
    gamma = v.write_native("Gamma Test Trainer.nes", trainer, directory)
    # Relocate alternating clusters to free space, creating a truly fragmented ROM.
    chain = v.chain(gamma.cluster)
    new = []
    for i, c in enumerate(chain):
        if i and i % 2:
            replacement = v._allocate(1)[0]
            v._write([(v.cluster_lba(replacement), v._read(v.cluster_lba(c)))])
            v.put(replacement, fat32.EOC)
            new.append(replacement)
        else:
            new.append(c)
    v._link(new)
    for c in set(chain) - set(new):
        v.put(c, 0)
    v.flush_fat()
    assert any(b != a + 1 for a, b in zip(new, new[1:]))
    assert v.read_entry(gamma) == trainer
    gb = v.write_native("Cross Core.gb", rom, directory)
    gbc = v.write_native("Cross Core Color.gbc", rom, directory)
    # Hidden/system/non-ROM files must not be menu games.
    v.write_native("Ignore.txt", b"ignored", directory)
    hidden = v.write_native("Hidden.nes", rom, directory)
    e = bytearray(hidden.slot.entry); e[11] |= 2
    v._write_entry(hidden.slot, bytes(e))
    out = ROOT / "build" / "sim_system"
    out.mkdir(parents=True, exist_ok=True)
    (out / "sd_native_image.hex").write_text("\n".join(f"{b:02x}" for b in img) + "\n")
    def fixture(name, image):
        (out / name).write_text("\n".join(f"{b:02x}" for b in image) + "\n")
    empty = fat32.format_image(8192, part_lba=64, spc=1)
    volume(empty).mkdir()
    fixture("sd_empty.hex", empty)
    fixture("sd_missing.hex", fat32.format_image(8192, part_lba=64, spc=1))
    # FAT32 without an MBR. Partition-relative fields are already suitable.
    fixture("sd_super.hex", img[64 * 512:])
    cycle = bytearray(img)
    cv = volume(cycle)
    for copy in range(cv.nfats):
        struct.pack_into("<I", cycle, (cv.fat_lba + copy * cv.fat_size)*512 + new[0]*4, fat32.EOC)
    fixture("sd_broken.hex", cycle)
    bad = bytearray(img)
    bv = volume(bad)
    bad[bv.cluster_lba(gamma.cluster)*512 + 4] = 255
    fixture("sd_oversize.hex", bad)
    # Three entries fit per sector, so this also crosses FAT sector boundaries
    # while scanning a directory larger than the complete 512-game index.
    limit = fat32.format_image(8192, part_lba=64, spc=1)
    lv = volume(limit); ld = lv.mkdir()
    for i in range(514):
        lv.write_native(f"Limit game {i:03}.nes", b"N" * 16, ld)
    fixture("sd_limit.hex", limit)
    print(f"Native fixture: /rom cluster {directory}, trainer index 26, GB index 27, GBC index 28")
    print("TEST_NATIVE_PASS")


if __name__ == "__main__":
    main()
