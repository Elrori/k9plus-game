"""Build an original 32 MiB ROM covering every cache line and ROM address bit."""
import argparse
from array import array
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--toolchain', type=Path, default=Path(
        'D:/XILINX/SDK/2019.1/gnu/aarch32/nt/gcc-arm-none-eabi/bin'))
    args = parser.parse_args()
    out = ROOT / 'build/gba/cache_demo'
    out.mkdir(parents=True, exist_ok=True)
    subprocess.run([str(args.toolchain / 'arm-none-eabi-gcc.exe'), '-mcpu=arm7tdmi',
                    '-marm', '-nostdlib', '-Wl,-Ttext=0x08000000', '-Wl,--build-id=none',
                    '-Wl,-e,_start', str(ROOT / 'tests/gba_cache_demo.S'),
                    '-o', str(out / 'cache.elf')], check=True)
    subprocess.run([str(args.toolchain / 'arm-none-eabi-objcopy.exe'), '-O', 'binary',
                    str(out / 'cache.elf'), str(out / 'code.bin')], check=True)
    code = (out / 'code.bin').read_bytes()
    assert 192 <= len(code) <= 4096
    words = array('I', (offset ^ 0x5aa5c33c for offset in range(0, 0x2000000, 4)))
    if sys.byteorder != 'little':
        words.byteswap()
    rom = bytearray(words.tobytes())
    rom[:len(code)] = code
    rom[0xa0:0xac] = b'K9 CACHE32M '
    rom[0xac:0xb0] = b'K9PG'
    rom[0xb2] = 0x96
    rom[0xbd] = (-sum(rom[0xa0:0xbd]) - 0x19) & 255
    (out / 'cache32.gba').write_bytes(rom)
    print('GBA_CACHE32_DEMO_BUILT', out / 'cache32.gba', 'bytes=', len(rom))


if __name__ == '__main__':
    main()
