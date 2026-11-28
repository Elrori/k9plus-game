# K9+ GBA 可行性研究与实施门槛

日期：2026-11-28。驻留实验版已实机可玩，32MiB只读SD分页已通过板级数据验收。
现有NES/GB/GBC正式位流与Flash槽未改；SD仅通过普通FAT新增隔离测试ROM，
旧文件内容保留，未格式化、未写LBA0或使用分区前空隙。

### 最新：SD缓存实机验收（2026-11-28 15:01）

- 独立固件`6b0a0002`，bit SHA256 `3dd83ca5cbdda1cdff5319f653d52bd7a4ba00fc81374ceb636828ea7ad44413`；
  setup/hold +1.298/+0.033ns，21090 LUT、64.5 BRAM tiles、24 DSP，0 errors/critical。
  manifest校验通过；IWRAM8/EEPROM2 RAMB硬检查仍通过。未写板载Flash。
- 4MiB direct-mapped cache、8192×512B，数据在SDRAM`0..0x3fffff`；每ROM扇区
  一个32bit真实LBA，映射表在`0x700000`，最大256KiB覆盖32MiB。EWRAM256KiB
  位于`0x780000`，backup128KiB位于`0x7c0000`，均不换出到SD。
- Host只读解析FAT、验证GBA头/尺寸、完整读取文件并计算散列，上传并全读回映射表，
  同时限制合法FAT数据区范围。运行时FPGA自主CMD17，完整收完512B且128word写ACK
  后才发布tag。LBA0、映射越界/非法映射被拒绝，硬件SD写请求恒0，无raw交换区。
- cache miss同步暂停CPU、GPU、DMA、APU和timer的两个核心时钟；SDRAM刷新、bridge、
  SD、网络和HDMI扫描常开。先恢复时钟再交付CPU响应；停止后独立排空物理事务。
- 原创32MiB诊断ROM复制测试代码到IWRAM，以8191奇数步长遍历所有ROM扇区；
  前4KiB为代码/头，其余65528扇区分别校验偏移0/256/508的word，共196584次
  比较零错，含`0x09fffffc`，65529次miss，约33.735秒。**这是全地址范围采样，
  不是32MiB逐字节全读**。16次检测到paused后停止/重启全部通过，无fault。
  证据`build/gba/board_cache/{result.json,pass.png}`与`board_cache.log`。
- Mario4MiB、中文Emerald32MiB从SD启动，后者已见开场、中文对话、新游戏选择与
  介绍剧情，尚未完成全流程兼容性/可控制地图验证。Mario30秒采样PPU58.8667帧/秒、
  miss14.3667/s；该PPU速率不证明CPU原速、音频连续或全场景性能。
- 真实Tk/worker/UDP连接、只读SD列表、加载Mario、Q/E=L/R、失焦释放、停止/重新开始/
  复位循环通过。NES固件下`.gba`目录导入、逐字节验证、GUI列表、隔离文件删除通过；
  保护176352个原有文件数据扇区，MBR与原文件清单不变。鼠标操作/外观因Windows
  锁屏未能完成，不把程序级验收写作点击验收。桌面已留打开但未连接的游戏中心。
- 平台66checks、host12项、GBA文件管理6项、probe8项、GUI离线通过；旧NES/GB
  FAT/native/缺目录/空目录/512上限/坏链等系统仿真全PASS。未重做NES/GB全量实现。

复现（会停止当前游戏；准备脚本只新增测试文件，拒绝同名不同内容）：

```powershell
python scripts/build_gba_cache_demo.py
# 先用 scripts/boot_existing_flash.tcl 进入原NES固件
python tests/board_gba_prepare_sd.py build/gba/cache_demo/cache32.gba --name "K9 Cache32 Diagnostic.gba"
# 经 scripts/program_gba_jtag.tcl 只做易失下载
python tests/board_gba_cache.py
python tests/board_gba_gui.py
python tests/test_gba_manager.py
```

