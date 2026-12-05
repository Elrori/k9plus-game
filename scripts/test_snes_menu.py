"""Mixed directory ordering and SNES cross-core boot with an emulated SD card."""
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT/'host'))
import fat32

out = ROOT/'build/snes/menu_test'
out.mkdir(parents=True, exist_ok=True)
disk = fat32.format_image(8192, part_lba=64, spc=1)
def read(lba):
    return bytes(disk[lba*512:(lba+1)*512])
def write(blocks):
    for lba, data in blocks:
        disk[lba*512:(lba+1)*512] = data
vol = fat32.Fat32(read, write)
directory = vol.mkdir()
for name in ('First.sfc', 'Second.nes', 'Third.gb'):
    vol.write_native(name, bytes(32768), directory)
(out/'sd_image.hex').write_text('\n'.join(f'{b:02x}' for b in disk))
shutil.copyfile(ROOT/'rtl/menu_text.mem', out/'menu_text.mem')
bin_dir = Path(os.environ.get('K9_VIVADO_ROOT', 'D:/XILINX/Vivado/2019.1'))/'bin'
files = ['third_party/nestang/src/game_loader.v', 'rtl/sd_spi.sv', 'rtl/k9_system.sv',
         'tests/sd_card_model.sv', 'tests/tb_system.sv']
commands = [[str(bin_dir/'xvlog.bat'), '--relax', '-sv'] + [str(ROOT/f) for f in files],
            [str(bin_dir/'xelab.bat'), '--relax', 'tb_system', '-s', 'snes_menu', '-timescale', '1ns/1ps'],
            [str(bin_dir/'xsim.bat'), 'snes_menu', '-runall', '--testplusarg', 'snesmenu']]
for i, command in enumerate(commands):
    with (out/f'{i}.log').open('w') as stream:
        subprocess.run(command, cwd=out, stdout=stream, stderr=subprocess.STDOUT, check=True)
log = (out/'2.log').read_text()
if 'TB_SNES_MENU_PASS' not in log or 'Fatal:' in log:
    raise RuntimeError(log[-3000:])
print('TB_SNES_MENU_PASS')
