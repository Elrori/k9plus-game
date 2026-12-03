# GBA 低资源性能优化（2026-12-03）

分支 `codex/gba-low-resource-performance`，起点 `9cace8e`。板子未连接，未执行下载、烧录、SD 写入或用户存档操作。游戏输入只读；32 MiB 解包仿真文件在 ignored `build/` 内。

## RTL 修改

1. `gba_resident_bridge.sv`：把 512 个独立 valid FF 移入原来 47-bit L1 的第 48 位，仍占 1 个 BRAM tile。复位后 512 个 mclk 周期串行清除；清除期间请求经原外部路径完成，禁止旧 cache 命中。写回单端口复用；错误响应不得装入 L1。
2. `gba_rom_cache.sv`：复用已有 512-byte sector_buffer 为最近一次成功填充页服务。仅在 SD 全页成功、128 次 SDRAM 写入 ACK 后置 valid；首次读仍保留 SDRAM 回读/错误检查。新流、失效、读错误均清除 buffer valid。不新增 BRAM，保留所有 tag 发布和 timeout quarantine 规则。
3. `gba_masked_memory.sv`：可选单个 32-bit write-through cache，仅用于 EWRAM 物理 word 地址 0x1e0000–0x1effff。读命中直接返回；部分写命中省去 RMW 的物理读，但绝不提前写 ACK。写错误、超时、复位失效；同一适配器串行承载 CPU/DMA/维护访问。ROM/存档/页表不缓存。默认 generic adapter 关闭，板级开启。
4. `k9gba_top.sv`：最终 `GBA_FAST_CLOCK=1` 为 25×33/48=17.1875 MHz，fclk=51.5625 MHz，系统/SDRAM=68.75 MHz，保持原 1:3:4 比例。`k9_system.CLK_HZ` 与 SDRAM `FREQ` 同步更新；UART及内存刷新/等待时间由实际频率推导。`GBA_FAST_CLOCK=0` 保留原16.666667/50/66.666667MHz。
5. SD运行期保守设定HIGH=1、LOW=3系统周期，即17.1875MHz SPI，LOW≈43.636ns；初始化SLOW_HALF=86，68.75MHz下约399.7kHz。这个选择牺牲SD miss带宽以保持此前板测需要的至少30ns低电平；不能声称SD读取更快。
6. `k9_system.sv`：原26-bit秒计数器及25-bit半秒计数器在68.75MHz会截断阈值。改为随`CLK_HZ`增长的位宽，并保留旧频率的最小位宽；避免uptime、手柄超时和菜单组合键计时回归。新版fast build ID为`6b0af007`，优化后legacy配置为`6b0a0007`，system/runtime一致。

试过保持系统66.667MHz、核心17.3913MHz的不同整数分频组合，真实整片route setup WNS=-3.958ns，已放弃。没有通过false path/multicycle掩盖它。当前使用原比例以避免短跨域窗口。

## 隔离综合（Vivado 2019.1，XC7A50T-1）

| 模块 | LUT 前→后 | FF 前→后 | BRAM tile 前→后 |
|---|---:|---:|---:|
| resident bridge | 934→342 | 919→393 | 1→1 |
| masked memory | 95→197 | 106→163 | 0→0 |
| ROM cache | 250→287 | 234→251 | 1.5→1.5 |
| 三者合计 | 1279→826（−453） | 1259→807（−452） | 2.5→2.5 |

隔离综合不能代替全芯片 packing/routing/timing。首轮未压缩 L1 的 candidate 在 place 阶段因 slice packing 失败；已据此压缩 L1 并重跑，不能把该失败版本当作可下载固件。

## 完整访存链仿真

`bridge → paged_storage → backup_flash → masked_memory → sdram_gba_packed`，真实 RTL；SD 用约30 us token延迟的合成模型，legacy每24系统周期一个字节、fast每32周期一个字节；SDRAM含数据、CL2、命令/引脚延迟、刷新和时序断言。不是实际SD卡长尾、板级电气仿真或游戏FPS测量。

| 路径，接受请求至ready | 基线60ns mclk | 仅缓存优化60ns mclk | 最终缓存优化58.1818ns mclk |
|---|---:|---:|---:|
| L1 hit | 60 ns | 60 ns | 58.2 ns |
| 最近ROM页hit（L1 miss） | 540 ns | 300 ns | 290.9 ns |
| EWRAM同字read | 420 ns | 240 ns | 232.7 ns |
| EWRAM同字halfword write | 600 ns | 420 ns | 407.3 ns |
| EWRAM cold read | 420 ns | 420 ns | 407.3 ns |

ready至core实际消费还需一个mclk。缓存无法加快SD miss的串行传输，不能用命中收益外推整体游戏提速百分比。

同一模型单次冷缺页由约246 us变为299 us：fast配置为了保留SD低电平建立时间降低了SPI频率，因此缺页密集场景会抵消一部分核心升频收益。

