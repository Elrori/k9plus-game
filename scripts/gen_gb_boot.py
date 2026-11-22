"""Convert the MiSTer Gameboy boot ROM MIF (SameBoy-derived, MIT) to rtl/gb/cgb_boot.hex."""
import pathlib, re
ROOT = pathlib.Path(__file__).resolve().parents[1]
mem = [0] * 4096
for line in (ROOT / "third_party/gameboy/BootROMs/cgb_boot.mif").read_text().splitlines():
    m = re.match(r"\s*([0-9A-Fa-f]+)\s*:\s*([0-9A-Fa-f ]+);", line)
    if m:
        addr = int(m.group(1), 16)
        for i, b in enumerate(m.group(2).split()):
            mem[addr + i] = int(b, 16)
(ROOT / "rtl/gb/cgb_boot.hex").write_bytes(("\n".join(f"{b:02x}" for b in mem) + "\n").encode())
print("wrote rtl/gb/cgb_boot.hex")
