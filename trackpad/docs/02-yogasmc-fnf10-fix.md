# YogaSMC `Fn+F10` 触控板开关分析与修复方案

## 1. 结论速览

基于只读诊断副本（`diagnostics/YogaSMC.kext` 1.5.3 `REL-153-2022-10-22`、`diagnostics/VoodooI2CHID.kext` 1.0）完整反汇编与上游 `zhen-zen/YogaSMC`、`VoodooI2C/VoodooI2CHID`、`linux/drivers/platform/x86/lenovo/ideapad-laptop.c` 源码核对，已 100% 证实两处代码缺陷，且上游 `YogaSMC` `master` 分支仍未修复：

1. **EC 读失败穿透漏洞（`IdeaVPC::updateVPC` `0x4a12..0x4a61`）**：读取 `VPCCMD_R_TOUCHPAD (0x1b)` 失败时仅打印错误日志并穿透执行状态比较，将 `-0x30(%rbp)`（初值 `0` 或前序 VPC bit 留下的陈旧值）误写入 `TouchPadEnabledHW` (`0x15d(%r15)`)。
2. **未向 `VoodooI2CHID` 派发开关消息（`0x4acf..0x4b96`）**：即使 EC `0x1b` 读取成功且 `0x15d(%r15)` 变更，`IdeaVPC::updateVPC` 也只置 `-0x38(%rbp) = 1` 并在循环末尾调用 `dispatchMessage(0xe3ff806e, &time)`（按键时间戳），从未调用 `dispatchMessage(0xe3ff8064, &enabled)` 或 `toggleTouchpad()`。结果是 `VoodooI2CHID` 只触发短时 `QuietTimeAfterTyping`（100 ms）抑制，而不会切换 `ignore_all`。

`VoodooI2CHID` 侧**无需修改**：其消息语义无反转且严格幂等，`RM,deliverNotifications` 已为 `<true/>`。

---

## 2. 已证实的二进制与源码事实

### 2.1 目标样本指纹

| 文件 | 版本 / UUID | SHA-256 |
| --- | --- | --- |
| `YogaSMC.kext/Contents/MacOS/YogaSMC` | `1.5.3` / `904736D1-17D6-3F51-B745-23FB3191C805` | `073736c22b66e9bfee30ab159e53227a004ec507a043042c4c3e03baaf642e6e` |
| `VoodooI2CHID.kext/Contents/MacOS/VoodooI2CHID` | `1.0` / `84ED0F48-9496-3ABA-8058-728AD4BC492A` | `65975f7018ef10e2f058f46492f52fe49a5e5e2680dc7cf66af12b167f1d7f0a` |

### 2.2 `IdeaVPC` 关键行为对照

- `IdeaVPC::IdeaVPC()`（`0x1f88..0x1fde`）：`movw $0x100, 0x15c(%rbx)`，即 `rapidChargeMode (0x15c) = 0`，`TouchPadEnabledHW (0x15d) = 1`（初始启用）。
- `IdeaVPC::updateVPC`（`0x46ce..0x4ba9`）：
  - `0x46ed`：`result`（`-0x30(%rbp)`）在循环外清零为 `0`。
  - `0x46f6` / `0x470f`：读取 `VPCCMD_R_VPC1 (0x10)` 与 `VPCCMD_R_VPC2 (0x1a)`，合并为 `vpc1 = (vpc2 << 8) | vpc1`。
  - 跳转表（`0x4bac`，14 项）：
    - `vpc_bit 0` -> `0x482f`（`VPCCMD_R_SPECIAL_BUTTONS = 0x31`）
    - `vpc_bit 1` -> `0x48ac`（`isPowerChanged()` / `updateKeyboard(true)`）
    - `vpc_bit 2` -> `0x4929`（`VPCCMD_R_BL_POWER = 0x18`）
    - `vpc_bit 3` -> `0x4985`（`VPCCMD_R_NOVO = 0x19`）
    - `vpc_bit 4` -> `0x49ab`（`VPCCMD_R_BL = 0x12`，仅 `brightnessPoller != nullptr`）
    - `vpc_bit 5` -> `0x49fd`（`VPCCMD_R_TOUCHPAD = 0x1b`）
    - `vpc_bit 6,7,8,9,10,11,13` -> `0x47dd`（仅置 `time = 1`，`data = 0`，并调用 `sendNotification`）
    - `vpc_bit 12` -> `0x48bc`（`updateKeyboard(true)`）
  - `vpc_bit 5` 细节：
    - `0x4a0d` 调用 `read_ec_data(0x1b, &result, &retries)`；
    - `0x4a12: testb %al, %al; jne 0x4a50`；返回 `false` 时于 `0x4a16..0x4a4b` 打印日志，**无跳过指令，直接落入 `0x4a50`**；
    - `0x4a50..0x4a61` 比较 `(result != 0)` 与 `0x15d(%r15)`，不同则跳至 `0x4acf` 覆写 `0x15d(%r15)` 并跳至 `0x4b15` 置 `-0x38(%rbp) = 1`；
    - `0x4b78..0x4b96`：调用 `clock_get_uptime(&time)` 与 `dispatchMessage(0xe3ff806e, &time)`。
  - 上游 `IdeaVPC.cpp`（tag `1.5.3` 第 797–809 行与 `master` 第 798–810 行完全一致）：同样存在上述两个缺陷；`case 10`（注释 `"Touchpad on"`）在 Linux `ideapad-laptop.c` 第 2368–2379 行明确记录为 Yoga 300 姿态传感器误报，应忽略。