SD保留三个普通测试文件：`K9 GBA Test Mario.gba`、`K9 GBA Test Emerald.gba`、
`K9 Cache32 Diagnostic.gba`。逐扇区写前journal和验证记录在`build/gba/sd_prepare/`；
管理验收临时文件已删除，journal在`build/gba/manager_test.before.bin`。
游戏运行仍不写SD。不能凭这些结果宣布持久存档、RTC、声音、特殊卡带/联机、
全部商业游戏或原速兼容完成。下一阶段优先实现带备份/校验的持久存档，再接正式菜单。

### 最新实机结论（2026-11-28 13:57）

用户已现场确认 HDMI 输出正常、实际能玩。独立 GBA `6b0a0001` 的
4 MiB Mario 上传/全读回、菜单、地图、关卡切换通过；原创 demo 方向移动与十键
像素验证通过。7.5MiB全地址SDRAM写读通过。最终bit setup/hold +1.340/+0.017ns，
IWRAM/EEPROM完整保留，bit及封存记录备份在 `build/gba_resident_20261128/`。
声音、原速性能、持久存档、大ROM和全外设兼容性不能由该结论推导。
下面较早进度仅作历史排错记录，当前状态以本节与 HANDOFF 顶部为准。

### 驻留集成进度（2026-11-28 13:26）

已加入独立实验顶层、packed SDRAM 共享桥、网络上传与全读回、HDMI/APU、
卡带 Flash 命令仿真、统一 GUI 本地加载与 L/R。尚未证实真实游戏可玩。
7.5 MiB ROM 驻留，不访问 SD 或板载 Flash；存档仅在易失 SDRAM。
上游生成副本用开源 Cult-of-GBA BIOS，跳过启动动画但保留初始化/SWI。
生成与实现目录为 `build/gba/frozen`，构建中禁止重生成此目录。

已修综合误删 IWRAM/EEPROM 的多驱动初始化，脚本硬检查两者分别 8/2 块
RAMB；帧缓冲按行分 bank，整体 62 RAMB36+2 RAMB18、约 20.3k LUT。
13:05 旧 bit 虽时序过关但缺内存，禁止使用。13:22 完整内存版 setup
-0.281 ns，脚本按预期阻止生成 bit；截图地址增加目标域锁存后正在重建。
CPU Thumb 标志同步复位替代异步复位，消除其直接驱动 BRAM 控制的风险。

`sim_gba_platform.ps1` control/bridge/backup/video 共 43 checks 通过；
核心仿真执行用户本地 4 MiB ROM，约 1.2M 周期离开 BIOS，7 帧、268800
已知像素、406921 外存访问。该结果只是执行/出帧，不是标题/游戏场景验证；
仿真外存是理想响应，不代表真实 SDRAM 性能。`tests/gba_input_demo.S`
是独立原创输入测试 ROM，验证方向移动与 10 个按钮，可公开复现。

复现次序：

```powershell
python scripts/prep_gba_src.py --output build/gba/frozen
vivado -mode batch -source scripts/build_gba.tcl -log build/gba/vivado.log
python scripts/gba_build_manifest.py
vivado -mode batch -source scripts/program_gba_jtag.tcl
python tests/board_gba.py --size 0x10000
python tests/board_gba.py
python scripts/build_gba_demo.py
python tests/board_gba_input.py
python host/gba.py load build/homebrew/super-mario-advance-4.gba
```

仅在构建/散列 gate 全通过后才允许 JTAG，绝不由这些脚本写 Flash。
用户 `pokemon-emerald-cn.gba` 实际为 ZIP，解压后 32 MiB，不能按压缩后大小
使用驻留模式；原文件未修改。完整游戏需后续 SD 分页/全机 CE/兼容性测试。

## 结论与推荐路线

