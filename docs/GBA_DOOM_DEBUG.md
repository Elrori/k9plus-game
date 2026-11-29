# GBA DOOM 黑屏排查（2026-11-29）

## 发布状态更新

用户要求通过游戏中心一键固化后，已新增独立发布包
build/releases/doom_fix_20261129_v1 并将 host/firmware_release.json 切至此包。
GBA 6b0ad002 使用下述同一实板 BIT/BIN；NES/GB 和 ESP32-C3 文件保持 v2 原哈希。
旧包完整保留。新 GBA routed UART/IO/时序检查、三核加载校验与26项发布/固化单测通过。
本步骤只本地打包，没有代用户固化。重新打开游戏中心固化窗口，应显示 GBA 6b0ad002。
下文“未切默认包”是此前诊断/BIN导出时的历史状态，以本节为准。

## 当前结论

HALT 与内存流水线的兼容性缺陷已修复，并在实际 XC7A50T 板上验证：
DOOM 能显示标题、进入菜单与第一关，右转和开枪有响应，弹药从 50 减到 49。
通过以太网回读实际 framebuffer 取得证据，不是仅观察 GPU 帧计数。
源码生成器只修改 CPU 到内存控制器的请求门控，不修改游戏 ROM，
不关闭 GPU、定时器、DMA 或中断，不替换 BIOS SWI 实现。

实板旧固件中 DOOM 黑屏时，CPU 大部分采样停在 BIOS IntrWait 附近，
但 VBlank 中断和游戏回调仍在执行。2.360 秒的连续采样中没有新增
ROM cache miss 或存储暂停，因此当时黑屏不是持续的 SD 吞吐不足。
GPU 帧计数继续增加不代表主游戏逻辑在前进。

## 最小复现与修复

最小诊断 ROM 启用 VBlank IRQ，处理中断并更新 BIOS 共享标志，
执行 SWI05 后应该返回并写入成功标记。

- 旧内存连接：CPU HALT 后，内存控制器仍重复接受 CPU 的未撤销请求。
  唤醒后的 BIOS 标志读取没有正确执行，SWI05 不返回。
- 候选连接：仅在内存入口将 rom_en、ram_cen 与 ~halt 相与。
  同一用例在 759042 周期写入 0x600d600d，正常返回到诊断 ROM。
- 补充回归：tests/gba_intrwait.S 交替调用 SWI04/SWI05 共四次，
  检查返回次数、中断次数及 callee-saved 寄存器；同时使用完整渲染器和 XPM。
  本轮运行 PASS：1601783 周期，returns=4、irqs=4。

其余验证：36 项 GBA 上位机单元测试通过；7 组平台仿真通过
（控制、桥接、Flash 存储、视频、分页缓存、暂停、存档）；音频与 SD 时钟仿真通过。
此外已完成下述实板启动、输入和暂停/恢复检查。
补充 DOOM CPU/MMIO 长仿真已正常结束：12,000,000 周期、DOOM_DIAGNOSTIC_DONE，
无 Fatal/ERROR。该长仿真使用简化渲染器和本地 ROM，不代替完整视频/SD/音频验收；
日志 build/doom_diagnosis/doom_long/runtime.log。

重跑时先生成单独源码目录，避免改变已经验收的 build/gba/frozen：

    python -E scripts/prep_gba_src.py --output build/gba/intrwait_source
    .\sim_gba_intrwait.ps1 -Source build/gba/intrwait_source

该测试 ROM 不具备商业卡带头，仅用于仿真，不导入玩家 SD 卡。

## 排查中已纠正的误判

1. 仿真里上游未连接的 dma_bus_unread 输入导致四态 X/Z 污染 DMA，
   让 IRQ 处理代码没有正确复制。此时的异常不能当作实板 CPU 异常证据。
2. ARM 流水线会在执行 0x170 的正常 SWI 返回前预取 0x174/178。
   单凭 fetch PC 进入该地址不能断言陷入异常；测试现在同时检查 CPSR 模式。

## 实板回归与证据

测试对象：SD 卡现有 /rom/Doom (USA, Europe).gba，8 MiB，CRC32 58C641B3。
不重新上传、不修改 ROM。主板 IP 169.254.75.57。

