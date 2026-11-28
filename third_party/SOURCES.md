# Third-party sources (cloned, not vendored)

| dir | url | commit |
|---|---|---|
| third_party/nestang | https://github.com/nand2mario/nestang | 5b24a710b176fc33575cb7a69d3afabad92f1f7d |
| third_party/gameboy | https://github.com/MiSTer-devel/Gameboy_MiSTer | f6796f3a021db61f804c3151678941ce4d74a3b9 |
| third_party/gbatang (experimental resource probe only) | https://github.com/nand2mario/gbatang | a8f9d182053a8108a7859c35613794cae9b72319 |

verilog-ethernet: fdda280ae377b7401fab6726292ed445bb291bbc fix

Restore: git clone <url> <dir> && git -C <dir> checkout <commit>

GBATang runs in an experimental standalone K9+ GBA build, separate from NES/GB.
Its GPL-3.0 LICENSE is retained with generated probe sources under build/.
See docs/GBA_FEASIBILITY.md and scripts/prep_gba_probe.py for the pinned,
non-mutating source preparation and the limits of the resource estimate.