8 MiB SDRAM 并没有直接否定 GBA；DQM 接地也不等于物理内存只剩 2 MiB。
但 SD 只能用作只读 ROM 的后备存储，不能把实时工作 RAM/VRAM 换到 SD。
通过 cache 可以解决 32 MiB ROM **可寻址和数据正确性**问题，不能保证所有
游戏在任意卡上稳定原速、无音频卡顿。核心资源、全机暂停语义、HDMI/APU
以及真实负载 cache miss 必须分别验证。

因此“完整功能”须拆开：32 MiB ROM 的地址覆盖可以由缓存解决；CPU/PPU/
APU/DMA/计时器正确性、存档持久化、RTC、特殊卡带传感器和联机功能不能
由缓存自动补齐。目标应是逐步达到常规 GBA 游戏可玩，而非承诺全游戏/
全外设兼容。首阶段研究结论支持继续移植，不是立即烧录试跑的许可证明。

实施按以下 gate 顺序推进，不以仿真模块冒充成品：

1. 锁定上游并对完整基础 GBA 核做 XC7A50T 独立综合，确认 LUT/BRAM。
2. 验证 packed 32-bit memory、byte/halfword read-modify-write 和 ROM cache。
3. 先跑可完整驻留 SDRAM 的小 ROM，验证 CPU/PPU/APU/DMA/计时器与输入。
4. 接 FAT 随机扇区映射和 SD 仲裁，再做 16/32 MiB ROM cache 压力测试。
5. 音画、输入、存档和掉电恢复测试通过后，才增加正式菜单/GUI 的 GBA 项，
   最后再考虑独立 Flash 槽；不能在核心未就绪时把 `.gba` 显示为可启动。

## 本地硬件与资源证据

板卡为 Colorlight K9+，XC7A50T-1FGG484。现有 Vivado routed reports 的器件
可用资源为 32,600 LUT6、65,200 FF、75 RAMB36 和 120 DSP。75 RAMB36 总物理
容量 2,764,800 bit（含 parity）；普通 byte/32-bit 数据模式有效约 300 KiB。

M12L64322A 是 2M x 32 bit = 8 MiB；地址由 BA[1:0]、row[10:0]、column[7:0]
组成。CS#/CKE/DQM 固定，其中 DQM 接地意味着不能原生遮蔽 byte lane。
NES 为简化写操作采用每 byte 复制为整个 word，才成为 2 MiB 逻辑空间。
GB 的只读 ROM 已四字节打包并有一字 cache；其 4 MiB 限制是现有布局限制。

| 当前镜像 | LUT6 | RAMB36 等效 | DSP | setup / hold WNS |
|---|---:|---:|---:|---:|
| NES | 20,702 | 26 | 0 | +0.462 / +0.022 ns |
| GB/GBC | 20,500 | 43.5 | 2 | +1.546 / +0.029 ns |

证据：`build/{utilization_route,timing_route,utilization_route_hier}.rpt`，
`build/gb/` 同名文件；`rtl/sdram_k9.sv`、`rtl/gb/sdram_gb.sv`、
`constraints/k9nes.xdc`。GBA 使用独立位流，不与 NES / GB 核并排常驻。

现有 `k9_system` 自身约 10,736 LUT（GB 版本 10,775），即器件约三分之一；
不能默认完整 FAT/菜单/调试 FSM 和 GBA 核能同时放下。若预算不足，应采用
较小 shell/loader，或先由上位机配置，不能从现有镜像“剩余资源”推断 GBA。

## 上游比较（锁定研究版本）

| 核心 | 研究版本 | 评估要点 |
|---|---|---|
| GBATang | `a8f9d182053a8108a7859c35613794cae9b72319` | Verilog/SV，传统 CPU/存储设计，Gowin 平台需移植；不是所有存储等待都会冻结 GPU/计时器/APU |
| GBA_MiSTer | `93790a023395bbd90e5eaf4dfb2cb5910afd55f5` | 更成熟，平台依赖、CPU/显存及 save-state/rewind 等必须核对；上游原版假设更大 SDRAM/DDR |

