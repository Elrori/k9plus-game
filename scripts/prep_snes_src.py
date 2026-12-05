"""Prepare pinned SNESTang portable sources for K9/Vivado."""
from pathlib import Path
import subprocess, re, json
ROOT=Path(__file__).resolve().parents[1]
REV="5f0ef193145f67bded7f73f2c477ac8da4d85f7e"
src=ROOT/"build/snes_upstream"
if not src.exists():
    subprocess.run(["git","clone","https://github.com/nand2mario/snestang.git",str(src)],check=True)
    subprocess.run(["git","-C",str(src),"checkout",REV],check=True)
if subprocess.check_output(["git","-C",str(src),"rev-parse","HEAD"],text=True).strip()!=REV:
    raise RuntimeError("SNESTang revision mismatch")
out=ROOT/"build/snes/src";out.mkdir(parents=True,exist_ok=True)
files=list((src/"src/65C816").glob("*"))+list((src/"src/spc700").glob("*"))
files += [src/"src"/n for n in ["main.v","SNES.v","cpu.v","ppu.v","ppu_defines.vh","smp.v","dsp.v","dsp.vh","CEGen.v","swram.v","ppucgram.v","ppuoam.v","ppuhoam.v"]]
files += [src/"src/chip/DSP"/n for n in ["DSP_LHRomMap.v","DSPn.v","OBC1.v","SRTC.v"]]
paths=[]
for f in files:
    if f.suffix not in (".v",".sv",".vh"):continue
    rel=f.relative_to(src/"src");dest=out/rel;dest.parent.mkdir(parents=True,exist_ok=True)
    t=f.read_text(encoding="utf-8", errors="replace")
    if f.name in ("ppucgram.v","ppuoam.v","ppuhoam.v"):
        t=t[:t.index("`ifndef VERILATOR")]+t[t.index("`else")+5:t.index("`endif")]+"\nendmodule\n"
    if f.name == "dsp.v":
        # Vivado 2019.1 folds the partially updated Gaussian address into
        # block ROM incorrectly. Keep the table in LUT ROM and preserve
        # the explicit one-cycle lookup latency (also saves scarce BRAM).
        t=t.replace("reg signed [11:0] GTBL_DO;", """reg signed [11:0] GTBL_DO;
(* rom_style="distributed" *) reg signed [11:0] gaussian_rom[0:511];
initial begin
    for(integer g=0;g<512;g=g+1) gaussian_rom[g]=GTBL[g];
end""")
        t=t.replace("GTBL_DO <= GTBL[GTBL_ADDR];", "GTBL_DO <= gaussian_rom[GTBL_ADDR];")
    if f.name == "ppucgram.v":
        t=t[:t.index("reg [14:0] mem")]+"""
(* ram_style="block" *) reg [14:0] mem[0:255];
reg [14:0] qa,qb;
assign q_a=qa;assign q_b=qb;
always @(posedge clock)begin
  qa<=mem[address_a];if(wren_a)mem[address_a]<=data_a;
end
always @(posedge clock)begin
  qb<=mem[address_b];if(wren_b)mem[address_b]<=data_b;
end
endmodule
"""
    if f.name == "ppuoam.v":
        t=t[:t.index("reg [15:0] mem")]+"""
// Two 16-bit banks preserve the original 16/32-bit synchronous ports.
(* ram_style="block" *) reg [15:0] lo[0:127],hi[0:127];
reg [15:0] al,ah,bl,bh;reg sel;
assign q_a=sel?ah:al;assign q_b={bh,bl};
always @(posedge clock)begin
  al<=lo[address_a[7:1]];ah<=hi[address_a[7:1]];sel<=address_a[0];
  if(wren_a&&!address_a[0])lo[address_a[7:1]]<=data_a;
  if(wren_a&&address_a[0])hi[address_a[7:1]]<=data_a;
end
always @(posedge clock)begin
  bl<=lo[address_b];bh<=hi[address_b];
  if(wren_b)begin lo[address_b]<=data_b[15:0];hi[address_b]<=data_b[31:16];end
end
endmodule
"""
    t=re.sub(r"^.*\$(?:fdisplay|display)\([^;]*;", "", t, flags=re.M)
    dest.write_text(t,encoding="utf-8")
    if f.suffix in (".v",".sv"):paths.append(dest.as_posix())
# Packages precede compilation units importing them.
paths.sort(key=lambda p:(0 if p.endswith(("common.sv","_spc700_package.v")) else 1,p))
(out.parent/"sources.tcl").write_text("read_verilog -sv {"+" ".join(paths)+"}\n")
print("SNES prepared",REV)

