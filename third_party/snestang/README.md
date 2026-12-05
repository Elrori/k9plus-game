# SNESTang source dependency

Upstream: https://github.com/nand2mario/snestang
Pinned revision: 5f0ef193145f67bded7f73f2c477ac8da4d85f7e
License: GPL-3.0 (see LICENSE and upstream per-file notices).

`scripts/prep_snes_src.py` fetches the pinned source into build/snes_upstream
and prepares the exact source in build/snes/src. It replaces Gowin CGRAM/OAM
primitives with synchronous Xilinx-inferable RAMs and removes simulation logging.
No CPU, PPU, SPC700, or DSP algorithms are replaced. Ordinary LoROM/HiROM only;
the enhancement-chip implementations are not enabled.

Board integration and the reproducible source adaptation are in rtl/snes and
scripts/prep_snes_src.py. Keep these sources and notices with distributed builds.