上游原始资料（以下是研究入口，不引入/分发商业 BIOS 或游戏）：

- https://github.com/nand2mario/gbatang/tree/a8f9d182053a8108a7859c35613794cae9b72319
- https://github.com/MiSTer-devel/GBA_MiSTer/tree/93790a023395bbd90e5eaf4dfb2cb5910afd55f5
- https://nand2mario.github.io/posts/2024/gbatang_part_2/

GBATang README 自述 top 100 中的 90 款游戏通过；MiSTer 自述约 1600 游戏进入游戏，
但也列出联机/e-Reader/Game Boy Player 等未实现功能。不能把某上游兼容性
直接继承为本板“完整 GBA”。BIOS 兼容性与授权也须单列。
第三方源码不改；任何兼容生成副本只放 `build/`，并保留来源和许可证。

### 实际 XC7A50T 综合结果

Vivado 2019.1 已完成 GBATang 基础核 out-of-context 综合：

| 项目 | 已使用 | 器件总量 |
|---|---:|---:|
| LUT6（synth / opt） | 16,321 / 16,166 | 32,600 |
| FF | 9,744 | 65,200 |
| RAMB36 | 41 | 75 |
| DSP | 24 | 120 |

保留 CPU/Thumb、PPU 基础模式、DMA、APU、timer、joypad、BIOS/IWRAM/
VRAM/palette/OAM/EEPROM；不带 Tang PLL/SDRAM/软核菜单/HDMI/SD/网络。
按上游关闭 2x 分辨率、混帧与色彩增强。Gowin RAM 改为等容量 XPM/
推断 RAM，移除 VRAM 全数组仿真 reset。原第三方目录未改。
正式可重复入口为 `scripts/prep_gba_probe.py` 和
`scripts/build_gba_probe.tcl`。2026-11-28 已完成 synth → opt → DRC → DCP，
报告在 `build/gba_probe/{utilization_synth,utilization_opt,drc_opt}.rpt`；
`manifest.json` 记录 101 个上游输入和 39 个生成文件的 SHA-256，
`critical_warnings.txt` 保留全部 32 条综合 critical warning。

这是**资源可行性探针**，不是可烧录固件：没有布局布线或带约束的时序
通过结论，32 条 `Synth 8-5799` 内部三态转逻辑 critical warning 尚需
明确总线 mux 重构/功能回归；其他未驱动/仿真构造警告也需按功能逐项核对。
完整流程无 error，opt 后 DRC 的 83 项均为 warning，包含 DSP 流水线、
RAM 异步控制与尚未设置的板级属性；不能据此宣称板级时序已经通过。
资源估计说明值得继续，不能证明所有逻辑保真或板级集成后仍能收敛。

以基础核 + 现有 GB 版 system + 以太网简单相加约 27,930 LUT，余 4,670
给存储、SD、视频等，只能作为预算参考，集成后会重新优化。BRAM 加上
system 9.5、以太网 2.5、cache 1.5 后只剩约 20.5；双帧缓冲或照搬
现有大 BRAM framebuffer 很紧张，建议 SDRAM framebuffer + 双行缓存，
或评估较小 shell，不预先保证照搬全部菜单调试功能。

## 存储层次

```text
GBA CPU / DMA / PPU / APU / timers -- synchronized emulated CE
             |
     BRAM: IWRAM, PPU多端口RAM, 小型L1/行缓存（按实测预算调整）
             |
     SDRAM: packed EWRAM + save RAM + framebuffer + ROM cache
             |                            |
       masked RMW bridge             512-byte ROM cache line
                                          | logical ROM sector
                                   FAT cluster/extent map
                                          | physical card LBA
                                    SD arbiter / CMD17
```

