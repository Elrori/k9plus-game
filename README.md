# K9+ FPGA NES / GB / GBC / GBA 游戏机

基于 Colorlight K9+（XC7A50T-1FGG484）和 XI050CD 底板。NES 使用 [NESTang](https://github.com/nand2mario/nestang)，GB/GBC 使用 [Gameboy_MiSTer](https://github.com/MiSTer-devel/Gameboy_MiSTer)。

- HDMI 输出 720p，设计带 48 kHz 音频。NES 默认按 4:3 显示，GB/GBC 画面放大 5 倍并居中。
- NES 位流位于 Flash `0x000000`，GB/GBC 位流位于 `0x400000`，GBA 位于 `0x800000`。默认从 Flash 进入 NES 菜单，选游戏会自动切换对应核心并加载。
- 三个位流直接扫描 FAT32 SD 卡根目录下的 `rom` 文件夹，支持原始 `.nes`、`.gb`、`.gbc` 和 `.gba` 文件，普通文件复制即可导入，无需打包。以太网用于手柄、游戏管理和调试。没有 `rom` 文件夹时菜单仍可使用；上位机首次导入自动创建，也兼容旧 `K9NES.LIB`。

## 无线手柄软件（2026-11-29）

无线手柄软件：新增 ESP32-C3 Mini / Bluepad32 → UART 输入，接入三核共享菜单与
NES/GB/GBC/GBA游戏，保留网口输入。三核完整编译/布局布线及时序检查已通过，
发布包在 build/releases/wireless_20261129_v1，游戏中心固化已选择新版；尚未烧板。
ESP尚未接线，蓝牙与新位流未实板验收。
编译、按键和接线边界见 [无线手柄](docs/WIRELESS_PAD.md)。

## GBA持久存档与正式菜单（2026-11-28）

- 新版三核已写入板载Flash；GBA `6b0a0003` 接入四系统目录与自动切核，电脑无需上传ROM映射。
- ESC呼出正式菜单并暂停，继续游戏保留现场；F5才复位。上位机搜索框等非手柄区域同样支持ESC/F5。
- GBA通过普通FAT双快照SAV保存SRAM/Flash/EEPROM；原创SRAM跨JTAG重配、跨核恢复和Mario Flash游戏内保存/重配读档已板测。EEPROM串行存储与持久化已分别仿真，真实游戏DMA整条仍需更多板测。
- 游戏内先保存，再按ESC，等显示「存档已同步」后断电。该SAV为K9容器，不是通用模拟器raw SAV；不是即时状态存档，NES/GB电池存档不包含在本次实现内。
- 上位机可识别误命名为 `.gba` 的ZIP包：包内仅一个有效GBA ROM时自动读取其内容导入，忽略Mac资源文件，原压缩包不变。SD卡里保存的是解压后的原始ROM；直接用读卡器复制时仍须先解压。
- 慢动作主因之一是ROM指令每次跨时钟访问SDRAM。新增CPU侧ROM L1，同原创ROM驻留诊断由4182提升到11596 loops/可见帧（约2.77倍）；Mario4MiB改为驻留，较大ROM仍使用SD缓存。此值不是所有游戏或原机原速认证。

32MiB原生缓存196584次比较零错、16轮缺页暂停重启、GUI事件/UDP及三核真实切换均通过。详细板上版本与证据以HANDOFF.md顶部为准。
使用约定、存档格式和掉电边界见 [GBA存档与菜单](docs/GBA_SAVE_MENU.md)。

## 已验收的GBA驻留与只读SD缓存实验版（2026-11-28）

GBA 独立实验位流已通过 JTAG 实机运行，用户确认 HDMI 输出正常且能玩。
历史 `6b0a0002` 支持 ≤7.5 MiB 本地 ROM 上传，以及 **FAT32 `/rom/*.gba` ≤32 MiB
只读 SD 缓存**。上位机校验文件、上传 FAT 扇区映射后，FPGA 自主缺页读取，运行时
无需电脑提供 ROM 数据；以太网键盘手柄仍需上位机。游戏中心提供本地/SD 两个加载入口，
Q/E 为 L/R；GBA 固件不能增删 SD 文件，管理文件请切回 NES/GB 固件或用读卡器。
NES/GB 模式的游戏中心已支持 `.gba` 导入、显示、删除，但不会错误地用 NES 核启动它。

```powershell
python host/gba.py load build/homebrew/super-mario-advance-4.gba
python host/gba.py load-sd "K9 GBA Test Mario.gba"
```

32 MiB 中文游戏已显示开场、对话和新游戏菜单。原创诊断从 IWRAM 执行，遍历32MiB
的65528个数据扇区、每扇区首/中/末word，196584次比较零错，包含最高ROM地址；
16次缺页暂停中停止/重启通过。GUI真实worker/UDP加载、L/R、失焦释放与重启通过；
鼠标外观验收因桌面锁屏未完成。Mario缓存模式30秒PPU约58.87帧/秒，不等同于CPU
原速、声音或所有游戏认证。7.5MiB驻留全地址读写和原创十键ROM此前也已通过板测。

仅JTAG易失配置，**未替换NES/GB Flash**；SD运行时完全只读，无raw交换区。
存档尚未持久化、RTC未支持，正式HDMI GBA菜单/自动切核尚未实现。不能视为
全游戏兼容或全功能完成。方案与证据见 [GBA 可行性报告](docs/GBA_FEASIBILITY.md)。

## 原始 ROM 与桌面游戏中心（2026-11-27）

双击项目根目录的 **`游戏中心.cmd`**，或运行 `python host/k9game.py gui`。仅需 Python 自带的 tkinter，无需额外安装 GUI 库。

- 填写本机直连网卡 IP 和板卡 IP，点击「连接设备」。
- 游戏列表支持搜索，双击或点击「启动」运行；切换 NES / GB / GBC 自动完成。
- 「导入文件」或「导入文件夹」通过以太网将原始文件写入 `/rom`，不会重建整个游戏库或删除其他游戏。目录导入包含子目录，统一平铺到 `/rom`；重名文件会拒绝，替换需勾选并确认。
- 多选游戏后可删除，操作前显示确认；默认开启写后读回校验。
- 点击右侧手柄区域后使用键盘或屏幕按键；移开焦点自动松键。网络读写在后台串行执行，导入时暂停手柄，退出时不会中断卡写入。

也可以取出 SD 卡，在电脑上直接建立 `rom` 文件夹并拷贝原始文件。重新上电、重新插卡后执行 SD 初始化，或在上位机点击「刷新列表」。**必须 FAT32、512 字节扇区，不支持 exFAT/NTFS。**

```text
SD 卡/
  rom/
    Jackal.nes
    Game Boy.gb
    Color Game.gbc
```

支持 FAT32 分区卡和无分区表卡、碎片文件、扩展目录簇链和长文件名；只扫描 `/rom` 第一层，按目录实际顺序显示前 512 个游戏。隐藏/系统文件和子目录不显示。板上菜单最多显示文件名开头 34 字符，现有 ASCII 字库不能显示中文（显示 `?`），上位机保留并显示完整中文文件名。NES PRG/CHR 各限 512 KB，GB/GBC ROM 限 4 MB；不改变原始文件，NES trainer 在 FPGA 加载时跳过。

跨核心请求使用根目录普通文件 `K9BOOT.REQ`（512 字节）。上位机导入时创建；直接用电脑复制游戏的卡，FPGA 首次切核时会自行创建。若根目录无空目录项或卡无空闲簇，首次切核会失败，不会覆盖其他文件；可用上位机导入一次预建该文件。保留此文件即可，系统只在切核时写入并在目标核心消费后清空。

```powershell
python host/k9game.py sd-write D:\roms --verify
python host/k9game.py sd-add "D:\roms\Game.nes" --replace --verify
python host/k9game.py sd-delete "Game.nes"
python host/k9game.py list
```

`sd-write` / `sd-add` 默认复制原始文件。`sd-write --legacy` 仍可重建旧 `K9NES.LIB`，`sd-image` / `--raw` 是旧格式；**有现有数据的卡绝不要使用 `--raw`**。`rom` 存在时优先于旧库，两个列表不会合并。不要在传输中拔卡或断电，默认拒绝覆盖同名 ROM，替换失败时优先保留旧数据，但 FAT32 不是日志文件系统。

## 当前状态（2026-11-27）

新目录与 GUI 已完成综合、Flash 读回校验、真实板卡文件管理/手柄回包/跨核心自动加载测试；NES Jackal 标题画面已通过网络帧缓冲截图确认。当前卡上两个用户游戏已迁移到 `/rom`，旧合并库和其他文件保留。GUI 鼠标流程/外观、HDMI 音频、GB/GBC 游戏画面仍需现场确认。详细证据和备份路径见 HANDOFF。

| 核心 | 已在板上验证 | 还需确认 |
|---|---|---|
| NES | 默认从 Flash 启动进入菜单，SD 游戏加载、手柄输入和多项 CPU、APU、PPU、mapper 测试已验证 | `mmc3_test_2` 的黑屏问题仍待定位。用常玩的 ROM 做一次画面、声音和手柄检查，可确认具体游戏的兼容性 |
| GB/GBC | 构建、Flash 写入和读回校验通过。GB 与 GBC 测试 ROM 均上报加载成功。NES ↔ GB/GBC 双向切换和跨核心后自动加载已通过板测 | 用实际游戏分别确认 GB 单色画面、GBC 彩色画面、HDMI 声音和按键响应。加载成功状态只覆盖 ROM 加载流程 |

要确认 GB/GBC 正常可玩，先在同一张卡的游戏库里放入一个已知正常的 GB ROM 和一个 GBC ROM。接上 HDMI 和键盘手柄，从 NES 菜单依次启动 GB、GBC，再切回 NES。每款游戏进入实际游戏场景，检查画面稳定、音效可听、方向键、A/B 和 START/SELECT 有响应，以及退出游戏后能返回菜单。GB/GBC 卡带存档跨重启保存、画面比例和扫描线设置持久化都属于后续功能。

## 快速开始

当前板子已连接双核心系统。可直接把 NES、GB/GBC 原始 ROM 放进 SD 卡 `/rom`，或从项目根目录运行以下命令。

```powershell
python host\k9game.py status
python host\k9game.py sd-write D:\roms --verify
python host\k9game.py list
python host\k9game.py pad
```

`sd-write` 默认增量写入 FAT32 `/rom`，保留卡上其他游戏与文件，同名替换需加 `--replace`。旧库模式需显式加 `--legacy`；有数据的卡不要使用 `--raw`。

只有网线时，当前 NES 核心也可直接上传 `.nes` 文件并打开键盘手柄。

```powershell
python host\k9game.py load "D:\roms\Super Mario Bros (World).nes" --pad
```

## 构建与固化

使用 Vivado 2019.1。从干净检出构建前，按 [third_party/SOURCES.md](third_party/SOURCES.md) 准备外部核心源码。

```powershell
.\build.ps1 -Core nes
.\build.ps1 -Core gb
.\build.ps1 -Core gba
# 一次编译三个核心，不烧录硬件
.\build.ps1 -Core all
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
| `gui` | 图形游戏管理与以太网键盘手柄 |
| `sd-write` / `sd-add ROM目录或文件... [--verify] [--replace]` | 增量复制原始文件到 FAT32 `/rom` |
| `sd-delete` / `sd-rm 文件名...` | 删除 `/rom` 中精确指定的 ROM 文件 |
| `sd-image ROMS -o lib.img` | 只生成镜像文件，可用 Win32DiskImager / dd 写卡 |
| `list` | 列出 SD 卡游戏库 |
| `select N` / `menu` / `menu --close` / `reset` | 远程控制 |
| `screenshot shot.png` | 读回画面（NES 帧缓冲加菜单文字层）保存为 PNG |
| `bist [--full]` | SDRAM 自检 |
| `phase-scan` | 扫描 NES 的 SDRAM 时钟相位，自动选在窗口中心 |
| `reboot --slot nes` / `reboot --slot gb` | 手动从指定的 Flash 槽启动核心 |

默认从 169.254.x.x 网卡连接 FPGA（IP 为 169.254.75.57）。其他网段请用
`--bind 本机IP`，必要时加 `--ip 255.255.255.255` 改用广播。
板卡IP目前固定，换电脑时「板卡IP」仍填 `169.254.75.57`；「本机网卡」填写新电脑
有线网卡实际IP（不能填成板卡IP）。直连自动获得的169.254.x.x通常可用；若网卡
不在该网段，可手动设置例如 `169.254.172.8`、掩码 `255.255.0.0`、不填网关/DNS。
电脑和板卡地址不能相同，也不要同时开启多个管理客户端。

新FAT32卡没有`rom`目录不会破坏程序：NES/GB无旧库时显示空菜单，首次上位机导入
会自动创建`/rom`；GBA SD选择显示未找到游戏，需要先复制有效`.gba`到该目录。
新卡若为exFAT/NTFS则不支持，程序不会自动格式化。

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
