"""SNES cartridge validation for the K9 ordinary LoROM/HiROM core."""
from pathlib import Path


def inspect_rom(data):
    copier = len(data) % 1024 == 512
    rom = data[512:] if copier else data
    if not 32768 <= len(rom) <= 4194304 or len(rom) % 1024:
        raise ValueError('SNES ROM must contain 32 KiB–4 MiB, optionally with a 512-byte header')
    candidates = []
    for kind, offset in enumerate((0x7fc0, 0xffc0)):
        h = rom[offset:offset+64]
        if len(h) != 64:
            continue
        score = 2
        checksum = int.from_bytes(h[30:32], 'little')
        if checksum and checksum ^ int.from_bytes(h[28:30], 'little') == 65535:
            score += 8
        if 0x8000 <= int.from_bytes(h[60:62], 'little') < 0xffff:
            score += 4
        if h[21] in (0x20+kind, 0x30+kind):
            score += 4
        candidates.append((score, -kind, h))
    score, neg_kind, h = max(candidates)
    kind = -neg_kind
    if score < 10 or h[21] not in (0x20+kind, 0x30+kind):
        raise ValueError('Unrecognized SNES LoROM/HiROM header')
    if h[22] not in (0, 1, 2):
        raise ValueError('This SNES ROM needs an enhancement chip not included in this core')
    if not 5 <= h[23] <= 12 or h[24] > 7:
        raise ValueError('Unsupported SNES ROM/RAM size')
    return dict(mapper=('LoROM', 'HiROM')[kind], copier=copier,
                pal=2 <= h[25] <= 12, size=len(rom), ram_bytes=(1024 << h[24]) if h[24] else 0)


def read_rom(path):
    data = Path(path).read_bytes()
    inspect_rom(data)
    return data