GBA 主要工作 RAM 为 EWRAM 256 KiB、IWRAM 32 KiB、VRAM 96 KiB、
palette 1 KiB、OAM 1 KiB；另有 BIOS 和卡带存档硬件。具体 BRAM/SDRAM
分配取决于所选核心的端口需求，不能只按这些字节相加来推断 BRAM 足够。

首版实验 ROM cache 为 4 MiB direct-mapped、512-byte line，剩余 SDRAM
留给 EWRAM、存档、帧缓冲和映射表。并不强求最终使用 direct-mapped：
若 trace 显示冲突严重，应比较 2-way/页大小/预取，不能只看命中率平均值。

### DQM 与一致性

ROM cache line fill 天然是整 32-bit 写，可用满物理容量。可变内存的 byte/
halfword 写采用 read-modify-write 或 dirty-byte write-back cache。
RMW 必须对 CPU/DMA/调试 master 原子，禁止另一个 master 绕过仲裁修改同字。
上游 ARM 的不对齐旋转、符号扩展、VRAM 特殊 byte 写语义仍在总线/核心层
实现，不由通用整字适配器擅自处理。写错误不意味着已经提交的写可以回滚。

### FAT 随机映射

现有 loader 是顺序簇链读，不是按缺页随机寻址。启动时生成 cluster base LBA
表或 extent map，miss 时将逻辑文件 sector 转为物理 LBA。32 MiB /512-byte
cluster 最坏有 65,536 个映射，4-byte/LBA 表为 256 KiB，应放 SDRAM，不硬塞
BRAM；常见 16 KiB cluster 只需 8 KiB。`host/gba_probe.py` 提供只读软件
参考与碎片/断链/环链测试，但还没有 FPGA 随机映射模块。

游戏运行时必须锁定 ROM 文件与其 FAT 映射；管理端先暂停/卸载再修改文件。
不能让删除/替换与正在使用的页缓存并发。禁止用未分配扇区、MBR 前空隙
或覆盖 LBA0 作为交换区；用户 SD 原有数据必须保留。

### 为什么 SD cache 不保证原速

现有 `sd_spi` 为单块 CMD17，SCK 为主时钟一半：NES 约 10.742 MHz，GB
约 16.667 MHz。仅 512-byte 数据位最低分别 381/246 us；4 KiB 最低约
3.05/1.97 ms，均未含命令、token、FSM 或 FAT。卡自身还可能有长尾延迟。

ROM miss 必须暂停全部**模拟时间**，保持 CPU/PPU/APU/DMA/timer 相对进度。
GBATang 单独延长 CPU 的 memory-ready 等待不满足此条件。需要确认 3:1
GPU/CPU 相位和跨域握手；不能随意组合逻辑门控时钟。HDMI serializer、
SD、以太网、SDRAM refresh 和实体音频输出仍需运行。外层音频欠载应静音/
保留最后采样并记录计数；内部时序正确仍可能在现实时间卡顿。

缓存的 `stall` 不能直接反相同时门控请求源和响应消费者，否则响应阶段
依然 stall 会死锁。必须由常开 bridge 接收并锁存响应，再在安全相位释放
整个模拟系统 CE；目前资源探针没有实施这一全核 CE 改造。

### 命中路径也需要性能优化

当前实现优先验证正确性，不是已完成的实时存储系统。默认
66,666,667 Hz / CL2 下，独立 FSM 计时仿真得到以下理想下界：

| 路径 | 周期 / 时间 | 说明 |
|---|---:|---|
| packed SDRAM 单字请求到上游采到 ACK | 10 clk / 150 ns | 连续请求最小间隔 10 clk，约 26.667 MB/s |
| ROM cache 命中到消费者采到结果 | 13 clk / 195 ns | 响应在第 12 clk 后可见 |
| ROM cache 连续命中请求最小接受间隔 | 14 clk / 210 ns | 约 19.048 MB/s，不是单周期 cache |
| 已收完 SD 扇区到最后写 ACK / tag 发布 | 1,536 clk / 23.04 us | 512 B / 128 word，写请求间隔 12 clk |
| 已收完 SD 扇区到请求 word 响应可见 | 1,547 clk / 23.205 us | 不含先前的 SD 读时间 |

