"""Generate a local simulation word image from a user-supplied GBA ROM."""
from pathlib import Path
import sys
rom=Path(sys.argv[1]).read_bytes()
if rom[:4]==b'PK\x03\x04':
    raise SystemExit('Input is a ZIP archive, not raw GBA ROM; extract before simulation')
if len(rom)>0x780000:
    raise SystemExit('ROM exceeds resident simulation capacity (7.5MiB)')
rom+=bytes([255])*(-len(rom)%4)
out=Path(sys.argv[2]);out.parent.mkdir(parents=True,exist_ok=True)
with out.open('w',encoding='ascii') as f:
    for i in range(0,len(rom),4):
        f.write(f'{int.from_bytes(rom[i:i+4],"little"):08x}\n')
print(f'GBA_SIM_ROM words={len(rom)//4} sha header={rom[0xa0:0xb0]!r}')
