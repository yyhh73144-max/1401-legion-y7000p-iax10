# Best-Fit 修复方案：`ELAN06FA` 原生 APIC + 修补版 `VoodooI2CHID` + `YogaSMC`

> 当前现场事实（2026-12-29 12:41 启动）：触控板**完全无响应**（同时 `IOReg` 显示 `VoodooI2CHIDDevice` 已成功通过 `I2C1` 读回 30B `HIDDescriptor` 与 675B `ReportDescriptor`，`Interrupt Mode = "APIC"`，`GSI 0x20`；键盘无 `F10` LED）。本文基于只读二进制/DSDT/上游源码取证与本地离线编译结果，未修改 `/Volumes/OCBOOT`、`/Library/Extensions` 或 AuxKC。

## 1. `SSDT-TPD0-APIC.aml` 与 `DSDT.aml` `PAD_CFG_DW0` 审计

对照 Linux `drivers/pinctrl/intel/pinctrl-intel.c` 的 Intel Arrow Lake / Meteor Lake `PAD_CFG_DW0` 位定义与 `DSDT.aml`（`PC02.I2C1.TPD0` 位于 `0x91c3b..0x91f0f`、`PGPI` 方法位于 `0x2cc90..0x2d176`）：

| 位域 | 名称 | 期望（IOAPIC level-low 输入） | 当前 `SSDT-TPD0-APIC.aml`（`And 0xEFFFFFFF`, `Or 0x00900000`） | 建议严格掩码（`And 0xE9F1C1FF`, `Or 0x00900100`） |
| --- | --- | --- | --- | --- |
| `bit 28` | `RXRAW1` | `0`（不强制拉高 RX） | 已清零 | 清零 |
| `bits 26:25` | `RXEVCFG` | `00`（Level，匹配 `0x03`） | **未处理**（若前序 OS/BIOS 留为 Edge `01` 或 Disabled `10`，会丢中断/锁死） | 清零为 `00` |
| `bit 23` | `RXINV` | `1`（低电平有效） | 已置位 | 置位 |
| `bit 20` | `GPIROUTIOXAPIC` | `1`（路由到 IOAPIC） | 已置位 | 置位 |
| `bit 19` | `GPIROUTSCI` | `0` | **未处理**（可能同时触发 SCI） | 清零 |
| `bit 18` | `GPIROUTSMI` | `0` | **未处理**（SMI 冲突风险） | 清零 |
| `bit 17` | `GPIROUTNMI` | `0` | **未处理** | 清零 |
| `bits 13:10` | `PMODE` | `0000`（GPIO 模式） | **未处理** | 清零 |
| `bit 9` | `GPIORXDIS` | `0`（启用输入缓冲） | **未处理**（若被置 `1` 将完全无 IRQ） | 清零 |
| `bit 8` | `GPIOTXDIS` | `1`（关闭输出驱动） | **未处理** | 置位 |

其余 ACPI 审计结论：
- `PGPI.SHPO(\GPDI, 0)`（`0x2d090..0x2d176`）：`Arg1=0` 将 `HOSTSW_OWN` 清零，归属 ACPI（符合 IOAPIC 模式要求）。
- `PGPI.INUM`（`0x2cce7`）：返回 `GPC1(pad) & 0x7F`（GSI `0x20`）；`PGPI.SRXO`（`0x2ce77`）操作 `bit 28`（`RXRAW1`）。
- `PC02.I2C1._PS3`（`0x29d45`）调用 `SOD3(IC01, 1)`（写 `PMEC=3`、清 `BAR0`），`_PS0` 为空；`VoodooI2CPCILakeController` 写入 PMCSR D0 已实测生效（描述符读取成功）。
- `PC02.I2C1.TPD0._S0W = 3`，无 `_DEP`/`_PS0`/`_PS3`。

