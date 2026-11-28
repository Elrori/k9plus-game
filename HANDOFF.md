# 交接单（HANDOFF）

最后更新：2026-11-28。新接手的人先读本文件，再读 README.md 和 docs/PROTOCOL.md。

## 当前有效状态：GBA SD只读缓存验收通过（2026-11-28 15:01）

- 用户已确认驻留版HDMI正常可玩；本阶段继续完成32MiB SD cache。当前JTAG易失
  固件`6b0a0002`，未改NES/GB Flash。最终板上运行SD版Mario，`fault=false`。
- bit SHA256 `3dd83ca5cbdda1cdff5319f653d52bd7a4ba00fc81374ceb636828ea7ad44413`；
  setup/hold +1.298/+0.033ns，21090 LUT、64.5 BRAM tiles、24 DSP，manifest通过。
  驻留回退版在`build/gba_resident_20261128/`；新版封存在`build/gba_paged_20261128/`。
- 4MiB/512B cache+SDRAM真实LBA表，FPGA运行时自主CMD17只读；miss暂停CPU/GPU/
  DMA/timer/APU，HDMI/SD/网络/SDRAM刷新常开。不使用SD裸区，不写LBA0。
- 原创32MiB诊断：65528个数据扇区×3word=196584次比较零错，覆盖最高ROM word，
  约33.735秒、65529次miss；不是逐字节全读。16次在paused时停止/重启全部通过。
  `build/gba/board_cache/result.json`、`board_cache.log`、`pass.png`。
- Mario4MiB与中文Emerald32MiB从SD启动；Emerald中文对话/新游戏介绍可交互，
  尚未到可控制地图。Mario缓存模式30秒PPU58.8667fps，miss14.3667/s，无fault，
  不能用PPU帧率推导CPU原速/声音认证。`build/gba/mario_paged_metrics.json`。
- GUI真实Tk/worker/UDP SD列表/加载、Q/E、失焦释放、3轮停止/重启/复位通过；
  `build/gba/gui_board_result.json`。已读computer-use技能，桌面锁屏，GetCursorPos
  拒绝访问后截图证实锁屏，未继续操作。**鼠标布局验收未完成**；已启动未连接GUI。
- `.gba`管理补齐：NES固件目录导入、完整验证、GUI列表、隔离测试文件删除通过；
  保护176352原有数据扇区，MBR/原文件清单不变，journal在`build/gba/manager_test.before.bin`。
  GBA固件只能读SD，增删需NES/GB或读卡器；GUI防止GBA虚拟索引误发NES SELECT。
- SD新增并保留3文件：`K9 GBA Test Mario.gba`(4MiB)、`K9 GBA Test Emerald.gba`(32MiB)、
  `K9 Cache32 Diagnostic.gba`(32MiB)。写前journal/散列在`build/gba/sd_prepare/`；
  不覆盖旧游戏，不格式化，不借用分区前空隙。管理测试临时GBA已删除。
- 平台66checks、host12、manager6、probe8、GUI离线、旧系统FAT/native/边界仿真全PASS；
  manager覆盖旧库大于511的合法索引，避免GBA虚拟索引保护误伤旧库。
  `scripts/build_gba_cache_demo.py`、`tests/board_gba_cache.py`可复现高地址诊断；
  `tests/board_gba_gui.py`与`tests/board_gba_manager.py`为显式有状态板测，不自动跑。
- **下一阶段**：安全持久存档（含EEPROM实际存储路径确认）、性能/音频验收，然后
  正式HDMI GBA菜单/Flash槽自动切核；RTC/特殊外设/联机仍未支持。禁止声称完整GBA。

以下13:57及更早内容为历史记录，本节优先。

## 当前有效状态：GBA 驻留实机通过（2026-11-28 13:57）

- 用户已现场确认 HDMI 输出正常、实际能玩；网络截图已验证 Mario 标题、文件/模式选择、世界地图和关卡切换。用户现场确认是可玩结论的来源，不能把此前自动截图误写成已完成精确角色追踪。
- 板上 JTAG 易失 GBA `6b0a0001`，4 MiB Mario 完整上传与逐字节读回通过；Flash 与 SD 未被本阶段修改。位流已备份到 `build/gba_resident_20261128/`。
- 当前 bit SHA256 `5e6a2c9c9c7eaacb1766dd9ecefa6b54ec5106316e100e192ca818aa2c5a6dee`；setup/hold +1.340/+0.017 ns；0 errors/critical，IWRAM8/EEPROM2 RAMB 容量检查通过。
- 7,864,320 字节 ROM 区全地址板上写读、EWRAM256KiB 与 backup128KiB 初始化全部通过；原创输入 ROM 方向移动和十个按钮像素验证通过，证据 `build/gba/board_input/result.json`。
- 平台43checks、存储6组、核心 demo smoke 全 PASS；host10项与 GUI 离线通过。核心仿真 `build/gba/demo_fixed/xsim.log` 最终 GBA_CORE_SMOKE_PASS。
- 当前上限仍为7.5MiB驻留，存档仅易失，声音尚无单独量化验收；32MiB SD缓存、正式菜单/Flash切核尚未接入。用户已要求继续下一步。
- 接下来在独立生成/实现目录推进只读 SD ROM cache、全机安全时钟暂停和32MiB映射；保留当前可回退位流。禁止 raw/格式化/LBA0/未分配区写入。

