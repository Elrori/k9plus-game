"""Generate the pinned GBATang K9 integration; never edit the upstream checkout."""
from pathlib import Path
import argparse
import hashlib
import json
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
p = argparse.ArgumentParser(description=__doc__)
p.add_argument('--source', type=Path, default=ROOT / 'build/gba_research/core_audit/gbatang')
p.add_argument('--output', type=Path, default=ROOT / 'build/gba/src')
a = p.parse_args()
out = a.output.resolve()
subprocess.run([sys.executable, str(ROOT / 'scripts/prep_gba_probe.py'),
                '--source', str(a.source), '--output', str(out)], check=True)
source = a.source.resolve()
header = (source / 'src/common/pproc_bus_gba.sv').read_text(encoding='utf-8')
header = header.replace('inout [31:0] gb_bus_dout', 'output wire [31:0] gb_bus_dout')
(out / 'pproc_bus_gba.sv').write_text(header, encoding='utf-8')
# Preserve all preg headers locally so integration has no include-path mutation.
for h in (source / 'src').rglob('preg_*.sv'):
    (out / h.name).write_bytes(h.read_bytes())

for f in list(out.glob('*.v')) + list(out.glob('*.sv')):
    if f.name.startswith('preg_') or f.name == 'pproc_bus_gba.sv':
        continue
    t = f.read_text(encoding='utf-8')
    if f.name == 'gba_core_probe.sv':
        t = t.replace('module gba_core_probe (', 'module gba_core (')
        t = t.replace('output gba_on,', 'output gba_on, output [27:0] debug_pc,')
        t = t.replace('output gba_on,', 'output [63:0] debug_audio, output gba_on,')
        t = t.replace('.debug_fifocount()', '.debug_fifocount(debug_audio)')
        t = t.replace('input clk16, clk50, resetn,', 'input clk16, clk50, resetn, input [2:0] backup_type,')
        t = t.replace('input eeprom_rd, eeprom_wr,', 'input eeprom_clk, input eeprom_rd, eeprom_wr,')
        t = t.replace('.eeprom_rd(eeprom_rd)', '.eeprom_clk(eeprom_clk), .eeprom_rd(eeprom_rd)')
        t = t.replace(".clk(clk16), .resetn(resetn), .ce(1'b1),", ".clk(clk16), .resetn(resetn), .ce(1'b1), .backup_type(backup_type),")
        t = t.replace('wire [proc_buswidth-1:0] gb_bus_dout;',
                      'wire [proc_buswidth-1:0] gb_bus_dout;\nassign debug_pc = rom_addr;')
        # HALT stops CPU retirement, not GPU/timers/DMA/IRQ. Its pending
        # instruction/data request must also stop at the memory boundary.
        # Otherwise memory repeatedly consumes a request while CPU is frozen,
        # losing the post-HALT load on wake (BIOS IntrWait/SWI04/SWI05).
        for old, new in (
            ('.rom_en(rom_en), .rom_addr(rom_addr), .rom_data(rom_data), .thumb(thumb), .cpu_en(cpu_en),',
             '.rom_en(rom_en & ~halt), .rom_addr(rom_addr), .rom_data(rom_data), .thumb(thumb), .cpu_en(cpu_en),'),
            ('.ram_cen(ram_cen), .ram_wen(ram_wen), .ram_addr(ram_addr), .ram_rdata(ram_rdata),',
             '.ram_cen(ram_cen & ~halt), .ram_wen(ram_wen), .ram_addr(ram_addr), .ram_rdata(ram_rdata),'),
        ):
            assert t.count(old) == 1, old
            t = t.replace(old, new)
    # Replace wired internal tri-states by a hierarchical explicit OR mux.
    # Read enables already decode mutually exclusive MMIO addresses upstream.
    terms = []
    def child(_):
        n = 'k9_bus_child_' + str(len(terms))
        terms.append(n)
        return '.gb_bus_dout(' + n + ')'
    # The memory controller is the sole bus consumer in the root. Its explicit
    # connection must stay on the combined bus; root producers use the macro.
    if f.name != 'gba_core_probe.sv':
        t = re.sub(r'\.gb_bus_dout\(gb_bus_dout\)', child, t)
    def macro_child(_):
        n = 'k9_bus_child_' + str(len(terms))
        terms.append(n)
        return ('`GB_BUS_PORTS_INST_K9(' + n + ')')
    t = re.sub(r'`GB_BUS_PORTS_INST\b', macro_child, t)
    leaf = "assign gb_bus_dout = reg_dout_en ? reg_dout : {32{1'bZ}};"
    if leaf in t:
        t = t.replace(leaf, "assign k9_bus_own = reg_dout_en ? reg_dout : 32'd0;")
        terms.append('k9_bus_own')
    if 'inout [31:0] gb_bus_dout' in t:
        t = t.replace('inout [31:0] gb_bus_dout', 'output wire [31:0] gb_bus_dout')
    if terms:
        decl = '\n' + ''.join('wire [31:0] ' + n + ';\n' for n in terms)
        at = t.index('`include "pproc_bus_gba.sv"')
        t = t[:at] + decl + t[at:]
        t = t.replace('endmodule', 'assign gb_bus_dout = ' + ' | '.join(terms) + ';\nendmodule')
    elif f.name == 'sound_gba_sound_dma.v':
        t = t.replace('endmodule', "assign gb_bus_dout = 32'd0;\nendmodule")
    if f.name == 'memory_gba_memory.sv':
        # These are child-memory outputs, not locally assigned state. An INIT
        # on a reg connected to an output creates a second driver in Vivado.
        t = t.replace('reg  [31:0] rdata_iwram;', 'wire [31:0] rdata_iwram;')
        t = t.replace('input              clk,', 'input              clk,')
        t = t.replace('module gba_memory (', 'module gba_memory (input wire [2:0] backup_type,')
        t = t.replace('module gba_memory (', 'module gba_memory (input wire eeprom_clk,')
        t = t.replace('.rv_rd(eeprom_rd)', '.rv_clk(eeprom_clk), .rv_rd(eeprom_rd)')
        dirty_start=t.index('// cartram_dirty')
        dirty_end=t.index('//////////////////////////////////////////////',dirty_start)
        t=t[:dirty_start]+'''// EEPROM completion crosses to the always-on save clock as a toggle.
reg k9_ee_toggle=0;
always @(posedge clk)begin
    if(!resetn)k9_ee_toggle<=0;
    else if(eeprom_written)k9_ee_toggle<=!k9_ee_toggle;
end
(* ASYNC_REG="TRUE" *)reg [1:0]k9_ee_sync=0;
reg k9_ee_seen=0;
always @(posedge eeprom_clk)begin
    k9_ee_sync<={k9_ee_sync[0],k9_ee_toggle};
    if(!resetn)begin cartram_dirty<=0;k9_ee_seen<=0;k9_ee_sync<=0;end
    else begin
        if(cartram_dirty_clear)cartram_dirty<=0;
        if(k9_ee_sync[1]!=k9_ee_seen)begin
            k9_ee_seen<=k9_ee_sync[1];cartram_dirty<=1;
        end
    end
end

'''+t[dirty_end:]
        old = 'port = 0; addr = 0; wdata = 0; be = 0; wr = 0;'
        assert old in t
        t = t.replace(old, old + '''
        state <= MAIN; bram_rd_buf <= 0; bram_wr_buf <= 0;
        bram_port_buf <= 0; sdram_rd_buf <= 0; sdram_wr_buf <= 0;
        sdram_port_buf <= 0; double_req <= 0; dma_sdram <= 0;
        dma_on_r <= 0; rom_rdata_buf <= 0; ram_rdata_buf <= 0;
        rom_rdata_new <= 0;
''')
        t = t.replace('loader_addr <= 0;', '''loader_addr <= 0; loading_r <= 0;
        loader_writing <= 0; loader_cnt <= 0; loader_start <= 1;
        config_backup_type <= backup_type; config_eeprom_type <= 1;''', 1)
        t = t.replace('config_backup_type <= BACKUP_NONE;', 'config_backup_type <= backup_type;')
        t = t.replace('assign gb_bus_adr =', 'assign gb_bus_rst = ~gbaon;\nassign gb_bus_done = gb_bus_ena;\nassign gb_bus_adr =')
        bios = 'reg [31:0] mem_bios [0:4095];'
        t = t.replace(bios, '')
        t = t.replace('reg [2:0] loading_r;', bios + '\nreg [2:0] loading_r;')
        t = t.replace(bios, '(* ram_style="block" *) ' + bios)
    if f.name == 'cpu_gba_cpu.v':
        # gbaon/rst comes from the same mclk domain. Match the CPU's other
        # synchronous resets; avoid asynchronous reset driving BRAM controls.
        assert 'always @ ( posedge clk or posedge rst )' in t
        t = t.replace('always @ ( posedge clk or posedge rst )', 'always @(posedge clk)')
    if f.name == 'gpu_gba_gpu_timing.v':
        # The original final cycles_reg<=cycles overwrites its reset assignment.
        # Reset the working variable too; otherwise simulation never leaves X.
        t = t.replace('cycles_reg <= 0;', 'cycles = 0; cycles_reg <= 0;\n                drawsoon <= 1; mclk_r <= 0; pixelpos <= 0;')
    if f.name in ('gpu_gba_gpu.v', 'gpu_gba_gpu_timing.v'):
        # Sampling an MMCM clock directly as data has a real same-edge hold
        # hazard. Synchronize the level before edge detection at 3x fclk.
        at = t.index('    reg mclk_r;') if '    reg mclk_r;' in t else t.index('    reg mclk_r')
        t = t[:at] + '''    (* ASYNC_REG="TRUE" *) reg k9_mclk_meta=0, k9_mclk_sync=0;
    always @(posedge fclk) begin k9_mclk_meta<=mclk; k9_mclk_sync<=k9_mclk_meta; end
''' + t[at:]
        t = t.replace('mclk_r <= mclk;', 'mclk_r <= k9_mclk_sync;')
        t = t.replace('if (mclk & ~mclk_r)', 'if (k9_mclk_sync & ~mclk_r)')
        t = t.replace('if (mclk & !mclk_r)', 'if (k9_mclk_sync & !mclk_r)')
    if f.name == 'memory_gba_eeprom.sv':
        t = t.replace('input rv_rd,', 'input rv_clk, input rv_rd,')
        t = t.replace('.clkb(clk)', '.clkb(rv_clk)')
        # Initialize the physical RAM at FPGA configuration. Resetting a game
        # resets its serial command FSM, never destroys restored battery data.
        t = t.replace('state <= INIT;', 'state <= IDLE; init_write <= 0; out1 <= 1;')
        t = t.replace('reg mem_dout;', 'wire mem_dout;')
        t = t.replace('wire mem_write = state == WR_DATA ? write : init_write;', 'wire mem_write;')
        t = t.replace("wire mem_din = state == WR_DATA ? din : 1'b1;", 'wire mem_din;')
        t = t.replace("localparam WR_ZERO  = 4'd9;", "localparam WR_ZERO  = 4'd9;\nassign mem_write = state == WR_DATA ? write : init_write;\nassign mem_din = state == WR_DATA ? din : 1'b1;")
    if f.name == 'sound_gba_sound_dma.v':
        t = t.replace('assign debug_fifocount = fifo_cnt;', '')
        t = t.replace('reg [2:0] fifo_cnt;', 'reg [2:0] fifo_cnt;\nassign debug_fifocount = fifo_cnt;')
        t = t.replace('assign debug_fifocount = fifo_cnt;', '''reg [31:0] k9_samples=0,k9_underruns=0;
assign debug_fifocount={k9_underruns,k9_samples};
always @(posedge clk)begin
    if(reset)begin k9_samples<=0;k9_underruns<=0;end
    else if(new_sample_request&&!FIFO_REGISTER_written)begin
        k9_samples<=k9_samples+1;
        if(afterfifo_cnt==3&&fifo_cnt==0)k9_underruns<=k9_underruns+1;
    end
end''')
        t = t.replace('output [31:0]                        debug_fifocount;', 'output [63:0]                        debug_fifocount;')
    if f.name == 'sound_gba_sound.v':
        # PSG derives from the original 4 MHz GB timebase, while direct sound
        # must consume CPU timer ticks at 16 MHz. Keep MMIO/mixing clocked on
        # every CPU cycle; only the four PSG channels receive a quarter tick.
        t = t.replace('    input                      clk;', '''    input                      clk;
    reg [1:0] k9_psg_div=0;
    wire k9_psg_tick=(k9_psg_div==3);
    always @(posedge clk)begin
        if(reset||!gb_on)k9_psg_div<=0;
        else k9_psg_div<=k9_psg_div+1'b1;
    end''')
        assert t.count('.gb_on(gbsound_on)') == 4
        t = t.replace('.gb_on(gbsound_on)', '.gb_on(gbsound_on), .k9_psg_tick(k9_psg_tick)')
        t = t.replace('output [31:0]              debug_fifocount;', 'output [63:0]              debug_fifocount;')
        # Count channel A only: do not connect both channels to one output.
        t = t.replace('.debug_fifocount(debug_fifocount)', '.debug_fifocount()')
        t = t.replace('.debug_fifocount()', '.debug_fifocount(debug_fifocount)', 1)
    if f.name in ('sound_gba_sound_ch1.v', 'sound_gba_sound_ch3.v', 'sound_gba_sound_ch4.v'):
        t = t.replace('(clk, reset, gb_on,', '(clk, reset, gb_on, k9_psg_tick,', 1)
        at = t.index('    `GB_BUS_PORTS_DECL;')
        t = t[:at] + '    input k9_psg_tick;\n' + t[at:]
        # Accumulate on the quarter tick and subtract on intervening clocks.
        # Otherwise a later nonblocking subtraction drops an increment and
        # makes every period threshold+1 (especially audible at high notes).
        t, n = re.subn(r'(soundcycles_\w+ <= soundcycles_\w+ \+ 1;)',
                       r'if(k9_psg_tick) \1', t)
        assert n == (4 if 'ch1' in f.name else 2 if 'ch3' in f.name else 3)
        t, n = re.subn(r'if \(soundcycles_(\w+) >= ([^)]+)\)',
                       r'if (!k9_psg_tick && soundcycles_\1 >= \2)', t)
        assert n == (4 if 'ch1' in f.name else 2 if 'ch3' in f.name else 3)
    if f.name == 'common_sim_spram_be.sv':
        # Upstream simulation indexes the full 32-bit bus into an 8K RAM.
        # Hardware truncates the index; explicitly model IWRAM mirroring too.
        t = t.replace('mem[addr]', 'mem[addr[$clog2(DEPTH)-1:0]]')
        t = t.replace('reg [WIDTH-1:0] mem', '(* ram_style="block" *) reg [WIDTH-1:0] mem')
    # GBATang relies on FPGA power-up-zero for unreset local FSM/counter
    # registers. State it explicitly so four-state simulation and Xilinx INIT
    # agree. Do not initialize memory arrays or override explicit initializers.
    # Only module-scope declarations (upstream indent <=4). In particular,
    # packed-struct members and procedural temporary variables are not state.
    def init_register(m):
        if re.search(r'\bassign\s+' + re.escape(m[2]) + r'\b', t):
            return m[0]
        return m[1] + m[2] + " = '0" + m[3]
    t = re.sub(r'(?m)^([ \t]{0,4}(?:output[ \t]+)?reg(?:[ \t]+signed)?(?:[ \t]+\[[^]\n]+\])?[ \t]+)([A-Za-z_]\w*)([ \t]*(?:/\*[^\n]*?\*/)?[ \t]*;)',
               init_register, t)
    f.write_text(t, encoding='utf-8')