> 掩码校验：`clear=0x160e3e00`、`And=0xe9f1c1ff`、`Or=0x00900100`、`clear & Or == 0`。本机未安装 `iasl`，待安装后更新 `SSDT-TPD0-APIC.aml` 的 `TPDF()` 即可收紧全部脏位。

## 2. `VoodooI2C` 2.9.1 vs master（`dc1d2df5...`）

对比 `VoodooI2C-2.9.1`（`e3ac3ed2...`）与 `master`：
- `master` PR #575 **移除了 `VoodooI2CPCILakeController`**（将 D0 写入移入 `VoodooI2CPCIController`），会直接导致当前 `LegionI2CArrowLake.kext` 1.1.0 无法绑定。
- `master` PR #602 在 `Info.plist` 直接加入 `0x7f4c8086&0xFFFCFFFF`（`7F4C..7F4F`）。
- `master` 在 `VoodooI2CDeviceNub` 新增 `transferI2C`/`callPlatformFunction`，并在 `VoodooI2CMultitouchEvent` 新增 `UInt16 external_buttons`（**破坏与 2.9.1 的结构体 ABI 兼容性**）。
- `master` PR #595 仅修复 GPIO 分支 `getInterruptType` 前置设置（无 Arrow Lake `VoodooGPIO` 表时不生效）。

**结论**：保留已验证能唤醒 D3hot 的 **`VoodooI2C 2.9.1` + `LegionI2CArrowLake 1.1.0`**，只单独升级/修补基于 **2.9.1 头文件** 编译的 `VoodooI2CHID.kext`，风险最小且零 ABI 破坏。

## 3. `VoodooI2CHID` 1.0 根因与修补版构建

实测 `ELAN06FA` 的 675B `ReportDescriptor` **明确暴露**了三项 Windows PTP Feature Report：
- **Report ID `0x07`**（Usage `0x60`）：`Latency Mode`（1-bit + 15-bit padding = 2 B）
- **Report ID `0x03`**（Usage `0x52`）：`Input Mode`（16-bit = 2 B）
- **Report ID `0x05`**（Usage `0x57` Surface Switch bit 0 + Usage `0x58` Button Switch bit 1 + 14-bit padding = 2 B）

而原版 `VoodooI2CHID 1.0`（`0xdf0..0xe43`）：
1. 仅向 `input_mode` 写入 1 字节 `{0x03}`，**完全未写入 `latency_mode`、`surface_switch` 与 `button_switch`**（若热重启/前序驱动留下 high latency 或关闭了 Surface/Button Switch，设备进入 PTP 后也会完全静默）。
2. `VoodooI2CHIDDevice::setReport()`（`0x7373: cmpb %r13b, (%r12)`）在 `buffer[0] == reportID` 时剥离首字节——若对 Report ID `0x03` 传入未带前缀的 `{0x03, 0x00}`，会直接吞掉 `INPUT_MODE_TOUCHPAD (0x03)`。
3. `resetHIDDevice()` 单次等待 12 s 且忽略 `SET_POWER ON` / `RESET` 返回值与超时；无 `ELAN06FA` 的 `I2C_HID_QUIRK_RESET_ON_RESUME`；`getInputReport()` 缺少 `return_size < 2` 下溢保护。

补丁 [`polling/voodooi2chid-elan06fa.patch`](../polling/voodooi2chid-elan06fa.patch)（基于 `VoodooI2CHID` `d3d80aa0...` + `VoodooI2C 2.9.1` 头文件）：
- 继承上游 `latency_mode` / `surface_switch` / `button_switch` 解析，并以 `reportID` 前缀调用 `hid_device->setReport()`（杜绝 `0x03` 被剥离）。
- **原子写入** Report ID `0x05`（`{0x03, 0x00}` 同时开启 `surface_switch | button_switch`，防止先后 `setDataValue` 相互覆盖清零）。
- `enterPrecisionTouchpadMode()` 与 `resetHIDDevice()` 均增加 **3 次重试 + 返回值/回读校验日志**（`RESET` 单次超时缩至 4 s）；新增 `{0x04f3, 0x327e, I2C_HID_QUIRK_RESET_ON_RESUME}` 与 `return_size < 2` 保护。
- 为 `VoodooI2C 2.9.1` 屏蔽 `event.external_buttons`（ABI 100% 匹配）；为 `0xe3ff8064`（状态切换）与 `0xe3ff8065` 增加非刷屏 `IOLog`（不打印 `0xe3ff806e`）。

