# 触控板故障诊断与 APIC / Polling 路径验证

目标机型：Lenovo Legion Y7000P 2025 IAX10（Arrow Lake-HX，macOS 26.7.3 Tahoe，1401 / NullMoth 3.4.1，`NMTrust.kext` 启用）。

## 1. 当前硬件与驱动栈（已验证事实）

| 项目 | 实测值 / 来源 |
| --- | --- |
| I2C 控制器 | `I2C1@15,1`（`\_SB.PC02.I2C1`），PCI `8086:7F4D`，subsystem `17aa:3d73` |
| 控制器匹配 | `LegionI2CArrowLake 1.1.0` -> `VoodooI2CPCILakeController`（`IOPCIMatch=0x7f4c8086&0xFFFCFFFF`，`I2CClkRate=133000000`，SDA hold `42ns` / falling `171ns`，SCL falling `208ns`） |
| 触控板节点 | `TPD0`（`name/IOName=ELAN06FA`，`compatible=PNP0C50`，`i2cAddress=21/0x15`，`addrWidth=7`，`sclHz=400000`，`_STA=15`） |
| 驱动栈 | `VoodooI2C 2.9.1` + `VoodooI2CServices 1` + `VoodooGPIO 1.1` + `VoodooI2CHID 1.0`（`VoodooI2CPrecisionTouchpadHIDEventDriver`，`0x04f3:0x327e`，`ReportInterval=8000`） |
| GPIO 控制器 | `GPI0`（`INTC1082`）、`PGPI`（`INTC1084`），`VoodooGPIO 1.1` 无 Arrow Lake 社区引脚表 |
| 当前中断模式 | `Interrupt Mode = "APIC"`，`IOInterruptControllers = ("io-apic-0")`，`IOInterruptSpecifiers = (<2000000003000000>)`（GSI `0x20`） |
| `boot-args` | 未包含 `-vi2c-force-polling`（现有配置含 `-amfipassbeta`，而 `Kernel/Add` 中 `AMFIPass.kext` 已关闭、`NMTrust.kext` 已启用；本工具不会新增任何 `amfi*` 或 `voodoo-layout-id=18`） |

## 2. 核心结论：`-vi2c-force-polling` 无法覆盖当前 APIC 中断

对 `diagnostics/VoodooI2C.kext`（2.9.1）、`diagnostics/VoodooI2CHID.kext`（1.0）、`diagnostics/SSDT-TPD0-APIC.aml` 及只读备份 `DSDT.aml` 的核验结果如下。

### 2.1 `VoodooI2C 2.9.1` 反汇编证据

1. `VoodooI2CDeviceNub::attach()`（`0x1ca8..0x1e66`）调用 `getDeviceResources()`（`0x1d3a`），随后按 `0xb8(%r15)`（`has_gpio_interrupts`）和 `0xb7(%r15)`（`has_apic_interrupts`）依次写入 `"Interrupt Mode"` = `"GPIO"` / `"APIC"` / `"Polling"`（`0x1dbf..0x1e17`）。
2. `VoodooI2CDeviceNub::getDeviceResources()`（`0x1e66..0x221f`）解析 `_CRS` 与 `_DSM`/`XDSM` 后，在 `0x204d` **先**调用 `validateAPICInterrupt()`：
   - `validateAPICInterrupt()`（`0x286c..0x297f`）读取 `acpi_device` 的 `gIOInterruptSpecifiersKey`，执行 `cmpw $0x2f, (%rax)`（`0x28f9`）。本机 GSI `0x20 <= 0x2f`，因此置 `0xb7(%rbx) = 1`（`0x28ff`），打印 `Found valid APIC interrupt pin (0x%x)` 并返回 `0`（`kIOReturnSuccess`）。
   - 返回后 `0x2052..0x2054` 为 `testl %eax, %eax; je 0x20ea`，**直接返回 `0`**。
   - **完全不会执行**到 `0x209c`（`PE_parse_boot_argn("-vi2c-force-polling", ...)`）与 `0x211c`（PCI 设备属性 `force-polling`）。这与上游 `VoodooI2CDeviceNub.cpp` 注释一致：`// There is actually no way to avoid APIC interrupt if it is valid`。
3. `VoodooI2CDeviceNub` 的 `getInterruptType`（`0x2980`）、`registerInterrupt`（`0x2a86`）、`enableInterrupt`（`0x2326`）、`disableInterrupt`（`0x22e6`）、`unregisterInterrupt`（`0x2cc2`）全部仅判断 `0xb8`（GPIO 标志）；`0xb8 == 0` 时直接转发至 `acpi_device`（`0x88(%rdi)`）。
4. `VoodooI2CHIDDevice::handleStart()`（`0x77a3`）调用 `IOInterruptEventSource::interruptEventSource(..., api, 0)`；仅在返回 `NULL` 时（`0x77af..0x77e9`）才打印 `Warning: Could not get interrupt event source, using polling instead` 并回退到 `IOTimerEventSource`（`simulateInterrupt`）。`startInterrupt()`（`0x763e..0x7695`）在定时器存在时以 `0xc8`（200 ms）启动，否则直接启用硬件中断源。

### 2.2 `SSDT-TPD0-APIC.aml` 与 `DSDT.aml` 职责边界

