# ESP32-C3 Mini + Xbox 蓝牙手柄（2026-11-29）

## 范围与兼容性

路径：Xbox 手柄 → BLE → ESP32-C3 / Bluepad32 → UART1 → FPGA 共享系统壳 → NES / GB / GBC / GBA。
菜单与游戏使用相同输入；现有以太网键盘/手柄保留，不需要游戏中心常驻才能使用无线手柄。
NES 可使用两只手柄；GB/GBC/GBA 只消费玩家1。玩家编号按首次连接的空位分配，
玩家1掉线不会把仍连接的玩家2自动改成玩家1，避免 NES 双人游戏中交换控制权。

直接使用 Bluepad32，不自行重写 Xbox HID。固定提交：

- Bluepad32 d49ff7afb30ea29317d913b1fdea4434515cfe6e（5.0.0-beta1，Apache-2.0）。
- 上述提交的 BTstack 子模块 9edb5d82ea6ec4466a393415d65030929330acdf，并应用其 external/patches。
- ESP-IDF 5.5.2；已为 C3 设置目标、BLE、自定义平台、双手柄、USB 控制台。

上游当前 docs/supported_gamepads.md 的 Xbox 1914 一节列出 BLE、固件 v5.15 或更新；
README 和 docs/plat_esp32.md 明确支持 ESP32-C3。2020 款通常是 Series X/S 型号1914，
请以电池仓型号为准。C3 **不支持经典蓝牙**；不能保证旧 Xbox 手柄/旧固件可用。
先在 Xbox Accessories 更新手柄固件；按 Xbox 开机，再按住顶部配对键约3秒进入闪烁配对。
以上v5.15+为上游兼容性建议，不是本项目已经验证的最低版本。2026-11-29实测
用户ESP32-C3 SuperMini（COM7，rev0.4，4MB）成功连接Microsoft 045e:0b13 Xbox手柄，
手柄报告固件5.13.3143.0；BLE重加密、HID初始化成功，分配为玩家1。
这不保证所有旧固件；UART到FPGA的接线及游戏按键响应仍待实测。

官方上游：
- https://github.com/ricardoquesada/bluepad32/tree/d49ff7afb30ea29317d913b1fdea4434515cfe6e
- https://github.com/ricardoquesada/bluepad32/blob/d49ff7afb30ea29317d913b1fdea4434515cfe6e/docs/supported_gamepads.md
- https://github.com/espressif/esp-idf/tree/v5.5.2

Bluepad32 为开源项目；BTstack 有自己的许可，商业产品使用前请检查其 LICENSE，
不能将 Bluepad32 的 Apache 许可理解为 BTstack 同样许可。

## 默认接线（未接线，不要按芯片球号猜排针序号）

| ESP32-C3 Mini | K9+ / XI050CD | 说明 |
| --- | --- | --- |
| GPIO4 / UART1 TX | H1 / exter_io2[0]，FPGA 球号 N4 | 单向115200、8N1、3.3V TTL |
| GND | GND | 必须共地 |
| USB | 独立USB供电、下载和调试 | 软件默认原生USB Serial/JTAG |

FPGA N4 来源：同一工作区 XI050CD 官方例程 all_test/src/top.xdc 的 exter_io2[0]，
与 uart_adc0809 例程“TF卡侧H1 exter_io2”交叉核对。**N4是FPGA球号，不是H1第4针**；
真正接线前仍要对照这块底板排针丝印/原理图确认物理脚，C3 Mini 各厂家引脚布局也可能不同。
没有选择 R16（板载 USB-UART 的 RX 通路），避免 ESP TX 与板载桥接芯片 TX 并联冲突。

仅需 TX 与 GND 两条信号线；无需 FPGA TX/ESP RX。不能接 RS232 电平或5V串口，
不要把两路 TX 相连。先用USB给C3供电，别在没有确认稳压器负载能力时从底板取电。
FPGA输入带上拉，ESP未连接时保持空闲高，无效数据不会改变现有网口手柄状态。
若需要改 GPIO，使用 menuconfig → K9 wireless pad → UART1 TX GPIO；修改 FPGA 引脚则
同步修改 constraints/k9nes.xdc 并重新生成三个核心位流。

## 独立供电与USB控制台（ESP固件1.0.1）

