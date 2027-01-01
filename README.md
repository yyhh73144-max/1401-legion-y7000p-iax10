# 1401-legion-y7000p-iax10

联想拯救者 **Y7000P 2025 (IAX10)** 在 **macOS 26.7.3 Tahoe (`25G342`)** + **1401 / NullMoth `3.4.1`** 上的全套深度适配与性能优化项目，涵盖已实机冷启动验证通过（**53/53 PASS**）的：
- **蓝牙修复**（消除 `bluetoothd` 997 次 UART 崩溃死循环，`Transport: USB` + `BtRpaFix` 内核版本锁定）
- **专属 USB 端口定制**（`UTBMap.kext` 恢复全部 4 个 PCH USB 3.2 高速口、4 个内置设备正确标为 Internal、解除 USB4 `TDM0` 误劫持）
- **外接显示器 HDMI / DP 音频 + USB 音频恢复**（迁移 `VoodooHDA` 为 `/Library/Extensions` 动态链接 `LE` 版，根治 `IOAudioFamily` 重名冲突，同时解锁 `NMXAudio`、`AppleUSBAudio` 与内置 ALC287）
- **防睡死与 `VoodooI2C 2.9.1` S3 唤醒死锁根治**（修复无中断 `I2C0` 僵尸驱动 `data.kalloc.16` UAF 锁混淆导致的 5 秒自旋锁 Panic + `pmset` 防睡死收紧）
- **RTX 5060 渲染效率深度优化**（用户态 P1–P19 + Electron/Chromium 异步表面上传消除滚动掉帧 + 硬件 `OpImageSampleExplicitLod(0.0)` 模糊提速 3× + **JetBrains / Android Studio JBR `256×160` NPOT `A8Unorm` 暗块修复** + 内核 `NVRM`/`NVRMFB`[原生 12-bit 亮度 v3]/`NVAccel` 优化，保持 `1600×1000 HiDPI @ 240Hz` 清晰字体与完整代码签名 `NMTrust` 16/16 放行）
- **基础外设适配**（ALC287 扬声器/麦克风调优、12-bit 亮度曲线、原生 APIC 触控板 + `Fn+F10` 联动、`Win ↔ Ctrl` 键位互换、微信 TCC 权限恢复）

> **隐私与合规声明**：本仓库**不包含**任何专有 Intel/Realtek 固件、Windows 驱动、Apple `KernelCollections`、编译后的 NullMoth 二进制、OpenCore `config.plist`、MAC 地址、磁盘 UUID 或 SMBIOS 序列号/UUID。所有系统/EFI 修改脚本均支持 `--dry-run`、自动备份与一键回滚，**绝不自动重启**。

---

## 目标硬件与环境

| 项目 | 规格 |
| --- | --- |
| 机型 | Lenovo Legion Y7000P 2025 (`IAX10`) |
| CPU | Intel Core Ultra 7 255HX (Arrow Lake-HX, 20C) |
| dGPU | NVIDIA GeForce RTX 5060 Laptop (`10de:2d59`, GB206-B, 8 GiB VRAM/BAR1, 音频 `10de:22eb`) |
| 内屏 | CSOT `MNG007DA6-2` (`0e77:1659`, 原生 2560×1600@240, 推荐 `1600×1000 HiDPI @ 240Hz`, eDP AUX 12-bit) |
| 无线 / 蓝牙 | MediaTek MT7925 (`WTLWireless 0.15.5`, USB 蓝牙 `0489:e111` on `HS14`) |
| 声卡控制器 / Codec | `8086:7f50` (class `0x040100`, subsys `17aa:3d73`) / **Realtek ALC287** (`0x10ec0287`) |
| 触控板 | `ELAN06FA` (`0x04f3:0x327e`) on `I2C1` (`8086:7f4d`)，ACPI `SSDT-TPD0-APIC` (`GSI 0x20`) |
| 系统 / 驱动 | macOS 26.7.3 Tahoe (`25G342`), Darwin 25.6.0, SMBIOS `MacBookPro16,4`, 1401 / NullMoth `3.4.1` |

---

## 模块总览与实机验证状态 (`v2.0.0`)

