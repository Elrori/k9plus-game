"""Build a standalone Windows game center; FPGA images are selected by users."""
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'build/game_center'
env = os.environ.copy()
env['PYTHONPATH'] = str(ROOT / 'build/desktop_pack_tools') + os.pathsep + env.get('PYTHONPATH', '')
subprocess.run([sys.executable, '-m', 'PyInstaller', '--noconfirm', '--windowed', '--onedir',
                '--name', 'K9GameCenter', '--distpath', str(OUT),
                '--workpath', str(ROOT/'build/game_center_work'), '--specpath', str(ROOT/'build'),
                '--paths', str(ROOT/'host'), '--hidden-import', 'serial.tools.list_ports',
                str(ROOT/'host/k9gui.py')], env=env, cwd=ROOT, check=True)
dest = OUT / 'K9GameCenter'
source = dest / 'host_source'; source.mkdir(exist_ok=True)
for path in (ROOT/'host').glob('*.py'): shutil.copy2(path, source/path.name)
for path in ROOT.glob('LICENSE*'): shutil.copy2(path, dest/path.name)
(dest/'使用说明.txt').write_text('''K9 游戏中心（Windows 64 位）

解压整个文件夹，双击 K9GameCenter.exe。保留 _internal 文件夹，无需安装 Python 或 Vivado。
连接 ESP32 USB，目标选 auto 或 COM 端口。支持游戏导入、校验、管理与调试。

固化 FPGA：点击“固化 FPGA”，选择本地 .bit / .bin，再选择 NES、GB/GBC、GBA 或 SNES 槽。
只使用对应核心的 K9+ XC7A50T-FGG484 SPI 固件。程序检查 FPGA 型号、大小和完整性；
单文件没有可信发布签名，文件来源及核心必须由提供者确认。
也可选择便携的三核或四核 JSON 发布清单（文件路径须相对于清单所在目录）。
先保存游戏并返回板上菜单；程序备份原槽、写入并完整回读。单文件固化后重新启动生效。
备份在 %LOCALAPPDATA%\\K9GameCenter\\firmware_backups，烧录时不可断电。
本程序不附带游戏或 FPGA 固件；硬件须已安装可通过 ESP32 USB 通信的 SPI 网关固件。
首次空白板需要另行使用 JTAG 引导。

USB 调试不占玩家席位；网页和蓝牙手柄统一分配玩家 1 / 2。
host_source 是本程序对应 Python 源码，分发时请一并保留。
''', encoding='utf-8')
archive = shutil.make_archive(str(OUT/'K9GameCenter-Windows'), 'zip', OUT, 'K9GameCenter')
print('GAME_CENTER_PACKAGE_READY', archive)
