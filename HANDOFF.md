# 2026-12-05：SNES 音频部分改善（用户要求停止，遗留TODO）

- 用户反馈旋律失真、音量小、左右声道异常。已复现 Vivado 2019.1 高斯系数查表综合偏差：
  自制 BRR 方波 RTL 峰值 28020，旧综合网表只有 10121，波形不同；HDMI 传输 320 个样本顺序/左右/位宽检查通过。
- scripts/prep_snes_src.py 将 Gaussian 512x12 系数表显式放入 LUT ROM，保留原一级查表延迟；不改 third_party。
  四种 BRR 滤波、正负样本、非整数音高、不同左右音量：修复网表与 RTL 共129个稳态样本完全一致。
- 新增 tests/tb_snes_audio.sv、scripts/test_snes_audio.py；复现命令 python scripts/test_snes_audio.py --synth。
  证据 build/snes/audio_test/result.json、audio_regression_allfilters.log；旧错误样本 audio_net_samples.txt。
- 候选6b140815构建/时序通过，已JTAG下载并从SD启动SMW，loader无错误；未再截图。
  LUT20852（+90）、BRAM75/75、DSP27；setup+1.397ns、hold+0.030ns。
  镜像与报告 build/releases/snes_audiofix_20261205。Flash/默认发布清单仍为下节版本，未固化。
- 用户试听结论：“有改善，但仍有异常。先这样吧，记个TODO。结束”。已停止调试；
  后续需继续排查残余音频问题，不能把RTL/综合网表一致等同于实机音频全部修复。
- 0.5秒 SMW 仿真只覆盖音频上传阶段，未据此宣称游戏声音验证通过；实机需用户试听。

# 2026-12-05：SNES 已固化，存档与四面键收尾完成

- SNES `6b13fc50`，Flash `0xC00000`；NES 菜单 `6b13f025`，Flash `0x000000`。
  两槽均备份、全槽回读、保护尾部校验通过；从 Flash NES 菜单选 SMW 自动切 SNES 通过。
- 当前板上运行 Super-Mario-World.smc；GB/GBA 槽未写。NES 保留 Zelda II CN 修复。
- 存档复用 gba_save_store：/rom/<ROM CRC32>.SAV，263168字节双快照，CRC验证及损坏回退。
  游戏内保存后返回菜单，等至少3秒再断电；切游戏/重启/主机SD访问自动等待flush。
  自制 battery ROM 首次写5A、保存generation2；Flash重启后恢复5A且generation仍2，证明恢复后未重新初始化。
  原始记录 build/snes/battery_first.log、battery_reboot.log；生成的测试ROM和测试SAV已从SD移除。
- 暂停通过 BUFGCE 停核心，SDRAM/SD保持工作；恢复留31主时钟重新取数。
  定时SDRAM仿真验证CPU/WRAM/DMA/双人串行输入、完整57344像素、存档维护读写及暂停恢复。
  SNES保存适配仿真验证128KiB全字节恢复、命令期间flush、CRC坏副本回退；菜单/host/firmware测试通过。
- 横条由显示缓存链路修复：寄存写地址/数据，XPM双口RAM使用WRITE_FIRST；修复后板上6次整帧纯红一致。
  用户已确认画面可以，并要求后续不再截图；最终存档版本未再抓图，音频与更多游戏兼容性由试玩反馈。
- ESP32 2.4.0 已下载且hash校验通过，网页A/B/X/Y/L/R，横屏圆摇杆；BLE双人席位逻辑未改。
- 最终LUT20762/32600 (63.69%)，BRAM75/75，DSP27；setup +2.255ns，hold +0.032ns。
- 发布 build/releases/snes_20261205（含四核便携清单、ESP、源码）；默认host清单已更新。
  独立游戏中心 build/game_center/K9GameCenter-Windows.zip 已重打包，支持SNES固件文件选择。
- 不支持增强芯片及完整512/隔行模式；PAL仍用NTSC主时钟；USB直接上传ROM存档不落盘。
  源码来源/限制见 docs/SNES_PORT.md。备份在 build/snes/deploy_{snes,nes}_final。

# 2026-12-05：NES 塞尔达中文版竖纹修复已固化

- NES 新版 `6b13d9c8`，用户确认室外画面通过；Flash NES 槽全槽回读及启动版本核验通过。
- 精确 CRC/长度识别该汉化 ROM，兼容独立 CHR RAM；普通 N163 不变，使用现有 SDRAM，不增 BRAM。
- `scripts/prep_nes_src.py` 在构建时生成 cart 补丁；详见 `docs/NES_ZELDA_CN_20261205.md`。
- 原槽备份 `build/zelda_diag/flash_deploy/nes_before.bin`；默认发布清单已更新 NES。GB/GBA/ESP 未改。

# 交接单（HANDOFF）

## 2026-12-05：独立游戏中心与横屏网页（ESP 2.3.0）

- 用户要求加快收尾，已完成：固化窗口可选择 BIT/BIN 和目标 NES/GB/GBA 槽，也支持
  相对清单目录的三核 JSON。BIT 自动提取配置数据，检查 XC7A50T IDCODE、长度，
  确认后文件变化会拒绝；沿用原槽备份/写前核对/全槽回读，单文件不自动重启。
- 独立分发 build/game_center/K9GameCenter-Windows.zip，解压整个目录运行 EXE，
  无需 Python/Vivado/工程目录；不含ROM和FPGA镜像。当前用户 LocalAppData 下存备份。
  在系统 TEMP 作为工作目录启动/退出通过，91项host测试通过。
- ESP 2.3.0 已下载并Hash核验。网页横向整屏，竖屏时CSS旋转，禁止滚动；圆形摇杆
  支持拖动、斜方向、多点A/B、松手/失焦归中；全屏按钮在浏览器支持时锁定横向。
  844x390、667x300、568x250、390x844均所有按键可见，旋转前后摇杆方向和释放通过。
- 发布包 spi_gateway_20261205_v3；沿用原FPGA三槽。2.2版双人已由用户在魂斗罗
  确认网页+BLE独立控制；无需再重复刷FPGA。手机刷新网页使用新布局。