以下较早时刻的“未上板/未可玩”和长任务状态均为历史记录，以本节为准。

## 2026-11-28：GBA 驻留集成进行中（13:15 更新）

后续 13:40：完整内存+截图锁存+CPU 同步 reset 版构建过关，setup/hold
+1.000/+0.056 ns，DRC 仅 59 条 DSP pipeline warnings，无异步 BRAM control
警告。已 JTAG 易失下载一次，但顶层主动拉低 PHY reset 使网口掉链；通过
`scripts/boot_existing_flash.tcl` 仅重读原 Flash，恢复 NES `6b098b73` 与 1Gbps。
现已把 `eth_rst_n` 改回与 NES/GB 一致常高，session 49183 重建中；
**不要用上次的 accepted_build.json 下旧位流**，源码散列会正确拒绝。
核心 Mario 仿真执行到 ROM 0x080007xx 且 7 帧 PASS，但画面全白、未可玩。
原创 demo 初版被 GCC 默认 build-id 段撑到 128MiB（已定位并用
--build-id=none + ROM 大小/首字断言修好）；不是 GBA CPU 异常，当前
`build/gba/demo_fixed` 仿真 session 73649。平台43checks及存储6组全PASS，
FAT/native/probe回归通过，GUI 原NES实机连接/列表/PAD/释放/刷新/断开通过。

- **仍未证实可玩，尚未 JTAG 下载 GBA**。板上最近 PING 是正式 GB/GBC `6b098b75`；不能沿用更早 NES 状态。新固件不会访问 SD 或板载 Flash，仅计划 JTAG 易失配置。
- 独立顶层 `rtl/gba/k9gba_top.sv` 已接核心、packed SDRAM、CDC bridge、以太网加载/读回、HDMI/APU、卡带 Flash 仿真、手柄。7.5 MiB 驻留 ROM + 256 KiB EWRAM + 128 KiB backup；未接 SD 分页、持久存档、全机 CE。
- **废弃 13:05 的旧 bitstream**：虽然 setup/hold +0.060/+0.053 ns，但初始化脚本误给子模块输出 `rdata_iwram/mem_dout` 加 INIT，综合丢失 IWRAM/EEPROM（8-5972）。已改为 wire，重建；不能烧该旧 bit。
- 新构建从冻结的 `build/gba/frozen` 读取，不再与仿真生成目录共用。综合 0 critical，20,291 LUT、62 RAMB36+2 RAMB18、24 DSP；硬检查 IWRAM=8 和 EEPROM=2 块 RAMB 均通过。帧缓冲按 128+32 行分 bank，真实 XPM 边界读回测试通过，降低地址取整浪费。实现尚在运行。
- `sim_gba_platform.ps1`：control 13、bridge 9、backup Flash 15、video 6 checks 全 PASS。`tests/test_gba_host.py` 8 项及 `tests/test_gui.py` 通过。核心仿真仍在启动；旧 1M-cycle 测试只停在 BIOS 初始化，未判通过；现允许 3M cycles 并要求真实 game PC 和渲染。
- GUI 增加实验固件识别、本地 GBA 加载、Q/E=L/R，GBA 时禁 SD 按钮，明确停止后重新开始而非暂停；未完成 GBA 板级联调或 GUI 点击验收。
- 用户 `build/homebrew/pokemon-emerald-cn.gba` 实为 ZIP，内含 32 MiB ROM，首版拒绝加载；原文件未改。`super-mario-advance-4.gba` 是有效 4 MiB 原始 GBA、FLASH1M，用于用户本地测试，不分发。
- 当前长任务：Vivado session 39374；核心仿真 session 55386。先等时序/bit，再仅 JTAG；跑 `tests/board_gba.py` 小块→全地址读回，然后 Mario 上传、画面与按键证据。勿格式化/raw/写 LBA0 或未分配区。

## 2026-11-28：GBA 可行性与首阶段存储原型

