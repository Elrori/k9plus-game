# 交接单（HANDOFF）

最后更新：2026-11-27。新接手的人先读本文件，再读 README.md 和 docs/PROTOCOL.md。

## 2026-11-27：原始 ROM 目录与统一游戏中心

- **当前正式方式**：FAT32 `/rom` 原始 `.nes/.gb/.gbc`，直接拷贝即可。共用 `rtl/k9_system.sv` 扫描，BRAM 最多 512 条；支持 LFN 校验、碎片 ROM、根目录与 rom 扩展簇链、分区卡与 superfloppy。只扫描第一层，顺序为目录顺序；中文文件名在板上用 `?`，GUI 完整保留。旧库只在 `/rom` 不存在时回退。
- **跨核心请求**：原始文件模式用根目录普通 `K9BOOT.REQ`，上位机预建，纯电脑文件复制卡首次切核也会由 FPGA 创建（FAT 两份、数据、目录发布）；无空目录项/空闲簇时安全失败。旧库仍使用库内请求扇区。不能覆盖 LBA0、MBR 前间隙或其他文件。
- **上位机**：`python host/k9game.py gui` 或双击根目录 `游戏中心.cmd`；`host/k9gui.py`（tkinter，自带库）统一文件/目录导入、搜索、批量删除、启动和键盘/屏幕手柄。单 worker 单 UDP socket 串行，传输时松键，焦点离开手柄区域自动松键，忙时禁止退出。删除确认，同名覆盖明确授权，默认读回校验。
- **CLI**：`sd-write` / `sd-add` 默认增量复制 `/rom`，可 `--replace --verify`；`sd-delete` / `sd-rm` 精确文件名。`--legacy` 才重建旧库，`sd-image/--raw` 仍为旧格式。不能并行运行多个管理客户端。
- **固件已更新到 Flash**：NES `6b098b73` @0，GB/GBC `6b098b75` @0x400000。每槽 4282 个读回块一致。Vivado 2019.1 正式构建 NES setup/hold +0.462/+0.022 ns；GB +1.546/+0.029 ns。未改第三方核心。
- **板测**：JTAG 新固件、旧库回退、原文件导入/同名拒绝/替换/删除、trainer、文件逐字节校验、GB→NES→GBC→NES 切核自动加载及请求清空都通过。Vivado `boot_hw_device` 从 Flash 重配，BOOT_STATUS=1，进入新菜单；没有遥控切断电源，未做真正物理掉电测试。
- **GUI 实机测试**：Tk 事件循环 + worker 实际连接、列游戏、搜索、PAD 状态回读及释放、刷新、断开通过；通过 GUI submit 调度的导入、校验进度、启动、同名替换、删除完整流程也通过（`tests/test_gui.py --transfer`，有副作用、仅隔离测试文件）。桌面 Computer Use native pipe 不可用（按技能重试和重置后仍失败），未完成自动点击和布局截图目视验收；不要把程序级测试当成鼠标流程验收。
- **画面与声音边界**：NES Jackal 原文件加载后的帧缓冲截图已目视确认标题画面，三个 PRG 地址读回一致，板上 32 KB BIST 无错。GB/GBC 这里只验证加载与切核，原有 GB 顶层 FB_READ 返回 0，不能凭当前网络截图确认彩色画面；HDMI 声音和 GB/GBC 实际游玩仍需现场。
- **卡上保留用户游戏**：`/rom/Jackal.nes` 与 `/rom/KOUDAI.gbc` 从原有两条库记录迁移，SHA-256 一致。旧 `K9NES.LIB`、`umac0_v1_10mb.img` 和 System Volume Information 未动；检查写入日志的 5031 个扇区与两份旧文件的 24864 个保护扇区无交集，所有写入在分区内，MBR 字节一致。测试专用 trainer、`k9_smoke.gb` 已删除，电脑源文件保留。板子最终留在 NES 菜单、两个原游戏。
- **本机恢复证据（build 不纳入 git）**：`build/native_backup/{nes,gb}_flash.bin`（每槽原 0x220000 字节）、旧 bit/bin；`build/native_acceptance/original_roms/` 原游戏备份；`original.json` 原目录信息与散列、`mbr.bin`、`sd_before_native_writes.bin` 每条 `uint32 LBA + 512 bytes` 的写前备份。`build/native_acceptance/board_test.log`、`multiboot.log`、`gui_board.log`、`flash_boot.log`；NES 标题截图 `jackal_after_startup.png`。需要恢复时先确认卡与当前卷匹配，不要直接盲写备份。
- **回归**：`tests/test_fat32.py`、`tests/test_native.py`（7-Zip 独立 FAT 读取）、`tests/test_gui.py`、`tests/test_gui.py --board`；`sim_system.ps1` 包含旧专用卡、旧 FAT 库、原始文件、空/缺失目录、512 上限、superfloppy、断链和超限 ROM；`sim_sdram.ps1` / `sim_iprog.ps1` 通过。`tests/board_native.py` 是显式板测，不应当作无副作用单元测试直接运行。