header = (out / 'pproc_bus_gba.sv').read_text(encoding='utf-8')
start = header.index('`define GB_BUS_PORTS_INST ')
end = header.index('`define GB_BUS_PORTS_LIST', start)
macro = header[start:end].replace('`define GB_BUS_PORTS_INST ', '`define GB_BUS_PORTS_INST_K9(BUS) ')
macro = macro.replace('.gb_bus_dout(gb_bus_dout)', '.gb_bus_dout(BUS)')
header = header[:end] + macro + '\n' + header[end:]
(out / 'pproc_bus_gba.sv').write_text(header, encoding='utf-8')
sl = (out / 'source_list.tcl').read_text(encoding='utf-8')
# Scope portable-core selection separately from the physical HDMI serializer.
for f in list(out.glob('*.v')) + list(out.glob('*.sv')):
    f.write_text(f.read_text(encoding='utf-8').replace('VERILATOR', 'K9_GBA_PORTABLE'), encoding='utf-8')
sl = re.sub(r'set gba_probe_includes .*', 'set gba_probe_includes [list {' + out.as_posix() + '}]', sl)
(out / 'source_list.tcl').write_text(sl)
# Skip only the open-source BIOS startup animation, not initialization/SWIs.
# Its long HALT-based splash obscures early integration diagnostics.
bios_path = out / 'gba_bios_cultofgba.hex'
bios_words = bios_path.read_text(encoding='ascii').split()
assert int(bios_words[0x38//4], 16) == 0xeb0009cc
bios_words[0x38//4] = 'e1a00000'  # ARM NOP instead of BL splash at 0x2770
bios_path.write_text('\n'.join(bios_words)+'\n', encoding='ascii')
m = json.loads((out / 'manifest.json').read_text())
m['purpose'] = 'Experimental K9 GBA integration, generated explicit MMIO read mux and reset fixes'
m['integration_sha256'] = {f.name: hashlib.sha256(f.read_bytes()).hexdigest()
                           for f in out.iterdir() if f.suffix in ('.sv', '.v', '.hex', '.tcl')}
(out / 'manifest.json').write_text(json.dumps(m, indent=2) + '\n')
print('K9_GBA_SOURCE_PREP_PASS', out)