## 2026-12-05：USB 提速及网页/蓝牙统一双人（ESP 2.2.0）

- 当前 ESP app 已下载并 Hash 校验，版本 2.2.0；无需再刷 FPGA。三槽原 SPI 镜像、
  GBA 缓存/真机节拍/资源均不变。发布包 spi_gateway_20261205_v2。
- SD 长测 write 201.3/read+compare 271.7 KiB/s，4 MiB 完整比较；实际 GUI 导入验证
  2 MiB+19 bytes 18.783 s；所有临时文件已删除，原目录/链/MBR/存档快照一致。
- 修复 Windows pyserial 每次读取都重配端口造成的 USB 控制字节混入：仅 timeout
  变化时设置。8 MiB/16384 扇区零重试、零杂字节。ESP 不再因 SOF 提示 false 丢应答。
  CRC 查表/复用、SPI polling DMA、按时间让步；host 滑窗和 GUI verify 流水化。
  缺失最早应答时限制窗口跨度，确保同序号重试仍命中 ESP 八条缓存。
- 用户随后报告两个输入都控制 P1：改统一席位，BLE 源0/1、网页源2..5，共享 P1/P2；
  USB 调试源6不占席位。多余输入等待、断开补位、存活玩家不换号。网页显示玩家号。
  用户已确认魂斗罗网页＋蓝牙两边独立控制成功。当前 BLE=P1、用户网页=P2。
  不要为补测试打断用户游戏；两网页和两实体 BLE 的完整游戏实测未单独确认。
- 原生测试覆盖30种有序来源组合、路由/等待/断开重连/USB不占位；87项Python通过。
  持续写SD下网页输入观测 P50 12.17/P95 23.04/max35.14 ms（含USB状态回读）。
- 本次不是 USB 满速：当前单扇区 CMD24+8MHz SPI 为主要限制，用户接受当前写速。
  性能长测在2.1.0完成，最终2.2.0保留该传输路径，仅新增统一席位。详细证据见
  docs/USB_SPEED_20261205.md、build/usb_speed_20261205/final_acceptance.json。

## 2026-12-05：ESP32-C3 SPI 网关已固化

- 用户授权 FPGA/ESP 实现并下载；原接线 GPIO4/5/6/7/8 → N4/P4/M6/L5/L3，
  分别 SCK/MOSI/MISO/CS#/READY，8 MHz mode 0。FPGA 删除 Ethernet/UART 手柄前端及
  200 MHz 专用 MMCM；保留 K9G 命令、GBA 四路缓存和原机节拍。
- ESP32-C3 SuperMini 原生 USB COM7，固件 2.0.0（最终 esp_build8/flash8）。
  AP K9-Gamepad / k9gamepad，192.168.4.1；BLE 双座位实现，实体手柄当前 0 个。
  100/15 ms 被动 BLE 扫描修复连续扫描导致热点 WPA 握手超时。
- 三槽均已持久下载/整槽回读：NES 6b13796c、GB 6b137d21、GBA 6b0ac009。
  GBA ID 沿用 paced 版，但新 SPI BIN 哈希不同，必须用发布清单判别版本。
  当前返回 NES 菜单，PC WLAN 已恢复 MTK-SDR，来源按键全释放。
- 全部布局布线时序通过；GBA 27818 LUT/18180 FF/73 BRAM/47 DSP/2 MMCM，
  setup +0.722 ns、hold +0.017 ns。NES +1.188/+0.025，GB +2.613/+0.057。
- 实测网页与 USB 来源独立释放/超时，菜单上下，P50 6.03/P95 17.63 ms（含回读）。
  USB SD 写 124.9/read 161.9 KiB/s；512 KiB 临时文件往返校验并删除。
  BIST 64 KiB 零错，MEM_READ 2048，P1/P2 输入、四种游戏启动/截图均通过。
  宝可梦开场 30 秒 59.4104 fps，SD 暂停 0.5199%，A 新增欠载 0，与名义节拍一致。
- MBR、21 项目录/链、六份 SAV 哈希迁移前后不变；宝可梦 generation6。
  build/spi_gateway_20261205/flash_deploy 保存原三槽双读备份、部署报告；
  esp_before_4mb.bin 是原 ESP 完整备份，普通更新保留 NVS。
- host 默认自动 USB，显式 --port COM7；gba/profile/probe/firmware 都已支持。
  prepare_wireless.ps1 保留名字但现在构建/审计 SPI；不会写硬件。
  发布包 build/releases/spi_gateway_20261205_v1、host/firmware_release.json 同步。
- **未验收**：手机真实触摸/后台释放、两只实体 BLE 手柄同时接入/重连/射频共存、
  完整断电重启。不可把软件双座位或两网页测试说成两实体蓝牙已通过。
  详见 docs/SPI_GATEWAY_20261205.md 和同目录 JSON/日志。

## 2026-12-04：GBA真机节拍校准已上板

- 在四路缓存版基础上新增均匀有理数时钟门控，GBA_ORIGINAL_PACE默认1。
  物理17.1875/51.5625/68.75MHz及SD SPI不变，有效核心16.777216MHz。
  每41/42个源周期跳过完整1:3时钟组，23-bit累加器，无帧尾集中等待。
- 暂停语义分开：bridge/video使用包含调速间隙的paused；runtime维护/
  存档使用request_paused，避免单周期调速错误授权内存访问。
- 新bit 6b0ac009已临时JTAG；宝可梦原generation5在实验室外运行。
  180秒PPU59.72595fps，三次早期缺页共1.894ms；后149.864秒零缺页/
  暂停，59.727521fps（目标59.72750057），音频A13378.958请求/s，新增欠载0。
  128次运行期内存读均拒绝，菜单暂停/维护读/恢复实测通过。
- 整片28864LUT/19876FF/73.5BRAM/47DSP，setup+0.480ns、hold+0.053ns、
  pulse+0.264ns；门控CE单独STA通过，23个相位寄存器、零黑盒、RAM8/2。
  73主机测试、长周期精确节拍/实际MMCM/4500次门控bridge检查、平台/
  native/save回归及宝可梦真实核心启动3游戏帧仿真通过。
