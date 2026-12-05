# K9+ 实现 N64 的可行性研究

研究日期：2026-12-05。对象为本工程的 Colorlight K9+、XC7A50T-1FGG484、XI050CD 底板。

**结论：原板不能直接移植现有完整 N64 核心；不建议把“原速、支持扩展内存、广泛兼容”列为当前硬件的正式开发目标。若接受只支持 4 MiB 主内存模式、部分游戏及较大改造量，可以做资源探针，但目前没有在本板上运行 N64 的证据。** 最明确的障碍是外部内存容量及访问架构；逻辑是否能装下，需要对较小的 MIRLO64 核心做实际 Vivado 综合，不能仅凭 MiSTer 的规模判死刑。

本次完成了本地约束、RTL、现有实现报告和两个上游核心的源码研究；没有进行 N64 综合、布局布线或板测。工程变更仅为本文；上游资料快照及 URL/SHA-256 记录存于 `build/n64_research_20261205/`，未修改游戏 RTL 或烧录硬件。

**本板的实际条件**

| 项目 | 已核实条件 | 对 N64 的意义 |
|---|---|---|
| FPGA | XC7A50T-1FGG484；32,600 LUT6、65,200 FF、75 BRAM36、120 DSP48E1 | 必须重新预算独立 N64 镜像，不能按 GBA/SNES 的剩余资源计算 |
| BRAM | 2,764,800 bit 物理容量含 parity；常规 32-bit 数据组织约 300 KiB | 可做缓存、纹理/行缓冲，不能补齐数 MiB 外存缺口 |
| SDRAM | M12L64322A，2M × 32-bit，实际 8 MiB | 不是 64 MiB；完整字打包才能使用全部容量 |
| SDRAM 控制 | DQM 固定，不能直接按 byte lane 屏蔽写入 | CPU、DMA、RDP 的部分写须原子 RMW 或写合并缓存 |
| 现有 packed 控制器 | GBA 路径默认 66.667 MHz，单请求、BL1、自动预充电 | 不能直接当作适合 N64 多主设备的高吞吐控制器 |
| 外围基础 | HDMI、FAT/SD、SPI 网关、独立位流切换已有实现 | 可复用传输及管理基础，但视频扫描和模拟摇杆协议仍需适配 |

本地依据：`constraints/k9nes.xdc`，`rtl/gba/sdram_gba_packed.sv`，`rtl/gba/gba_masked_memory.sv`，`rtl/k9_clocks.sv`，`firmware/esp32_pad/main/k9_pad.h`，`build/releases/snes_audiofix_20261205/utilization_route.rpt`。最后一份 routed 报告明确给出器件总资源；其中 SNES 已使用 75/75 BRAM，但这并不意味着独立 N64 镜像没有 BRAM。

**两条现有核心路线**

| 核心与锁定版本 | 核查结果 | 本板适用性 |
|---|---|---|
| `MiSTer-devel/N64_MiSTer`，`5725381706e0710c1eb6d38b46f6675fc05a12ce` | `DDR3Mux.vhd` 用 DDR3 保存 RDRAM 等内容；`SDRamMux.vhd` 另存隐藏位、存档、ROM，N64 ROM 从 16 MiB 偏移开始 | 8 MiB 单颗 SDRAM 无法照搬；移植要重写内存层，不是换顶层和引脚即可 |
| `tortugaveloz/MIRLO64`，`01e46792caa3118543f76451ba316f92f8ba162f` | 面向 Analogue Pocket；`projects/fits.json` 记录 2026-11-28 的 18,237 ALM、最差余量 +0.085 ns | 更值得做 XC7A50T 资源探针，但该记录是上游 Quartus 结果，不是本板资源或时序证明 |

MIRLO64 当前平台使用 64 MiB SDRAM 与 32 MiB PSRAM。它的硬件之外还包含 `n64rt.sys` 运行时，因此移植范围包括运行时的地址布局、启动、文件服务与外设接口。上游的游戏兼容性声明不作为 K9+ 的验收结果。

ALM、ALUT、Xilinx LUT6、不同厂商 DSP 和 RAM 块均不能直接按数量一比一互换，也没有足够依据套一个固定换算倍率。上游 `sim/area_study.md` 的分模块历史统计只能说明值得进一步综合，不能加总后当成当前版本的 XC7A50T 完整占用。也不能用市场标称的“50K/49K 逻辑单元”直接比较。

**外存容量是最明确的门槛**

按现有核心保存每个 16-bit RDRAM 字的两个图形隐藏位，附加容量是主内存的 1/8。MIRLO64 的 `layout.h` 明确分配 8 MiB RDRAM 和 1 MiB hidden plane。由此得到以下基础预算：

| 模式 | 游戏主内存 | 图形隐藏位 | 小计 | 8 MiB 板载外存余量 |
|---|---:|---:|---:|---:|
| 标准 4 MiB 模式，假设连隐藏位地址范围也相应裁剪 | 4 MiB | 0.5 MiB | 4.5 MiB | 3.5 MiB |
| 8 MiB 扩展内存模式 | 8 MiB | 1 MiB | 9 MiB | 缺 1 MiB |

这还没有计 ROM 缓存、运行时、存档和额外输出缓冲。4 MiB 行是**拟议裁剪后的预算**，不是上游仅关闭 Expansion Pak 菜单项便能自动获得的资源节省。完整模式连基础数据都放不下，片上 BRAM 也补不上该缺口。必须增加外部存储，或提出并验证全新的存储表示；不能靠修改地址参数解决。