- `YogaBaseService::toggleTouchpad()`（`0xe4cc..0xe520`）：通过 `dispatchMessage(0xe3ff8065, &TouchPadenabled)` 读取当前状态、`xor $1` 翻转、再通过 `dispatchMessage(0xe3ff8064, &TouchPadenabled)` 写回，并更新 IORegistry 属性 `TouchPadEnabled`。`IdeaWMIYoga`、`IdeaWMIPaper`、`IdeaWMISuperRes` 与 `ThinkVPC` 均调用 `setTopCase(bool)` -> `0xe3ff8064`，唯独 `IdeaVPC::updateVPC` 漏发该消息。
- 外部重定位核查：`otool -r` 显示 `0x49f0..0x4b1f` 内仅 `0x4a4c`（`callq _IOLog`）与 `0x4b11`（`callq _IOLog`）有外部重定位；`callq dispatchMessage`（`0x4b96` / `0xe4e5` / `0xe4fc`）为内部 PC 相对调用，无重定位项。

### 2.3 `VoodooI2CHID` 消息语义核查

`VoodooI2CPrecisionTouchpadHIDEventDriver` 未覆写 `message()`；vtable 偏移 `0x740` 直接继承 `VoodooI2CMultitouchHIDEventDriver::message`（`0x561a..0x5663`），且 `Info.plist` 第 313 行已设置 `RM,deliverNotifications = true`，`QuietTimeAfterTyping = 100`（构造函数默认 `0x1dcd6500 ns = 500 ms`）。

| 消息常量 | `YogaSMC/message.h` | `VoodooI2CHID` 宏 | 参数与行为 | 极性与幂等性 |
| --- | --- | --- | --- | --- |
| `0xe3ff8064` | `kSMC_setDisableTouchpad`（命名易混淆） | `kKeyboardSetTouchStatus` | `bool enable = *(bool*)arg; if (enable == ignore_all) ignore_all = !enable;` | **`1`=启用(`ignore_all=0`)，`0`=禁用(`ignore_all=1`)**，无反转、严格幂等 |
| `0xe3ff8065` | `kSMC_getDisableTouchpad` | `kKeyboardGetTouchStatus` | `*(bool*)arg = !ignore_all;` | **`1`=启用，`0`=禁用** |
| `0xe3ff806e` | `kPS2M_notifyKeyTime` | `kKeyboardKeyPressTime` | `key_time = *(uint64_t*)arg;` | 仅更新打字抑制时间戳，绝不修改 `ignore_all` |

`ignore_all`（偏移 `0x148`）随 `OSObject` 零初始化为 `0`（初始启用）；`handleInterruptReport`（`0x3319`）在 `ignore_all != 0` 时直接返回丢弃报告。

---

## 3. 待实机验证的 Legion Y7000P 2025 IAX10 未知项

上述分析证明了 **如果 `Fn+F10` 触发 VPC bit `5` + `VPCCMD_R_TOUCHPAD (0x1b)`**，原版 `YogaSMC 1.5.3` 必定失效。但本机当前**尚无按下 `Fn+F10` 时的实时 ACPI/EC/WMI 日志与 DSDT**，以下三点仍需实机确认：