## 用户游戏集成对照

只读解包用户镜像，实际ROM为32 MiB，CRC32 `A4BB8693`、SHA256 `1dfac09e1e6cbc9c269f84344d77f4c17a2fb7f3977aef4b61e551abd2769e2d`。使用空白FF存档启动，没有读取或改写用户存档。

四态XSim发现既有核心`dma_bus_unread`输入悬空，原版与新版均在启动时进入undefined exception。下列对照显式使用`-ReadableDma`，只在测试台强制该输入为0；日志打印`SIM_ASSUMPTION`。生产核心未改，invalid-source/open-bus DMA不在此项覆盖范围内。**这是带假设的启动对照，不是默认配置无条件全核通过。**

| XSim：BIOS启动及进入ROM后的3帧 | 原版 | 优化版 |
|---|---:|---:|
| 仿真经过时间 | 144.003730 ms | 143.112544 ms |
| 后端事务 | 134,506 | 134,506 |
| SDRAM ROM cache hit / SD miss | 3,184 / 57 | 3,184 / 57 |
| SD pause系统周期 | 933,161 @66.6667MHz | 1,171,347 @68.75MHz |
| 音频A请求 / 欠载 | 233 / 0 | 232 / 0 |
| 终点PC | 082dfa34 | 082dfa34 |

优化版总经过时间缩短约0.62%；这是合成SD冷启动短窗口，不能外推行走/战斗帧速。音频请求数在帧结束采样点差1，不等于测得音高或节拍误差。日志在`game_reference/results.log`和`game_final/results.log`。此测试包括真实CPU/PPU/APU、XPM、时钟门控、完整访存链和SDRAM引脚模型；不包括板级UART/菜单计时器或真实SD初始化，后两项另作回归。

额外scratch Verilator二态诊断采用简化XPM和固定延迟交易式SDRAM，运行进入ROM后30帧：原版613.980010ms、优化版602.334983ms；均115次miss、6,279次音频A请求、0次欠载。最后一个热缓存帧由16.853760ms缩短为16.343091ms。该诊断仅作趋势参考，不替代上述四态XSim、实际控制器或实机验收。

## 已通过的回归

- masked原有903检查、word cache559检查、ROM cache373检查。
- resident bridge25检查，含reset期间访问、串行清除后旧tag无效、failed response不填L1、F5 epoch、pause与维护。
- `sim_gba_memory.ps1`：上述缓存及SDRAM CL2/CL3、50/66.667/85MHz用例全通过。
- `sim_gba_platform.ps1`：最终源码完整重跑，control、bridge（25 checks/24 requests）、flash、video、paged storage、clock pause、save store全通过，日志`platform_final.log`。
- `tb_gba_clock_profile`：真实UNISIM MMCM/BUFGCE模型确认17.1875/51.5625/68.75MHz，19组异相pause/resume无窄脉冲，恢复3:1。
- `sim_gba_system_timers.ps1`：21.484375/66.666667/68.75MHz三组终值及跨原位宽边界测试通过；UART回归新增68.75MHz通过。
- `sim_sd_spi_speed.ps1`：真实SPI移位器、18ns MISO延迟卡模型；保留3组旧分频并新增68.75MHz/HIGH1/LOW3/SLOW_HALF86。初始化脉宽≤400kHz、运行期LOW≥30ns、CMD17读、CMD24写后读、CMD18背压/CMD12退出均通过。
- `sim_gba_shell.ps1`：原生目录扫描、加载、ESC不重置游戏、恢复、SD管理等待存档flush、跨核IPROG等待存档全部通过。
- Python `test_gba*.py` 42 tests通过，全部离线。

## 复现

本机Vivado在 `D:/exe/Xilinx/Vivado/2019.1/bin`；脚本参数可覆盖。所有运行输出位于 ignored build，基线源码由变更前复制至 `build/gba_perf_20261203/baseline/rtl`。

```powershell
python scripts/prep_gba_src.py --output build/gba_perf_20261203/core
./sim_gba_memory.ps1 -VivadoBin D:/exe/Xilinx/Vivado/2019.1/bin
./sim_gba_platform.ps1 -VivadoBin D:/exe/Xilinx/Vivado/2019.1/bin
./sim_gba_clock_profile.ps1
./sim_gba_system_timers.ps1
./sim_sd_spi_speed.ps1
./sim_gba_memory_path.ps1 -Fast 1 -Output build/gba_perf_20261203/path_compact
./sim_gba_integrated.ps1 -Rom C:/Users/zhouc/Downloads/pokemon-emerald-cn.gba -Output build/gba_perf_20261203/integrated_compact -Frames 3 -ReadableDma
python tests/gen_test_image.py
python tests/test_fat32.py
python tests/test_native.py
./sim_gba_shell.ps1 -VivadoBin D:/exe/Xilinx/Vivado/2019.1/bin
python -m unittest discover -s tests -p 'test_gba*.py' -v
```