| 模块 | 目录 / 文档 | 状态 | 核心要点 |
| --- | --- | --- | --- |
| **蓝牙修复** | [`bluetooth/`](bluetooth/) · [`REPORT.md`](bluetooth/REPORT.md) | ✅ **实机正常** | 追加苹果原生 `bt-transport-override=0`（消除 `MacBookPro16,4` UART 误判与 `/dev/cu.BLTH` 崩溃死循环），并将 `BtRpaFix.kext` 锁定 `25.0.0..25.99.99`。开机 `Transport: USB`、0 崩溃。 |
| **专属 USB 定制** | [`usb/`](usb/) · [`UTBMap.kext`](usb/UTBMap.kext/Contents/Info.plist) · [`REPORT.md`](usb/REPORT.md) | ✅ **实机正常** | 替换 `UTBDefault.kext`：`PC02.XHCI` 13/15（恢复 `SS02`–`SS05` USB 3.2）、`PC00.TXHC` 1/15（雷电 4 `SS01`）、`PC00.TDM0` 0 劫持、4 个内置设备全标 `UsbConnector=255`（`USBPortType=2`）。 |
| **HDMI/DP + USB + 内置音频** | [`hdmi-audio/`](hdmi-audio/) · [`REPORT.md`](hdmi-audio/REPORT.md) | ✅ **实机正常** | 将 `VoodooHDA 3.7.0` 从 OpenCore 静态内嵌 `BL` 版迁移为 `/Library/Extensions` 动态链接 `LE` 版（合入 `legion.patch` OOB 修复）+ `nmxaudio=2`，解除 `IOAudioFamily` 重名冲突，同时恢复 **`NMXAudio`（双 HDMI/DP 8ch 输出）**、**`AppleUSBAudio`** 与内置 **ALC287** 扬声器/麦克风。 |
| **睡眠防睡死 + `VoodooI2C` 修复** | [`sleep/`](sleep/) · [`voodooi2c-fix/`](sleep/voodooi2c-fix/) | ✅ **实机正常** | 根治 `VoodooI2C 2.9.1` 唤醒自旋锁 Panic（`I2C0` 僵尸驱动 `data.kalloc.16` UAF 破坏 `I2C1` `controllerLock`、`handleInterrupt` 锁重入、`setPowerState` 中断屏蔽时序），`IOPower` 实测 0 僵尸 `I2C0`；配套 `pmset` 禁用 S4 休眠与 DarkWake（严格禁用 `nvrtd3=1`）。 |
| **统一双模显示栈（核显主显 + RTX 5060 `0 W D3cold` / BIOS 独显直连）** | [`hybrid-gpu/`](hybrid-gpu/) · [`deploy/legion-gpu-stack`](deploy/legion-gpu-stack) | ✅ **双模已就绪（独显直连实机验证通过）** | 单套统一驱动栈同时兼容 `MXDS=1`（混合）与 `MXDS=2`（独显）：`XeGfx`/`XeGfxIntelFB`/`XeMTLDriver` 按 `MXDS(0)==2` 自动静默，`NVMTLDriver v6-hybrid`（含 `MetalFX`/`DLSS`/`Metal 4` 与 `/System/` 通配符 `"*"` 防死锁守卫），`XeMTLAppSurfaceHolds` 类名隔离，修复 `XeGfx` `sysctl -a`/`debug.xegfx_mux_status` 空指针 Panic（`CR2=0x2e`），配套回滚安全的 `legion-gpu-stack`。 |
| **系统与电源监控 (`LegionMonitor`)** | [`legion-monitor/`](legion-monitor/) | ✅ **实机正常** | Swift 6 / SwiftUI 原生监控 App：新增 BIOS 显卡模式识别、`.bootFallback` 状态、可定制状态栏小组件与明细弹窗、只读性能保护、30 天 SQLite 历史回溯与免密白名单控制。 |
| **VoodooHDA 3.7.6 统一音频、双麦与 HDMI 音量修复** | [`hdmi-audio/voodoohda-3.7.6/`](hdmi-audio/voodoohda-3.7.6/) · [`patch-nmxaudio-hdmi-volume.py`](hdmi-audio/patch-nmxaudio-hdmi-volume.py) | ✅ **实机正常** | 升级 `VoodooHDA 3.7.6`（`LayoutId=13`、`oGain=0`、`InhibitCache=true`、`SAMPLE_OFFSET/LATENCY=256`）并加入 **2 秒空闲功放自动断电（防爆音时序 + 按 assoc 隔离 EAPD）** 根治空闲底噪；恢复 ALC287 双麦（`Rec=85`、`Line=34` + `nid 25 VREF 0x25`、`iMix=100` 零回环 + `resolveInputOssDev()` 绑定 `SOUND_MIXER_RECLEV`）；配套 `NMXAudio` 5 字节 SSE 软件音量补丁脚本解锁 HDMI/DP 原生音量调节与静音。 |
| **RTX 5060 渲染优化 & HDMI 热插拔修复** | [`gpu-tuning/`](gpu-tuning/) · [`GPU_VERIFICATION_VERDICT.md`](gpu-tuning/GPU_VERIFICATION_VERDICT.md) | ✅ **实机正常** | `NVMTL_SURF_IMPORT_CACHE=1` + `debug.nvaccel_pageoff_unlocked_wait=1` + `nvrmtgp=1` + `08/09/10` NVMTL v6 补丁（含 `v6-hybrid` `/System/` 通配符防死锁）+ [`11-nvrmfb-standby-hotplug-v2.patch`](gpu-tuning/patches/11-nvrmfb-standby-hotplug-v2.patch) + [`12-nvrmfb-hotplug-v3-flicker-fix.patch`](gpu-tuning/patches/12-nvrmfb-hotplug-v3-flicker-fix.patch)（`nvfbstandby=1` `MXDS=2` 预留离线 `fb1`、消除 `audioFire()` 连接风暴与重复 `headOff()` 闪烁、信号时序判等、`fHdrActive` 回滚与热插拔计数）。 |
| **屏幕亮度（独立二进制补丁参考）** | [`brightness/`](brightness/) · [`06`](docs/06-brightness-diagnosis.md) | ✅ **实机正常** | CSOT 12-bit `[61, 4095]` 单调映射（若未编译 `gpu-tuning/patches/02-nvrmfb-flip-vramgrant.patch`，可使用本目录独立补丁原版 `NVRMFB.kext`；**新版源码编译 `NVRMFB` 已内置该曲线，切勿重复打补丁**）。 |
| **触控板 + `Fn+F10` 开关** | [`trackpad/`](trackpad/) · [`03`](trackpad/docs/03-best-fit-plan.md) | ✅ **实机正常** | 原生 APIC 中断（125Hz+），修补版 `VoodooI2CHID.kext`（修 `setReport` 吞字节 Bug）+ `YogaSMC.kext`（`Fn+F10` 开关），搭配新版 `VoodooI2C 2.9.1` 睡眠修复。 |
| **`Win ↔ Ctrl` & 微信 TCC** | [`keyboard/`](keyboard/) · [`07`](docs/07-wechat-tcc-and-keyboard.md) | ✅ **实机正常** | `hidutil` LaunchAgent 互换键位；`1401` 开启 `Switch code signing on` 恢复完整代码签名与微信等 App 的麦克风 TCC 权限。 |
| **统一部署与离线急救工具** | [`deploy/`](deploy/) | ✅ **实机验证** | 单事务协调更新 `OCBOOT` / `/Library/GPUBundles/` / `NMTrustList` / `AuxKC`、纯 Bash 的 macOS Recovery 兼容离线恢复脚本 [`recover-plan23.sh`](deploy/recover-plan23.sh) 及 53 项开机自检 [`post-boot-verify.sh`](deploy/post-boot-verify.sh)。 |
| **旧版内置音频 / DMIC 原型** | [`audio/`](audio/) | 📦 归档参考 | `v1.0.0` 的 `VoodooHDA_BL` 方案（新部署请改用 [`hdmi-audio/`](hdmi-audio/) 的 `LE` 版以兼容 `NMXAudio` 与 USB 音频）及 Intel ACE/IPC4 DMIC 逆向原型。 |

