"""Apply the small K9 compatibility override to an otherwise untouched NESTang."""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def prepare(output=None):
    output = Path(output) if output else ROOT / 'build/nes_src'
    source = ROOT / 'third_party/nestang/src/cart.sv'
    text = source.read_text(encoding='utf-8')
    original = "\tchr_aout = vram_ce ? {11'b11_0000_0000_0, vram_a10, chr_ain[9:0]} : chr_aout;"
    replacement = """\t// K9: exact-ROM compatibility flag for the legacy mapper-19 CHR RAM
\t// extension. Standard N163 still aliases the two CIRAM banks. The
\t// extension uses the existing 32 KiB CHR RAM window, not extra BRAM.
\tif (vram_ce) begin
\t\tif (flags[35] && me[19] && !chr_ain[13])
\t\t\tchr_aout = {7'b1111111, chr_addr_b[14:0]};
\t\telse
\t\t\tchr_aout = {11'b11_0000_0000_0, vram_a10, chr_ain[9:0]};
\tend"""
    if text.count(original) != 1:
        raise RuntimeError('NESTang CIRAM mapping changed; review compatibility patch')
    output.mkdir(parents=True, exist_ok=True)
    (output / 'cart.sv').write_text(text.replace(original, replacement), encoding='utf-8')
    return output


if __name__ == '__main__':
    print('prepared', prepare())
