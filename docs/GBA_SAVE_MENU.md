# GBA 原生菜单与持久存档

2026-11-29：GBA 6b0a0005 已通过JTAG验收；Flash仍为6b0a0003，断电/从Flash切核
不会保留本轮加载优化。板级验收状态以 HANDOFF.md 顶部为准。

## 使用方式

- 新版三个核心共享 /rom 的实际目录顺序，识别 .nes/.gb/.gbc/.gba，最多512条。
- GBA 位流使用 Flash 0x800000。≤7.5MiB 驻留SDRAM，较大ROM采用只读SD分页。
- ESC 或「板上菜单」暂停 CPU、PPU、APU、DMA、定时器，不清空RAM或复位CPU。
- 「继续游戏」恢复现场；F5 才是复位。切换游戏/核心、管理SD前等待存档完整落盘。
- 新游戏中心统一导入/删除/启动与以太网手柄；Q/E 为 GBA L/R。
- 新卡没有 /rom 时菜单仍可启动；首次上位机导入自动创建目录。卡必须为FAT32。
- 误命名为.gba的ZIP可由上位机自动读取：要求仅一个有效.gba成员，忽略__MACOSX/._元数据，解压上限32MiB；歧义、多ROM、加密、损坏或非法头部会在写卡前拒绝。保留外部文件名和源文件，写入SD的是原始ROM，不是ZIP。

## 存档语义

GBA卡带SRAM/Flash128KiB、EEPROM8KiB通过普通FAT文件保存：
/rom/<ROM CRC32的8位大写十六进制>.SAV。这是 K9 双快照容器，**不是可直接
交给其他模拟器的原始 .sav**。同一ROM改名不影响存档，内容改变则使用新的CRC。
CRC32不是密码学唯一标识，容器另验证ROM尺寸和backup类型。

文件263168字节，两个257扇区槽，各为512字节header+128KiB payload。
每次写非当前槽，逐扇区读回计算payload CRC，再最后写header并读回校验。
启动优先最新有效代，header或payload损坏时回退旧有效代；两槽都坏则报错并停机，
不自动抹档。EEPROM未用payload填FF。新文件必须连续分配，不能覆盖其他文件。
现阶段碎片化SAV会安全拒绝，ROM本身仍支持碎片FAT链。

**游戏内先执行保存，再按ESC，等上位机显示存档已同步后才能断电。**
绿宝石已有记录时需完成“是否保存”及“覆盖原有进度”两次确认，并等待游戏完成保存。
ESC只把已写入卡带RAM的数据同步到SD，不代替游戏内保存，也不是即时状态。
上位机“卡带数据已同步SD”不代表游戏已产生新进度；游戏内尚未保存时也可能显示同步。
宝可梦“内置电池已耗尽”提示的是RTC时钟功能未实现，不等于进度保存失败。

不每秒写整个快照，避免游戏中周期性冻结；不承诺随时硬断电保留最新进度。
FAT32不是日志文件系统，新文件分配中途掉电可能泄漏未发布簇，双快照也不能
保证SD控制器任意掉电原子性。暂无RTC、即时状态存档、存档导入导出UI。
NES/GB/GBC的电池存档持久化不由本次GBA保存引擎实现。

## 协议与调试

- PING的46..47为ASCII G4，代表四系统原生目录顺序；NES/GB也有此标志。
- GBA 0x70/0x75返回128字节：84 backup类型，85 dirty，86保存中，87错误码，
  88..91 generation，92..95 ROM CRC，均小端。
- 6b0a0004增加96..99 SD缺页暂停周期、100..103运行周期（66.667MHz）、
  104..107 DMA声道A消费样本数、108..111 A声道FIFO耗尽数。均32bit，差值取模；
  系统周期约64.4秒回绕，采样窗口须短于此值。计数不是原机CPU速度认证，
  FIFO计数只覆盖声道A，HDMI实际声音仍需试听。
- 0x76请求显式保存，请求跨忙状态锁存。完成须dirty=0、active=0且error=0。
- 0x30/arg0=1打开菜单无回复；arg0=0续玩有回复。不要等不到开菜单回复而重试复位。
- 0x52只在暂停且总线排空后提供物理SDRAM读回，不支持运行中偷读。
- 新版正式菜单不再使用旧实验0x20/21/22/73/74加载流程。

## 回归与验收

离线：sim_gba_native.ps1、sim_gba_platform.ps1、sim_system.ps1、
tests/test_gba_host.py、tests/test_gba_manager.py、tests/test_gui.py。
sim_gba_eeprom.ps1额外验证生成的真实串行EEPROM+混宽XPM，覆盖最高地址、
6/14bit地址、soft reset保留与维护byte口；这不等于游戏DMA整条板测。

原创测试ROM由 scripts/build_gba_persistence_demo.py 构建，不含第三方游戏资源。
SRAM mailbox含启动次数、A键次数、每可见帧ROM循环吞吐和帧计数。
tests/board_gba_native.py preflight只读预测FAT分配并保存写前sector；
exercise验证暂停/续玩/快照CRC；重新JTAG配置后restore验证启动次数递增、A计数保留。
只用原创诊断做首次写入验收，不用用户商业游戏的存档当实验。