集成仿真包含原CPU/PPU/APU、桥、分页、Flash协议、masked adapter、真实SDRAM控制器和行为SDRAM。使用原镜像全32MiB、初始擦除FF存档；按进入ROM后帧数验收，游戏调用BIOS SWI时PC可合法位于BIOS。仅短启动smoke，不能证明行走/战斗/音频节拍与真机一致。

全芯片运行用 `K9_GBA_OUT` 隔离结果、`K9_GBA_SOURCE` 指定prepared core、`K9_GBA_RTL` 指定基线/当前板级RTL，再运行 `scripts/build_gba.tcl`。保持原RAM检查与setup/hold非负门槛；不得放宽约束换取假通过。

```powershell
$env:K9_GBA_OUT = 'D:/doc/workspace/k9plus-game/build/gba_perf_20261203/full_verified'
$env:K9_GBA_SOURCE = 'D:/doc/workspace/k9plus-game/build/gba_perf_20261203/core'
$env:K9_GBA_RTL = 'D:/doc/workspace/k9plus-game/rtl/gba'
& D:/exe/Xilinx/Vivado/2019.1/bin/vivado.bat -mode batch -source scripts/build_gba.tcl
& D:/exe/Xilinx/Vivado/2019.1/bin/vivado.bat -mode batch -source scripts/check_gba_performance.tcl -tclargs build/gba_perf_20261203/baseline/rtl build/gba_perf_20261203/repro_ooc
```

上面隔离综合脚本已实跑，复现三模块资源表。整片原版报告在`full_baseline/`，当前版本在`full_verified/`；重新运行应使用新的输出目录保留本次证据。

## 验收边界

宏观速度需要同时满足核心节拍、CPU访存吞吐、SD暂停占比和音频FIFO。17.1875MHz比真机16.777216MHz快约2.4455%，仅考虑核心节拍与全局暂停时，可容忍约2.3871%的暂停时间。超过该预算仍会慢；CPU/DMA等待和游戏帧逻辑还需独立验证。当前没有实机测量，不能声称所有宝可梦场景已达原速。

## 最终整片验收

输出目录为`build/gba_perf_20261203/full_verified/`，包括SLOW_HALF=86、计时器位宽修复及build ID `6b0af007`。Vivado 2019.1已完成综合、布局、布线及位流生成，日志为`K9GBA_BUILD_PASS`。

| 整片route结果 | 原版 `full_baseline` | 最终版 `full_verified` |
|---|---:|---:|
| LUT | 29,216 | 28,835（−381） |
| FF | 20,125 | 19,679（−446） |
| BRAM tile | 73.5 / 75 | 73.5 / 75 |
| DSP | 47 | 47 |
| Setup WNS | +0.263 ns | +0.075 ns |
| Hold WHS | +0.018 ns | +0.008 ns |
| Pulse width slack | — | +0.264 ns |

最终setup/hold/pulse-width失败端点均为0；RAM保留检查IWRAM=8、EEPROM=2通过。DRC 0 errors、0 critical warnings，126条DSP流水线建议与原版相同。无未约束内部端点或无时钟寄存器；沿用原版外部I/O约束，报告仍有5个未指定output delay的端口及61个以false path排除的输出端口，原版数量相同。因此此处“时序通过”限定为工程现有约束下的STA，不能代替板级SD/SDRAM电气验收。

时序余量紧张，尤其hold仅8ps；没有增加false path/multicycle或放宽时序门槛。整片结果与隔离模块的资源差值不同，以上表为最终占用。

位流`full_verified/k9gba.bit`：2,192,117字节，SHA256 `edf52f2177969ddd45dfe232483fdfd74ecf9c9aef1e6f39de061a2a0227342f`。`full_verified/artifact_sha256.json`记录位流、routed DCP及报告校验值，`candidate_rtl_sha256.json`记录板级和prepared core输入。构建输入在结束后重新核对无变化。ROM及生成文件仅保留在ignored build目录，未写入发布manifest，未烧板。

## 额外验证记录

- 原版整片route：setup +0.263ns，hold +0.018ns。
- 原比例加速+缓存版本（SD初始化及计时器修正前）`full_ratio`整片route：28,786 LUT、19,681 FF、73.5/75 BRAM、47 DSP；setup +0.243ns，hold +0.015ns，生成本地bit。该镜像已被后续修复取代，不作为交付版本。
- `full_final`只包含SD初始化修正，尚缺计时器及build ID修复；被`full_verified`取代后已停止，不能作为最终通过证据。
- `host/gba_profile.py --clock-profile performance` 对应68.75/17.1875MHz，默认legacy避免误解旧板测记录；build ID未用于自动推断时钟。
