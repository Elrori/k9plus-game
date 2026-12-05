# Zelda II 中文版天空竖纹

## 定位

- 现场 ROM：`zelda-ii-adventure-of-link-cn.nes`，262160 字节。
  iNES 头 `4e45531a081032100000000000000000`，Mapper 19，PRG/CHR 各128 KiB。
- 全文件 CRC32 `fed6b127`，SHA256
  `77d616e8b5246192dd4f71d7f8bdd89af2959ce6fc9566022360ea7aff5f67aa`。
- 旧 NES 固件 `6b13796c` 实机截图复现。PRG、CHR 从 SDRAM 全量读回，
  与 SD ROM 相应区域逐字节一致，排除本次 ROM 加载损坏。
- 汉化代码 PRG 偏移 `0x1be8d` 附近把 `$B800` 设为 `$E7`，随后向
  PPU `$1C00` 和 `$1F40` 上传字形/空白图块；它依赖独立 CHR RAM。
- 标准 N163 将 `$E0..FF` 映射到两页 CIRAM，`E7` 因而别名到 CIRAM 页1。
  游戏画背景后，空白图块 F4 对应的 CIRAM `0x740..74f` 被地面编号
  `4b` 覆盖，位图 `01001011` 与实测天空8像素周期的黑纹一致。

这属于旧模拟器映射扩展兼容问题，不能把标准 N163 全局改错。
对照源码：Mesen2 `Core/NES/Mappers/Namco/Namco163.h`、FCEUX
`src/boards/n106.cpp` 使用 CIRAM；VirtuaNESex
`NES/Mapper/Mapper019.cpp` 的图形银行使用独立 `SetCRAM_1K_Bank`，
名字表仍用 `SetVRAM_1K_Bank`。本地参考副本保存在诊断目录，未纳入产品源码。

## 修复

- `rtl/k9_nes_rom_quirks.sv` 在加载流计算全文件 CRC32 和长度，完全匹配
  此版本才设置内部 `mapper_flags[35]`；文件名及 SD/USB 加载路径无关。
- `scripts/prep_nes_src.py` 对 NESTang cart 生成受检查的补丁。仅当该标志、
  Mapper19、图形地址和 RAM 银行同时成立时，映射到现有 SDRAM
  `0x3F8000..3FFFFF` 的32 KiB CHR RAM 区。名字表仍在 `0x300000`。
- 普通 N163、Mapper210、CHR ROM 和禁用 RAM 的行为保持原映射。
  不添加 BRAM，不改 ROM 或 SD 卡内容，不动 GB/GBA 固件。
- 第三方目录被 Git 忽略，因此补丁保存在受版本控制的生成脚本中，构建自动应用。

## 回归

`./sim_nes_compat.ps1 -Rom <上述本地ROM路径>`：

- 从生产源码提取实际 N163 和 cart CHR 路由测试，覆盖32个 RAM 银行、
  原有2 KiB别名、独立CHR地址、名字表隔离、ROM和RAM禁用，已通过。
- 实际 ROM 流验证完整匹配、截断不匹配、单字节变化不匹配、追加字节不匹配、
  重载及复位清除，已通过。测试不分发 ROM。

实机诊断、构建和下载证据目录：`build/zelda_diag/`。

## 上板进展

- 新 NES `6b13d9c8`：20768 LUT、8945 FF、24.5 BRAM36；setup +1.108 ns、
  hold +0.021 ns，SPI 路由审计通过。
- 已 JTAG 下载，SD 选择同一游戏启动成功。宫殿场景截图中背景竖纹、台阶上的
  错误图块均消失；用户已确认室外场景通过。NES 槽已固化、全槽回读及 Flash 启动版本核验通过。
- 发布候选 `build/releases/nes_zelda_cn_20261205/`。