---

## Releases 预编译开源 Kext 下载

在仓库 **Releases** 中可直接下载已通过 SHA-256 校验的开源 BSD/MIT 许可 kext（**不含任何闭源或 NullMoth 二进制**）：

- **`v2.0.0`**：
  - `UTBMap-y7000p-iax10.kext.zip`（专属 USB 端口表，`MacBookPro16,4` + `USBToolBox 1.2.0`）
  - `VoodooHDA-3.7.0-LE-alc287.kext.zip`（BSD-2-Clause，安装到 `/Library/Extensions/` 并重建 `AuxKC`，同步支持 ALC287 + `NMXAudio` + `AppleUSBAudio`）
  - `VoodooI2C-2.9.1-wake-fix.kext.zip`（BSD-3-Clause，修复 `I2C0` 僵尸驱动 UAF 唤醒 Panic，含完整 `PlugIns/`）
  - `SHA256SUMS-v2.0.0.txt`
- **`v1.0.0`**：`VoodooI2CHID-elan06fa-ptp.kext.zip`、`YogaSMC-1.5.3-fnf10.kext.zip`、`VoodooHDA_BL-3.7.0-alc287.kext.zip`

---

## 快速上手指南

### 1. 蓝牙修复 + 专属 USB 定制 + HDMI/DP 音频 (`VoodooHDA LE`)
```bash
# 蓝牙（dry-run 后执行）
./bluetooth/apply-bt-fix.sh --dry-run
./bluetooth/apply-bt-fix.sh --apply

# USB 端口表（复制 UTBMap.kext 到 OCBOOT/EFI/OC/Kexts，禁用 UTBDefault.kext）
python3 ./usb/verify_usb_map.py

# HDMI/DP 音频与内置 ALC287 共存（从源码构建 LE 版或用 Release 压缩包）
./hdmi-audio/build-voodoohda-le.sh
./hdmi-audio/apply-hdmi-audio-fix.sh --dry-run
```