这些结果来自 `build/gba_research/cache_timing/{tb_gba_cache_timing.sv,xsim.log}`，
计时测试故意关闭 refresh，只测 FSM 最小路径；不包含仲裁、RMW、CDC、
全核 CE bridge 或真实 SDRAM 电气裕量，不能作为持续带宽或板测成绩。
默认 TRCD=2 / TRP=2 / TRAS=4 / TRC=5 / POST_CYCLES=7；
TRAS 向上取整为 4，不能把 45 ns 在该频率下近似为 3 个周期。

因此即使 ROM cache 100% 命中，也不能据此保证原速。后续需评估 BRAM L1、
顺序 word / burst 预取、更高效的 SDRAM burst / open-row 与优先仲裁，
并在小 ROM 全驻留跑通后用真实 GBA 访问 trace 测量等待占比和音画表现，
再决定 cache 组织和最终时钟，不能只凭平均命中率做结论。

## 第一阶段实现和验证状态

- `rtl/gba/gba_masked_memory.sv`：单 outstanding 整字后端适配器，
  partial write 原子 RMW，显式 error 与 timeout 隔离；不是 SDRAM 管脚控制器。
- `rtl/gba/sdram_gba_packed.sv`：独立 2M×32-bit SDRAM 管脚后端原型，
  BL1 / auto-precharge / 初始化 / refresh；与 RMW 适配器组合验证。
  尚未接入板级顶层，也未完成真实管脚相位、约束和 BIST 验收。
- `rtl/gba/gba_rom_cache.sv`：512-byte 无反压 sector buffer，完整读入、
  128 个整字写 ack 后才发布 tag；默认 4 MiB cache /32 MiB 地址空间；
  invalidation、越界/短读/错误处理；不是已接入的 GBA 存储系统。
- `host/gba_probe.py`：只对已有文件做 PING/SD_READ，无 SD/Flash 写、
  初始化、启动游戏或重启；要求板卡已在菜单，其他客户端应先关闭。
- `tests/test_gba_probe.py`：离线检查映射、边界、坏链和不写入属性。
- `sim_gba_memory.ps1`：独立存储模块 self-check 仿真，检查 PASS marker，
  不只看 xsim exit code。

RMW 仿真已通过 903 项检查；ROM cache 最终通过 351 项检查，含 66 次
SD 请求、7,037 次内存事务、32 MiB 地址、冲突/短读/错误/迟到响应隔离
与复位无幽灵握手。默认 cache 综合为 250 LUT、234 FF、1 RAMB36 +
1 RAMB18、0 DSP。以上是独立模块证据，不是 GBA 集成或板测结果。

`tb_gba_sdram` 将 RMW 与真实管脚后端串接，独立从延迟后的 SDRAM
命令/BA/A/DQ 重建物理地址；模型等待 READ 后完整 CL 个 pin-clock
周期再返回数据，不用 DUT 内部地址直接查参考值。已检查 4 bank、
行/列及 8 MiB 首尾边界、各 byte lane/halfword、响应背压、初始化、
持续负载/空闲刷新、零 strobe 和中途协同复位。默认 66.667 MHz
CL2/CL3 各 28,583 项检查、50 MHz CL2 为 26,294、85 MHz CL2 为
30,475，每项 809 次管脚访问。它不是 vendor model，也没有遍历
2M 个物理 word；不能由行为仿真推断真实板卡 I/O 已闭合。

探针只遍历文件长度所需的 FAT 簇数，允许文件末尾多分配簇，不验证尾后
整条链的健康。测试时需关闭游戏中心和其他管理客户端，保持板子在菜单；
本工具不会切菜单、初始化卡或试图修复文件系统。

运行：

