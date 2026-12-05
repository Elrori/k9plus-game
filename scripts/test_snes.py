"""Repeatable SNES integration simulations, no board or commercial ROM needed."""
import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
os.chdir(ROOT)
OUT = ROOT / 'build/snes'
BIN = Path(os.environ.get('K9_VIVADO_ROOT', 'D:/XILINX/Vivado/2019.1')) / 'bin'


def run(command, log):
    with (OUT / log).open('w') as stream:
        subprocess.run(command, stdout=stream, stderr=subprocess.STDOUT, check=True)


subprocess.run([sys.executable, '-X', 'utf8', 'scripts/prep_snes_src.py'], check=True)
subprocess.run([sys.executable, 'scripts/gen_snes_diagnostic.py'], check=True)
sources = (OUT / 'sources.tcl').read_text().split('{', 1)[1].rsplit('}', 1)[0].split()
sources += [str(BIN.parent/'data/verilog/src/glbl.v'), 'rtl/gba/gba_save_store.sv', 'rtl/snes/snes_save.sv', 'tests/tb_snes_save.sv', 'rtl/snes/snes_loader.sv', 'rtl/snes/sdram_snes.sv', 'rtl/snes/snes_machine.sv',
            'tests/tb_snes_machine.sv', 'tests/tb_snes_loader.sv']
project = OUT / 'test.prj'
project.write_text('\n'.join('sv work "' + (ROOT / f).as_posix() + '"' for f in sources))
run([str(BIN/'xvlog.bat'), '-sv', '-i', str(OUT/'src'), '-i', str(OUT/'src/spc700'),
     '-prj', str(project)], 'test_compile.log')
for top, marker in [('tb_snes_loader', 'SNES_LOADER_PASS'), ('tb_snes_machine', 'SNES_MACHINE_PASS'), ('tb_snes_save', 'SNES_SAVE_PASS')]:
    run([str(BIN/'xelab.bat'), top, 'glbl', '-s', top+'_test', '-L', 'unisims_ver', '-timescale', '1ns/1ps'], top+'_elab.log')
    run([str(BIN/'xsim.bat'), top+'_test', '-runall'], top+'_run.log')
    log = (OUT/(top+'_run.log')).read_text()
    if marker not in log or 'Fatal:' in log or 'FAIL @' in log:
        raise RuntimeError(log[-3000:])
    print(marker)
