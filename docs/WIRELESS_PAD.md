# ESP32-C3 网页、BLE 双手柄与 USB 网关（2026-12-05）

当前固件 2.0.0 已下载至 ESP32-C3 SuperMini；三核 FPGA 已固化 SPI 版本。
旧 UART1 手柄帧和 USB 文本控制台不再启用，不能用串口终端直接输入文本调试。
PC 通过原生 USB Serial/JTAG 的二进制帧使用现有 K9G 调试工具。
完整接线、协议、超时和使用步骤见 [SPI_GATEWAY.md](SPI_GATEWAY.md)。

## 蓝牙

Bluepad32 仍负责 HID，不自行实现控制器协议。固定版本：

- Bluepad32 `d49ff7afb30ea29317d913b1fdea4434515cfe6e`。
- BTstack `9edb5d82ea6ec4466a393415d65030929330acdf`，使用上游 external/patches。
- ESP-IDF 5.5.2，目标 esp32c3，BLE，两个设备槽，USB 日志关闭。

C3 仅支持 BLE；仅支持 Bluetooth Classic 的手柄需更换硬件或手柄。
普通启动和下载保留 NVS 配对信息。将兼容手柄置于配对状态，空座位按 P1/P2 分配；
P1 断开不会挪动仍在线 P2。NES 消费两路，GB/GBC/GBA 只消费 P1。
上次任务曾实测 Xbox VID/PID 045e:0b13；本次新网关尚未接入实体手柄，不能视为
新固件的双手柄、重连或 BLE 与热点共存验收。

按键映射：A/B 对应 A/B，X/Y 对应 B/A 连发，肩键对应 GBA L/R；方向十字和左摇杆
共享方向状态，摇杆有死区和滞回。Share 请求菜单；SELECT+START 保持 0.5 秒也请求
菜单，组合键在 ESP 端抑制，避免 FPGA 旧组合键同时触发。系统键不复位游戏。

网关对 BLE、USB、四个网页连接独立记录状态，合并按键，过滤相反方向；来源失效
只清除自身。BLE 座位每 10 ms 刷新到仲裁器，断连接收回调清零；来源 350 ms 超时，
FPGA 另有 500 ms PAD 看门狗。BLE 底层链路失联检测时间另由协议栈决定。

单射频共存修复：上游默认连续 BLE 扫描使实际 C3 热点 WPA 握手超时，平台初始化后
设置被动扫描间隔 100 ms、窗口 15 ms，给热点留出射频时间。此调整已解决电脑连接
热点问题，仍需两只实体手柄下测试延迟、重连和手机操作。

## 网页与 USB

Wi-Fi **K9-Gamepad**，密码 **k9gamepad**，页面 **http://192.168.4.1/**。
网页只提供 P1 手柄和菜单。WebSocket 100 ms 心跳，页面失焦/隐藏/触摸取消松键。
断线/休眠由 ESP 来源超时兜底。网页文件管理未实现，使用 PC 游戏中心管理 ROM。
USB 目标 `auto` 或 COM7；`K9GAME_PORT` 环境变量也可指定串口。

## 构建与校验

`./scripts/build_esp32_pad.ps1` 构建；`./scripts/prepare_wireless.ps1` 为保留名称的
新 SPI 全套构建/审计/发布入口，不访问硬件。`./scripts/flash_esp32_pad.ps1`
不带 `-Flash` 只验证清单哈希，带 `-Flash -Port COM7` 才下载发布包 ESP 镜像。
`./tests/test_pad_mapping.ps1` 原生验证真实 Bluepad32 头文件映射；
`tests/test_gateway_native.c` 验证来源仲裁/超时/CRC；`sim_spi_link.ps1` 验证 FPGA 帧。

验收证据、时序资源和未完成项目见 [2026-12-05 验收记录](SPI_GATEWAY_20261205.md)。