游戏自身的帧缓冲、Z buffer、纹理通常就在模拟 RDRAM 内，预算时不能重复计算；只有移植实现另加的 HDMI 缓冲、缓存、隐藏位及其他副本才额外计入。

ROM 可以研究 SD 缓存，但实时可写主内存和图形数据不应照搬只读 ROM 分页。现有 GBA 的缺页方案会冻结模拟时间，本地 `docs/GBA_AUDIO_DIAGNOSIS_20261204.md` 已记录暂停与音频速率问题。若 N64 用剩余几 MiB 缓存覆盖更大 ROM，必须测实际 DMA/CPU 访问分布和缺页停顿；“地址覆盖全部 ROM”不等于原速可玩。MIRLO64 现有布局让 ROM 分布在 PSRAM/SDRAM 中，不能直接继承为本板的 SD 分页实现。

**带宽、时序和接口改造**

现有 GBA packed 外存路径在历史理想模型中，连续命中请求间隔 14 个 66.667 MHz 周期，约 19.05 MB/s，见 `docs/GBA_FEASIBILITY.md`。这是当时的整条访问路径模型，不是 SDRAM 芯片最大带宽，也不是当前 N64 的实测性能。相同 32-bit 总线在 66.667 MHz 的纯数据理论峰值约 266.7 MB/s，开关行、刷新、读写转向与仲裁都会降低有效带宽。

因此不能仅凭物理峰值判断成功，也不能将单字控制器的性能当作板卡的绝对上限。需要 burst、保留已打开行、多 bank 调度、读写队列、部分写合并、原子性和 CPU/RSP/RDP/VI/AI 公平仲裁。VI 扫描与音频 DMA 的服务截止时间尤其需要验证。

MIRLO64 的 PLL 源码使用 93.75 MHz CPU、62.5 MHz 系统及 125 MHz 时钟域。把这些时钟生出来与让移植后的设计通过时序是两回事；Xilinx RAM 的读写同址行为、DSP 映射、复位、跨时钟与 SDRAM 相位都需要验证。不能把“CPU 频率高于 GBA”当作完整难度描述。

原板 DQM 固定，需要对部分写实施缓存合并或原子读改写，避免多个 master 丢更新。现有 GBA 的单 master 适配只能作参考。HDMI 物理输出可以复用，但 N64 扫描、滤波及行缓存需要新设计；现有 ESP 手柄会把摇杆转换为方向按键，N64 的模拟 X/Y、Z 与四个 C 键也要贯穿 BLE/网页、SPI 协议和核心接口。

**可执行的下一阶段与停止条件**

1. 仅选 MIRLO64 固定版本做独立 Vivado 探针。先保留 CPU/FPU、RSP、RDP、VI/AI、缓存及所需寄存器，替换必要的 Intel 原语和内存包装，去掉 Pocket 专属外围。确保逻辑没有被未连接输出优化删除，不允许用黑盒隐藏资源。输出分层 LUT/FF/BRAM/DSP 报告。
2. 拟定 4 MiB 模式的完整外存表，纳入隐藏位、运行时、存档、ROM cache 和索引。先确定每一字节放在哪里，再决定缓存大小。若预算或资源无法满足，应停止板级移植。
3. 验证新的存储控制器：混合读写、部分写、刷新、多 master 一致性、VI/AI 最长等待时间；板上 BIST 后再跑来自核心的真实访问负载。若不能满足服务期限，不能用长期暂停整机掩盖问题。
4. 资源通过后，做最小板级时序收敛，再依次跑 CPU 测试、RSP/RDP 测试、原创演示和合法持有的 4 MiB 模式游戏。画面、音频、输入、实际运行速度分别验收。最后才考虑菜单、存档和发布。

该路线是有条件的研究建议，不是移植成功预测。若目标明确要求 8 MiB 扩展内存及广泛游戏兼容，优先选择已有 N64 核心验证的平台。自研换板时，应依据所选核心配置足够的外存和逻辑余量；本次没有得到支持某个 Artix-7 型号“保证够用”的 Xilinx 实现数据。也不能假定换焊更大 SDRAM 就可扩容：现板只连接 A[10:0]、BA[1:0]，新器件的地址、封装、电源、走线及时序都须重新核对。

**证据与复核方式**

- 本地硬件与构建依据见前文的约束、RTL、routed report；现有游戏状态以 `HANDOFF.md` 为准，README 的三核说明尚未覆盖后续 SNES 发布。
- MiSTer 原始资料：上述固定版本的 `README.md`、`rtl/DDR3Mux.vhd`、`rtl/SDRamMux.vhd`、`N64.sv`。
- MIRLO64 原始资料：上述固定版本的 `projects/fits.json`、`projects/mirlo.qsf`、`sim/area_study.md`、`lang/mips/include/layout.h`、`docs/mips.md`、`CONTRIBUTING.md`、`target/pocket/mf_pllbase/mf_pllbase_0002.v`、`rtl/soc/sdr_{arb,ctrl,phy}.sv`。
- 所下载文件的不可变 URL、文件长度与 SHA-256 在 `build/n64_research_20261205/sources.json`。清单中一次大小写/文件名猜测导致的 404 保留为失败记录，没有用该缺失文件作为证据。
- 本次没有 N64 综合或板测结果；结论区分了确定的现有架构容量不足、尚未确定的 Xilinx 逻辑资源，以及需实测的带宽与兼容性。
