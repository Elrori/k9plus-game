# K9+ FPGA NES / GB / GBC 游戏机

基于 Colorlight K9+（XC7A50T-1FGG484）和 XI050CD 底板。NES 使用 [NESTang](https://github.com/nand2mario/nestang)，GB/GBC 使用 [Gameboy_MiSTer](https://github.com/MiSTer-devel/Gameboy_MiSTer)。

- HDMI 输出 720p，设计带 48 kHz 音频。NES 默认按 4:3 显示，GB/GBC 画面放大 5 倍并居中。
- NES 位流位于 Flash `0x000000`，GB/GBC 位流位于 `0x400000`。默认从 Flash 进入 NES 菜单，在菜单中选游戏会自动切换到对应核心并加载游戏。
- 两个核心共用 FAT32 SD 卡根目录的 `K9NES.LIB`，支持 `.nes`、`.gb` 和 `.gbc`。以太网用于手柄输入、写游戏库和调试。

## 当前状态（2026-11-22）

| 核心 | 已在板上验证 | 还需确认 |
|---|---|---|
| NES | 默认从 Flash 启动进入菜单，SD 游戏加载、手柄输入和多项 CPU、APU、PPU、mapper 测试已验证 | `mmc3_test_2` 的黑屏问题仍待定位。用常玩的 ROM 做一次画面、声音和手柄检查，可确认具体游戏的兼容性 |
| GB/GBC | 构建、Flash 写入和读回校验通过。GB 与 GBC 测试 ROM 均上报加载成功。NES ↔ GB/GBC 双向切换和跨核心后自动加载已通过板测 | 用实际游戏分别确认 GB 单色画面、GBC 彩色画面、HDMI 声音和按键响应。加载成功状态只覆盖 ROM 加载流程 |

要确认 GB/GBC 正常可玩，先在同一张卡的游戏库里放入一个已知正常的 GB ROM 和一个 GBC ROM。接上 HDMI 和键盘手柄，从 NES 菜单依次启动 GB、GBC，再切回 NES。每款游戏进入实际游戏场景，检查画面稳定、音效可听、方向键、A/B 和 START/SELECT 有响应，以及退出游戏后能返回菜单。GB/GBC 卡带存档跨重启保存、画面比例和扫描线设置持久化都属于后续功能。

## 快速开始

当前板子已经固化双核心，SD 卡中有 5 个 NES 测试条目。可以直接在 NES 菜单选择现有条目。要在菜单里玩 GB/GBC，把想保留的 NES ROM 和待测试的 GB/GBC ROM 一起放进同一个目录，再从项目根目录运行以下命令。

```powershell
python host\k9game.py status
python host\k9game.py sd-write D:\roms --verify
python host\k9game.py list
python host\k9game.py pad
```

`sd-write` 默认更新 FAT32 根目录的 `K9NES.LIB`，保留卡上其他文件。每次写入会重建整份游戏库，请把希望保留在菜单中的 ROM 一并传入。有数据的这张卡请使用默认 FAT32 模式。`--raw` 会写入 LBA 0，适用于可整卡覆盖的专用卡。

只有网线时，当前 NES 核心也可直接上传 `.nes` 文件并打开键盘手柄。

```powershell
python host\k9game.py load "D:\roms\Super Mario Bros (World).nes" --pad
```

## 构建与固化

使用 Vivado 2019.1。从干净检出构建前，按 [third_party/SOURCES.md](third_party/SOURCES.md) 准备外部核心源码。

```powershell
.\build.ps1 -Core nes
.\build.ps1 -Core gb
.\program.ps1
```

NES 镜像在 `build/k9nes.bit` 和 `build/k9nes.bin`，GB/GBC 镜像在 `build/gb/k9gb.bit` 和 `build/gb/k9gb.bin`。`program.ps1` 默认通过 JTAG 临时启动 NES。可用 `.\program.ps1 -Bit build\gb\k9gb.bit` 临时启动 GB/GBC。

需要重新烧录两个 Flash 槽时，先用 JTAG 下载任一核心并确认以太网连通，再执行以下命令。写 NES 槽会替换原先位于 Flash `0x000000` 的固件。

```powershell
python host\k9game.py flash-write build\gb\k9gb.bin --slot gb
python host\k9game.py flash-write build\k9nes.bin --slot nes --force
python host\k9game.py reboot --slot nes
```

## 操作

| 场景 | 按键 |
|---|---|
| 菜单 | 上/下：选游戏；左/右：翻页；A 或 START：开始；B：回到正在玩的游戏 |
| 游戏中 | 按住 SELECT+START 0.5 秒，或按板上的 K0（V18）：打开菜单（游戏在后台暂停输入并静音） |
| 板载按键 | K0 = 菜单/返回，K1（V19）= 上，K2（U18）= 下，K3（P16）= 确定 |

键盘手柄窗口（`k9game.py pad`）：方向键 = 十字键，X = A，Z = B，S/A = 连发 A/B，
Enter = START，空格/右 Shift = SELECT，Esc = 打开菜单，F5 = 复位游戏。

## 主机工具 `host/k9game.py`

| 命令 | 作用 |
|---|---|
| `status` | 显示板子状态 |
| `load ROM.nes [--pad]` | 通过以太网向 NES 核心上传 ROM 并运行 |
| `pad` | 键盘手柄窗口（tkinter，无需额外安装） |
| `sd-write ROM目录或文件... [--verify]` | 将 NES、GB 和 GBC ROM 写入 FAT32 的 K9NES.LIB |
| `sd-image ROMS -o lib.img` | 只生成镜像文件，可用 Win32DiskImager / dd 写卡 |
| `list` | 列出 SD 卡游戏库 |
| `select N` / `menu` / `menu --close` / `reset` | 远程控制 |
| `screenshot shot.png` | 读回画面（NES 帧缓冲加菜单文字层）保存为 PNG |
| `bist [--full]` | SDRAM 自检 |
| `phase-scan` | 扫描 NES 的 SDRAM 时钟相位，自动选在窗口中心 |
| `reboot --slot nes` / `reboot --slot gb` | 手动从指定的 Flash 槽启动核心 |

默认从 169.254.x.x 网卡连接 FPGA（IP 为 169.254.75.57）。其他网段请用
`--bind 本机IP`，必要时加 `--ip 255.255.255.255` 改用广播。

协议和 SD 卡格式见 [docs/PROTOCOL.md](docs/PROTOCOL.md)。

## 硬件要点

| 功能 | 连接 |
|---|---|
| HDMI | 核心板直出 TMDS：CLK Y8/Y7，D0 V9/V8，D1 W9/Y9，D2 AA8/AB8 |
| SDRAM | M12L64322A，32 位，NES 85.938 MHz，GB/GBC 66.667 MHz；CS#、CKE、DQM 在板上固定 |
| SD 卡 | SPI 模式：CS=T4（DAT3），MOSI=R4（CMD），SCK=N5，MISO=P6（DAT0） |
| 以太网 | PHY0 RGMII，RXC V4，与 FM 收音机工程相同 |
| 按键 | V18、V19、U18、P16（低有效） |
| LED | P17 = 游戏运行中（菜单时闪烁），V20 = 网络包指示 |

### NES 的 SDRAM 布局

K9+ 的 SDRAM DQM 引脚接地，无法单独写某个字节，因此每个 NES 字节独占一个
32 位字：写入时 4 个字节通道复制同一数据，读取时取通道 0。8 MB 芯片因此相当于
2 MB 字节空间，NES 的 22 位地址去掉 a[19] 后折叠成 21 位。PRG 和 CHR 各支持到
512 KB，覆盖全部正版卡带；更大的盗版合卡会被主机工具跳过。

### NES 的 SDRAM 时钟相位

SDRAM 时钟由 MMCM 的 CLKOUT2 产生，默认相位 270°，可以通过以太网以 26 ps 为一步
动态调整。实测出现花屏或自检出错时运行 `python host\k9game.py phase-scan`，它会
在每个相位上跑自检，再停在无错窗口的中心。相位在掉电后恢复为默认值，可以把
扫描结果写进 `rtl/k9_clocks.sv` 的 `SDRAM_PIN_PHASE` 参数。

## NES 核心实测结果（2026-11-21）

blargg instr_test-v5 16/16、apu_test 8/8、instr_timing、cpu_timing_test6、palette_ram、
mmc3 IRQ counter 全部通过；ppu_vbl_nmi 9/10（even_odd_timing 属核心精度问题）；
blargg mmc3_test_2 判定 Passed 但结束后黑屏，待查。SDRAM 全片自检通过。

## 时钟

| 时钟 | 频率 | 说明 |
|---|---|---|
| clk_nes | 21.484 MHz | NES 主时钟（NTSC 标准为 21.477 MHz，偏差 0.03%） |
| clk_sdram | 85.938 MHz | 4 倍 NES 时钟，每 8 拍一个固定访问时隙 |
| clk_pixel | 74.375 MHz | 720p 刷新率 60.10 Hz，与 NES 的 60.099 Hz 几乎一致 |
| eth_rx_clk | 125 MHz | RGMII，千兆 |

## 仿真

```powershell
.\sim_system.ps1    # 系统控制器 + SD 卡模型 + GameLoader：启动、菜单、SD 读写、加载、网络命令
.\sim_sdram.ps1     # SDRAM 控制器与带 IO 延迟的 SDR SDRAM 模型：时序参数、CPU/PPU 争用、刷新
```

系统仿真覆盖跨核心启动请求，另可运行 `.\sim_iprog.ps1` 验证 ICAP 写入时序。三项仿真通过时分别输出 `TB_SYSTEM_PASS`、`TB_SDRAM_PASS` 和 `TB_IPROG_PASS`。

## 目录

```text
rtl/            NES 与公共 RTL（NES 顶层 k9nes_top.sv）
rtl/gb/         GB/GBC RTL（顶层 k9gb_top.sv）
constraints/    XDC
scripts/        Vivado 构建脚本、字体与菜单文字生成
host/           k9game.py 主机工具
tests/          仿真
docs/           协议
third_party/    NESTang、Gameboy_MiSTer、verilog-ethernet 和厂商 Flash 解锁位流
```

本工程包含 NESTang（GPL-3.0），整体按 GPL-3.0 发布。
