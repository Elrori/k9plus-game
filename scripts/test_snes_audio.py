"""DSP regression: known BRR waveform plus RTL/synthesized-netlist equivalence.

Use --synth to exercise the Vivado 2019.1 Gaussian ROM inference regression.
No commercial ROM or board required. No extra FPGA debug memory is needed.
"""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
BIN = Path(os.environ.get("K9_VIVADO_ROOT", "D:/XILINX/Vivado/2019.1")) / "bin"
OUT = ROOT / "build/snes/audio_test"
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--synth", action="store_true")
parser.add_argument("--netlist", type=Path, help="Use an already synthesized DSP netlist")
args = parser.parse_args()
OUT.mkdir(parents=True, exist_ok=True)
os.chdir(ROOT)
subprocess.run([sys.executable, "scripts/prep_snes_src.py"], check=True)

def run(cmd, log):
    with (OUT / log).open("w") as stream:
        subprocess.run(cmd, stdout=stream, stderr=subprocess.STDOUT, check=True)

def simulate(netlist=None):
    mode = "netlist" if netlist else "rtl"
    sources = ([str(netlist)] if netlist else
               ["build/snes/src/CEGen.v", "build/snes/src/dsp.v"])
    define = ["-d", "AUDIO_NETLIST"] if netlist else []
    run([str(BIN/"xvlog.bat"), "-sv", "-i", "build/snes/src", *define,
         *sources, "tests/tb_snes_audio.sv", str(BIN.parent/"data/verilog/src/glbl.v")], mode+"_compile.log")
    run([str(BIN/"xelab.bat"), "tb_snes_audio", "glbl", "-L", "unisims_ver",
         "-s", "snes_audio_"+mode, "-timescale", "1ns/1ps"], mode+"_elab.log")
    run([str(BIN/"xsim.bat"), "snes_audio_"+mode, "-runall"], mode+"_run.log")
    log = (OUT/(mode+"_run.log")).read_text()
    if "SNES_AUDIO_PASS" not in log or "Fatal:" in log:
        raise RuntimeError(log[-2000:])
    source = ROOT/"build/snes/audio_samples.txt"
    shutil.copyfile(source, OUT/(mode+"_samples.txt"))
    return [tuple(map(int, line.split())) for line in source.read_text().splitlines()]

rtl = simulate()
netlist = args.netlist
if args.synth:
    netlist = OUT/"dsp_netlist.v"
    tcl = OUT/"synth.tcl"
    tcl.write_text("set_param general.maxThreads 1\n"
                   "read_verilog -sv {build/snes/src/CEGen.v build/snes/src/dsp.v}\n"
                   "set_property include_dirs {build/snes/src} [current_fileset]\n"
                   "synth_design -top DSP -part xc7a50t-fgg484-1\n"
                   f"write_verilog -force -mode funcsim {{{netlist.as_posix()}}}\nexit\n")
    run([str(BIN/"vivado.bat"), "-mode", "batch", "-nojournal", "-log",
         str(OUT/"synth.log"), "-source", str(tcl)], "synth_console.log")
report = {"samples": len(rtl), "rtl_peak": max(abs(x) for pair in rtl[40:] for x in pair)}
if netlist:
    gate = simulate(netlist.resolve())
    mismatch = sum(a != b for a, b in zip(rtl[40:], gate[40:]))
    report.update(netlist_samples=len(gate), stable_samples=len(rtl)-40, mismatches=mismatch)
    if len(rtl) != len(gate) or mismatch:
        raise AssertionError(report)
(OUT/"result.json").write_text(json.dumps(report, indent=2)+"\n")
print("SNES_AUDIO_PASS", json.dumps(report))