- **当前边界：尚无可玩的 GBA 固件**。没有 GBA bitstream、HDMI/APU/输入集成、板级时序或游戏兼容性通过结论；菜单和游戏中心不增加 `.gba` 启动入口。正式 NES/GB 构建与位流保持不变。完整分析、复现命令和 gate 见 `docs/GBA_FEASIBILITY.md`。
- **硬件纠正与方案**：M12L64322A 为 2M×32-bit，物理 8 MiB；DQM 接地不等于只有 2 MiB。采用独立 GBA 位流、packed SDRAM、byte/halfword 原子 RMW；SD 仅后备只读 ROM，不能替代实时 RAM/VRAM。4 MiB / 512-byte line cache 可覆盖 32 MiB ROM 地址，但不能保证所有游戏原速或全部卡带外设。先小 ROM 全驻留验证，再接 FAT 随机映射和 SD 分页。
- **核心资源 gate 已做**：固定 GBATang `a8f9d182053a8108a7859c35613794cae9b72319`，生成兼容副本，不改第三方 tracked 源码。Vivado 2019.1 / XC7A50T OOC synth / opt 为 16,321 / 16,166 LUT、9,744 FF、41 RAMB36、24 DSP；保留基础 CPU/PPU/APU/DMA/timer 等，不含平台壳。不是功能等价或时序证明，32 条内部 MMIO 三态转逻辑 critical warning 尚需重构与回归。`scripts/prep_gba_probe.py` / `scripts/build_gba_probe.tcl` 可复现，证据 `build/gba_probe/`，manifest 记录来源和生成文件散列。
- **已实施独立模块**：`rtl/gba/gba_masked_memory.sv` 原子 RMW / timeout 隔离；`gba_rom_cache.sv` 完整扇区接收、128 word 写 ACK 后发布 tag、失效/越界/短读/超时处理；`sdram_gba_packed.sv` 真实 8 MiB pin 后端、初始化/刷新/BL1 auto-precharge。这些尚未与 GBA 核、FAT 和板级顶层接通。全核 CE 必须同步冻结模拟时间并由常开响应 bridge 解除，不能简单反相 stall 门控所有消费者。
- **最终仿真**：`.\sim_gba_memory.ps1` 六组全 PASS；RMW 903 checks，cache 351 checks / 66 SD reads / 7,037 memory transactions；SDRAM 66.667 MHz CL2/CL3 各 28,583 checks、50 MHz CL2 26,294、85 MHz CL2 30,475，每组 809 次访问。独立行为 pin 模型不是原厂模型，未遍历 2M word，也不是板上 BIST。最终 SDRAM RTL SHA-256 `818d03ab8e4a200bdb3c4042d1360f154667cc718fc6beaafae7569cce9c23e9`。
- **最终存储资源检查**：`scripts/build_gba_memory_probe.tcl` synth → opt → DRC → DCP 全部完成。cache synth/opt 250/249 LUT、234 FF、1 RAMB36+1 RAMB18；RMW 95 LUT、106 FF；packed OOC 230 LUT、296 FF，正常 pin top 199/198 LUT、327 FF；均 0 DSP。data/T IOB 控制集引起的 AVAL-250 已修复且脚本禁止复发；pin probe 无板级 XDC，仍有 NSTD/UCIO 两个 DRC critical，不能生成位流。OOC 的 32 条外部 pin 三态诊断另行保留，不等于核心 MMIO 警告已解决。证据 `build/gba_memory_probe/summary.tsv` 等。
- **性能限制已量化**：66.667 MHz / CL2，忽略刷新/仲裁等的理想仿真中，packed 单字 ACK 10 clk、cache hit 消费者取数 13 clk、连续命中请求间隔 14 clk（约 19.05 MB/s）；收完 SD 扇区后写入/发布 tag 另需约 23.04 us。100% 命中也非单周期，需 L1/预取/高效 SDRAM 调度和真实访问 trace，不能宣称满速。计时证据 `build/gba_research/cache_timing/`。
- **只读板测**：`host/gba_probe.py` 只用 PING / SD_READ，不初始化卡、不切菜单、不启动/重启、不写 SD/Flash。最终 `/rom/KOUDAI.gbc` 48 次（24 随机+24重复）内容一致；PING 中位数 0.266 ms，512 B SD_READ 往返中位数 0.891 ms / p95 0.912 / max 0.947。包含网络/主机/固件，不是裸 SD 或 GBA 缺页时间。最终板卡 NES `6b098b73`、菜单、SDHC ready、6 游戏、无游戏运行、joy0、bad packets0；板卡 IP `169.254.75.57`，本机 `169.254.172.8`，UDP50100。本阶段没有 JTAG 编程、Flash 或 SD 写入。
- **软件回归**：新增 `tests/test_gba_probe.py` 8 项通过，覆盖最坏 32 MiB 映射、碎片/短链/环链和只读属性；`tests/test_fat32.py`、`tests/test_native.py`（7-Zip 独立读取）、`tests/test_gui.py` 离线与新 Python 编译通过。未重做 GUI 点击或原 NES/GB 全套实机验收。
- **下一实施 gate**：真实 SDRAM packed/RMW 约束和 BIST；核心 RAM/MMIO 功能回归及全机 CE；小 ROM 驻留的音画/输入；随后 FAT 映射/SD 仲裁/大 ROM 压力/存档持久化。须分别过关后才发布 GBA 菜单和 Flash 槽。用户 SD 包含重要数据及分区前数据，禁止用裸扇区当交换区，绝不可 raw/格式化或写 LBA0。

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
