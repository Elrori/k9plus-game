"""Generate menu ROM contents: rtl/font8x8.mem and rtl/menu_text.mem.

The glyphs are font8x8_basic (public domain, as shipped in NESTang's
tools/myfont.py).  Bit 0 of every row byte is the leftmost pixel.  Two
glyphs are added for the menu: 0x10 is a right-pointing cursor triangle and
0x7f a solid block.
"""
from __future__ import annotations

import ast
import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parents[1]
SOURCE = ROOT / "third_party" / "nestang" / "tools" / "myfont.py"
OUTPUT = ROOT / "rtl" / "font8x8.mem"
TEXT_OUTPUT = ROOT / "rtl" / "menu_text.mem"

# Fixed 40-column menu lines, indexed by message id (k9_system.sv MSG_*).
MESSAGES = [
    "              K9+ FPGA NES",                      # 0 MSG_TITLE
    "-" * 40,                                          # 1 MSG_RULE
    " UP/DN select  L/R page  SELECT setup",       # 2 MSG_HELP1
    " A/START play  B resume  SEL+START menu",   # 3 MSG_HELP2
    "   SD card not found or init failed.",            # 4 MSG_NOSD
    "   No K9 game library on the SD card.",           # 5 MSG_NOLIB
    "   Write one over Ethernet with:",                # 6 MSG_HOWTO1
    "   python host/k9game.py sd-write ROMS",          # 7 MSG_HOWTO2
    "   The game library is empty.",                   # 8 MSG_EMPTY
    "   Loading...",                                   # 9 MSG_LOADING
    "   Load failed: bad or unsupported ROM.",         # 10 MSG_LOADFAIL
    " Page    /       Games",                          # 11 MSG_FOOTER
    "   Reading SD card...",                           # 12 MSG_READING
    "   SD read error.",                               # 13 MSG_SDERR
    "                SETTINGS",                        # 14 MSG_SETUP
    "   Display aspect        4:3",                    # 15 MSG_ASPECT + 0
    "   Display aspect        Square pixels",          # 16 MSG_ASPECT + 1
    "   Display aspect        16:9 full",              # 17 MSG_ASPECT + 2
    "   Scanlines             Off",                    # 18 MSG_SCAN + 0
    "   Scanlines             On",                     # 19 MSG_SCAN + 1
    " UP/DOWN item   LEFT/RIGHT/A change",             # 20 MSG_SETHELP1
    " B or SELECT  back to the game list",             # 21 MSG_SETHELP2
    "   GB/GBC core not installed in flash.",     # 22 MSG_NOCORE
] + [""] * 9


def load_font() -> list[list[int]]:
    text = SOURCE.read_text(encoding="utf-8")
    match = re.search(r"FONT\s*=\s*(\[.*\])", text, re.S)
    if not match:
        raise SystemExit(f"FONT table not found in {SOURCE}")
    body = re.sub(r"#[^\n]*", "", match.group(1))
    font = ast.literal_eval(body)
    if len(font) != 128 or any(len(glyph) != 8 for glyph in font):
        raise SystemExit("unexpected font table shape")
    return font


def main() -> None:
    font = load_font()
    font[0x10] = [0x00, 0x03, 0x0F, 0x3F, 0x3F, 0x0F, 0x03, 0x00]
    font[0x7F] = [0xFF] * 8
    lines = [f"{row:02x}" for glyph in font for row in glyph]
    OUTPUT.write_text("\n".join(lines) + "\n", encoding="ascii")
    print(f"wrote {OUTPUT} ({len(lines)} bytes)")

    text = []
    for message in MESSAGES:
        if len(message) > 40:
            raise SystemExit(f"menu line too long: {message!r}")
        row = message.ljust(64).encode("ascii")
        text.extend(f"{byte:02x}" for byte in row)
    TEXT_OUTPUT.write_text("\n".join(text) + "\n", encoding="ascii")
    print(f"wrote {TEXT_OUTPUT} ({len(text)} bytes)")


if __name__ == "__main__":
    main()
