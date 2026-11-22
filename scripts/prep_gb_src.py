"""Copy MiSTer Gameboy SystemVerilog files to build/gb_src, typing bare
`output` ports as `output logic` (Quartus accepts procedural assignment to
them, Vivado does not)."""
import pathlib, re
ROOT = pathlib.Path(__file__).resolve().parents[1]
src = ROOT / "third_party" / "gameboy" / "rtl"
dst = ROOT / "build" / "gb_src"
dst.mkdir(parents=True, exist_ok=True)
for f in [src / "megaswizzle.sv", *sorted((src / "mappers").glob("*.sv"))]:
    text = f.read_text(encoding="utf-8", errors="replace")
    text = re.sub(r"\boutput(\s+)(?!(?:reg|wire|logic|var)\b)", r"output logic\1", text)
    (dst / f.name).write_text(text, encoding="utf-8")
# gbc_snd.vhd uses signal'high on an integer signal, which Vivado rejects.
snd = (src / "gbc_snd.vhd").read_text(encoding="utf-8", errors="replace")
snd = snd.replace("dac_decay_timer'high", "100")
(dst / "gbc_snd.vhd").write_text(snd, encoding="utf-8")
print("prepared", dst)
