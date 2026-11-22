"""Check host/fat32.py against 7-Zip's independent FAT reader.

Also writes build/sim_system/sd_fat_image.hex, a small MBR+FAT32 card with
K9NES.LIB for the FPGA system simulation.
"""
from __future__ import annotations

import pathlib
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "host"))
import fat32  # noqa: E402
import k9game  # noqa: E402
from gen_test_image import make_rom  # noqa: E402

SEVEN_ZIP = pathlib.Path(r"C:\Program Files\7-Zip\7z.exe")


def volume(img: bytearray) -> fat32.Fat32:
    def read(lba: int) -> bytes:
        return bytes(img[lba * 512:(lba + 1) * 512])

    def write(blocks):
        for lba, data in blocks:
            assert len(data) == 512
            img[lba * 512:(lba + 1) * 512] = data

    return fat32.Fat32(read, write)


def library(tmp: pathlib.Path, specs) -> bytes:
    paths = []
    for name, seed, prg, chr_ in specs:
        p = tmp / f"{name}.nes"
        p.write_bytes(make_rom(seed, prg, chr_))
        paths.append(p)
    image, skipped = k9game.build_library(paths, "FAT TEST")
    assert not skipped
    return image


def main() -> None:
    out = ROOT / "build" / "sim_system"
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmpdir:
        tmp = pathlib.Path(tmpdir)

        # --- 64 MB, 1 sector per cluster: >65525 clusters, a real FAT32 for 7-Zip
        img = fat32.format_image(131072, part_lba=2048, spc=1)
        vol = volume(img)
        vol.write_file("HELLO.TXT", b"hello from the K9+\r\n")
        small = library(tmp, [("Alpha Test", 1, 1, 1)])
        vol.write_file("K9NES.LIB", small)
        big = library(tmp, [("Alpha Test", 1, 1, 1), ("Beta Test", 2, 2, 2), ("Gamma Test", 3, 4, 1)])
        lba = volume(img).write_file("K9NES.LIB", big)        # replace, fresh mount
        first, size, contiguous = volume(img).file_info("K9NES.LIB")
        assert size == len(big) and contiguous, (size, contiguous)
        assert bytes(img[lba * 512:lba * 512 + 8]) == b"K9NESLIB"
        # the replaced file's clusters were released
        v = volume(img)
        used = sum(1 for c in range(2, v.clusters + 2) if v.get(c) != 0)
        expect = 1 + 1 + -(-len(big) // v.cluster_bytes)        # root + HELLO + library
        assert used == expect, (used, expect)

        path = ROOT / "build" / "fat_test_part.img"     # the partition alone
        path.write_bytes(img[2048 * 512:])
        if SEVEN_ZIP.exists():
            listing = subprocess.run([str(SEVEN_ZIP), "l", "-tFAT", str(path)],
                                     capture_output=True, text=True).stdout
            assert "K9NES.LIB" in listing and "HELLO.TXT" in listing, listing
            exdir = tmp / "x"
            subprocess.run([str(SEVEN_ZIP), "e", "-tFAT", "-y", f"-o{exdir}", str(path)],
                           capture_output=True, check=True)
            got = next(exdir.rglob("K9NES.LIB")).read_bytes()
            assert got == big, "7-Zip extracted different K9NES.LIB contents"
            assert next(exdir.rglob("HELLO.TXT")).read_bytes() == b"hello from the K9+\r\n"
            print("7-Zip reads both files back correctly")
        else:
            print("7-Zip not found, skipped the independent check")

        # --- 4 MB card for the FPGA simulation (same ROMs as tb_system expects)
        img = fat32.format_image(8192, part_lba=64, spc=4)
        vol = volume(img)
        vol.write_file("README.TXT", b"x" * 3000)
        specs = [("Gamma Test", 3, 1, 1), ("Alpha Test", 1, 1, 1), ("Beta Test", 2, 2, 0)]
        lib = library(tmp, specs)
        lba = vol.write_file("K9NES.LIB", lib)
        (out / "sd_fat_image.hex").write_text("\n".join(f"{b:02x}" for b in img) + "\n")
        (out / "sd_fat_base.txt").write_text(f"{lba}\n")
        print(f"FAT32 simulation card: library at LBA {lba}")
    print("TEST_FAT32_PASS")


if __name__ == "__main__":
    main()
