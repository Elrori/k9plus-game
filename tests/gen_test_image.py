"""Create synthetic NES ROMs and an SD library image for tb_system.sv."""
from __future__ import annotations

import pathlib
import random
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "host"))
import k9game  # noqa: E402

OUT = ROOT / "build" / "sim_system"


def make_rom(seed: int, prg_banks: int, chr_banks: int, mapper: int = 0) -> bytes:
    rng = random.Random(seed)
    header = bytearray(b"NES\x1a" + bytes(12))
    header[4] = prg_banks
    header[5] = chr_banks
    header[6] = (mapper & 0x0F) << 4
    header[7] = mapper & 0xF0
    body = bytes(rng.getrandbits(8) for _ in range(prg_banks * 16384 + chr_banks * 8192))
    return bytes(header) + body


def main() -> None:
    roms_dir = OUT / "roms"
    roms_dir.mkdir(parents=True, exist_ok=True)
    specs = [("Gamma Test", 3, 1, 1), ("Alpha Test", 1, 1, 1), ("Beta Test", 2, 2, 0)]
    paths = []
    for name, seed, prg, chr_ in specs:
        path = roms_dir / f"{name}.nes"
        path.write_bytes(make_rom(seed, prg, chr_))
        paths.append(path)
    # one ROM for the network upload test
    (OUT / "net.nes").write_bytes(make_rom(99, 1, 1))
    image, skipped = k9game.build_library(paths, "SIM LIBRARY")
    assert not skipped, skipped
    (OUT / "sd_image.hex").write_text("\n".join(f"{b:02x}" for b in image) + "\n")
    (OUT / "net.hex").write_text("\n".join(f"{b:02x}" for b in (OUT / "net.nes").read_bytes()) + "\n")
    print(f"image {len(image)} bytes, net rom {(OUT / 'net.nes').stat().st_size} bytes")


if __name__ == "__main__":
    main()