1. **事件通路**：Legion 机型在 `ideapad-laptop.c`（第 1437 行）及 `YogaSMC/YogaWMI/IdeaWMI.hpp`（第 59–61 行）中还存在 WMI 通路：
   - `GAME_ZONE_WMI_CAP_TOUCHPAD = 0x18`
   - `GAME_ZONE_WMI_SET_TOUCHPAD = 0x19`
   - `GAME_ZONE_WMI_GET_TOUCHPAD = 0x1A`
   - `IDEAPAD_WMI_KEY | 0x29`（`KEY_TOUCHPAD_TOGGLE`）
   而 `IdeaWMIGameZone::ACPIEvent` 目前仅打印日志。若实机 `Fn+F10` 走 Game Zone WMI 或键盘 SC 码而非 VPC bit `5`，则仅修 `IdeaVPC::updateVPC` 不会触发，需另补 `IdeaWMIGameZone` 或键盘映射。
2. **EC `0x1b` 可读性与极性**：确认 `Fn+F10` 切换时 `VPCCMD_R_TOUCHPAD (0x1b)` 是否在 `1`（开）与 `0`（关）之间切换，或是否存在硬件直断 I2C 供电的情况。
3. **验证方式**：安装调试版 `YogaSMC`（开启 `DebugLog`）或观察内核日志中 `IdeaVPC` / `IdeaWMIGameZone` 输出，及 `ioreg -r -c IdeaVPC -l` 中 `Capability.Touchpad`（`_CFG` bit 30）与 `TouchPadEnabled` 变化。

---

## 4. 修复方案对比：源码重编 vs 二进制补丁

| 维度 | 源码重编（推荐，长期方案） | 定点二进制补丁（实验性） |
| --- | --- | --- |
| 产物 | `yogasmc-fix/ideavpc-fnf10.patch` | `yogasmc-fix/patch_yogasmc.py` |
| 修复完整性 | 修复 EC 失败穿透 + 发送 `0xe3ff8064` + 同步 `TouchPadenabled` + 更新 `TouchPadEnabled` 属性 + 保留 `AlwaysLog` | 修复 EC 失败穿透 + 发送 `0xe3ff8064` + 跳过 `time=1`；**省略** EC 失败日志与 `TouchPadEnabled` 属性更新 |
| Mach-O 安全 | 完整重编译与链接 | 锁定 `SHA-256` 与 `LC_UUID`，仅改动 `0x4a12..0x4a4a`（57 B）与 `0x4a50..0x4a62`（19 B NOP），**完整保留 `0x4a4b..0x4a4f` 及 `0x4a4c` 外部重定位项**；输出自动 adhoc 重签（`codesign -f -s -`） |
| 可扩展性 | 若实机证明走 WMI `0x18..0x1A`，可直接在同一源码树补 `IdeaWMIGameZone` | 仅绑定 `YogaSMC 1.5.3` 且仅覆盖 VPC bit `5` |
| 当前环境依赖 | **已完成** — 仅需 macOS Command Line Tools（`clang` + `MacOSX26.5.sdk`）+ `codeload.github.com` 拉取 `MacKernelSDK`/`Lilu`/`VirtualSMC` 头文件 | 仅需系统 `python3`、`otool`、`codesign` |

### 源码构建结果（已完成）

通过 `yogasmc-fix/build_yogasmc.sh` 直接使用 CLT（无需完整 Xcode）编译 `zhen-zen/YogaSMC` tag `1.5.3` + `ideavpc-fnf10.patch`（含 `0x1b` 读取/失败与 `0xe3ff8064` 派发的 `AlwaysLog` 实机追踪），输出至已 gitignore 的 `local-build/out/YogaSMC.kext`：

- 固定上游快照（已校验 SHA-256）：
  - `YogaSMC` `1.5.3` (`0a7a35e1d9aa816137a2d8d5c3ab92a2c6a52121`): `56e16db35d010af094710138e706b1a6f190e072d7b52c7484968bd1416ca766`
  - `MacKernelSDK` (`3f750085caa17ec3a7880f11c11bf4f48cd6a164`): `8931e622b6d16a7052cb2c2dabe16be06963a34b747f19e6cda2bbe8bc7e2557`
  - `Lilu` `1.7.1` (`dc01cb583295ceded4f42a6310a15e3abac1c025`): `f375341cccd7fce5bde49c5349d4c200214988a4e91666bf2319cf58db821d17`
  - `VirtualSMC` `1.3.7` (`dbd1ae1ee5adc7f2debd9311bf28ca2902d1bfcc`): `930c26200dfcd7d8dfde83c69babe4e272990bcc8df560f5880c5a6965c72640`