- 六份SAV哈希、21项目录记录/簇链、MBR前后相同；按键释放、fault/save_error=0。
  **仍是易失JTAG，Flash保持6b0af007**；没有更改NES/GB/默认发布包。
- bit: build/gba_pace_20261204/full/k9gba.bit；SHA256
  7a0ae7da67f0f79bf7b57d6f36bd48eb142b26e8ead1ae3f82851b35765b316a。
  sealed/check及独立routed验证完成。说明docs/GBA_ORIGINAL_PACE_20261204.md。
  本次校准名义模拟节拍，不是外部晶振频率测量、逐指令精度或HDMI音频认证。
  host/gba_profile.py测本版使用--clock-profile original。

## 2026-12-04：四路 ROM 缓存实板 A/B 已通过

- 分支 codex/gba-low-resource-performance；新候选 `6b0af008` 已临时 JTAG
  运行。4 MiB 数据缓存不扩容，改为2048组×4路、成功填充后轮转替换。
- 同一宝可梦 ROM CRC A4BB8693、同一generation5、同一实验室外读档落点
  各120秒：缺页31918→22，SD暂停14.116%→0.0114%，PPU52.55→61.18fps，
  A通道新增欠载均0。新版本22次缺页均在前25秒，之后约95秒零缺页。
  另一次门口附近180秒预热后零缺页/暂停。旧版回切已复现慢速。
- 实测单次冷缺页约548us：等首字节256us、传输262us、填充30us；因此优先
  降冲突有效，未改SD时钟或4bit总线。未采集miss地址trace/HDMI音频。
- 整片28909 LUT（比007多74）、19862 FF（多183）、73.5/75 BRAM（不变）、
  DSP47。Setup+0.318ns/hold+0.034ns/pulse+0.264ns，RAM保留8/2，DRC无错误。
- 缓存373/746检查、WAYS1/2/4完整内存路径、平台/native/save回归、71主机
  测试及宝可梦真实核心启动3帧仿真通过。细节和限制见
  docs/GBA_ASSOC_CACHE_20261204.md，证据build/gba_assoc_20261204/。
- 当前板上008在实验室门口运行、fault/save_error=0、generation5；六份SAV
  内容、21项目录记录/簇链和MBR在JTAG往返前后完全一致。
- **Flash仍为007**，未改NES/GB和默认发布包；掉电/跨核会回旧版。当前
  保留17.1875MHz，零暂停约快真机2.45%，不是精确原速认证。可直接试听。
- 候选bit：build/gba_assoc_20261204/full/k9gba.bit，SHA256
  5a4412ab3779a89e0a2783ac08777d29312bc7aaab8288fa9a6a9e233c53f028。
  accepted_build.json已封存并复核，后续固化先完成听感/更多场景验收。

## 2026-12-04：性能版固化与宝可梦 BGM 变速定位

- 当前分支 codex/gba-low-resource-performance。release 6b0af007 已固化 GBA 槽 0x800000，完整槽读回、尾部保护及 Flash 启动通过；NES/GB 未改。备份/报告：build/firmware_deploy/gba_perf_20261204_192606/。
- 用户进入宝可梦后报告音乐逐渐慢再变快。本轮只读 0x70 两次采样（180s/120s），SD pause 8.39%/8.63%、单次缺页均约550us、A FIFO 新增欠载均0。PPU约56fps，与SD暂停预测一致。
- 按FPGA计时的音频速率与SD pause相关系数-0.999997；扣除暂停后A采样节拍稳定。主因是缺页冻结整机造成模拟时间伸缩；不能据A通道计数排除全部音频问题。
- 优先补miss地址/替换tag和分段延迟，再比较缓存策略；单SPI提频收益有限，4-bit的DAT1/DAT2接线未确认。详见 docs/GBA_AUDIO_DIAGNOSIS_20261204.md。
- 本轮定位未暂停/重启/切游戏/烧写；结束仍运行6b0af007、ROM CRC A4BB8693、fault=false、save_error=0、generation5。尚未修复或做新固件A/B。

最后更新：2026-11-29。新接手的人先读本文件，再读 README.md 和 docs/PROTOCOL.md。

## 最新：游戏中心默认固化包已接入 DOOM 修复（2026-11-29）

- 用户要用游戏中心一键固化，已新建 build/releases/doom_fix_20261129_v1，
  host/firmware_release.json 现选择该包。GBA 为实板验收的 6b0ad002；NES 6b0b9fcc、
  GB/GBC 6b0ba2c3 和 ESP32-C3 1.0.1 文件复用旧 v2，哈希不变。
- 新包 GBA BIT/BIN 配置载荷一致；额外离线打开其 routed.dcp 核验 UART N4/LVCMOS33/
  上拉/两级同步器/输入不绕过同步器、零黑盒、IO DRC 通过，setup +0.274/hold +0.025ns。
  独立来源哈希/封存记录和日志随包保留；不冒用 build/gba 的旧 accepted_build.json。
- 默认与包内 manifest 逐字节一致，firmware.load_release() 完整三核校验通过。
  固化模块18项、发布检查8项单元测试通过。旧 v2 包和 previous_firmware_release.json 保留。
- 仅本地打包/切换，未连接/重配置/烧写板卡，也未改 SD。用户自己点击游戏中心固化。
  重新打开固化窗口，确认 GBA 显示 6b0ad002；先保存、Esc 同步、停菜单。
  之前章节“未切游戏中心包”描述的是当时诊断阶段，已由本节取代。

## 最新：DOOM GBA 黑屏修复与实板第一关验收（2026-11-29）

- 根因：HALT 只冻结 CPU，但内存模块仍重复接受 CPU 保持的请求，导致 BIOS
  IntrWait 唤醒后丢失/错读标志，主循环不返回。旧板黑屏采样无新增 ROM miss/SD 暂停，
  不是当时持续 SD 吞吐不足。scripts/prep_gba_src.py 仅门控内存入口 rom_en/ram_cen
  与 ~halt，不停 DMA/GPU/定时器/IRQ，不改 ROM/BIOS/上游仓库。
