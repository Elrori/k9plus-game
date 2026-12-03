# K9+ GBA 性能研究：绿宝石中文版

日期：2026-12-03。对象：XC7A50T、8 MiB SDRAM、GBATang 移植、SD ROM 分页。

本文保留实施前研究快照；下文“当前”“未修改RTL”“未完成布局布线”等均指该研究阶段。后续已在`codex/gba-low-resource-performance`实施并仿真，最终配置、结果和限制以同目录`GBA_PERFORMANCE_IMPLEMENTATION_20261203.md`为准。

## 结论

仍有提升空间。优先顺序建议是：**补测量 → ROM L1 命中率/命中路径 → EWRAM 与 SDRAM 服务延迟 → 按实际缺页率优化 SD 缓存 → 校准时钟 → 音频输出收尾**。校准时钟可以独立推进，但其收益上限仅约 0.66%，不能代替存储优化。

当前存在三个不同的减速来源，不能用一个 FPS 数字混为一谈：

1. **固定时钟偏慢**：当前 GBA 域 16.666667 MHz，对比标准 16.777216 MHz，慢 0.658925%。CPU、timer、PPU、APU 均受影响。
2. **SD 缺页造成模拟时间整体停止**：CPU/GPU/DMA/APU/timer 同停，真实 HDMI 继续输出，画面和音乐都会拖慢。
3. **普通 ROM/EWRAM 外存访问拖慢 CPU/DMA**：未发生 SD 缺页也会等待跨时钟桥、串行 FSM、单字 SDRAM。此时 PPU/timer 仍运行，可能错过游戏更新或混音的截止时间。

Multiboot/IPROG 负责切核加载，不在稳态每次取指的数据通路上；优先优化它不能解决游戏内持续慢速。

## 证据边界

- 检查了本地生产 RTL、生成脚本、测试及 HANDOFF。固定上游 GBATang 为 `a8f9d182053a8108a7859c35613794cae9b72319`，已恢复到忽略目录 `build/gba_research/core_audit/gbatang` 做只读审查。
- 用户 ROM 只读分析。未改游戏镜像、存档、生产 RTL、位流或发布 manifest；未烧板。
- 本机访问板卡失败：指定本地地址绑定返回 WinError 10049，默认路由尝试返回 WinError 10051。因此没有本次实时板测、HDMI 听感、当前板载版本或游戏访问 trace。
- HANDOFF 中的板测是 2026-11-28/29 历史记录，不是本次重新测量；其引用的完整历史 build 证据当前工作区未恢复。
- 本次跑通既有 resident bridge 回归（18 checks/17 backend requests），以及离线完整外存路径的延迟模型。后者使用合成 SD 和固定 SDRAM 输入，只验证 RTL 等待时间，不验证电气正确性或游戏帧速。
- 本机默认 Vivado 路径不存在，老 Icarus 对既有完整 SDRAM 测试部分语法不兼容；未宣称全核/完整 SDRAM 回归或新布局布线通过。

## 1. 用户镜像确认

输入 `C:/Users/zhouc/Downloads/pokemon-emerald-cn.gba` 实际是 ZIP。游戏中心已有自动解包支持；不能把压缩文件的 7,282,268 字节当 ROM 大小。

| 项目 | 结果 |
|---|---|
| 解压后大小 | 33,554,432 B，32 MiB |
| 标题/游戏代码 | POKEMON EMER / BPEE |
| CRC32 | A4BB8693，与 HANDOFF 绿宝石相同 |
| SHA256 | 1dfac09e1e6cbc9c269f84344d77f4c17a2fb7f3977aef4b61e551abd2769e2d |
| 存档签名 | FLASH1M_V，128 KiB flash 类型 |
| RTC 签名 | SIIRTC_V |

16–17 MiB 区间及最后 1 MiB 有非 00/FF 内容；不能仅凭大片空白把镜像裁成 16 MiB，更不能直接变成 7.5 MiB 驻留。仅静态非空检测也不能判定哪些数据运行时会被访问。改变 ROM 内容/长度还可能改变当前 CRC 存档身份。

## 2. 真实数据通路与主要开销