- 产物：`local-build/out/YogaSMC.kext/Contents/MacOS/YogaSMC`（`293520 bytes`，`MH_KEXT_BUNDLE`，`SHA-256 = ae6bf4884385699f2c1e21d7720144a1e93a3eda030989d03404392a98f6e8ee`，adhoc `codesign --verify --deep --strict` 通过）。
- 入口与 `Info.plist`：`kmod_info`（`org.zhen.YogaSMC` `1.5.3`）、`_YogaSMC_kern_start`、`_YogaSMC_kern_stop` 就位；语义 `Info.plist`（含全部 `IOKitPersonalities`、`OSBundleLibraries`、`LSMinimumSystemVersion`）与 `diagnostics/YogaSMC.kext/Contents/Info.plist` **零差异**。
- `kmutil libraries`（macOS 26.7.3 KernelCollections，只读）：392 个未定义符号中 **383** 个由系统 KPI 解析（`IOACPIFamily` 2、`kpi.iokit` 287、`kpi.libkern` 88、`kpi.mach` 5、`kpi.unsupported` 1）；其余 **9** 个与原版 `1.5.3` 完全一致（8 个 `VirtualSMC`/`Lilu` 运行时符号 + `__Z5qsortPvmmPFiPKvS1_E`），相对原版 `1.5.3` **新增未定义符号 = 0**。
- Windows `AcpiVpc.sys`（只读核查）：`ACPI\VEN_VPC&DEV_2004` 仅作为 `VPCW`/`VPCR` 桥接器转发至 `\BaseNamedObjects\EnergyDrvEvent1..3`，未在驱动层直接处理触控板。
- 当前 12:41 启动实机复现说明：本机此刻触控板完全无响应且键盘无 F10 LED，优先排查 `VoodooI2C` / `VoodooI2CHID` APIC 与唤醒重初始化（见 `docs/03-best-fit-plan.md`），本 `YogaSMC.kext` 负责 `Fn+F10` 同步与 `0x1b`/`0xe3ff8064` 实时日志验证。

---

## 5. 交付物与验证

目录 `./yogasmc-fix/`（不含任何专有 kext 二进制；构建输出位于已 gitignore 的 `local-build/`）：

- `ideavpc-fnf10.patch`：干净 unified diff，已验证可应用到上游 `IdeaVPC.cpp`（`1.5.3` 与 `master`），含 `AlwaysLog` 追踪（`0x1b` 读/失败、`0xe3ff8064` 派发）。
- `build_yogasmc.sh`：可复现 CLT 源码构建脚本（固定上游 commit 与 SHA-256、自动打补丁、校验 `MH_KEXT_BUNDLE`/`kmod_info`/`kmutil libraries`/C++ ABI、`codesign`）。
- `test_toggle_logic.c` + `Makefile`：`make test`（C11 `-Wall -Wextra -Werror`）覆盖初始启用、1.5.3 双 Bug 复现、开关切换、重复操作幂等、EC `0x1b` 失败保持状态（含前序 bit 2 陈旧值场景）、`0xe3ff806e` 不改 `ignore_all` 及 `toggleTouchpad()` 互操作。
- `patch_yogasmc.py`：hash-locked 实验性二进制补丁器（支持 `--dry-run` / `--verify` / `--output`，拒绝写 `diagnostics/` 或原地覆盖）。
- `install-yogasmc.sh` / `rollback-yogasmc.sh`：支持 `--dry-run`、动态 `OCBOOT` 发现、自动备份、`plutil -lint`、拒绝安装未构建 kext、无 `sudo`、无自动重启。

### 安装与回滚示例（需用户手动执行并重启）

```bash
# 仅预演检查（不写入 EFI）
./yogasmc-fix/install-yogasmc.sh --kext <path-to-YogaSMC.kext> --dry-run
# 实际安装（先确认已挂载 OCBOOT）
./yogasmc-fix/install-yogasmc.sh --kext <path-to-YogaSMC.kext>
# 回滚
./yogasmc-fix/rollback-yogasmc.sh --dry-run
./yogasmc-fix/rollback-yogasmc.sh
```

> 说明：本任务未修改 `/Volumes/OCBOOT`、`diagnostics/` 或任何系统目录，实验性补丁 kext 未安装，未执行 `sudo` 或重启。

## 6. 未验证事项与风险

- 尚未在本机重启加载修补版 `YogaSMC.kext`，亦未捕获实机按下 `Fn+F10` 时的 VPC/WMI/EC 实时事件。
- OpenCore 配置 `SecureBootModel = Disabled`、`Vault = Optional`，允许加载 adhoc 重签的 kext；但仍需实机验证 macOS 26.7.3 下 `kmutil`/OpenCore 注入与重定位行为。
- 二进制补丁方案在 EC 读取 `0x1b` 失败时静默跳过（无日志），排查问题时优先使用源码构建的 Debug 版。
