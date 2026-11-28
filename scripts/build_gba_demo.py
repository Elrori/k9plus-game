"""Build original GBA input diagnostic, no third-party ROM assets."""
from pathlib import Path
import argparse
import subprocess
ROOT=Path(__file__).resolve().parents[1]
p=argparse.ArgumentParser(description=__doc__)
p.add_argument('--toolchain',type=Path,default=Path('D:/XILINX/SDK/2019.1/gnu/aarch32/nt/gcc-arm-none-eabi/bin'))
a=p.parse_args();out=ROOT/'build/gba/input_demo';out.mkdir(parents=True,exist_ok=True)
subprocess.run([str(a.toolchain/'arm-none-eabi-gcc.exe'),'-mcpu=arm7tdmi','-marm','-nostdlib',
 '-Wl,-Ttext=0x08000000','-Wl,--build-id=none','-Wl,-e,_start',str(ROOT/'tests/gba_input_demo.S'),'-o',str(out/'input.elf')],check=True)
subprocess.run([str(a.toolchain/'arm-none-eabi-objcopy.exe'),'-O','binary',str(out/'input.elf'),str(out/'input.gba')],check=True)
rom=bytearray((out/'input.gba').read_bytes())
assert 192<=len(rom)<=32768 and int.from_bytes(rom[:4],'little')==0xea00002e, 'Unexpected ROM sections/header'
rom[0xa0:0xac]=b'K9 INPUT DEM';rom[0xac:0xb0]=b'K9IT';rom[0xb2]=0x96
rom[0xbd]=(-sum(rom[0xa0:0xbd])-0x19)&255
rom+=bytes([255])*(32768-len(rom));(out/'input.gba').write_bytes(rom)
print('GBA_INPUT_DEMO_BUILT',out/'input.gba')