- tests/gba_intrwait.S + sim_gba_intrwait.ps1：完整渲染器/XPM，交替 SWI04/05 四次
  返回/中断及 r4 保存检查 PASS（1601783 cycles）。修正 tb_gba_core.sv 将 SWI 正常
  预取当异常的旧检查，并避免外存模型重复收请求。36 项 host、7 组平台及音频/SD 仿真 PASS。
  DOOM CPU/MMIO 长仿真 1200 万周期正常结束，无 Fatal/ERROR；渲染器简化，非视频验收。
- 已完整编译 plain 候选并临时 JTAG 加载到唯一 XC7A50T，BUILD_ID 6b0ad002；
  setup +0.274ns、hold +0.025ns，IWRAM8/EEPROM2，无 ERROR/CRITICAL WARNING。
  build/doom_diagnosis/plain/k9gba.bit SHA256
  796fb60d47c784c10d0eb829e221f27753336b8bea427f812b6881384fc10767。
  先前 candidate/minimal/ECO 失败镜像未部署，不要混用。
- 实板 DOOM 标题/菜单/第一关正常，右转与开枪有响应，弹药50→49；framebuffer证据
  build/doom_diagnosis/board/doom_*。ESC 等效菜单协议暂停/恢复及外存停止/继续 PASS。
  马里奥标题/START、宝可梦从原档进入未白镇地图 PASS，非全流程兼容/听感验收。
- 四份 SAV 在 saves_before_jtag 与 saves_after_regression 的内容哈希/目录记录/簇链及
  MBR 完全一致；宝可梦 generation3/4 外层CRC及各28个游戏段有效。未新建/覆盖存档。
  RTC提示仍在，宝可梦切标题时 audio_underruns 有增加，不声称音频完全正常。
- 未固化 Flash、未切游戏中心发布包；正式 build/gba/k9gba.bit 及其封存检查仍保持原样。
  当前修复只在易失 JTAG 配置中，掉电/重新配置/跨核再回 GBA 可能恢复旧版。
  详见 docs/GBA_DOOM_DEBUG.md；正式发布需另走封存、打包、固化流程。

## 最新：ESP32-C3 独立供电控制台调度修复1.0.1（2026-11-29）

- 用户反馈电脑USB供电能连手柄，充电器不能。已确认源码缺陷：IDF5.5.2 USB VFS
  无主机SOF时read立即返回-1；优先级2的REPL在linenoise返回NULL后无休眠重试，
  会饿死优先级1的BTstack主任务。C3单核、USB控制台开启，和现象吻合。
- 新增firmware/esp32_pad/main/k9_console.c/h，在项目内覆盖linenoise弱读取初始化
  钩子；错误/EOF时休眠20ms且至少1 tick，成功读取直接透传。钩子在控制台任务启动前
  安装，覆盖无主机冷启动，保留USB日志/命令及GPIO4 UART，不改SDK/Bluepad32。
- 应用版本1.0.1，683072bytes，完整编译成功；ELF/map确认强钩子来自k9_console.c，
  SDK弱实现被丢弃。SHA256 8fe0451d609baafda552fb4874dfc7f728533f9bfa290cd8b57df8f5f6219dd4。
- tests/test_pad_console.py用生产C源码+MSVC原生桩验证1000次断连错误、EOF、正数读取
  恢复、最少1 tick、初始化hook与fcntl失败路径PASS；发布日志门槛8项及git diff --check PASS。
- 新建独立发布包build/releases/wireless_20261129_v2并激活；三核FPGA镜像复用已验收
  版本、GBA seal/check通过。未重新编译或写FPGA/SD，旧v1包保留。
- 已用scripts/flash_esp32_pad.ps1 -Flash -Port COM7烧录同一C3（MAC尾7b:bc），
  bootloader/应用/分区表三次Hash verified及K9_ESP32_FLASH_PASS。烧前后0x9000起
  0x6000字节NVS备份哈希一致，配对信息未擦除。证据build/esp32_headless_20261129/。
- USB下34秒两次list_devices保持Xbox在线；另执行restart，日志确认板上App version
  1.0.1并自动重连到玩家1。该次首轮加密失败/0x3e后自动重试成功，未清配对；
  保留原始日志restart_usb.log，不声称每次首次连接都成功。观察无panic/watchdog。
- 物理充电器供电/断电冷启动尚未验收，需用户将C3拔离电脑后用充电器测试。
  不将USB复位或原生桩测试等同于充电器实测；也未验证FPGA接线与游戏按键。

## ESP32-C3 SuperMini 实际烧录与 Xbox 连接（2026-11-29，1.0.0阶段记录）

- 用户表示已通过游戏中心固化FPGA；本轮未独立核验FPGA版本，也未写FPGA/JTAG/SD。
- 实际设备COM7，USB 303A:1001，ESP32-C3 QFN32 rev0.4，4MB XMC Flash，
  MAC 3c:0d:0d:57:7b:bc。先备份完整4MiB原Flash至build/esp32_flash_20261129_124419/
  original_flash_4mb.bin，SHA256 9a4b8a001b605d24bac52dfb157656d1f16ef8a06726842cd546046466378daa。
- 使用scripts/flash_esp32_pad.ps1 -Flash -Port COM7烧录wireless_20261129_v1发布包；
  本地SHA校验通过，bootloader/应用/分区表三次写后Hash verified，命令返回0并输出
  K9_ESP32_FLASH_PASS（该Write-Host标记不在Tee记录内，实际写后校验在flash.log）。
  应用1.0.0，683008bytes，SHA256 381c1aef2e7549df5d93021518cffd0647d366312dec2d432be069482ab68322。
- 首次硬复位后USB无响应，经esptool --after watchdog_reset read_mac及USB线状态释放后
  启动正常；USB日志确认ESP-IDF5.5.2、Bluepad32 5.0.0-beta1、K9 UART gamepad及BLE scan。