```text
CPU instruction / CPU data / DMA
        ↓
gba_memory（ROM 与 RAM 请求串行仲裁）
        ↓
CPU 域 ROM L1：512 × 32 bit = 2 KiB，直接映射，4 B 每项
        ↓ miss：toggle + 双级同步往返
gba_paged_storage → 4 MiB SDRAM ROM cache（8192 × 512 B）
        ↓ hit                         ↓ miss
backup adapter                    SDRAM 内 FAT LBA 表
        ↓                            SD SPI CMD17
masked-memory adapter             完整收 512 B
        ↓                            串行写 128 word / ACK
SDRAM BL1 + auto-precharge          发布 tag，再读目标 word
```

源码锚点：`rtl/gba/gba_resident_bridge.sv:28`、`gba_rom_cache.sv:28`、`gba_paged_storage.sv:41`、`gba_masked_memory.sv:76`、`sdram_gba_packed.sv:18`。

### 本次离线延迟模型

从 bridge 第一次采到请求的 mclk 上升沿起，记录 ready 置位时间；消费者在下一 mclk 上升沿采到 ready。mclk 60 ns、sysclk 15 ns，包含生产 bridge/storage/backup/masked/SDRAM 控制器。

| 请求路径 | ready 置位 | 消费者可采到 |
|---|---:|---:|
| ROM L1 hit | 60 ns | 120 ns，2 个 mclk |
| 驻留 ROM、L1 miss | 480 ns | 540 ns，9 个 mclk |
| 分页 ROM、L1 miss/L2 hit | 540 ns | 600 ns，10 个 mclk |
| EWRAM read / 32-bit write | 420 ns | 480 ns，8 个 mclk |
| EWRAM 16-bit write（RMW） | 600 ns | 660 ns，11 个 mclk |

这些是给定相位、请求序列下的模型结果，不是全场景固定延迟或原机对照。刷新、仲裁、CPU 层发起请求等仍会改变端到端结果。

合成 SD token 等待 30 us、22.222 MHz 字节流的单次缺页约 245.55 us pause / 245.88 us 消费者完成；不是实卡延迟。日志与 harness：`build/gba_research/performance_20261203/path_timing.log`、`tb_path_timing.sv`。为老 Icarus 仅对忽略目录中的 SDRAM 副本加了显式 generate/genvar；生产 RTL 未变。

历史独立模块测量给出的约 195 ns cache hit **没有包含本表的完整跨域和适配器链**，不能当本项目 CPU 命中的真实总时延。

## 3. 为什么宝可梦与声音会一起慢

时钟配置在 `rtl/gba/k9gba_top.sv:15`：25 MHz × 32 得 800 MHz VCO；/48 得 16.666667 MHz，/16 得 50 MHz，/12 得 66.666667 MHz。

按 280896 个 GBA 周期/帧，零 SD 暂停时：

- 标准 GBA：59.7275006 Hz。
- 当前核心理论：59.3339409 Hz。
- 整体模拟时间比例近似 `16.666667 / 16.777216 × (1 - SD_pause_fraction)`。这不是 CPU 指令吞吐或游戏更新率公式。

HANDOFF 记录同 CRC 镜像开场 19.859 秒、431 次 miss、pause 1.0872%、DMA A 新增欠载 0。若这一历史场景代表当前版本，则上述时间比例约 98.261%，仅固定时钟和缺页即可解释约 **1.74%** 变慢；消除该场景所有 SD pause 的相对提速上限约 **1.10%**。如果当前实际慢 5–10% 或更多，必须继续检查普通外存等待和游戏每帧完成情况。

上游 pokeemerald 可复核到 `VBlankIntr → m4aSoundMain`，PCM 频率按帧周期/Timer0 配置。它说明“CPU 混音赶不上、VBlank 漏处理”也可能影响声音，即使 DMA FIFO 没空；中文版是否完全保持该逻辑需 trace/反汇编验证，不能套用原版符号地址。

当前 `profile_stalls` 只计 `pause_request`；`hits/misses` 是 L1 之后的 4 MiB cache；音频计数只接 **通道 A**。都不是 CPU busy%、L1 miss rate 或双通道完整音频健康指标。

## 4. 具体优化方案与优先级

### P0：建立可比较的测量

本次新增 `host/gba_profile.py`，只发 `0x70` 状态读，不暂停、不切游戏、不保存、不复位。支持按短区间累加 32 位计数器环绕，并排除菜单/换 ROM/计数异常区间。它与会按 ESC、可能同步 SAV 的 `tests/board_gba_latency.py` 用途不同。

先让宝可梦在目标场景运行，再使用实际有线网卡 IP：

