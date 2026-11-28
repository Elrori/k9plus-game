"""Prepare a pinned, resource-only GBATang OOC probe without changing upstream.

Clone https://github.com/nand2mario/gbatang and check out EXPECTED_COMMIT first.
Then run this script and scripts/build_gba_probe.tcl under Vivado 2019.1.
Generated sources include adapted GPL-3.0 upstream code; retain its LICENSE.
This probe does not implement or validate GBA on the K9+ board.
"""
from pathlib import Path
import re
import argparse
import hashlib
import json
import subprocess

EXPECTED_COMMIT = "a8f9d182053a8108a7859c35613794cae9b72319"
PROJECT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--source', type=Path, default=PROJECT / 'third_party' / 'gbatang',
                    help='unmodified GBATang checkout at the pinned commit')
parser.add_argument('--output', type=Path, default=PROJECT / 'build' / 'gba_probe')
args = parser.parse_args()
source = args.source.resolve()
head = subprocess.check_output(['git', '-C', str(source), 'rev-parse', 'HEAD'],
                               text=True).strip()
if head != EXPECTED_COMMIT:
    raise SystemExit(f'Expected GBATang {EXPECTED_COMMIT}, got {head}; refusing unreviewed source')
if subprocess.check_output(['git', '-C', str(source), 'status', '--porcelain',
                            '--untracked-files=no'], text=True).strip():
    raise SystemExit('GBATang has tracked modifications; use a clean pinned checkout')
src = source / 'src'
out = args.output.resolve()
if out == source or source in out.parents:
    raise SystemExit('Output must be outside the upstream checkout')
out.mkdir(parents=True, exist_ok=True)

t = (src / 'gbatang_top.sv').read_text(encoding='utf-8')
start = t.index('module gbatang_top (')
end = t.index('`include "pproc_bus_gba.sv"', start)
t = t[:start] + '''module gba_core_probe (
    input clk16, clk50, resetn,
    input [11:0] joy_btns,
    input [2:0] loading,
    input [7:0] loader_do,
    input loader_do_valid,
    output gba_on,
    output [25:2] cpu_mem_addr,
    output [31:0] cpu_mem_wdata,
    input [31:0] cpu_mem_rdata [1:3],
    output cpu_mem_rd, cpu_mem_wr,
    output [3:0] cpu_mem_be,
    input cpu_mem_ready, backup_written,
    output [1:0] cpu_mem_port,
    input eeprom_rd, eeprom_wr,
    input [12:0] eeprom_addr,
    output [7:0] eeprom_rdata,
    input [7:0] eeprom_wdata,
    input cartram_dirty_clear,
    output cartram_dirty,
    output [2:0] config_backup_type,
    output [7:0] pixel_out_x, pixel_out_y,
    output [17:0] pixel_out_data,
    output pixel_out_we,
    output [15:0] sound_out_left, sound_out_right
);

''' + t[end:]
t = t.replace('reg resetn = 0;', '')
t = t.replace('wire cartram_dirty_clear;', '').replace('wire cartram_dirty;', '')
a = t.index('`ifndef VERILATOR\nreg [15:0] rstCnt')
b = t.index('`ifdef VERILATOR\nassign gba_on', a)
t = t[:a] + t[b:]
for x in [
    'wire [7:0] pixel_out_x /* verilator public */, pixel_out_y /* verilator public */;',
    'wire [17:0] pixel_out_data /* verilator public */;',
    'wire pixel_out_we /* verilator public */;',
    'wire [15:0] sound_out_left /* verilator public */, sound_out_right /* verilator public */;',
    'wire [25:2] cpu_mem_addr;', 'wire [31:0] cpu_mem_wdata;',
    'wire [31:0] cpu_mem_rdata [1:3];', 'wire        cpu_mem_rd, cpu_mem_wr;',
    'wire [3:0]  cpu_mem_be;', 'wire        cpu_mem_ready;', 'wire [1:0]  cpu_mem_port;',
    'wire        eeprom_rd, eeprom_wr;', 'wire [12:0] eeprom_addr;',
    'wire  [7:0] eeprom_rdata, eeprom_wdata;',
    'wire  [2:0] config_backup_type;', 'wire        backup_written;'
]:
    assert x in t, x
    t = t.replace(x, '')
a = t.index('`ifndef VERILATOR\nsdram_gba sdram')
b = t.index('////////////////////////////\n// Interrupts', a)
t = t[:a] + t[b:]
(out / 'gba_core_probe.sv').write_text(t)

