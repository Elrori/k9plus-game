# 交接单（HANDOFF）

最后更新：2026-11-22。新接手的人先读本文件，再读 README.md 和 docs/PROTOCOL.md。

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
- Flash 0 地址是用户的 FM 收音机固件。0x400000 是 GB 槽，当前放诊断用 NES 镜像。本轮板上编程走 JTAG，Flash 和 SD 仅执行读操作。
- 配置协议见 [UG470 第 7 章](https://docs.amd.com/v/u/en-US/ug470_7Series_Config) 和 [XAPP1247](https://docs.amd.com/v/u/en-US/xapp1247-multiboot-spi)。

## GB/GBC 核心移植

- 源码：`third_party/gameboy`（MiSTer Gameboy_MiSTer）。自写部分在 `rtl/gb/`：
  - `gb_rams.sv`：Altera RAM 的替代模块；
  - `sdram_gb.sv`：ROM 每字打包 4 字节，最大 4 MB；卡带 RAM 每字节占一个字；
  - `gb_video.sv`：由 `scripts/gen_gb_video.py` 从 nes_video 派生，5 倍放大到 800×720；
  - `k9gb_top.sv`。
- 启动 ROM：`scripts/gen_gb_boot.py` 生成 `rtl/gb/cgb_boot.hex`（源自 SameBoy，MIT 许可）。
- `.\build.ps1 -Core gb` 会生成启动 ROM 并准备 Vivado 兼容源码副本。Vivado 2019.1 完整综合在存储器映射后触发 `EXCEPTION_ACCESS_VIOLATION`。保留层次、限制线程和禁用 DSP/SRL 映射的重试均在 `librdi_synth.dll+0x8a8eb0` 崩溃。目前无 `build/gb/k9gb.bin`。
- 游戏库条目类型：1 = NES，2 = GB，3 = GBC。主机工具已支持 .gb/.gbc。

## 下一步计划

1. IPROG 已修复并通过完整 NES 位流板测。
2. 构建并调通 GB 核心，写入 0x400000，测试从 NES 启动 GB。
3. 经用户同意后，把 NES 核心固化到 Flash 0 地址（会替换收音机），再验证 GB 返回 NES。
4. 设置持久化。
5. 排查 blargg mmc3_test_2 通过后黑屏的问题。

## 约定

- 用户希望节省 token：少输出中间过程，只汇报结论；关键节点更新本文件并 git 提交。
- 不修改 third_party 的源码；板级改动都放在 `rtl/`。
- Vivado 2019.1 位于 `D:\XILINX`。xsim 编译 NESTang 时需要加 `--relax`。