```powershell
python host/gba_profile.py --bind <有线网卡IPv4> --seconds 30 --output build/gba_profile/emerald_map.json
```

固定场景分别采 30 秒：标题 BGM、地图静止/行走、室内外切换、同一场战斗。保持相同 ROM、存档、位置、音乐和输入序列；冷启动与热缓存分开。看 `sd_pause_fraction`、`misses_per_second`、`sd_pause_us_per_miss`、`channel_a_underruns`、完成的 PPU 帧数。短窗口边界会使每 miss 延迟成为估算，非延迟直方图。

下一诊断位流建议增加：

- ROM L1 hit/miss 按 port=1取指、2数据、3 DMA 分开。
- `pending`/`lookup` 等待周期按 ROM、EWRAM read、word write、partial write 分开。
- `cpu_en`、HALT、DMA 活跃周期分别计数，避免把正常 HALT 当瓶颈。
- SD token/stream/fill 的耗时分解、最大值与 miss 地址抽样；顺序性和复用距离用于决定预取/相联方式。
- 双通道 FIFO 欠载、timer reload、游戏混音/帧更新是否赶上 VBlank；PPU 画了 59 帧不代表游戏逻辑更新了 59 次。

### P1：先改善 L1 与 EWRAM，收益面最广

现有 L1 4 B 每项，每次顺序跳到下一个 word 都要 miss；仅同 word 的另一条 Thumb 半字或之后复用才命中。地址相差 2 KiB 的不同 ROM word 共用槽。取指、ROM 数据和 DMA ROM 读取共用这一个缓存，会相互替换。

建议分两步 A/B：

1. **同容量两路相联或小 victim cache**：先针对 2 KiB 周期冲突；按 port 拆统计后再考虑取指/数据分区，避免无依据地一分为二。两路会增加 tag、比较、替换状态，须看综合而非只看数据字节数。
2. **16/32 B line、critical-word-first + 顺序预取**：先交付所需 word，再利用空闲带宽填邻近 word。已发出的物理操作需排空，不能中途丢事务；CPU 请求优先于预取。配合 SDRAM burst/open-row 才能充分摊薄开行和 CDC 成本。只有把 line 改大、仍串行完整填满再响应，可能反而更慢。

也可小步评估 2→4 KiB；8 KiB 需要重新预算 BRAM，不能预设装得下。历史完整 GBA 已用 **73.5/75 BRAM**，有版本 setup 仅 +0.098 ns，后续 DOOM 版 +0.274 ns；数据/标签/有效位/关联比较都需要重新 P&R。不要照搬 32 KiB/64 KiB BRAM cache 建议。

EWRAM 当前没有 L1，16/8-bit 写因 DQM 固定接地走 read-modify-write；测试模型中比整字写多约 3 个 mclk。可先做极小 last-word buffer / write-combine 或 1–4 KiB 数据 cache 候选。CPU 与 DMA 必须一致，菜单/host 读取/存档/软复位要有 flush/invalidate 屏障；不能只缓存 CPU 而漏 DMA。是否值得加容量须先看 EWRAM 占比。

### P2：缩短所有外存访问路径

- ROM/EWRAM 无需执行 flash 命令状态机，却经过 `gba_backup_flash` SEND/WAIT。可针对非 backup 地址做直接旁路，并保持同一 outstanding 请求的响应归属；这是比重写整个控制器更小的第一步。
- 普通 ROM read / full-word write 可评估减少 `gba_masked_memory` 固定阶段，partial write 保留原子 RMW；吞吐和请求保持/重复接收必须回归。
- 当前 BL1、每次 ACTIVE→READ/WRITE→auto-precharge。burst 4/8 或 open-row 能改善连续取指、DMA 和填页，但必须补行命中/跨行、bank 冲突、读写转向与 refresh 抢占。不要通过直接砍 tRCD/tRP/tRFC 等时序获取速度。
- mclk/sysclk 本由同一 MMCM 得到，长期可评估有时序约束的相关时钟桥，减少 toggle 往返。须一并覆盖 core gated/bridge always-on、reset epoch 和维护访问；不能直接删同步器。

### P3：SD 缓存按缺页原因改，避免先加大读取单位

现有页数据仅用 SDRAM `0x000000..0x3fffff`（4 MiB），`0x400000..0x6fffff` 尚有 3 MiB；LBA map `0x700000..0x73ffff`，EWRAM `0x780000..0x7bffff`，backup `0x7c0000..0x7dffff`。

