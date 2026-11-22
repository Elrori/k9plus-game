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

## 正在排查：热重启（ICAPE2 IPROG）后设计不工作

- **现象**：`k9game.py reboot --slot gb` 跳到 0x400000 后，以太网无响应，HDMI 无信号，P17 LED 灭。热重启到 0 地址（用户的 FM 收音机固件）同样不响应，收不到它的 K9AD 广播。
- **已确认**：
  - JTAG 读到 BOOT_STATUS = IPROG、无 fallback、CRC 正常、DONE=1、EOS=1。
  - PC 网口不掉链，说明 PHY 没被复位。
  - JTAG 检测不到调试集线器（无论 ILA 挂在 RX 时钟还是 NES 时钟上）。
  - JTAG 启动时预留的启动请求，热重启后没有被消耗，说明我们的设计没有真正跑起来。
- **最新结论（2026-11-22，交接时）**：
  - IPROG 能执行（BOOT_STATUS：IPROG=1、无回退、CRC 正常），但**总是加载 Flash 0 地址**，也就是用户的收音机固件。用户观察到的 LED 图案（P17、V20 灭，V22、U21 亮）与收音机一致。
  - 已排除的原因：
    1. ICAP 位置：xdc 已加 `LOC ICAP_X0Y0`，在 X0Y0 和 X0Y1 都失败；
    2. 只发 UG470 标准序列，或多加 NOOP（`tests/icap_trials.py`）；
    3. 把镜像文件头里写入的 WBSTAR 改成 0x400000（`build/k9nes_slot4m.bin`）；
    4. WBSTAR 设成 0x100000 或 0x040000，检验是否左移后截断。
  - 关键实验：WBSTAR=0xC00000（空白区）时也**不触发回退**，照样加载 0 地址。说明配置逻辑实际使用的地址是 0，ICAP 写入的 WBSTAR 没被采用。
  - 用 ICAP 写入 WBSTAR 后，JTAG 读回是 0。不过镜像文件头本身也会把 WBSTAR 写成 0，所以这个读回不一定可信。
  - 下一步建议：
    - 检查 `k9_iprog` 在仿真里的 I/CSIB 波形（unisim ICAPE2 模型）；
    - 试一下「CSIB 每个字之间拉高一拍」的写法；
    - 试 ICAP_WIDTH X8 加逐字节写入；
    - 用 JTAG 读 REGISTER.COR1 / CTL0 / WBSTAR 的时序：写入之后、IPROG 之前读；
    - 查阅 XAPP1247、UG470 第 7 章。
    - 也可以绕开 MultiBoot：把 NES 和 GB 两个核心做进同一个位流（资源够：NES 用了 37% LUT），在菜单里切换。这是可靠的后备方案。
- **板子当前状态**：
  - 最近一次 REBOOT 后板上运行的是收音机固件，需要 `.\program.ps1` 用 JTAG 重新下载 NES。
  - Flash 0x400000 目前是 `k9nes_slot4m.bin`（文件头改过的 NES 镜像）。
  - SD 游戏库里可能还留着一个启动请求（game 3，LBA 为库起始扇区+1），NES 启动时会自动加载这个游戏并清除请求。
- **相关文件**：`rtl/spi_flash.sv` 中的 `k9_iprog`、`build/jtag_status.tcl`、`build/ila.tcl`。
- Flash 布局：0 = 用户的 FM 收音机固件（尚未替换），0x400000 = GB 核心槽（目前放的是诊断位流）。

## GB/GBC 核心移植（代码已写，尚未综合）

- 源码：`third_party/gameboy`（MiSTer Gameboy_MiSTer）。自写部分在 `rtl/gb/`：
  - `gb_rams.sv`：Altera RAM 的替代模块；
  - `sdram_gb.sv`：ROM 每字打包 4 字节，最大 4 MB；卡带 RAM 每字节占一个字；
  - `gb_video.sv`：由 `scripts/gen_gb_video.py` 从 nes_video 派生，5 倍放大到 800×720；
  - `k9gb_top.sv`。
- 启动 ROM：`scripts/gen_gb_boot.py` 生成 `rtl/gb/cgb_boot.hex`（源自 SameBoy，MIT 许可）。
- 构建：`.\build.ps1 -Core gb`，输出到 `build/gb/k9gb.bin`。尚未运行过，预计会有缺失模块或端口不匹配，需要逐个修。
- 游戏库条目类型：1 = NES，2 = GB，3 = GBC。主机工具已支持 .gb/.gbc。

## 下一步计划

1. 解决 IPROG 问题。
2. 构建并调通 GB 核心，写入 0x400000，测试 NES↔GB 自动切换。
3. 经用户同意后，把 NES 核心固化到 Flash 0 地址（会替换收音机）。
4. 设置持久化。
5. 待查：blargg mmc3_test_2 通过后黑屏的问题。

## 约定

- 用户希望节省 token：少输出中间过程，只汇报结论；关键节点更新本文件并 git 提交。
- 不修改 third_party 的源码；板级改动都放在 `rtl/`。
- Vivado 2019.1 位于 `D:\XILINX`。xsim 编译 NESTang 时需要加 `--relax`。