- 实际自动连接到Microsoft 045e:0b13 Xbox手柄，固件5.13.3143.0；重加密成功、
  HID service status=0、Device setup complete、K9: player 1 connected，list_devices确认BLE连接。
  这是本设备实际连接结果，不将上游建议的v5.15+当作本次必要条件，也不保证其他旧固件。
- 发现发布镜像运行时管理BLE service默认开启；通过控制台ble_service_enable 0持久关闭
  非必需开放管理服务，查询bp.ble.svc_en=0、bp.ble.enabled=true，手柄连接保留。未清配对/NVS。
  启动有一次经典蓝牙event-filter命令0x0c05 status1，之后BLE HID连接成功；未据此改依赖。
- 最后31秒观察无panic/重启循环；证据startup_after_reset.log、runtime_usb.log、
  final_runtime_usb.log及flash.log在上述备份目录。串口已释放。尚未实测GPIO4 UART波形、
  FPGA接线/按键/HDMI实玩，不将BLE连接成功等同全链路验收。

## 无线三核完整编译与发布准备（2026-11-29，阶段记录：当时未烧板）

- 用户要求把FPGA都编译好、准备做全。本轮已完成三核综合/布局布线/BIT/BIN，
  NES 6b0b9fcc：setup +1.391ns、hold +0.024ns；GB/GBC 6b0ba2c3：+1.650/+0.012ns；
  GBA 6b0a0006：+0.098/+0.010ns，29280 LUT、73.5/75 BRAM、47DSP。
- GBA初始因slice打包差24片失败；几种控制集/布局/面积方案实测无效后撤回，最终
  implement_gba.tcl仅新增opt_design -aggressive_remap，未改功能RTL/时钟/内存结构，
  未放宽时序或资源门槛。最终GBA seal/check PASS，bit SHA256
  8944fb5297a6ad496c901b773839e974b1da62ae175be9e1e3be321b4fcf3161。
- 三核routed检查均确认UART N4/LVCMOS33/上拉/两级ASYNC_REG、输入只到首级、
  零未解析黑盒、setup/hold非负，NSTD-1/UCIO-1零违规。GB日志的125条
  Synth8-5799三态转换和2条分阶段OOC Project1-486与旧accepted日志数量/类型相同；
  原日志未压低严重度，最终网表无黑盒且BIT生成通过。不声称三核零警告。
- 发布包build/releases/wireless_20261129_v1/含三核BIT/BIN、原日志/报告/哈希、C3
  应用/bootloader/分区表/地址表及许可。host/firmware_release.json已选此独立目录，
  游戏中心下一次固化会使用新版；这不表示板内已更新。本轮无JTAG/Flash/SD/ESP写入。
- 旧版完整本地镜像及GBA frozen/seal在build/pre_wireless_release_20261129/；
  rollback_release.json已验证可独立定位旧NES6b0a99a6/GB6b0a9cfa/GBA6b0a0005镜像。
- build.ps1新增-Core gba/all；scripts/prepare_wireless.ps1一键编译/验收/打包/选择
  （不烧录）。scripts/flash_esp32_pad.ps1默认检查当前包，显式-Flash -Port才烧C3，
  不重编译。C3重编译及image_info校验通过，应用SHA与上一节相同。
- 固化bootstrap改为传入通过manifest校验的NES镜像路径，避免未来重编译临时文件
  影响独立发布包；新增2项回归。UART/无线system/GBA shell仿真和映射回归PASS，
  host/GUI/FAT32/native离线回归PASS，发布日志门槛8项PASS。完整准备入口由分步实跑验证，
  未再次重复整套长时编译。硬件接线、BLE配对/重连、HDMI实玩仍待ESP连接后验收。

以下为本轮之前的阶段记录，若冲突以上节为准。

## 最新：Bluepad32无线手柄软件（2026-11-29，未接线）

- 用户要求ESP32-C3 Mini通过BLE连2020 Xbox手柄，再UART输入到四机型；优先直接使用Bluepad32。
  新增firmware/esp32_pad，固定上游d49ff7a（5.0.0-beta1）及BTstack子模块/patch；IDF5.5.2。
  上游列出C3 BLE支持、Xbox1914固件v5.15+。用户硬件未接，不能声称已配对或实际可玩。
- FPGA新增rtl/k9_uart_pad.sv，115200 8N1，10字节CRC8状态帧，10ms心跳、250ms有效帧超时，
  两玩家原子更新、菜单独立bit12；共享壳OR以太网输入，三核top均接入。Share=ESC，
  View+Menu长按0.5秒备用；保留网络键盘输入。默认C3 TX GPIO4→扩展exter_io2[0]/FPGA N4，
  内部上拉。N4不是排针序号；接线前核对H1物理位置，避免板载USB-UART R16冲突。
- UART仿真三时钟+波特偏差、CRC/断帧/停止位/超时通过；真实UART位流菜单/双路合并/
  长按/超时系统仿真通过，GBA Share保持游戏和flush屏障通过。C真实Bluepad32头文件映射测试通过。
  UART独立综合120/150/143 LUT、0BRAM、0DSP；不是完整布局布线结果。
  NES、GB/GBC、GBA完整顶层RTL展开检查均PASS；不等同于三核布局布线或实板验收。
- C3完整交叉编译出build/esp32_pad/k9_wireless_pad.bin，683008bytes，SHA256
  381c1aef2e7549df5d93021518cffd0647d366312dec2d432be069482ab68322，连续重复编译通过。
  最后审查补齐Bluepad32必需的connected/oob回调，避免扫描/连接时NULL调用；镜像已包含。
  scripts/build_esp32_pad.ps1默认只编译，-Flash -Port才烧ESP。未写本轮FPGA/JTAG/Flash/SD。
- GBA源码BUILD_ID预留6b0a0006。旧accepted_build/firmware_release未改；源码hash变化导致
  GBA旧seal校验失败是正确保护，不可重封旧bit来绕过。新三核位流仍须完整生成和实板验收。
