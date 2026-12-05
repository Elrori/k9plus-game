"""Extract the production N163 and cart CHR routing for focused XSim coverage.

Other NESTang mapper modules contain forward implicit declarations rejected by
XSim 2019.1. Do not rewrite them or duplicate the routing under test.
"""
from pathlib import Path
import sys
import re

ROOT = Path(__file__).resolve().parents[1]
out = Path(sys.argv[1])
cart = (ROOT / 'build/nes_src/cart.sv').read_text()
namco = (ROOT / 'third_party/nestang/src/mappers/Namco.sv').read_text()
ports = cart[cart.index('module cart_top ('):cart.index('\n);')+3]
instance = cart[cart.index('N163 n163('):cart.index('\n);', cart.index('N163 n163('))+3]
instance = instance.replace('(n163_audio)', '(audio_in)').replace('(n163_data)', "(8'd0)")
routing = cart[cart.index('\tif (chr_aout[21:20]'):cart.index('\n\tprg_aout = (prg_ain')]
fixture = ports + '''
tri0 prg_allow_b, vram_a10_b, vram_ce_b, chr_allow_b, irq_b;
tri0 [21:0] prg_addr_b, chr_addr_b;
tri0 [15:0] flags_out_b, audio_out_b;
tri1 [7:0] prg_dout_b, chr_dout_b;
wire [1023:0] me = 1024'd1 << {flags[18:17],flags[7:0]};
wire [6:0] chr_mask = (7'd1 << flags[13:11]) - 1'b1;
''' + instance + '''
always @* begin
    chr_aout = chr_addr_b;
    vram_ce = vram_ce_b;
    vram_a10 = vram_a10_b;
    chr_allow = chr_allow_b;
''' + routing + '\nend\nendmodule\n'
(out / 'cart_n163_fixture.sv').write_text(fixture)
namco = namco[:namco.index('module namco163_mixed')]
# XSim requires declarations before these continuous assignments (Vivado
# synthesis accepts the upstream order). Move assignments without editing them.
start = namco.index('assign prg_aout_b')
end = namco.index('wire [21:0] prg_aout, chr_aout;')
assignments = namco[start:end]
namco = namco[:start] + namco[end:]
namco = namco.replace('endmodule', assignments + '\nendmodule', 1)
parts = []
for module in namco.split('endmodule')[:-1]:
    deferred = []
    def defer(match):
        deferred.append('assign ' + match[2] + ' = ' + match[3] + ';')
        return match[1] + match[2] + ';'
    module = re.sub(r'^(wire\s+(?:\[[^\]]+\]\s+)?)(\w+)\s*=\s*([^;]+);',
                    defer, module, flags=re.M)
    parts.append(module + '\n' + '\n'.join(deferred) + '\nendmodule\n')
namco = ''.join(parts)
(out / 'namco_mapper.sv').write_text(namco)