- DOOM：标题 → NEW GAME → 关卡/难度选择 → 第一关；右转改变视角；
  A 键出现枪口闪光，弹药 50→49。证据 build/doom_diagnosis/board/doom_*。
  回归其他游戏后重新启动 DOOM 再次进入第一关；另有 30 秒只读观察、59 次状态采样，
  均保持运行、fault=false、save_error=0、dirty=false。最终未保持任何按键。
  证据 board/doom_final_check/report.json 与 frame.png。
- ESC 等效协议：CMD_MENU=1 打开菜单、暂停且外存事务计数停止；
  CMD_MENU=0 恢复游戏、事务继续，fault=false、save_error=0。
  证据 board/doom_menu_roundtrip/report.json。
  此项直接测试与上位机 ESC 共用的协议路径，不等同物理键盘/无线手柄端到端测试。
- 马里奥 super-mario-advance-4.gba：启动动画、标题和 START 响应正常；
  本次未覆盖新建存档/完整关卡。证据 board/mario_regression、mario_title_input。
- 宝可梦 pokemon-emerald-cn.gba：标题、继续游戏菜单、读取原存档进入未白镇地图；
  未执行游戏内保存。仍显示 RTC 电池耗尽提示，本次不涉及 RTC 修复。
  证据 board/emerald_*，其中 emerald_continue/frame_05.png 为读档后地图。
- 四份 SAV 的大小、文件内容 SHA256、目录记录、簇链及 MBR 在回归前后完全一致。
  宝可梦两份外层快照 CRC 正确，generation=3/4，各有 28 个有效游戏段。
  这是已有存档保护/读取回归，不声称本次验证了新增存档或断电持久化。

以上只是启动、第一关和输入的有限实板验收，未验证完整通关或音频听感/速度。
宝可梦标题切换期间 audio_underruns 曾增加，不能将音频仿真通过描述为实板无音频问题。

## 镜像与数据保护

- 正式 Flash 和游戏中心当前发布包保持原样。
- 实际已加载的是 build/doom_diagnosis/plain/k9gba.bit，BUILD_ID 6b0ad002，
  从源码完整综合/布局/布线产生，不含额外调试端口，不是 ECO 修改网表。
  setup WNS +0.274 ns、hold WNS +0.025 ns；IWRAM=8、EEPROM=2 完整容量检查通过。
  SHA256：796fb60d47c784c10d0eb829e221f27753336b8bea427f812b6881384fc10767。
  完整日志/时序/DRC 在 plain/，program_plain_console.log 确认临时 JTAG 加载成功。
- candidate/ 的 6b0ad001 额外调试版、minimal/ 和 eco/ 尝试未通过布局/检查，
  从未加载到板上；不得作为可烧录镜像。plain/ 成功结果取代这些失败尝试。
- 现有四份 SAV 已读取备份到 build/doom_diagnosis/saves_before_jtag，
  回归后另存至 saves_after_regression，并逐项比较一致。
- 正式 build/gba/k9gba.bit SHA256 仍为
  8944fb5297a6ad496c901b773839e974b1da62ae175be9e1e3be321b4fcf3161，
  gba_build_manifest.py --check 通过；游戏中心发布包仍为 wireless_20261129_v2。
- 临时配置在掉电/重新配置后消失，切换其他机型后再回 GBA 也可能加载旧 Flash 核。
  本次未固化 Flash，也未替换游戏中心的一键固化包。

生产修复位于 scripts/prep_gba_src.py，后续生成 GBA 源码会自动包含两处门控；
已验收 build/gba/frozen 保持不变。正式发布前应另走现有封存、打包与固化流程。

## 提供手工固化 BIN（2026-11-29）

已按用户要求离线导出 build/doom_diagnosis/plain/k9gba.bin（2,192,012 字节），
来自同一实板验收 BIT，配置同步字后的载荷逐字节一致，BUILD_ID 6b0ad002。
BIN SHA256：30bc2fceb69a27075ded1a880c77569dd74bd237a213a354207baa7c39b11027。
这是槽内相对地址镜像，实际写入 GBA Flash 槽 0x00800000，不是全片合并镜像，
不能写到 0 覆盖 NES 启动核。导出未连接或写入硬件，游戏中心默认发布包仍未切换。
