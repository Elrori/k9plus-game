"""Convert a user-owned ROM/ZIP to private byte-wide simulation input."""
from pathlib import Path
import argparse
import hashlib
import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'host'))
from gba import read_rom_file

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('rom', type=Path)
    p.add_argument('output', type=Path)
    a = p.parse_args()
    rom = read_rom_file(a.rom)
    if not 192 <= len(rom) <= 32 * 1024 * 1024:
        p.error('ROM must be between 192 bytes and 32 MiB')
    if a.rom.resolve() == a.output.resolve():
        p.error('output must not replace the input ROM')
    a.output.parent.mkdir(parents=True, exist_ok=True)
    with a.output.open('w', encoding='ascii') as f:
        for start in range(0, len(rom), 65536):
            f.write(chr(10).join(f'{b:02x}' for b in rom[start:start+65536]) + chr(10))
    print('ROM_BYTES', len(rom), 'SHA256', hashlib.sha256(rom).hexdigest())

if __name__ == '__main__':
    main()