以下 2026-11-22 记录为历史背景，旧固件号/旧 SD 条目数不代表当前状态。

## 已完成并在板上验证

- **NES 核心**（NESTang，未修改）在 K9+ 上运行。blargg CPU/APU/时序测试通过，详见 README 的「实测结果」。
- **菜单**：720p 文字层，游戏列表 + SELECT 进入的设置页（画面比例、扫描线，设置尚未持久保存）。
- **SD 游戏库**：FAT32 根目录里的连续文件 `K9NES.LIB`。FPGA 解析 MBR/BPB 找到它。主机工具 `host/k9game.py sd-write` 通过以太网写入（实现在 `host/fat32.py`），不破坏卡上原有文件。
  - **用户的 SD 卡有数据**（分区前的空隙里也有原始数据），绝不能写 LBA 0，也不能用 `--raw`。
- **以太网**：UDP 50100，FPGA IP 169.254.75.57，PC 网卡 169.254.172.8。支持手柄、上传 ROM、截图、SDRAM 自检、调相位、Flash 读写和热重启命令。
- **SPI Flash 访问**（`rtl/spi_flash.sv`，通过 STARTUPE2）：读 ID（c22018）、擦除、编程、读回校验都正常。`k9game.py flash-write/flash-id` 可用。
- **启动请求**：游戏库第 1 扇区。核心启动时读到 `K9BOOT` 请求后，清除请求并直接加载指定游戏。JTAG 启动时已验证有效。
- **仿真**：`sim_system.ps1`（专用卡和 FAT32 卡两种）、`sim_sdram.ps1`、`tests/test_fat32.py`（用 7-Zip 交叉校验）全部通过。
- **git**：仓库在本目录。`third_party/nestang` 和 `third_party/gameboy` 没有纳入版本库，恢复方法见 `third_party/SOURCES.md`。

## 热重启（ICAPE2 IPROG）

