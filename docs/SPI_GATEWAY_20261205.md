# SPI 网关实板记录 · 2026-12-05

分支 `codex/gba-low-resource-performance`，ESP32-C3 SuperMini（4 MiB，原生 USB COM7），
K9+ XC7A50T-FGG484 + XI050CD。用户原五线接法未变。代码、ESP 和三个 FPGA Flash
槽已更新；**实现完成不等于全部现场验收完成**，手机与两只实体 BLE 手柄仍待验证。

## 交付和实际状态

- FPGA 三槽完整读回验证、保护尾部验证，依次从 Flash 启动成功，最终返回 NES 菜单。
- NES `6b13796c`，GB/GBC `6b137d21`，GBA `6b0ac009`。GBA 版本号沿用节拍版，
  实际接口已变为 SPI，应以发布清单的 SHA256 区分。
- ESP 应用 2.0.0，最终构建/下载记录 `esp_build8.log` / `esp_flash8.log`，下载哈希验证通过。
  常规更新保留 NVS；没有整片擦除。BLE 被动扫描 100 ms 间隔/15 ms 窗口修复实际
  热点 WPA 握手受连续扫描阻塞的问题。
- 新发布包 `build/releases/spi_gateway_20261205_v1`，默认 `host/firmware_release.json`
  同步选中。原发布清单留在新包 `previous_firmware_release.json`。
- `GPIO4/5/6/7/8 → N4/P4/M6/L5/L3`：SCK/MOSI/MISO/CS#/READY，mode 0、8 MHz。
- 热点 **K9-Gamepad** / **k9gamepad**，页面 **http://192.168.4.1/**；游戏中心目标
  `auto` 或 `COM7`。实体蓝牙设备状态 `ble_seats=0`，未检测到现场手柄。

## 布局布线与资源

| 核心 | LUT | FF | BRAM36 等效 | MMCM | setup 裕量 ns | hold 裕量 ns |
|---|---:|---:|---:|---:|---:|---:|
| NES | 20,625 | 8,893 | 24.5 | 2 | +1.188 | +0.025 |
| GB/GBC | 19,852 | 8,709 | 42 | 2 | +2.613 | +0.057 |
| GBA | 27,818 | 18,180 | 73 | 2 | +0.722 | +0.017 |

GBA 保持 47 DSP、IWRAM 8/EEPROM 2 RAM 实例；相比上一节拍版节省 1,046 LUT、
1,696 FF、0.5 BRAM36、1 MMCM。SPI 两个邮箱各占一个 RAMB18。无额外 GBA 缓存扩容。
三个最终检查均零黑盒、无遗留 Ethernet/UART 顶层端口、管脚正确、无未布线网络。
GBA pulse 裕量 +0.534 ns；NES MISO 路径 8.004 ns，小于 15 ns 预算。

诊断未隐藏：NES 首次构建的 MISO `set_max_delay` 缺失 `-from` 引发一条 critical
warning，修正后在 routed checkpoint 上重施约束、检查并重新导出 bit/bin，实际固化
为修正版；最终审计再次通过。GB 保留既有分阶段 OOC 的 125 条 tricell 转逻辑和
2 条临时占位黑盒告警，最终链接零黑盒。GBA 构建无 critical warning。

## 实测

| 测试 | 结果 |
|---|---|
| USB PING | 约 2 ms 平均往返 |
| 网页输入到 FPGA 状态回读，40 次 | P50 6.029 ms / P95 17.633 ms / 最大 22.979 ms |
| 两网页 + USB | OR 合并、单来源断连/超时不误松另一来源、菜单上下通过 |
| USB ROM 分块上传 | LOAD_BEGIN/DATA/END，24,592 字节 croom 原始 NES ROM 通过 |
| USB 双玩家 | P1/P2 两状态正确回读，释放正常 |
| SD 临时文件 | 512 KiB 创建/写/读/SHA256/删除通过 |
| SD 吞吐 | 写 124.92 KiB/s，读 161.95 KiB/s |
| Flash 读取 | 流水约 172.5 KiB/s；三槽部署整槽验证通过 |
| 调试 | 最大 1472 请求、2048 文字 dump、2048 内存 dump、PHASE 查询、64 KiB BIST 零错 |
| 游戏中心 | Tk 窗口构造，实际 worker 自动 USB 连接和 15 款列表读取通过 |
| 四系统启动/截图 | croom NES、Kirby GB、Tetris DX GBC、宝可梦 GBA 均通过 |
| 跨核启动时间 | NES 0.391 s、GB 1.000 s、GBC 0.844 s、32 MiB GBA 19.938 s |
| 最终 SD 保护核对 | MBR、21 项目录/簇链、六份 SAV SHA256 均与基线一致 |