### 2. 防睡死策略 + `VoodooI2C 2.9.1` 唤醒死锁修复
```bash
# 1) 安装修复版 VoodooI2C.kext 到 OCBOOT/EFI/OC/Kexts（支持源码复现构建）
./sleep/voodooi2c-fix/build-voodooi2c.sh
./sleep/voodooi2c-fix/apply-voodooi2c-fix.sh --dry-run

# 2) 应用防睡死 pmset 策略（首次验证推荐 no-idle-sleep，确认手动 S3 稳定后可切 balanced）
sudo ./sleep/apply-sleep-policy.sh --mode no-idle-sleep
# sudo ./sleep/apply-sleep-policy.sh --mode balanced
```

### 3. 显卡渲染优化 & 完整代码签名
- 详见 [`gpu-tuning/README.md`](gpu-tuning/README.md)（包含零编译 `nvrm610.conf` / `sysctl` 配置、5 份针对 NullMoth `v3.4.1` 的 `-p1` 源码补丁、以及禁止开启项实测说明）。
- 更新 `/Library/GPUBundles/` 后务必先重签 `.bundle`，再用 [`deploy/build-nmtrust-list.py`](deploy/build-nmtrust-list.py) 重建 `/Library/Extensions/NMTrustList.kext` 并重建 `AuxiliaryKernelExtensions.kc`，随后即可在 `1401` 中打开 **Switch code signing on** 重启生效。
- 重启后运行 [`deploy/post-boot-verify.sh`](deploy/post-boot-verify.sh) 一键核对全部 53 项状态。

### 4. 触控板 + `Fn+F10` / 亮度独立补丁 / `Win ↔ Ctrl`
- 触控板：`cd trackpad && ./polling/build_voodooi2chid.sh && ./yogasmc-fix/build_yogasmc.sh`
- 独立亮度补丁（仅用于原版未源码编译的 `NVRMFB.kext`）：`cd brightness && make test && sudo bash install-brightness.sh`
- `Win ↔ Ctrl` 互换：`./keyboard/install-win-ctrl-swap.sh`

---

## 致谢与许可

- 本仓库原创脚本、补丁与文档采用 **MIT License**（见 [LICENSE](LICENSE)）。
- 感谢开源社区：[VoodooHDA](https://github.com/CloverHackyColor/VoodooHDA) (BSD-2-Clause)、[VoodooI2C / VoodooI2CHID](https://github.com/VoodooI2C/VoodooI2C) (BSD-3-Clause)、[YogaSMC](https://github.com/zhen-zen/YogaSMC) (BSD-3-Clause)、[USBToolBox](https://github.com/USBToolBox/kext) (BSD-3-Clause)、[watchthelight-labs](https://github.com/watchthelight-labs) 以及 `NullMoth` / `1401`。