可选设计：保留 4 MiB direct-map，加 1/2 MiB victim 区；或基于 trace 把实测热点固定在剩余区；或设计约 7 MiB 的多路/分区缓存。后一种需要新索引/tag/物理映射逻辑，**不能直接把 CACHE_LINES 改为 16384（8 MiB）**，那会覆盖 map/EWRAM/存档。仅填更多数据而不改查询路径不会产生缓存收益。

现有 4 MiB direct-map：相差 4 MiB 的 ROM 页冲突。该 ROM 0–16 MiB 多处都有数据，因此存在冲突机会；静态内容不能证明运行时 thrash，必须有访问统计。两路相联、victim cache 或 XOR 索引属于候选，不能承诺固定提升比例。

运行期仍是 CMD17 单块；CMD18 只用于启动扫描。SPI 当前 22.222 MHz，高 15 ns/低 30 ns，512 B **纯数据**最低 184.32 us，还未计命令/token/控制器字节间隙/填页。一次同步读 4 KiB 的纯数据至少 1.47456 ms，会把卡顿放大。

优先考虑：

1. 在完整接收并验证扇区后，从 sector_buffer 提前回复目标 word，后台填 SDRAM；或者让收流和填页重叠。必须为“正在填的 line”保留 buffer 命中/有效位和冲突处理；其他 master 仲裁可继续；全页 tag 仍只能在全部写 ACK 后有效。SD 传输中尚未确认错误就放行 CPU，可能执行错误数据，不是安全的直接删状态做法。
2. 若 trace 显示明显顺序访问，空闲时做 1–4 扇区可取消/可排空预取，需求 miss 优先。CMD18 仅对 **物理 LBA 连续** 的段使用，FAT 碎片处结束再启动，不能把文件连续等同卡 LBA 连续。
3. 先比较实卡 token 延迟和 p95/p99，再决定是否更换卡；速度等级不是单扇区随机响应保证。

直接上 33/50 MHz SPI 不列为第一步：HANDOFF 已记录缩短低相到 15 ns 的尝试读卡失败。4-bit SD 需要确认 DAT1/DAT2 实际布线和新控制器；当前约束只包含 SPI 四线，不能作为纯软件开关。

### P4：时钟校准与音频质量

把核心校准到接近 16.777216 MHz，并保持 fclk=3×mclk，可消除约 0.66% 固定误差。当前同一 MMCM 还管 SDRAM 与动态相位，不能只改一个参数而忘记 SDRAM时序、SD分频、系统 CLK_HZ、PHY/跨域约束。

候选是保留现有 66.667 MHz 外存域，单独给核心生成相关的 1×/3×时钟；例如 25×38.25/57 = 16.7763158 MHz、/19 = 50.3289474 MHz，频率误差约 -53.7 ppm。这只是算术可行点，尚未做 Clocking Wizard/器件资源/抖动/P&R 验证，也需要复核新时钟关系与门控低相安全性。现有动态 fine phase shift 路径有整数 M 约束注释，不能直接把原 CORE_MULT 换成分数。

音频方面：

- PSG 缺少 /4 时基的问题已经在 `scripts/prep_gba_src.py` 修过；不要再次除四，DMA direct sound 必须继续按 CPU timer tick。
- HDMI `74375000 / (2×774)` = 48045.866 Hz，对名义 48 kHz 偏 +0.09555%，量级和方向均不能单独解释游戏/音乐一起慢。
- `gba_video.sv` 当前直接两级采样 16-bit 音频总线，无样本级握手/FIFO；停核期间重复旧 sample。后续可增加小异步 FIFO/稳定采样握手与合适重采样，改善毛刺和边界连续性。HDMI ACR/N/CTS 与真实时钟应一起检查。
- FIFO 只能吸收短抖动，不能弥补长期慢于实时的生产速率。单独把 HDMI 音频“加速”不能修复游戏时间；强行让 APU 在 SD 缺页时独跑还会破坏 DMA/timer/游戏时序。
- 若要用更高物理频率赶回 SD 暂停丢失的时间，必须有明确的模拟时间账本和受控追赶。现有 GBATang 是墙钟驱动，不能简单超频 5% 就当原速。

## 5. ROM 压缩驻留：有研究价值，但不是第一版

对这份 ROM 做独立 zlib 分块测量（无修改 ROM）：