延迟包含 USB 回读观测，不是端到端显示延迟；尚未测两实体 BLE + Wi-Fi + SD 更新
同时运行的延迟。网页测试使用电脑连接真实热点、HTTP 和两个 WebSocket 客户端，
没有把它冒称为手机多点触摸实测。测试结束 PC WLAN 已恢复 MTK-SDR。
SD 写 32 MiB 约 4.4 分钟、读回验证另约 3.4 分钟，尚不是高速更新方案。SPI 往返、
USB 调度和现有逐扇区业务约束吞吐，未改 SD 物理频率或总线宽度。

GBA 未修改游戏核心、四路缓存或均匀时钟门控。开场场景预热 15 秒后采样 30.015 秒，
按名义 68.75 MHz 系统时钟归一后 PPU 59.41036 fps，SD 暂停 0.519906%，
按 16.777216 MHz 和实测暂停预测 59.41697 fps，音频 A 新增欠载 0。
开场仍有缺页，不能把此场景称为零缺页基准；也不是 HDMI 音质、所有场景或原机逐
指令精度认证。用户上一任务的场景测试结果仍见原节拍记录。

## 自动检查与证据

82 项 Python 测试通过，包括新增 USB 分包/粘包/CRC、流水乱序回包、丢包补读、
SD 写重试保持原序号、扇区地址验证；真实 Bluepad32 头文件映射 C 测试通过。
原生网关 C 测试验证 CRC 最大包、独立来源/超时/相反方向。xsim SPI 测试覆盖
最大 1472 请求/1036 应答、CRC、截断、额外字节、重复执行抑制、应答重读、错误 ACK、
序号回绕。共享壳与 GBA 菜单/暂停/存档切换仿真通过。

所有本机硬件原始证据在 `build/spi_gateway_20261205/`：

- `flash_deploy/report.json`：完成标志、原槽备份、保护尾部和启动检查。
- `wifi_acceptance.json`、`sd_usb_pipelined.json`、`final_hardware_acceptance.json`。
- `gba_warm_profile.json`、四系统 `*_final.png`、`gui_smoke.log`。
- 各核 `spi_acceptance.json` / routed timing/utilization/route/DRC 与构建日志。
- `esp_before_4mb.bin`：迁移前 ESP 全片备份；`esp_nvs_before.bin`；
  `saves_before` / `sd_before.json`；Flash 原三槽各 4 MiB 备份在 `flash_deploy`。

固化 BIN SHA256（每份 2,192,012 字节）：

```text
NES 538b3271925a9f61b52096812ed7e38c35dd033da61ef30e765cc131d4c3e250
GB  546cfc6da0c1ad1c8586ed3913b2b7e7ba7c41115e07968ccdcb5b2f59d07015
GBA deddb51cc3db4c6f8938a4122f941ae7c564a9e7da48e1c3d276e07a4e7af1ed
```

宝可梦 ROM CRC A4BB8693，载入存档 generation6；SAV SHA256：
`49e1d48a94362c77d5a308a0bc8fbc749e14cd2243183dc893e6e4e1755d3e74`。

## 未完成的现场验收

- 手机连接热点、真实多点触摸、休眠/切后台释放。
- 两只兼容 BLE 手柄同时连接，NES 双人实玩、单只断开/重连座位不变。
- 两 BLE + Wi-Fi + USB 并发、文件更新负载下的延迟和丢包。
- 完整掉电再上电及无需 PC 的独立使用。

C3 不支持 Bluetooth Classic，不能承诺任意型号手柄通用；请记录实际两只手柄型号。
网页游戏管理明确延期，当前网页只做手柄，PC 继续承担 ROM/SD/Flash 和调试。