1.0.0存在无USB主机时的控制台调度缺陷：IDF5.5.2 USB VFS在没有主机SOF时
立即返回-1，优先级2的REPL连续重试，会饿死优先级1的BTstack主任务。
因此插电脑能连接、插充电器却不能连接，不代表蓝牙必须依赖电脑。
1.0.1在项目内覆盖linenoise的弱读取初始化钩子，读取错误/EOF时主动休眠20ms
（至少1 tick）；在REPL创建前安装，覆盖冷启动和运行中拔掉USB两种场景。
保留原生USB日志/命令、GPIO4二进制UART及配对信息，不修改SDK/Bluepad32依赖。
原生回归入口tests/test_pad_console.py，使用生产C源码验证1000次断连错误、EOF、
恢复读取、tick下限和初始化钩子；物理充电器供电仍需实际拔插验收。

## 默认操作

| Xbox | 功能 |
| --- | --- |
| 十字键 / 左摇杆 | 方向，十字键优先；摇杆有进入/退出滞回死区 |
| A / B | 模拟器 A / B |
| Y / X | NES 连发 A / B；GB/GBC/GBA 忽略连发位 |
| View / Menu | SELECT / START |
| LB / RB | GBA L / R |
| Share（中间截图键） | 玩家1呼出菜单，等效ESC，不复位游戏 |
| View + Menu 按住约0.5秒 | 备用呼出菜单组合 |
| 菜单中 A / Menu | 启动所选游戏 |
| 菜单中 B | 继续当前游戏 |

Xbox 主键不映射复位，也不用于抢占玩家位置；扳机和右摇杆未映射。
本轮没有增加震动或即时存档，也未修改现有GBA保存完成时序问题。

## 编译与烧录

使用已安装/导出的 ESP-IDF 5.5.2 PowerShell：

    .\scripts\setup_esp32_pad.ps1
    .\scripts\build_esp32_pad.ps1

只编译不烧录；输出 build/esp32_pad/。连接C3后，核对其实际串口再执行：

    .\scripts\build_esp32_pad.ps1 -Flash -Port COM实际编号

脚本只在明确传 -Flash 时写ESP的Flash；不会写FPGA/JTAG/SD。
若本工作区已有 build/deps/esp-idf 和 build/esp-idf-tools，则可直接使用这些局部依赖，
Windows长路径的编译器通过 build/rv32 junction 缩短，未改变系统级安装。
完整 SDK 安装仍请按Espressif说明；Bluepad32 setup 只准备蓝牙源码，不安装SDK。
下载后原生USB控制台保留日志，可用 Bluepad32 的 list_bluetooth_keys、del_bluetooth_keys
查看/清除配对。普通重启**不会清除配对**，掉线会重新扫描。
若PC先连上手柄，先断开PC的蓝牙连接，再让手柄进入配对状态。

FPGA 侧需用更新的源重新生成 NES、GB/GBC、GBA 三个位流才会有输入。
完整准备入口为 scripts/prepare_wireless.ps1：顺序编译三核与C3，检查三核布局布线后的
UART引脚/同步器/时序，复制到独立版本目录，再更新游戏中心的固化文件选择；不访问硬件。
仅重编译三核可执行 .\build.ps1 -Core all；GB与GBC共用一个位流。
发布包内含三核BIT/BIN、时序/资源/DRC报告、哈希清单及C3的bootloader/分区表/应用。
scripts/flash_esp32_pad.ps1 默认检查当前发布包；连接C3后加 -Flash -Port COM实际编号，
使用已编译镜像烧录，无需重新编译。所有文件先核对SHA256，默认不会烧写。
本轮准备不自动刷板；firmware_release.json表示游戏中心下次选择的文件，不代表板内版本。
GBA必须新编译并通过时序后重新封存，不能重新封存旧镜像冒充新版。
旧的发布镜像不会因为源码修改就自动获得无线输入；GBA manifest 检测源码变化失败是预期保护。

## UART 协议 v1

115200 baud、8 data bits、无校验、1 stop bit、空闲高、LSB先发，固定10字节：

| 字节 | 内容 |
| --- | --- |
| 0..1 | A5 5A 同步头 |
| 2 | 01 协议版本 |
| 3 | 递增序号，255后回0；允许ESP重启从0重发 |
| 4 | bit0玩家1已连接，bit1玩家2已连接；其他位必须0 |
| 5..6 | 玩家1按键16位小端，bit0..11游戏键、bit12菜单，bit13..15保留0 |
| 7..8 | 玩家2同上；玩家2菜单位当前不处理 |
| 9 | CRC-8/SMBUS，多项式07、初值00、不反射、不异或，覆盖字节2..8 |

游戏12位沿用网口：A、B、SELECT、START、UP、DOWN、LEFT、RIGHT、Turbo A、Turbo B、L、R。
参考帧：A5 5A 01 FF 03 91 1C 22 02 44。

