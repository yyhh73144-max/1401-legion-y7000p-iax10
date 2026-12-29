# 1401-legion-y7000p-iax10

联想拯救者 **Y7000P 2025 (IAX10)** 在 **macOS 26.7.3 Tahoe (`25G342`)** + **1401 / NullMoth `3.4.1`** 上的全套外设适配项目，包含已实机验证的：**扬声器/麦克风/音量调优、12 位屏幕亮度滑块修复、原生 APIC 触控板 + `Fn+F10` 开关联动、微信 TCC 权限恢复说明、以及 `Win ↔ Ctrl` 键位互换**。

> **隐私与合规声明**：本仓库**不包含**任何专有 Intel/Realtek 固件、Windows 驱动、Apple `KernelCollections`、NullMoth `NVRMFB` 二进制、OpenCore `config.plist` 或 SMBIOS 序列号/UUID。所有系统/EFI 修改脚本均支持 `--dry-run`、自动备份与一键回滚，**绝不自动重启**。

---

## 目标硬件与环境

| 项目 | 规格 |
| --- | --- |
| 机型 | Lenovo Legion Y7000P 2025 (`IAX10`) |
| CPU | Intel Core Ultra 7 255HX (Arrow Lake-HX) |
| dGPU | NVIDIA GeForce RTX 5060 Laptop (`10de:2d59`, subsys `17aa:8015`) |
| 内屏 | CSOT `MNG007DA6-2` (`0e77:1659`, 2560×1600@240, eDP AUX) |
| 声卡控制器 / Codec | `8086:7f50` (class `0x040100`, subsys `17aa:3d73`) / **Realtek ALC287** (`0x10ec0287`, codec subsys `17aa:3908`) |
| 触控板 | `ELAN06FA` (`0x04f3:0x327e`) on `I2C1` (`8086:7f4d`)，ACPI `SSDT-TPD0-APIC` (`GSI 0x20`) |
| 系统 / 驱动 | macOS 26.7.3 Tahoe (`25G342`), Darwin 25.6.0, 1401 / NullMoth `3.4.1` |

---

## 当前验证状态

| 模块 | 目录 / 文档 | 状态 | 核心要点 |
| --- | --- | --- | --- |
| **扬声器 / 麦克风 / 音量** | [`audio/speaker/`](audio/speaker/) · [`01`](audio/docs/01-speaker-diagnosis.md) · [`02`](audio/docs/02-voodoohda-tuning.md) | ✅ **实机正常** | 真实 Codec 为 **ALC287**（非 ALC257），内置麦走 ALC287 `NID 18`（非 Intel `IntcDMic`）。`VoodooHDA_BL 3.7.0` 严格匹配 `0x7f508086`（不抢 `10de:22eb`），改用 BIOS 引脚 (`LayoutId=0`) + `VolumeChangeFix=true` + `MuteFix=true` + 显式 `Main=100,PCM=80,Mic=75,Monitor=75`。 |
| **屏幕亮度滑块（12 位）** | [`brightness/`](brightness/) · [`06`](docs/06-brightness-diagnosis.md) | ✅ **实机正常** | CSOT `MNG007DA6-2` 把 DPCD `0x722:0x723` 按 `mod 0x1000`（12 位 `0..4095`）解析，原版 `0..0xFFFF` 与旧 14 位方案都会循环绕回。v3 补丁单调映射到 `[61, 4095]`（x86_64 实测 `6051/6051` 通过）。 |
| **微信等 App 麦克风权限** | [`docs/07`](docs/07-wechat-tcc-and-keyboard.md) | ✅ **实机正常** | `1401.app` → **`Switch code signing on`**（由 `NMTrust` 接管驱动白名单），恢复 macOS TCC 正常弹窗与隐私列表。 |
| **`Win ↔ Ctrl` 键位互换** | [`keyboard/`](keyboard/) · [`docs/07`](docs/07-wechat-tcc-and-keyboard.md) | ✅ **实机正常** | `hidutil` + LaunchAgent 互换左右 `Ctrl` 与左右 `Win (Cmd)`，即开即用且登录自动生效。 |
| **触控板 + `Fn+F10` 开关** | [`trackpad/`](trackpad/) · [`01`](trackpad/docs/01-trackpad-diagnosis.md) · [`02`](trackpad/docs/02-yogasmc-fnf10-fix.md) · [`03`](trackpad/docs/03-best-fit-plan.md) | ✅ **实机正常** | 保留**原生 APIC 中断模式**（125Hz+）。免 Xcode 用 `CommandLineTools` + `MacKernelSDK` 编译修补版 `VoodooI2CHID.kext`（修 `setReport` 吞 `0x03` 字节 Bug + `ELAN06FA` `0x05`/`0x07` + 3× 重试）和 `YogaSMC.kext`（修 EC `0x1b` 误关 + 补发 `0xe3ff8064`），`Fn+F10` 联动正常。 |
| **Intel ACE/IPC4 DMIC 原型** | [`audio/dmic/`](audio/dmic/) · [`03`](audio/docs/03-windows-dmic-re.md) · [`04`](audio/docs/04-dsp-topology-analysis.md) · [`05`](audio/docs/05-dmic-architecture.md) | 🧪 离线原型 | 已确认本 SKU 内置麦不走 `IntcDMic`；保留 Windows `IntcOED`/`IntcDMic` 逆向工具、按需提取脚本（SHA-256 校验，不入库）及 C11 ACE/IPC4 协议原型（`9/9` 单测通过）。 |

