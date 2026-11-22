# K9+ FPGA NES 游戏机

基于 Colorlight K9+（XC7A50T-1FGG484）核心板加 XI050CD 底板的 NES（红白机）
游戏机：

- **NES 核心**：使用 [NESTang](https://github.com/nand2mario/nestang)，未作修改，
  位于 `third_party/nestang`。CPU、PPU、APU 以及 MMC1/2/3/4/5、VRC、Namco 等数十种
  mapper 都来自 MiSTer NES 核心，周期精确。
- **视频输出**：HDMI 720p@60.10 Hz，带 48 kHz 音频。NES 画面按 4:3 显示；菜单是
  720p 原生分辨率的文字层（40×30 个字符，8×8 字体放大 3 倍）。
- **游戏存储**：游戏放在 SD 卡里（自定义 K9NESLIB 格式），开机进入游戏选择菜单。
- **以太网**（PHY0，U11 后方 RJ45）：用来传手柄输入、通过网络把游戏库刷进 SD 卡、
  直接上传 ROM 运行，以及截图和调试。

## 快速开始

```powershell
cd E:\doc\WORK_SPACE\mix\fpga-radio\k9plus-game
.\build.ps1                 # Vivado 2019.1，约 20 分钟
.\program.ps1               # JTAG 下载到 FPGA（掉电丢失）
python host\k9game.py status
```

只用网线、不插 SD 卡，也能直接玩：

```powershell
python host\k9game.py load "D:\roms\Super Mario Bros (World).nes" --pad
```

把一个目录里的全部 `.nes` 文件刷进 SD 卡（**会覆盖整张卡原有的分区和数据**）：

```powershell
python host\k9game.py sd-write D:\roms --force --verify
python host\k9game.py pad
```

确认工作正常后，可以固化到板载 SPI Flash，以后上电直接进入菜单：

```powershell
.\program_flash.ps1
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
| `load ROM.nes [--pad]` | 通过以太网上传 ROM 并运行 |
| `pad` | 键盘手柄窗口（tkinter，无需额外安装） |
| `sd-write ROM目录或文件... [--verify]` | 生成游戏库，写成 FAT32 里的 K9NES.LIB |
| `sd-image ROMS -o lib.img` | 只生成镜像文件，可用 Win32DiskImager / dd 写卡 |
| `list` | 列出 SD 卡游戏库 |
| `select N` / `menu` / `menu --close` / `reset` | 远程控制 |
| `screenshot shot.png` | 读回画面（NES 帧缓冲加菜单文字层）保存为 PNG |
| `bist [--full]` | SDRAM 自检 |
| `phase-scan` | 扫描 SDRAM 时钟相位，自动选在窗口中心 |

默认从 169.254.x.x 网卡连接 FPGA（IP 为 169.254.75.57）。其他网段请用
`--bind 本机IP`，必要时加 `--ip 255.255.255.255` 改用广播。

协议和 SD 卡格式见 [docs/PROTOCOL.md](docs/PROTOCOL.md)。

## 硬件要点

| 功能 | 连接 |
|---|---|
| HDMI | 核心板直出 TMDS：CLK Y8/Y7，D0 V9/V8，D1 W9/Y9，D2 AA8/AB8 |
| SDRAM | M12L64322A，32 位，85.9 MHz CL2；CS#、CKE、DQM 在板上固定 |
| SD 卡 | SPI 模式：CS=T4（DAT3），MOSI=R4（CMD），SCK=N5，MISO=P6（DAT0） |
| 以太网 | PHY0 RGMII，RXC V4，与 FM 收音机工程相同 |
| 按键 | V18、V19、U18、P16（低有效） |
| LED | P17 = 游戏运行中（菜单时闪烁），V20 = 网络包指示 |

### SDRAM 每字节占一个 32 位字

K9+ 的 SDRAM DQM 引脚接地，无法单独写某个字节，因此每个 NES 字节独占一个
32 位字：写入时 4 个字节通道复制同一数据，读取时取通道 0。8 MB 芯片因此相当于
2 MB 字节空间，NES 的 22 位地址去掉 a[19] 后折叠成 21 位。PRG 和 CHR 各支持到
512 KB，覆盖全部正版卡带；更大的盗版合卡会被主机工具跳过。

### SDRAM 时钟相位

SDRAM 时钟由 MMCM 的 CLKOUT2 产生，默认相位 270°，可以通过以太网以 26 ps 为一步
动态调整。实测出现花屏或自检出错时运行 `python host\k9game.py phase-scan`，它会
在每个相位上跑自检，再停在无错窗口的中心。相位在掉电后恢复为默认值，可以把
扫描结果写进 `rtl/k9_clocks.sv` 的 `SDRAM_PIN_PHASE` 参数。

## 实测结果（2026-11-21）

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

两个测试分别以 `TB_SYSTEM_PASS` / `TB_SDRAM_PASS` 结束。

## 目录

```text
rtl/            本工程 RTL（顶层 k9nes_top.sv）
constraints/    XDC
scripts/        Vivado 构建脚本、字体与菜单文字生成
host/           k9game.py 主机工具
tests/          仿真
docs/           协议
third_party/    NESTang（GPL-3.0）、verilog-ethernet（MIT）、厂商 Flash 解锁位流
```

本工程包含 NESTang（GPL-3.0），整体按 GPL-3.0 发布。