- 上一轮已将GBA6b0a0005真正写Flash0x800000（下节历史“仅JTAG”文字已过时）；NES6b0a99a6、
  GB6b0a9cfa未改，三核Flash启动验证及SAV/目录/MBR核对通过，未物理断电测试。
  证据build/flash_deploy_20261129_1020/。固化GUI相关原有未提交文件已保留，本轮未改其逻辑。
- 使用/协议/默认键位/接线风险/测试命令详见docs/WIRELESS_PAD.md。本轮没有继续修复
  用户暂缓的“游戏保存马上ESC”问题，也不将新增Share菜单键宣称为该问题修复。

## 最新：连续读加载、绿宝石真实保存/恢复验收（2026-11-29）

- 新6b0a0005仅JTAG，两次重配验收；未写Flash，Flash仍6b0a0003。断电或从Flash
  自动切回GBA会回到旧固件。前版6b0a0004镜像备份build/gba_preburst_20261129。
- 启动ROM扫描改簇内CMD18连续读、CMD12停止，跨簇仍沿FAT链；消费者排空单扇区
  buffer才继续，不增BRAM。CRC/头部/backup签名改收字节时计算，去掉二次串行扫描。
  SPI仍22.222MHz（高15ns/低30ns），运行期cache miss仍单块CMD17，NES/GB默认不变。
- 同一32MiB pokemon-emerald-cn：SELECT到运行29.891/29.922秒→15.359秒，重配后
  再测仍15.359秒，约缩短49%。保留全文件CRC A4BB8693及原SAV身份；不是秒开，
  仍须全读32MiB以校验内容。证据build/gba/burst_acceptance/latency_burst_v1*.json。
- setup/hold +0.492/+0.021ns，29327 LUT、73.5/75 BRAM、47 DSP；manifest通过。
  bit SHA256 fb5ad0661ae9faec69b1c9c6c0f9b1d0a0a9ee6e76f827471d84768f744ba777。
- 用户反馈绿宝石保存异常，本轮未复现，未声称已找到/修复存档RTL根因。测试前全部SAV
  已备份，初始A4BB8693.SAV容器generation1有效但两份payload全FF，无游戏进度。
  旧版实际新游戏→游戏内保存→ESC产生generation2；新版覆盖保存完成第二次确认后
  产生generation3，游戏内部counter1→2。每次JTAG重配后都能识别继续游戏，
  第二次时间0:04，并已进入原家中场景（emerald_restored_playing3.png）。
- 最新128KiB payload与重配恢复后的RAM逐字节相同；两份K9快照CRC有效，最新payload
  28个游戏分段checksum全正确（两组各14段），两FAT的17簇链一致。最终MBR、14条
  目录项/尺寸/簇链均未变，除本轮有意测试的Emerald SAV外其他SAV全文SHA均未变。
  证据burst_acceptance/preflight、old_game_saved、new_game_saved、final及final_verification.json。
- 初次空档原因未确定，不认定用户误操作。ESC只同步卡带RAM，不代替游戏内保存/
  即时状态；游戏内需完成保存全部确认（已有记录时还有覆盖确认）再ESC等待同步。
  “内置电池耗尽”是RTC未实现提示，不等于坏档。GUI已澄清提示并新增状态文案测试。
- 实板32MiB cache196584次比较零错、30.672秒、16/16暂停重启PASS。
  native loader6checks（含碎片链/多块/部分末扇区/CRC/32MiB计数）、4类save_store各15checks，
  audio真实SPI三时钟/18ns MISO延迟/CMD18背压/CMD12后单读/CMD24写回及APU8项、
  platform、完整system（旧库/native/empty/missing/limit/bad-chain/oversize）全部PASS。
  host36项和GUI（含4种保存状态文案）收尾复跑PASS，git diff --check及manifest通过。
  未物理断电，未认证更多卡型；本轮未修改第三方tracked源码。
- 收尾GBA菜单暂停可继续：dirty=false、save_active=false、save_error=0、fault=false、
  generation3。未执行固件Flash发布，不要把JTAG验收等同于已持久安装。

以下为此前阶段记录，若冲突以上节为准。

## 最新：绿宝石里程碑、加载/音频修复已JTAG验收（2026-11-28）

- annotated tag `milestone/gba-emerald-playable-2026-11-28`指向c785184，未推送。
  原可玩bit/bin/seal/frozen保存在build/gba_milestone_20261128；Flash仍6b0a0003。
- 新6b0a0004仅JTAG：setup/hold +0.579/+0.025ns，29190 LUT、73.5 BRAM、47 DSP，
  bit SHA87425e848f3433cfff3d00a1290510f72ee7b06244901819b918b1fcfa046727，seal通过。
- 真实SPI改22.222MHz，高15ns/低30ns，保留下降沿至MISO采样的低相裕量。
  首次试验高30ns/低15ns在板读卡失败，已否决/回退，未SD写入；
  新测试增加18ns行为MISO延迟，防止理想零延迟SD模型掩盖错误。NES/GB实例默认不变。
- 同一32MiB绿宝石SELECT到运行：34.141→29.891秒，缩短12.45%；仍全文件CRC与
  backup签名扫描以匹配A4BB8693.SAV，不采用文件名/大小伪身份，也不裁剪ROM。
  开场19.859s：431次miss、SD停顿1.0872%、DMA A欠载0；证据latency_speed_v2.json。
- 已修正移植APU四个PSG声道缺失4MHz时基：只quarter tick累计，MMIO/DMA仍16MHz；
  同时避免增量被同周期非阻塞减法覆盖。真实APU八项pitch/length/sweep/envelope/DMA
  定向仿真PASS，旧源同测试失败。未编辑第三方tracked源码，只改生成脚本。
- Mario4MiB驻留加载4.140秒；实板进入File1/关卡（mario_level_confirmed.png），
  19.953s实关卡采样无SD暂停、DMA A新增欠载0，latency_mario_level_speed_v2.json。
  先前转场累计出现1736次欠载，不能宣称全部音频问题消除；最终HDMI听感待用户试听。
  PPU约59fps不是CPU原速证明，不宣称原机速度/全兼容。
