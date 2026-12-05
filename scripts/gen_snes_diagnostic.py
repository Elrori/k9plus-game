"""Generate an original 32 KiB LoROM CPU/WRAM/PPU diagnostic."""
from pathlib import Path
import sys
battery="--battery" in sys.argv
out=Path(__file__).resolve().parents[1]/"build/snes"
out.mkdir(parents=True,exist_ok=True)
code=bytes.fromhex("a9 01 8d 0d 42 5c 0a 80 80 ea")+(bytes.fromhex("af 00 00 70 c9 5a f0 06 a9 5a 8f 00 00 70") if battery else b"")+bytes.fromhex("78 d8 a9 80 8d 00 21 9c 00 42 a9 5a 8f 34 12 7e a9 00 af 34 12 7e c9 5a d0 fe a9 a5 8f 00 00 7e 9c 2c 21 9c 2d 21 9c 30 21 9c 31 21 9c 05 21 9c 33 21 9c 21 21 a9 1f 8d 22 21 9c 22 21 a9 0f 8d 00 21 80 fe")
# DMA 32 ROM bytes through the B-bus WRAM port, then poll both serial pads.
code=code[:-2]+bytes.fromhex("9c 81 21 a9 02 8d 82 21 9c 83 21 9c 00 43 a9 80 8d 01 43 9c 02 43 a9 81 8d 03 43 9c 04 43 a9 20 8d 05 43 9c 06 43 a9 01 8d 0b 42")
poll=len(code)
code+=bytes.fromhex("a9 01 8d 16 40 9c 16 40 a2 00")
loop=len(code)
code+=bytes.fromhex("ad 16 40 29 01 9f 00 01 7e ad 17 40 29 01 9f 20 01 7e e8 e0 10 d0")
code+=bytes([(loop-len(code)-1)&255,0x4c,(0x8000+poll)&255,(0x8000+poll)>>8])
r=bytearray(32768);r[:len(code)]=code
r[0x100:0x120]=bytes(range(0xa0,0xc0))
r[0x7fc0:0x7fd5]=b"K9 SNES DIAGNOSTIC".ljust(21,b" ")
r[0x7fd5:0x7fdb]=bytes([0x20,2 if battery else 0,5,1 if battery else 0,1,0])
r[0x7ffc:0x7ffe]=bytes([0,0x80])
r[0x7fdc:0x7fde]=bytes([255,255])
checksum=sum(r)&65535
r[0x7fdc:0x7fe0]=(checksum^65535).to_bytes(2,"little")+checksum.to_bytes(2,"little")
assert len(r)==32768
(out/("battery-test.sfc" if battery else "diagnostic.sfc")).write_bytes(r)
(out/("battery-test.hex" if battery else "diagnostic.hex")).write_text("\n".join(f'{int.from_bytes(r[i:i+4],"little"):08x}' for i in range(0,len(r),4)))