# Model asymmetric EEPROM with native XPM instead of an unsynthesizable
# mixed-width simulation memory. No memory capacity is removed.
(out / 'mem_eeprom.sv').write_text('''module mem_eeprom (
    output wire douta, output wire [7:0] doutb,
    input clka, ocea, cea, reseta, wrea,
    input clkb, oceb, ceb, resetb, wreb,
    input [15:0] ada, input dina, input [12:0] adb, input [7:0] dinb
);
xpm_memory_tdpram #(
    .MEMORY_SIZE(65536), .MEMORY_PRIMITIVE("block"),
    .CLOCKING_MODE("independent_clock"),
    .ADDR_WIDTH_A(16), .ADDR_WIDTH_B(13),
    .WRITE_DATA_WIDTH_A(1), .READ_DATA_WIDTH_A(1), .BYTE_WRITE_WIDTH_A(1),
    .WRITE_DATA_WIDTH_B(8), .READ_DATA_WIDTH_B(8), .BYTE_WRITE_WIDTH_B(8),
    .READ_LATENCY_A(1), .READ_LATENCY_B(1),
    .WRITE_MODE_A("read_first"), .WRITE_MODE_B("read_first")
) ram (
    .clka(clka), .clkb(clkb), .ena(cea), .enb(ceb),
    .rsta(reseta), .rstb(resetb), .regcea(ocea), .regceb(oceb),
    .wea(wrea), .web(wreb), .addra(ada), .addrb(adb), .dina(dina), .dinb(dinb),
    .douta(douta), .doutb(doutb),
    .sleep(1'b0), .injectsbiterra(1'b0), .injectdbiterra(1'b0),
    .injectsbiterrb(1'b0), .injectdbiterrb(1'b0)
);
endmodule
''')

(out / 'sim_dpram_be.sv').write_text('''module sim_dpram_be #(parameter WIDTH=32, DEPTH=1024)(
    input rst, clka, input [WIDTH-1:0] dina, addra, input wea,
    input [WIDTH/8-1:0] bea, output [WIDTH-1:0] douta,
    input clkb, input [WIDTH-1:0] dinb, addrb, input web,
    input [WIDTH/8-1:0] beb, output [WIDTH-1:0] doutb);
localparam AW=$clog2(DEPTH);
xpm_memory_tdpram #(
    .MEMORY_SIZE(WIDTH*DEPTH), .MEMORY_PRIMITIVE("block"),
    .CLOCKING_MODE("independent_clock"),
    .ADDR_WIDTH_A(AW), .ADDR_WIDTH_B(AW),
    .WRITE_DATA_WIDTH_A(WIDTH), .READ_DATA_WIDTH_A(WIDTH), .BYTE_WRITE_WIDTH_A(8),
    .WRITE_DATA_WIDTH_B(WIDTH), .READ_DATA_WIDTH_B(WIDTH), .BYTE_WRITE_WIDTH_B(8),
    .READ_LATENCY_A(1), .READ_LATENCY_B(1),
    .WRITE_MODE_A("read_first"), .WRITE_MODE_B("read_first")
) ram (
    .clka(clka), .clkb(clkb), .ena(1'b1), .enb(1'b1),
    .rsta(1'b0), .rstb(1'b0), .regcea(1'b1), .regceb(1'b1),
    .wea(bea & {WIDTH/8{wea}}), .web(beb & {WIDTH/8{web}}),
    .addra(addra[AW-1:0]), .addrb(addrb[AW-1:0]), .dina(dina), .dinb(dinb),
    .douta(douta), .doutb(doutb),
    .sleep(1'b0), .injectsbiterra(1'b0), .injectdbiterra(1'b0),
    .injectsbiterrb(1'b0), .injectdbiterrb(1'b0));
endmodule
''')

(out / 'dpram32_block.sv').write_text('''module dpram32_block(
    input clka, input [9:0] addr_a, input [31:0] datain_a,
    output [31:0] dataout_a, input we_a, re_a, input [3:0] be_a,
    input clkb, input [9:0] addr_b, input [31:0] datain_b,
    output [31:0] dataout_b, input we_b, re_b, input [3:0] be_b);
xpm_memory_tdpram #(
    .MEMORY_SIZE(32768), .MEMORY_PRIMITIVE("block"),
    .CLOCKING_MODE("independent_clock"), .ADDR_WIDTH_A(10), .ADDR_WIDTH_B(10),
    .WRITE_DATA_WIDTH_A(32), .READ_DATA_WIDTH_A(32), .BYTE_WRITE_WIDTH_A(8),
    .WRITE_DATA_WIDTH_B(32), .READ_DATA_WIDTH_B(32), .BYTE_WRITE_WIDTH_B(8),
    .READ_LATENCY_A(1), .READ_LATENCY_B(1),
    .WRITE_MODE_A("no_change"), .WRITE_MODE_B("no_change")
) ram (
    .clka(clka), .clkb(clkb), .ena(we_a|re_a), .enb(we_b|re_b),
    .rsta(1'b0), .rstb(1'b0), .regcea(1'b1), .regceb(1'b1),
    .wea(be_a & {4{we_a}}), .web(be_b & {4{we_b}}),
    .addra(addr_a), .addrb(addr_b), .dina(datain_a), .dinb(datain_b),
    .douta(dataout_a), .doutb(dataout_b),
    .sleep(1'b0), .injectsbiterra(1'b0), .injectdbiterra(1'b0),
    .injectsbiterrb(1'b0), .injectdbiterrb(1'b0));
endmodule
''')

