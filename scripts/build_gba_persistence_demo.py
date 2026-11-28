"""Build an original SRAM persistence and ROM CPU-throughput diagnostic."""
from pathlib import Path
import argparse
import subprocess

ROOT = Path(__file__).resolve().parents[1]

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--toolchain', type=Path, default=Path('D:/XILINX/SDK/2019.1/gnu/aarch32/nt/gcc-arm-none-eabi/bin'))
    args = parser.parse_args()
    out = ROOT / 'build/gba/persistence_demo'
    out.mkdir(parents=True, exist_ok=True)
    subprocess.run([str(args.toolchain/'arm-none-eabi-gcc.exe'), '-mcpu=arm7tdmi', '-marm', '-nostdlib',
                    '-Wl,-Ttext=0x08000000', '-Wl,--build-id=none', '-Wl,-e,_start',
                    str(ROOT/'tests/gba_persistence_demo.S'), '-o', str(out/'save.elf')], check=True)
    subprocess.run([str(args.toolchain/'arm-none-eabi-objcopy.exe'), '-O', 'binary', str(out/'save.elf'), str(out/'save.gba')], check=True)
    rom = bytearray((out/'save.gba').read_bytes())
    assert 192 <= len(rom) < 32768 and int.from_bytes(rom[:4], 'little') == 0xea00002e
    rom[0xa0:0xac] = b'K9 SAVE TEST'
    rom[0xac:0xb0] = b'K9SV'
    rom[0xb2] = 0x96
    rom[0xbd] = (-sum(rom[0xa0:0xbd])-0x19)&255
    rom += bytes([255])*(32768-len(rom))
    (out/'save.gba').write_bytes(rom)
    print('GBA_PERSISTENCE_DEMO_BUILT', out/'save.gba')

if __name__ == '__main__':
    main()