```powershell
python tests/test_gba_probe.py
.\sim_gba_memory.ps1
python host/gba_probe.py --samples 48
```

重现核心资源综合（需要独立的、未修改且已固定版本的上游检出）：

```powershell
git clone https://github.com/nand2mario/gbatang third_party/gbatang
git -C third_party/gbatang checkout a8f9d182053a8108a7859c35613794cae9b72319
python scripts/prep_gba_probe.py
$env:K9_VIVADO_ROOT = 'D:\XILINX\Vivado\2019.1'
& D:\XILINX\Vivado\2019.1\bin\vivado.bat -mode batch -source scripts/build_gba_probe.tcl -log build/gba_probe/vivado.log -journal build/gba_probe/vivado.jou
```

仅生成 build 内的兼容源码与综合证据，不产生 bitstream，不接触板卡。
若使用 `--output` 改输出路径，综合时同时设置 `K9_GBA_PROBE_OUT`；
若使用不同 `-log` 路径，同时设置 `K9_GBA_PROBE_LOG`。

重现独立存储资源检查（不产生 bitstream）：

```powershell
New-Item -ItemType Directory -Force build/gba_memory_probe | Out-Null
& D:\XILINX\Vivado\2019.1\bin\vivado.bat -mode batch -source scripts/build_gba_memory_probe.tcl -log build/gba_memory_probe/vivado.log -journal build/gba_memory_probe/vivado.jou
```

`summary.tsv` 区分干净综合和已审查诊断：packed 后端 OOC 的 32 条
外部管脚三态转换 critical warning 仍完整保留；正常顶层综合用于检查物理
双向缓冲。此资源探针故意不放板级 XDC，因此保留 NSTD-1 / UCIO-1
两个 DRC critical 项，不能用于生成板卡位流。不得与 GBA 核内部
MMIO 三态的 32 条 critical warning 混淆，后者仍须功能验证。

最终默认参数资源（2026-11-28，Vivado 2019.1）：

| 独立模块 | synth / opt LUT | FF | BRAM | DSP |
|---|---:|---:|---:|---:|
| ROM cache OOC | 250 / 249 | 234 | 1 RAMB36 + 1 RAMB18 | 0 |
| masked RMW OOC | 95 / 95 | 106 | 0 | 0 |
| packed SDRAM OOC | 230 / 230 | 296 | 0 | 0 |
| packed SDRAM 正常 pin 顶层 | 199 / 198 | 327 | 0 | 0 |

正常 pin 综合的 32 项 AVAL-250（data/T IOB FF 控制集不同）已通过
每拍加载、相同控制集的 I/O 寄存器修复，最终 DRC 不再出现；脚本将
任何再次出现的 AVAL-250 视为失败，未降低警告级别。最终 RTL 与两份
综合快照 SHA-256 均为
`818d03ab8e4a200bdb3c4042d1360f154667cc718fc6beaafae7569cce9c23e9`。

2026-11-28 在现有 NES 固件 `6b098b73` 上只读测量 `/rom/KOUDAI.gbc`
最终复测 48 次（24 个随机扇区 + 24 次重复读一致）：PING 中位数 0.266 ms；
512-byte SD_READ 往返中位数 0.891 ms、p95 0.912 ms、最大 0.947 ms。
文件 2 MiB、每簇 32 扇区、连续 1 extent、映射表 512 bytes。
这包括 UDP、主机调度和固件，不是裸 SD
缺页延迟，不能简单相减作为精确卡延时，更不是 GBA 游戏流畅性证明。
卡当前检测到六个游戏，不假定仍是此前交接记录的两个。

## 尚未完成，不可宣布可玩

独立核心资源 gate 已完成；真实 SDRAM 板级 packed/RMW 接线、全机 CE 改造、
GBA HDMI/音频、FAT 随机映射/SD 仲裁、存档持久化、原始 `.gba` 菜单、
真实游戏兼容/持续帧率与声音验证均未完成。