files = [out / 'gba_core_probe.sv', out / 'sim_dpram_be.sv', out / 'mem_eeprom.sv', out / 'dpram32_block.sv']
for directory in ['cpu', 'gpu', 'memory', 'peripherals', 'sound', 'common']:
    for p in sorted((src / directory).glob('*')):
        if p.suffix not in ('.v', '.sv'):
            continue
        if p.name in ['vram_hi.v', 'vram_lo.v', 'mem_iwram.v', 'mem_eeprom.v',
                      'mem_eeprom_sim.v', 'sdram_gba.v', 'sdram_sim.v',
                      'rv_sdram_adapter.v', 'controller_ds2.sv', 'dualshock_controller.v',
                      'sim_dpram_be.sv', 'dpram32_block.v']:
            continue
        if p.name.startswith('preg_') or p.name in ['gba_bios.sv', 'pproc_bus_gba.sv']:
            continue
        # Vivado 2019.1 rejects parameters without default values. Instance
        # parameters override these defaults exactly as in the upstream RTL.
        text = p.read_text(encoding='utf-8')
        text = re.sub(r'(parameter\s+regmap_type\s+\w+)\s*;', r"\1 = '{0,0,0,0,0,0};", text)
        text = re.sub(r'(parameter\s+(?:\[[^]]+\]\s*)?\w+)\s*;', r'\1 = 0;', text)
        target = out / (directory + '_' + p.name)
        target.write_text(text, encoding='utf-8')
        files.append(target)
# Keep Vivado scratch and BIOS lookup in the generated output, not upstream.
(out / 'gba_bios_cultofgba.hex').write_bytes((src / 'memory' / 'gba_bios_cultofgba.hex').read_bytes())
(out / 'LICENSE.GBATang').write_bytes((source / 'LICENSE').read_bytes())
brace = lambda p: '{' + p.as_posix() + '}'
file_list = ('set gba_probe_sources [list ' + ' '.join(brace(p) for p in files) + ']\n'
             'set gba_probe_includes [list ' + brace(src) + ' ' + brace(src / 'common') + ']\n')
(out / 'source_list.tcl').write_text(file_list, encoding='utf-8')
# Include all upstream RTL/header inputs (a conservative superset), BIOS and
# license so the manifest captures include dependencies as well as read files.
upstream_inputs = sorted(p for p in src.rglob('*')
                         if p.is_file() and p.suffix in ('.v', '.sv'))
upstream_inputs += [src / 'memory' / 'gba_bios_cultofgba.hex', source / 'LICENSE']
generated_inputs = files + [out / 'gba_bios_cultofgba.hex',
                           out / 'LICENSE.GBATang', out / 'source_list.tcl']
manifest = {
    'upstream': 'https://github.com/nand2mario/gbatang', 'commit': head,
    'purpose': 'Resource-only OOC estimate; not a working K9+ GBA integration',
    'part': 'xc7a50t-fgg484-1',
    'omitted': ['Tang clocks, SDRAM controller, SD/menu softcore, USB/DS2, HDMI/framebuffer',
                '2x rendering, interframe blend and color effects disabled at top'],
    'preserved': ['CPU, native GPU modes, DMA, timers, audio, joypad, BIOS, IWRAM, VRAM, EEPROM',
                  'external memory and loader requests/answers as top-level ports'],
    'adaptations': ['Missing parameter defaults added without changing instance overrides',
                    'Gowin/simulation RAM wrappers replaced by equal-capacity XPM/inferred RAM',
                    'Simulation-only full-array VRAM reset omitted (physical RAM has no array reset)'],
    'limitations': ['No timing constraints or place/route; no board function claim',
                    'Internal tri-state MMIO conversion warnings must be reviewed and simulation-tested',
                    'No whole-machine pause or cache integration; compatibility remains upstream-dependent'],
    'source_sha256': {p.relative_to(source).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
                      for p in upstream_inputs},
    'generated_sha256': {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in generated_inputs},
}
(out / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n', encoding='utf-8')
print(f'Prepared {len(files)} sources from GBATang {head} in {out}; upstream unchanged')