> **小提示（触控板）**：如果某次刚开机触控板没反应、按一次 `Fn+F10` 就恢复，通常是联想 EC 记忆了上一次关闭状态（`0x1b=0`）。保持开启重启即可。

---

## 快速恢复 / 使用指南

> 你也可以直接在仓库 **Releases (`v1.0.0`)** 中下载已校验的 3 个开源 BSD 许可 kext 压缩包：`VoodooHDA_BL-3.7.0-alc287.kext.zip`、`VoodooI2CHID-elan06fa-ptp.kext.zip`、`YogaSMC-1.5.3-fnf10.kext.zip`（附 `SHA256SUMS-release.txt`）。

### 1. 扬声器 / 麦克风 (`VoodooHDA_BL`)
```bash
cd audio
./scripts/install-speaker-efi.sh --dry-run
sudo ./scripts/install-speaker-efi.sh           # 自动备份 OCBOOT，移除旧 voodoo-layout-id=18，不自动重启
./scripts/check-audio.sh                        # 重启后只读自检
```
回滚：`sudo ./audio/scripts/rollback-speaker-efi.sh`

### 2. 屏幕亮度 12 位 v3 补丁 (`NVRMFB.kext` 3.4.1)
```bash
cd brightness
make test                                       # 可选：离线 x86_64 汇编执行验证（6051/6051）
bash install-brightness.sh --dry-run
sudo bash install-brightness.sh                 # 自动备份 NVRMFB.kext + AuxKC 并校验全部 6 个 com.nullmoth.*
```
回滚：`sudo bash ./brightness/rollback-brightness.sh`

> **提醒**：每次 `1401` / NullMoth 升级覆盖 `NVRMFB.kext` 后，需核对 `patch_nvrmfb.py --check` 确认锚点与版本再决定是否重打。

### 3. 触控板 + `Fn+F10` (`VoodooI2CHID.kext` + `YogaSMC.kext`)
免 Xcode 直接用 Command Line Tools 源码复现编译：
```bash
cd trackpad
./polling/build_voodooi2chid.sh                 # 产出 trackpad/local-build/out/VoodooI2CHID.kext
./yogasmc-fix/build_yogasmc.sh                  # 产出 trackpad/local-build/out/YogaSMC.kext
```
也可直接从 Release 下载对应 `.kext.zip`，备份 `OCBOOT/EFI/OC` 后替换 `EFI/OC/Kexts/` 下的同名 kext（无需修改 `config.plist`，保留 `VoodooI2C 2.9.1`、`LegionI2CArrowLake 1.1.0`、`SSDT-TPD0-APIC.aml`）。

- 回滚 `YogaSMC`：`./trackpad/yogasmc-fix/rollback-yogasmc.sh --efi <OCBOOT>/EFI/OC`
- 检查触控板：`./trackpad/polling/check-trackpad.sh`

### 4. `Win ↔ Ctrl` 互换 & 微信 TCC 权限
```bash
./keyboard/install-win-ctrl-swap.sh             # 立即生效 + 登录自启
./keyboard/uninstall-win-ctrl-swap.sh           # 一键恢复默认
```
微信无法录音 / 隐私列表为空：打开 `1401.app` → 点击 `Switch code signing on` → 重启（详见 [`docs/07-wechat-tcc-and-keyboard.md`](docs/07-wechat-tcc-and-keyboard.md)）。

### 5. `1401` / `NMXAudio` 兼容性与 DMIC 固件按需提取
- 详见 [`audio/docs/00-overview-and-1401-compat.md`](audio/docs/00-overview-and-1401-compat.md)
- 如需在挂载 Windows 盘后校验/提取 Intel OED 固件到本地（已 `.gitignore`）：
  ```bash
  ./audio/scripts/extract-dmic-fw.sh --verify-only
  ```

---

## 致谢与许可

- 本仓库原创脚本、补丁与文档采用 **MIT License**（见 [LICENSE](LICENSE)）。
- 感谢开源社区：[VoodooHDA](https://github.com/CloverHackyColor/VoodooHDA) (BSD-2-Clause)、[VoodooI2C / VoodooI2CHID](https://github.com/VoodooI2C/VoodooI2C) (BSD-3-Clause)、[YogaSMC](https://github.com/zhen-zen/YogaSMC) (BSD-3-Clause)、[watchthelight-labs](https://github.com/watchthelight-labs) 以及 `NullMoth` / `1401`。