- 原创32MiB196584次比较0错，30.703秒，16/16缺页暂停重启PASS，cache_speed_v2.log；
  CPU参考仿真11595，板上11595/11596，与既有L1性能一致。
- 新SD时钟下既有原创SRAM保存→JTAG重配→恢复/A键/续玩均PASS；独立两FAT/
  header和body CRC/latest generation对RAM一致。只有诊断SAV有意推进至20代；
  其他存档、MBR、14条目录项和簇链保持，speed_acceptance/save_clock_regression.json。
  最早first-creation journal因之前合法增加Emerald已过期，未绕过其保护；本轮另做既有
  文件baseline和SAV全文备份，用board_gba_speed_save.py执行单独验收。
- platform/native/audio/core仿真、host36项和GUI离线PASS；代码diff/manifest已检查。
  未烧新Flash，保留电源重启可回退的里程碑固件；不要把旧Flash误说成新版。
- 收尾再次绿宝石加载29.922秒，warmup/Start后19.875秒SD暂停0.7714%，
  DMA A本窗口新增欠载0（启动/转场此前累计56，不隐藏），latency_emerald_music_speed_v2.json。
  MBR/14条目录与簇链/所有SAV对本轮诊断后baseline一致，最终paused=true、dirty=false、
  active=false、error=0、fault=false、generation1，截图speed_acceptance/emerald_final.png。
  当前可从GUI继续绿宝石试听；新的SD卡/更多卡型与物理音频未认证。

以下为此前阶段记录，若冲突以上节为准。

## 最新修复：Emerald导入ZIP识别（2026-11-28）

- 用户的build/homebrew/pokemon-emerald-cn.gba实际为7282268字节ZIP，另含
  __MACOSX资源叉，并非坏的GBA ROM。源SHA256为88cbe026221d6350d7c095819f8560cdd1261cbca34e938f2c43750347a6b867。
- 上位机导入现在读取包内唯一.gba、忽略Mac元数据、限制解压大小并校验ZIP CRC与
  GBA头；多ROM/加密/损坏/非法头拒绝写卡，不修改源包。批量导入逐文件解压避免整库驻内存。
  GUI“导入文件/导入文件夹”和gba.py本地加载共用此逻辑，无需改RTL或重刷Flash。
- 网口实际新增/rom/pokemon-emerald-cn.gba，33554432字节逐字节读回PASS；
  内层ROM SHA256 1dfac09e1e6cbc9c269f84344d77f4c17a2fb7f3977aef4b61e551abd2769e2d，CRC A4BB8693。
  13条原目录项不变、两份既有SAV全文SHA不变、新分配簇不重叠、MBR不变。
- 正式菜单启动32MiB分页成功，frames1560→1679、无fault，Flash存档初始化generation1。
  收尾ESC暂停并确认无dirty/active/error；板当前改为Emerald正式菜单，不再是Mario。
  帧缓冲截图emerald_import_screen.png为游戏开场；不等于完整通关、音频或原机速度认证。
  证据build/gba/emerald_import_acceptance.json，复现tests/board_gba_import.py。
- 离线unittest共35项、GUI、FAT32、native测试及构建manifest全部PASS。

## 当前有效：GBA持久存档/正式菜单已发布并验收完成（2026-11-28）

- v9 GBA 6b0a0003已写Flash0x800000，NES/GB也已更新；真实GBA→NES→GBC→GBA
  自动切核加载和跨核存档恢复PASS，ESC暂停/继续原现场、GUI搜索框ESC/F5均通过实板事件测试。
- 原创SRAM跨JTAG重配恢复、独立SAV CRC/两FAT链/最新generation与RAM对比PASS；
  Mario Flash128KiB实际Save & Quit→ESC落盘→JTAG重配→File1 Continue→3命恢复已目视截图确认。
  证据mario_restore_file2.png/mario_restore_success.png，native_acceptance/mario_save_restore.json。
- 性能主因之一为ROM逐指令CDC/单字SDRAM往返；CPU侧L1后同原创驻留诊断
  11596/11596/11595（旧4182），约2.773倍，接近短延迟外存仿真11595。
  不代表所有游戏原速；Mario4MiB现驻留，与旧paged不能单因果比较。
  mario_final_level连续截图：4.0s时300、6.0s时297、8.0s时295、9.5s时292，
  真关卡计时推进、无fault；未做原机对照、音频或全兼容认证，勿宣称完全消除慢动作。
- 原生32MiB196584次比较0错，36.844s，16/16缺页暂停重启PASS，native_cache/result.json。
- GUI实机导入/启动/替换/删除隔离NES文件PASS（从GBA发起，含切回NES），无遗留临时ROM。
- 三槽均只擦0x220000并完整槽尾复核；原14文件与MBR最终SHA已PASS，
  额外GUI管理后original_files_after_gui_transfer.log也已14文件全部PASS。
- 本轮未做物理断电；重配验证清空FPGA状态但SD仍供电。持久化不是即时状态；
  用户必须游戏内保存后ESC等同步，不支持任意掉电保证。EEPROM最高地址串行/持久引擎
  分别仿真PASS，真实游戏DMA链路尚待更多板测。NES/GB电池存档不在本次范围。
- 完整system_release.log回归全部PASS（shell29、旧库两类、native两类、empty/missing/limit、
  bad chain/oversize），无Fatal/ERROR/FAIL；host14/manager8/GUI离线再次PASS。
- 源码/文档最终diff核对、git diff --check、构建manifest检查全部PASS；
  host14/manager8/GUI离线收尾复跑PASS，本次实现与验收脚本一并提交。
  build/第三方游戏与备份均不入库，第三方tracked源码未修改。
- 收尾只读网口复核：板停在GBA正式菜单，Mario CRC A44BA79F，4MiB驻留；
  paused=true、dirty=false、save_active=false、save_error=0、generation=4、fault=false。
  可从上位机“继续游戏”恢复；原始记录native_acceptance/final_board.json。

以下为本阶段过程记录，冲突时以本节为准。