慢动作须比较同一ROM的CPU吞吐与实际游戏，不以独立PPU计数证明CPU原速。
旧板6b0a0002实测4182 loops/visible-frame；短延迟外存核心仿真参考11595。
二者不是同一硬件时序，也不是原机校准值，但已证实长外存路径显著限制CPU吞吐。
新版ROM L1避开CDC/SDRAM往返，实板三样本11596/11596/11595，中位11596，
对旧驻留4182约2.773倍。Mario4MiB使用驻留，不能将其与旧paged模式的差异
全部归因于L1；32MiB仍会有SD缺页停顿。原机速度、声音和全部游戏兼容性未认证。

实板证据位于build/gba/native_acceptance：exercise/restore验证启动次数、A计数、
ESC冻结与snapshot CRC；performance验证吞吐/F5；gui验证搜索框Escape/F5事件；
multiboot验证GBA→NES→GBC→GBA与存档恢复。Mario实际执行Save & Quit后，
重新JTAG配置仍显示File1 Continue、恢复3条命，截图mario_restore_file2.png、
mario_restore_success.png。原创32MiB196584次比较零错、16轮暂停重启全通过。
tests/board_gba_performance.py对同一原创ROM做三次驻留吞吐采样，并测试F5；
tests/board_gba_cache.py识别新菜单，使用F5/续玩替代旧实验0x22重启。

## 加载与音频回归

2026-11-28的6b0a0004仅JTAG验证，Flash仍为6b0a0003以保留已验收回退版本。
同一32MiB绿宝石加载34.141→29.891秒；19.859秒开场采样SD暂停占1.0872%，
DMA A新增欠载0。Mario4MiB驻留加载4.140秒；已进入实际关卡，19.953秒采样
SD暂停0、DMA A新增欠载0。转场曾出现欠载，未认证全部场景声音或原机速度。
PSG专用4MHz时基已修复，最终HDMI听感待现场试听。证据见HANDOFF最新节。

`milestone/gba-emerald-playable-2026-11-28`保留用户确认绿宝石可玩的原版本。
`tests/board_gba_latency.py --relaunch --output ...`记录SELECT到运行的真实耗时；
可用`--warmup 15 --start`在开场之后再采样。脚本结束回菜单并等待存档同步。
`tests/board_gba_sd_integrity.py snapshot/verify <json>`只读核对MBR、目录项、
ROM/SAV簇链及完整SAV散列，不覆盖既有基线。

`sim_gba_audio.ps1 -Source build/gba/frozen`测试真实SPI和生成的APU：
SPI读/写/读回含18ns MISO延迟；四个PSG声道频率、length/sweep/envelope、
DMA仍按CPU timer节奏取样。PSG只将时间累计除4，MMIO和DMA不降频。
对旧生成源跑同一测试应失败，避免用没有覆盖错误的测试宣称修复。

大ROM每次启动仍完整读文件、计算CRC32和识别backup签名，以保留现有SAV身份
并检测直接换入的ROM内容。不以文件名/长度代替内容校验，也不擅自裁剪32MiB。

2026-11-29的6b0a0005把启动读取改为簇内CMD18连续读/CMD12停止；簇边界按FAT链
重新寻址，因此不要求ROM连续分配。每块排空后才继续，复用原单扇区buffer；
CRC32、GBA头校验和backup签名随SD字节流计算，不再二次串行扫描。SPI仍为
22.222MHz，运行期cache miss仍使用CMD17，未加速存档写入或更改存档格式。
同一32MiB绿宝石从29.891/29.922秒降到15.359秒，两次独立JTAG启动测量一致，
约缩短49%；CRC仍A4BB8693，继续使用/rom/A4BB8693.SAV。

## 绿宝石存档专项验收（2026-11-29）

用户反馈保存异常，本轮尚未复现，未修改存档RTL或认定根因。测试前全量备份既有SAV；
原绿宝石容器有效，但游戏payload全FF。实际游戏内首次保存、再次覆盖保存均成功，
K9 generation1→2→3、游戏内部counter1→2；两次JTAG清空FPGA状态后都能继续游戏。
第二次恢复继续页显示0:04并进入原家中场景，最新128KiB与恢复RAM逐字节相同。
最新payload两组各14段checksum均有效，两K9快照CRC和两FAT镜像链均通过；
MBR、14条目录项/尺寸/簇链不变，其他SAV全文散列不变。未做物理断电试验。

`tests/board_gba_emerald_save.py <新输出目录>`通过正常菜单暂停/同步后备份所有SAV，
生成目录/簇链/MBR散列及绿宝石快照、游戏分段checksum报告；拒绝覆盖既有证据目录，
不执行raw SD写入。证据在build/gba/burst_acceptance，最终final_verification.json。