| 独立块大小 | 压缩后 payload（每块取压缩/原样较小者） |
|---|---:|
| 512 B | 9,629,118 B |
| 4 KiB | 7,878,994 B |
| 16 KiB | 7,498,823 B |
| 64 KiB | 7,335,340 B |

这说明大片 00/FF 和可压缩资源值得研究，但 zlib 数字不代表硬件已有 Deflate 解压器；LZ4/自定义简单格式大小也不能用它代替。4 KiB 分块 payload 已略大于现有 7.5 MiB ROM 区，还没计索引/解压 cache。16/64 KiB 有容量机会，但需解压历史窗口、随机访问延迟、BRAM/LUT 与 runtime 修改；大块解压也可能增加延迟。

更小的试验是加载时识别全 00/FF 页、重复页，用元数据合成/共享只读数据，保留逻辑地址、原始 ROM 大小、CRC/存档身份。只有运行时实际访问这些页才节省 SD pause；不能从压缩率推导帧速提升。

不建议把游戏 ROM 数据长期写进板载配置 Flash 作为第一方案：涉及配置槽/容量、擦写寿命和导入流程，当前任务不需要走这条路。

## 6. 实施与验收建议

第一轮只增加计数并做同场景 A/B，再选择一个最小候选：L1 冲突缓解、非 backup 旁路、或小 EWRAM buffer。每轮保留可回退镜像，先 JTAG 临时验收，确认后才进入原发布流程。

验收同时看：

1. ROM/部分写/DMA 数据正确、cache 冲突与最高地址、停止/恢复/F5 epoch 无错。
2. 原创固定工作量 benchmark + 宝可梦同场景 + 音频 A/B；不能仅用 PPU 或 HDMI FPS。
3. 热态/冷态 SD miss 率、pause 总量及长尾，两个音频 FIFO 与混音截止时间。
4. 资源≤器件、setup/hold 非负、refresh/CDC/时钟门控/SD 延迟模型仍通过。
5. 游戏内保存、ESC flush、跨核返回、重载存档保持正确；高性能 cache 不能破坏维护访问一致性。

本次新增 profiler 的 5 项离线测试通过，含环绕、菜单/重置排除、正常 SD paused 样本保留、只发送状态命令；原 host GBA 15 项测试也通过，共 20 项。实际推荐的第一工程方向仍是 **L1 与 EWRAM/SDRAM 命中路径**；如果板测发现 SD pause 已达到 5–10% 以上，则把 victim/相联/预取提到同等优先级。

## 参考与复现

- 本地 `HANDOFF.md:176` 起：历史音频、SPI、同 CRC 绿宝石实测；`HANDOFF.md:230` 附近：L1 原创诊断提升。
- 本地 `docs/GBA_FEASIBILITY.md:258` 起：早期隔离 FSM 时序，注意范围及年代。
- GBATang 固定源码 `src/memory/gba_memory.sv`、`src/cpu/gba_interrupts.v`、`src/gbatang_top.sv`：CPU ready、DMA 仲裁、WAITCNT。当前 WAITCNT 保存/回读，但未接入 ROM 访问的等待/预取控制，真实卡带时序不能只靠扩大 cache 替代。
- mGBA 原始代码 `include/mgba/internal/gba/gba.h` 的 `GBA_ARM7TDMI_FREQUENCY=0x1000000U`；本次取回副本与 SHA 记在 `build/gba_research/performance_20261203/rom_analysis.json`。
- pret/pokeemerald `src/main.c` 的 VBlankIntr/VCountIntr、`src/m4a.c` 的 SampleFreqSet；本次只作原版架构参考，不作为中文镜像运行 trace。
- `build/gba_research/performance_20261203/analyze.py`、`rom_analysis.json`：ROM 与压缩测量；未输出解压 ROM 到项目。
- `python -m unittest discover -s tests -p test_gba_profile.py -v`。

网络检索服务本次未返回可用搜索结果，因此未采用搜索摘要。外部事实直接核对上述上游原始源码，取回副本随本地研究证据保留；上游 master 文件未固定提交，保存了取回字节的 SHA256。


## 后续实施更正

本机实际安装了 `D:/exe/Xilinx/Vivado/2019.1`（旧脚本写死的 `D:/XILINX` 不存在）。后续已开展真实综合与布局布线；详细代码、资源和仿真结果见 `GBA_PERFORMANCE_IMPLEMENTATION_20261203.md`，不再沿用“工具不可用”的早期判断。
