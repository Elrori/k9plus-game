# K9+ FPGA NES / GB / GBC / GBA 游戏机

基于 Colorlight K9+（XC7A50T-1FGG484）、XI050CD 底板与 ESP32-C3。
NES 使用 NESTang，GB/GBC 使用 Gameboy_MiSTer，GBA 使用本工程移植的 GBA 核心。
HDMI 输出 720p，音频设计采样率 48 kHz。

## 当前版本：SPI 网关（2026-12-05）

通信路径：网页手柄 / BLE 蓝牙手柄 / PC USB → ESP32-C3 → SPI + K9G → FPGA。
FPGA 以太网和 UART 手柄逻辑已移除；三个 Flash 槽和 ESP 固件已下载、读回验证。
实体双蓝牙手柄、手机触摸与完整断电重启验收尚待现场完成；电脑连接实际热点的
网页协议和按键已通过实测。

- NES：Flash `0x000000`；GB/GBC：`0x400000`；GBA：`0x800000`。
- 默认 NES 菜单，从 FAT32 `/rom` 选择原始 `.nes/.gb/.gbc/.gba` 自动切核加载。
- GBA 保留四路 ROM 缓存及原机有效主频 16.777216 MHz 的均匀节拍控制。
- 发布包：`build/releases/spi_gateway_20261205_v1`；游戏中心默认固化清单选择该包。
- 资源、时序、测试范围与备份见 [验收记录](docs/SPI_GATEWAY_20261205.md)。

## 连接与使用

五根信号线沿用现有接线，需要共地、3.3 V 电平：

| ESP32-C3 GPIO | FPGA 管脚 | 信号 |
|---|---|---|
| 4 | N4 | SCK |
| 5 | P4 | MOSI |
| 6 | M6 | MISO |
| 7 | L5 | CS# |
| 8 | L3 | READY |

手机连接 **K9-Gamepad**，密码 **k9gamepad**，浏览器打开 **http://192.168.4.1/**。
网页提供玩家 1 方向、A/B、L/R、SELECT/START 与菜单，无需互联网。
蓝牙手柄开机进入配对，两个空座位依次分配 P1/P2。NES 支持双人；GB/GBC/GBA
使用 P1。C3 支持 BLE，不支持仅有经典蓝牙的手柄，详见 [无线手柄](docs/WIRELESS_PAD.md)。

电脑连接 ESP 的 USB-C，安装 `pyserial`，运行 `游戏中心.cmd`，目标保持 `auto`
或填实际串口（本机 COM7）。打开手柄区域后使用键盘；ESC 呼出菜单，F5 复位游戏。
同一串口只能由一个管理/调试进程打开。旧 UDP 后端保留给旧位流，当前无需网线。

```powershell
python -m pip install pyserial
python host/k9game.py --port COM7 status
python host/k9game.py gui
python host/k9game.py --port COM7 sd-add "D:/roms/Game.nes" --verify
python host/k9game.py --port COM7 list
python host/k9game.py --port COM7 screenshot shot.png
python host/gba.py --port COM7 screenshot gba.png
python host/gba_profile.py --port COM7 --clock-profile original --seconds 30 --output profile.json
```

SPI 当前为 mode 0、8 MHz。实测 USB SD 写入约 125 KiB/s、读取约 162 KiB/s；
32 MiB 上传纯写约 4.4 分钟，写后校验另需约 3.4 分钟，文件系统开销另计。
批量导入仍建议读卡器。网页输入到 FPGA 状态回读中位 6.03 ms、P95 17.63 ms，
这是传输观测延迟，不包含显示扫描，也不是双 BLE 与文件传输并发下的保证值。

## SD 卡、菜单与存档

FAT32、512 字节扇区；不支持 exFAT/NTFS，不自动格式化。直接在卡上建立 `rom`
文件夹复制原始 ROM，或通过游戏中心增量导入。支持长文件名、碎片链，目录扫描前
512 个游戏。板上字库不能显示中文，上位机保留完整文件名。
NES PRG/CHR 各限 512 KiB；GB/GBC ROM 限 4 MiB；GBA 最大 32 MiB。
跨核请求使用普通根目录文件 `K9BOOT.REQ`，首次需要空目录项与空闲簇。

GBA SRAM/Flash/EEPROM 使用 FAT 双快照 SAV 容器。先在游戏内保存，再按 ESC，
等存档同步后断电。它不是即时状态存档，也不是通用 raw SAV。NES/GB 卡带存档
持久化不在本次实现中。现有 SD 游戏和六份 GBA SAV 在迁移前后校验一致。
不要在写 SD/Flash 时断电；`sd-write --raw` 是历史破坏性镜像模式，有数据的卡勿用。
详见 [存档与菜单](docs/GBA_SAVE_MENU.md)、[K9G 协议](docs/PROTOCOL.md)。

## 构建、固化与测试

Vivado 2019.1，默认路径 `D:/XILINX/Vivado/2019.1/bin`。
ESP 使用固定 ESP-IDF 5.5.2、Bluepad32/BTstack，见无线手柄文档和构建脚本。

```powershell
./build.ps1 -Core all
./scripts/build_esp32_pad.ps1
# 一并构建、审计、打包并更新本地发布清单；不会烧硬件：
./scripts/prepare_wireless.ps1
python host/firmware.py --check
# 校验选定发布包，显式 -Flash 才写 ESP，保留 NVS：
./scripts/flash_esp32_pad.ps1 -Flash -Port COM7
```

FPGA 可用游戏中心“固化”功能。工具双读备份全部三个槽、验证整槽与保护尾部，
不会整片擦除或格式化 SD。恢复旧以太网版本需配套旧 FPGA/ESP 接口，不能混用槽。

```powershell
python -m unittest discover -s tests -p "test_*.py"
./sim_spi_link.ps1
./sim_wireless_pad.ps1
./sim_gba_shell.ps1
./tests/test_pad_mapping.ps1
```

`rtl/k9_spi_link.sv` 是传输层，`rtl/k9_system.sv` 保留通用业务解析；
`firmware/esp32_pad` 为 ESP，`host` 为 PC，`docs` 为协议/验收记录。
第三方以太网源码未引用，保留作历史来源。项目包含 GPL-3.0 核心，整体按 GPL-3.0 发布。