蓝牙按键变化立即发送，另每10ms发送完整状态；UART一帧约0.87ms。
CRC/版本/保留位不合法整帧丢弃；3ms无字节清除半帧；错误停止位先等待空闲再接收。
合法帧原子更新两玩家，标记未连接的玩家立即松键。
250ms没有**有效UART帧**时FPGA清空无线状态；不影响以太网输入。
注意250ms是ESP→FPGA链路保护，**不是蓝牙失联总延迟**：蓝牙无线失联先由BLE链路
检测断开，回调后立即发松键；不能因为手柄静止不发送HID报告就误判长按失效。
网口与无线按位OR，状态回包22..25字节报告合并结果，菜单时游戏输出屏蔽。

## 可重复测试与验收边界

    .\sim_uart_pad.ps1
    .\sim_wireless_pad.ps1
    .\tests\test_pad_mapping.ps1

- UART仿真：21.484375 / 33.333333 / 66.666667MHz，对应NES、GB、GBA；
  另测试NES波特时长±3周期、CRC错/保留位错、序号回绕、同步字出现在负载、半帧超时、
  错误停止位恢复、超时松键及复位。
- 系统仿真：真实UART位流驱动共享壳，菜单上下/启动/恢复、两玩家网口合并、状态回包、
  网口超时不清无线、无线超时松键、组合菜单键；GBA Share菜单不复位且保持存档flush屏障。
- 本机C测试：直接包含固定Bluepad32的真实gamepad头文件，测试映射/摇杆死区/反向键/
  CRC标准向量与已知帧；不伪装成实际蓝牙连接测试。
- scripts/check_uart_pad.tcl 对三个时钟配置独立综合：新增约120/150/143 LUT，
  151/153/156寄存器，均0 BRAM、0 DSP。这是模块综合，**不是完整三核布局布线时序验收**。
- 完整顶层RTL展开检查：NES、GB/GBC、GBA均通过，确认新增UART端口与现有源文件集可连接；
  日志为build/pad_top_nes_console.log、build/pad_top_gb_console.log、build/pad_top_gba_console.log。

三核完整编译与发布准备已完成：

| 核心 | BUILD_ID | setup / hold裕量 |
| --- | --- | --- |
| NES | 6b0b9fcc | +1.391 / +0.024 ns |
| GB/GBC | 6b0ba2c3 | +1.650 / +0.012 ns |
| GBA | 6b0a0006 | +0.098 / +0.010 ns |

GBA加入opt_design -aggressive_remap解决slice打包，保留原逻辑、时钟和全部存储；
最终29280 LUT、73.5/75 BRAM、47 DSP。未放宽任何时序门槛。
三核routed检查均验证N4/LVCMOS33/上拉/两级同步器/无输入旁路，最终零未解析黑盒，
NSTD-1/UCIO-1零违规。GB原有125条三态转逻辑、2条OOC临时黑盒提示与旧版相同，
原始日志保留；最终黑盒已连接，不能将分阶段提示说成最终网表仍缺核，也不声称零警告。

当前发布包：build/releases/wireless_20261129_v1/，含三核BIT/BIN、报告、C3下载
所需全部镜像及哈希。游戏中心「固化FPGA」已指向此包；只有确认烧录才更新板内Flash。
旧版回退文件：build/pre_wireless_release_20261129/rollback_release.json，已核对旧三核哈希。
本轮不烧FPGA/ESP32、不改SD，不将编译成功当成实板验收。

ESP32 尚未接线，因此配对、自动重连、双手柄实测、实际延迟、接线电气，以及三个完整
新位流上板仍须后续验收；不能据软件测试宣称已在用户手柄上能玩。

ESP32-C3完整交叉编译与同一PowerShell连续重编译通过，产物
build/esp32_pad/k9_wireless_pad.bin 为683008字节（约667KiB），应用分区余量56%。
SHA256：381c1aef2e7549df5d93021518cffd0647d366312dec2d432be069482ab68322。
上游BTstack有两条Kconfig语法警告（visible if / 无类型BT符号），未影响编译；不声称零警告。
GBA新镜像BUILD_ID为6b0a0006；游戏中心发布清单已选择新版，板内Flash仍未更新。
证据：build/esp32_pad_build.log、build/esp32_pad_repeat.log、build/sim_wireless_pad/*.log、
build/sim_uart_pad/xsim.log、build/uart_pad_synth/。软件测试不等于实板输入验收。