可复现构建脚本 [`polling/build_voodooi2chid.sh`](../polling/build_voodooi2chid.sh)（使用 CLT + `MacKernelSDK` `3f750085...`，`TARGET_MIN=13.0`，固定所有 tarball SHA-256）：
- 产物：`local-build/out/VoodooI2CHID.kext`（已 gitignore，adhoc 签名通过 `codesign --verify --deep --strict`）
- Binary SHA-256：`a29528a562fcecd884942f936b093c7526274d100a113a8752b61e1aae40c400`
- `LC_UUID`：`F7820E49-0FEA-39D6-8BFE-5555717B540C`
- `kmutil libraries` 核验：全部 Apple KPI 解析完成，12 个非 KPI 符号全部由 `VoodooI2C 2.9.1` 导出；仅剩 **9** 个原版 `1.0` 已存在的 `_RESERVED*` 槽位（较原版 21 个更干净，零新增未解析符号）。

## 4. 方案对比与建议顺序

| 方案 | 报告率 / 能力 | 风险与前置条件 | 建议 |
| --- | --- | --- | --- |
| **A. 原生 APIC + 修补版 `VoodooI2CHID` + 源码编译 `YogaSMC`** | **125+ Hz**、支持 `Latency/Surface/Button Switch`、重试恢复与 `Fn+F10` 日志/修复 | 最低风险（不换 `VoodooI2C` 主干、不改 ACPI）；可再配合 `iasl` 收紧 `SSDT-TPD0-APIC.aml` 掩码 | **首选（Best Fit）** |
| **B. 真正 Polling 回退**（局部 `TPD0._CRS` SSDT 返回 `SBFG` + `-vi2c-force-polling`） | 约 **73 Hz**，不依赖 APIC IRQ | 需安装 `iasl` 编译局部 `TPD0._CRS` 覆写（**勿**盲开全局 `SSDT-XOSI.aml`）；仅当方案 A 实机日志证实 `IRQ` 仍超时/丢中断时启用 | **兜底备选** |

## 5. 下一步实机验证清单（待用户决定写入 `OCBOOT`）

1. 将 `local-build/out/VoodooI2CHID.kext`（及 `@yogasmc-fnf10` 源码构建的 `YogaSMC.kext`）备份原版后放入 `OCBOOT/EFI/OC/Kexts/`，先做**冷启动**（关机断电约 10 s，规避 `WTLI2CArrowLake` #3）与一次**热重启**对比。
2. 启动后执行只读检查与日志检索：
   - `./polling/check-trackpad.sh`
   - `log show --last boot --predicate 'eventMessage CONTAINS "VoodooI2CHID" OR eventMessage CONTAINS "PTP attempt" OR eventMessage CONTAINS "resetHIDDevice" OR eventMessage CONTAINS "setEnabledStatus"'`
3. 重点判定：
   - 若日志出现 `Device initiated reset accomplished` 且 `PTP attempt 1/3 ... rb=0x0[0x03]`、`sw ... rb=0x0[0x03]` -> APIC + 修补版 `VoodooI2CHID` 已完整闭环。
   - 若 `resetHIDDevice` 连续 3 次 `kIOReturnTimeout` -> 说明 APIC 中断线本身未拉起，优先用 `iasl` 将 `SSDT-TPD0-APIC.aml` 掩码收紧至 `And 0xE9F1C1FF` / `Or 0x00900100`；仍超时再切换到方案 B（局部 `TPD0._CRS` + `-vi2c-force-polling`）。