- K9+ 实测连续送 X32 配置字时，IPROG 可以执行，但 WBSTAR 写入未生效，加载的是 Flash 0 地址。单独写 WBSTAR 再发 DESYNC，JTAG 读回仍为 0。对照实验在 JTAG 位流头预设 0x500000，随后通过 ICAP 尝试改成 0x400000，JTAG 仍读回 0x500000。
- 最小位流用寄存后的数据和 CSIB，X32 在相邻配置字之间将 CSIB 拉高一拍，WBSTAR 数据后加一个 NOOP。板上成功加载 0x400000，`BOOT_STATUS=0x105`，目标镜像回写的 `WBSTAR=0x00400000`。连续 X8 逐字节发送也成功。`rtl/spi_flash.sv` 中的 `k9_iprog` 采用前一种时序。
- `sim_iprog.ps1` 用 Vivado UNISIM 验证 ICAP I/CSIB、WBSTAR 和发送完成后退回空闲。原来的连续 X32 序列也能写入仿真模型的 WBSTAR，问题需要板上复测。
- 完整 NES 正常构建通过，setup/hold WNS 为 +1.135 ns/+0.039 ns。从 JTAG 下载的新版 `6b029324` 发送 `reboot --slot gb` 后，收到 Flash 诊断镜像 `6b02885b` 的状态回包，运行时间从 0 开始。板上识别 5 个 FAT32 库条目并成功加载第 1 号测试游戏。Flash 0x400000 完整读回与 `build/k9nes_slot4m.bin` 一致。
- ICAP、SDRAM、专用卡和 FAT32 卡系统仿真，以及 Python FAT32 测试均通过。
- Flash 0x000000 是 NES `6b029324`，0x400000 是 GB/GBC `6b02968b`。两次写入各通过 4282 个块的读回校验。
- 用 Vivado `boot_hw_device` 重新从 SPI Flash 启动，`BOOT_STATUS=0x1`，NES `6b029324` 直接进入菜单并识别原有 5 个 SD 条目。板子停在这个菜单。
- 用户批准覆盖 Flash 0。覆盖前两次读出 Flash 0x000000–0x3FFFFF 并逐字节比对，备份保存在 `build/diag/fm_flash_000000_3fffff_backup.bin`。SHA-256 为 `ee7298d920b8862ae0e5776a06feacf55d37ba7c616a509e1d046fe9b0af7abd`。
- 配置协议见 [UG470 第 7 章](https://docs.amd.com/v/u/en-US/ug470_7Series_Config) 和 [XAPP1247](https://docs.amd.com/v/u/en-US/xapp1247-multiboot-spi)。

## GB/GBC 核心移植

- 源码：`third_party/gameboy`（MiSTer Gameboy_MiSTer）。自写部分在 `rtl/gb/`：
  - `gb_rams.sv`：Altera RAM 的替代模块；
  - `sdram_gb.sv`：ROM 每字打包 4 字节，最大 4 MB；卡带 RAM 每字节占一个字；
  - `gb_video.sv`：由 `scripts/gen_gb_video.py` 从 nes_video 派生，5 倍放大到 800×720；
  - `k9gb_top.sv`。
- 启动 ROM：`scripts/gen_gb_boot.py` 生成 `rtl/gb/cgb_boot.hex`（源自 SameBoy，MIT 许可）。
- Vivado 2019.1 把 GB 核心或卡带逻辑与板级设计一起综合时，原生综合器在 `librdi_synth.dll+0x8a8eb0` 崩溃。`.\build.ps1 -Core gb` 先生成启动 ROM 和兼容源码副本，分别对 `gb` 和 `cart_top` 做 OOC 综合，再把两个网表接入板级设计进行实现。
- 正式 `.\build.ps1 -Core gb` 通过布局布线，setup/hold WNS 为 +1.478 ns/+0.042 ns，产出 `build/gb/k9gb.bit` 和 `build/gb/k9gb.bin`。JTAG 下载后识别 FAT32 库，32 KB GB 和 GBC 测试 ROM 经以太网上传均收到加载成功状态。游戏画面和声音还需在 HDMI 上确认。
- 专用卡和 FAT32 卡的系统仿真都验证了选择 GB 条目会把 `K9BOOT` 与正确游戏索引写入启动请求扇区，然后发出跳转 `0x400000` 的 IPROG。
- 板测选择第 1 号 NES 条目后从 GB 自动回到 NES 并加载该游戏。随后用 `K9NES.LIB` 中的临时第 2 号 GBC 条目验证 NES 自动切到 GB 并加载该游戏。两边均清除了 `K9BOOT` 请求。测试结束后逐扇区恢复并校验了临时替换的数据，原有 5 个 NES 条目恢复，SD LBA 0 和 FAT32 元数据未写入。
- 游戏库条目类型：1 = NES，2 = GB，3 = GBC。主机工具已支持 .gb/.gbc。

## 下一步计划

1. 验证 GB/GBC 的 HDMI 游戏画面和声音。
2. 设置持久化。
3. 排查 blargg mmc3_test_2 通过后黑屏的问题。

## MMC3 复测

- 新版 NES 的 `mmc3_irq_tests_1.Clocking` 帧缓冲连续 6 秒有文字像素。`mmc3_test_2` 的 `1-clocking`、`2-details`、`3-A12_clocking` 有残留像素，`4-scanline_timing` 是全黑。复测截图位于 `build/diag/`，故障原因待定位。

## 约定

- 用户希望节省 token：少输出中间过程，只汇报结论；关键节点更新本文件并 git 提交。
- 不修改 third_party 的源码；板级改动都放在 `rtl/`。
- Vivado 2019.1 位于 `D:\XILINX`。xsim 编译 NESTang 时需要加 `--relax`。