- 18:55最新有效：v9已闭合setup/hold +0.470/+0.020ns，29107 LUT、73.5 BRAM、47 DSP，
  bit SHA d55198e1aa6456c1151ca382d91144fe29690a173da3e605d4a54d60ebeb4192。
  JTAG后exercise/重配restore全部PASS：boot1→2，A1保持→2；ESC期间CPU mailbox/PPU均冻结，
  resume不增加boot；独立SAV CRC/链/两FAT/generation与RAM一致。
  performance三样本11596/11596/11595（旧4182，同原创ROM驻留，约2.773倍），F5 boot3→4且A2保留。
  GUI搜索框真实Escape事件/worker/UDP暂停续玩PASS；F5板测为协议测试，GUI仅绑定+离线检查。
  正式GBA Flash0x800000已安全发布，只擦0x220000，镜像2192012bytes，完整4MiB槽尾复核相同。
  bin SHA a0cfa6aa81045eb8824844ae8aa4b891ebc498f0af2741f61a87fe6cdf8bf789。
  GBA→Jackal NES→Tetris GBC→GBA真实重配自动加载PASS，跨核boot6→7/A2保留，菜单文字检查PASS。
  32MiB新原生菜单cache回归session74537，native_cache.log；下一步Mario与最终原文件复核。

- 18:43接续：v8时序+0.740/+0.018ns且bit生成成功，seal后已JTAG。
  原创诊断首次自主FAT保存创建成功，generation1、两CRC正确；CPU未启动导致exercise失败。
  根因：menu_on=1时门控在boot loading握手完成前停钟，ungated boot计数却继续，
  核心看不到loading下降沿、gbaon保持0。top门控改为boot[3]后才允许暂停。
  v9 session79236、build_native_v9.log，18:36启动综合；**GBA Flash仍旧，不能发布v8。**
  tb_gba_core现使用真实BUFGCE+top启动时序，已观测loading完成和ROM执行，长回归继续。
  首写579扇区逐字节审计PASS（517扇区改变，仅文件514+两FAT+目录），原14文件/MBR SHA全部PASS。
  exercise重试需--existing-save，先独立验证既有SAV链/CRC和写前journal允许字节，禁止覆盖preflight。
  GUI补F5全窗口绑定，与ESC保持一致；host14/manager8/GUI离线再PASS。

- 18:19最新：v7布局/布线成功，但setup -5.104ns、hold +0.052ns，禁止上板。
  timing确认最坏为native_entry[0]→11字节LFN checksum展开→state（37级）。
  已改CORE4逐字节累加checksum（NES/GB不改），save头身份比较提前寄存。
  shell_checksum_sim.log全PASS，native_header_pipeline_sim.log runtime3+三种存档各15 PASS。
  完整v8 session42142、build_native_v8.log，18:17重新综合；板仍NES菜单，未GBA自主写卡。

- 本轮RTL/host已实现GBA原生FAT加载、双快照SAV、切换前flush、ESC现场暂停/续玩、
  四系统目录、GBA文字菜单、ROM L1。**尚未新GBA上板/GBA槽写入；NES/GB槽更新见下。**
- NES新版6b0a99a6、GB新版6b0a9cfa已通过JTAG和Flash，10条四系统菜单与GUI测试通过。
  NES setup/hold +0.676/+0.023ns；GB +1.585/+0.015ns。
- 17:43更新：NES0/GB0x400000两个Flash镜像均写入、逐块校验、全槽尾部保护复核通过。
  GB新版6b0a9cfa已JTAG和Flash启动；GB→Jackal NES→Tetris GBC→NES自动加载通过。
  GBA槽尚未写。两个镜像均2192012字节，只擦2228224字节，尾部逐字节保持。
- GBA v3 LUT超限、v4布局packing不足均未产有效新bit；v5因soft-reset CDC问题主动停止。
  现v6 session6689，17:53启动，18:02综合29482 LUT/72RAMB36+3RAMB18/47DSP，
  0 errors/critical，IWRAM8/EEPROM2通过；opt/place/route进行中。旧accepted_build不可使用。
  save/runtime sector四lane共享读、CORE4壳LFN单写LUTRAM、BCD顺序复用降低面积。
- 18:09更新：v6仍因packing失败（1365control sets），无新bit；v7 session20538
  从同源synth.dcp重试NoBramPowerOpt/remap/control_set_merge，已通过详细布局，正在post-place。
  scripts/implement_gba.tcl现拆分实现，resume检查源码时间且保留IWRAM/EEPROM/时序gate。
- F5时run仍高而CPU toggle复位会重放旧请求，bridge已将两端握手epoch一起复位。
  platform_softreset_fixed.log全PASS（bridge18），shell_serial_sim_v4.log全PASS，
  native_sim_banked_v2.log三种backup各15checks PASS；host14/manager8/GUI离线PASS。
  EEPROM真实serial+XPM另8checks PASS，含8KiB最高block、512B模式、soft reset保留、维护byte口。
- tests/board_gba_native.py preflight只读PASS：诊断CRC E458973F；预测SAV
  cluster5518..5534，LBA2171264起544扇区，metadata35sector写前备份已留存。
- 原SD文件/全部元数据与Flash三槽完整双读备份在 build/gba/native_backup/manifest.json。
  GBA槽尾offset0x280000..0x2e3aff有未知非FF数据，不可整槽擦除。
- 性能旧板4182 loops/frame；短延迟外存仿真11595，core smoke PASS。
  不是原机原速认证；新L1尚未实测。说明见 docs/GBA_SAVE_MENU.md。
- tests/board_gba_performance.py已补同ROM驻留吞吐与F5实测；board_gba_cache.py已适配原生菜单，
  不再向新版发旧0x22；两者待新GBA上板。GUI Escape窗口级绑定与事件worker板测待执行。
- 下一步：资源/时序→JTAG原创save→重配恢复→Mario性能→最小Flash擦除与三核切换→原文件hash复核。

## 历史已验收：GBA SD只读缓存（2026-11-28 15:01）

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