- `diagnostics/SSDT-TPD0-APIC.aml`（419 字节，Table ID `TPD0APIC`）**并不声明 `TPD0._CRS` 或 GSI `0x20`**。它仅包含：
  - `TPDF()`：`_OSI("Darwin")` 下对 `\_SB.PGPI.GPC0.GPDI` 执行 `And 0xefffffff` / `Or 0x00900000` 并写入 `SPC0.GPDI`，调用 `SHPO(\GPDI, 0)`（按 `config.plist` 注释对应 `PGPI` pad `0x1408`）。
  - `\_SB.PGPI.SRXO` 包装：拦截 `\GPDI` 并调用 `\TPDF()`。
  - `_WAK` 包装：S3 / S4 唤醒（`Arg0 == 3 || 4`）后重新调用 `\TPDF()`。
- 固件 `DSDT.aml`（`0x8df13..0x8e1e8`）中的 `TPD0._CRS`（`0x8e199..0x8e1e8`）在 `OSYS < 0x07DC` 时返回 `SBFI`（其中 `INT2` 由 `_INI` 通过 `INUM(GPDI)` 写入 GSI `0x20`）。由于 `current-oc-config.plist` 中 `SSDT-XOSI.aml` 为 `False`，Darwin 下 `OSYS < 0x07DC`，因此 **`IOInterruptSpecifiers` 来自固件 `DSDT.aml`，而非 `SSDT-TPD0-APIC.aml`**。

### 2.3 方案矩阵

| 方案 | 实际 `Interrupt Mode` | 评价 |
| --- | --- | --- |
| 保持当前配置（`SSDT-TPD0-APIC.aml` 开，无 `-vi2c-force-polling`） | `APIC`（GSI `0x20`） | 保留原生中断（理论 125+ Hz、低延迟/低 CPU），建议先确认是否存在中断丢包或异常 |
| 仅添加 `-vi2c-force-polling`（`patch_polling.py --mode polling` 默认行为） | **仍是 `APIC`** | 安全但**不生效**（`0x2054` 提前返回）；可作为预先标记，不破坏当前工作路径 |
| 仅关闭 `SSDT-TPD0-APIC.aml`（`--disable-apic-ssdt` 且不改 `TPD0._CRS`） | **仍是 `APIC`** | **高风险**：`VoodooI2C` 仍等待 GSI `0x20`，但 PCH pad `0x1408` 失去 APIC 路由，可能导致触控板完全无响应 |
| 真正切换为 `Polling` | `Polling`（`simulateInterrupt`） | 需**同时**：(1) 仅针对 `TPD0` 重命名 `_CRS -> XCRS` 并用 SSDT 返回 `SBFG`（或移除 `SBFI`，**不建议**盲开全局 `SSDT-XOSI.aml`），且 (2) 保留 `-vi2c-force-polling`。代价：报告率降至约 73 Hz |

> 本机未安装 `iasl`，且仓库不提交未验证的 `.aml` 二进制；如需实际进入 Polling 模式，应先用 `iasl` 对 `TPD0._CRS` 覆写补丁编译验证，再配合 `polling/install-polling.sh` 写入 `-vi2c-force-polling`。

## 3. 上游已知限制（`watchthelight-labs/WTLI2CArrowLake`）

- **Issue #3（Windows / 热重启后失灵）**：从 Windows 会话或强制断电重启进入 macOS 后，即使驱动栈全部加载，`ELAN06FA` 也可能整个启动周期无输入（日志未出现 `Putting device into Precision Touchpad Mode`）。**切换 Polling 模式不能解决此问题**；必须完全关机等待约 10 秒再冷启动。
- **Issue #2（Polling 报告率）**：Polling 模式下移动手指约 73 Hz，低于中断驱动 Precision Touchpad 常见的 125+ Hz，平滑度略差。
- **VoodooI2C 2.9.1 与 master 差异**：`LegionI2CArrowLake.kext` 使用的 `VoodooI2CPCILakeController` 仅存在于 2.9.1（上游 master 在 PR #575 移除该类，PR #602 才直接匹配 `7F4C..7F4F`）。本机使用 2.9.1 + `LegionI2CArrowLake 1.1.0` 时不要混用 master 构建。

## 4. `QuietTimeAfterTyping` 与 `Fn+F10`

- **`QuietTimeAfterTyping`**：`VoodooI2CHID.kext/Contents/Info.plist` 默认值为 `100`（ms），实时 IOReg 中 `VoodooI2CPrecisionTouchpadHIDEventDriver` 亦报告 `"QuietTimeAfterTyping" = 100`。该参数用于键盘输入后的防误触静默窗口（由 `0xe3ff806e` 更新时间戳驱动）。
- **`Fn+F10` 开关失同步问题**：`YogaSMC.kext`（`1.5.3`，`REL-153-2022-10-22`）的 `IdeaVPC::updateVPC` 与 `VoodooI2CHID` 消息协议（`0xe3ff8064` / `0xe3ff8065` / `0xe3ff806e`）存在同步缺陷及 EC 读取失败分支风险。完整反汇编证明、补丁、单元测试与构建/回滚方案见 [`02-yogasmc-fnf10-fix.md`](02-yogasmc-fnf10-fix.md)。

## 5. 待实机确认项

- 当前 APIC GSI `0x20` 模式下触控板本身在冷启动后的连续性与 S3/S4 唤醒后稳定性（本文仅基于静态二进制与当前只读 IOReg/ACPI 取证，未执行重启验证）。
- `Fn+F10` 按键触发的实际 `VPC2004` EC 事件位与 `0x1b` 返回语义（详见 [`02-yogasmc-fnf10-fix.md`](02-yogasmc-fnf10-fix.md)）。
