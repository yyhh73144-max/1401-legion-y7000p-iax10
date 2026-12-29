# 00. 项目总览与 1401 / NullMoth 兼容性审计

- **目标机型**：Lenovo Legion Y7000P 2025 (IAX10)
- **平台**：Intel Core Ultra 7 255HX (Arrow Lake-HX) + NVIDIA GeForce RTX 5060 Laptop (`10de:2d59`, subsystem `17aa:8015`, Blackwell)
- **系统环境**：macOS 26.7.3 Tahoe (`25G342`), Darwin `25.6.0` (`x86_64`)
- **图形栈**：1401 / NullMoth `3.4.1`（`NVRM` / `NVAccel` / `NVRMFB` / `NVRMAGDC` + `NMTrust` / `NMTrustList`）
- **审计范围**：`/Applications/1401.app/Contents/Resources/`、`/Library/Extensions/NMXAudio.kext/Contents/Info.plist`、`/Library/NullMoth/`（仅读取非敏感元数据）、`/Library/KernelCollections/AuxiliaryKernelExtensions.kc` 与本机 `ioreg` / `kmutil` 状态

---

## 1. 分层架构总览

本项目采用**双层隔离架构**，保证日常可用音频与实验性 DMIC 原型互不干扰，且不向 Git 提交任何专有固件或系统隐私数据：

1. **扬声器 / 模拟音频层（稳定可落地）**
   - 使用 OpenCore 注入的 `VoodooHDA_BL.kext`（位于 `EFI/OC/Kexts/`，通过 `speaker/config-patch.py` 管理 `EFI/OC/config.plist`）。
   - 仅精确匹配 Intel 音频控制器 `8086:7f50`（`IOPCIMatch = 0x7f508086`），避免触碰 RTX 5060 HDMI/DP 音频控制器 `10de:22eb`。
   - 不写入 `/Library/Extensions/`，不重建 `AuxiliaryKernelExtensions.kc`。
2. **Intel SST / OED DMIC 适配层（离线原型阶段）**
   - 从本机 Windows 分区按需提取 Intel 固件与拓扑到已 `.gitignore` 的 `local-firmware/`，通过 `dmic/firmware-manifest.json` 校验路径、大小与 SHA-256。
   - 在 `dmic/` 下独立开发与单元测试 IPC4、固件头校验、拓扑/DMIC 配置、DMA BDL 与 SPSC 环形缓冲原型，待后续板级验证。
3. **隐私与安全边界**
   - `backups/`、`diagnostics/`、`local-firmware/` 全部被 `.gitignore` 排除（`diagnostics/current-oc-config.plist` 与 `dmesg-full.txt` 实测包含 SMBIOS 序列号/MLB/UUID 或 MAC/IP 特征）。
   - 所有安装/回滚脚本均支持 `--dry-run`，自动备份、校验 `SHA256SUMS` 与 `plutil -lint`、同目录原子替换，且绝不执行 `sudo` 提权、不触碰 `/Library/Extensions` 或 AuxKC、不自动重启。

---

## 2. 本机音频 PCI 设备与 `NMXAudio.kext` 匹配规则审计

### 2.1 本机 PCI 音频控制器实测

| 设备节点 | PCI 路径 | Vendor:Device | Subsystem | `class-code`（小端 / 标准类码） | 当前驱动绑定 |
|---|---|---|---|---|---|
| `HDAS@1F,3` | `PC02/HDAS@1f0003` (`128:31:3`) | `8086:7f50` | `17aa:3d73` | `<00010400>` / `0x040100` (Multimedia Audio / DSP) | `org.voodoo.driver.VoodooHDA` (`3.7.0`, OpenCore 注入) |
| `pci10de,22eb@0,1` | `RP01@6/IOPP/pci10de,22eb@0,1` (`2:0:1`) | `10de:22eb` | `10de:0000` | `<00030400>` / `0x040300` (HD Audio) | 无（未绑定子驱动） |

### 2.2 `NMXAudio.kext` `Info.plist` 精确匹配规则

来自 `/Library/Extensions/NMXAudio.kext/Contents/Info.plist`（`com.nullmoth.NMXAudio` `1.0.0`，`Mach-O 64-bit kext bundle x86_64`，`OSBundleRequired = Root`）：

| Personality | `IOPCIClassMatch` | `IOPCIMatch` | `IOProbeScore` | `IOProviderClass` | 目标 |
|---|---|---|---|---|---|
| `HDAudio` | `0x04030000&0xffff0000` | （无） | `5000` | `IOPCIDevice` | 通用标准 HD Audio (`0x0403xx`) |
| `HDAudioNVIDIA` | `0x04030000&0xffff0000` | `0x000010de&0x0000ffff` | `300000` | `IOPCIDevice` | NVIDIA HDMI/DP HD Audio (`10de:*`, `0x0403xx`) |

### 2.3 为什么 `NMXAudio` 遗漏了 `8086:7f50`

- `HDAS@1F,3` (`8086:7f50`) 在 Arrow Lake-HX DSP/SST 模式下上报的 PCI 类码是 **`0x040100`**（`Multimedia Audio Controller`），而不是传统 HD Audio 的 **`0x040300`**。
- `NMXAudio.kext` 的两个 Personality 均硬性限定 `IOPCIClassMatch = 0x04030000&0xffff0000`，掩码后要求高 16 位等于 `0x0403`。因此 IOKit 在匹配阶段就会直接跳过 `8086:7f50`，`NMXAudio` 根本不会被调度到 `HDAS@1F,3`。
- 补充实测观察：本机 `AuxiliaryKernelExtensions.kc` 中已包含 `com.nullmoth.NMXAudio 1.0.0`（与 `NVRM` 等一同打包），但当前会话 `kmutil showloaded` 中并未看到 `com.nullmoth.NMXAudio` 加载，`pci10de,22eb@0,1` 也无子驱动绑定（`nvram` 与 `boot-args` 中无 `nmxaudio=` 参数，`dmesg-full.txt` 中无 `NMXAudio` 日志）。其二进制内嵌有 `nmxaudio=0`、`nmxaudio=2 (NVIDIA HDMI/DP only)` 及音频启动保护字符串（若上次启动在音频初始化期间中断，本次会跳过音频启动）。因此排查 NVIDIA HDMI/DP 音频属于独立的后续议题，不影响本项目聚焦的 `8086:7f50` 扬声器与 DMIC。

---

## 3. Probe Score 交互：`NMXAudio` vs `VoodooHDA_BL`

| 控制器 | `class-code` | `NMXAudio` 得分 | `VoodooHDA_BL` 得分 | 实际获胜者与安全性 |
|---|---|---|---|---|
| `8086:7f50` (`HDAS@1F,3`) | `0x040100` | 不匹配 | **`99000`** (`IOPCIMatch = 0x7f508086`) | `VoodooHDA_BL` 独占绑定 |
| `10de:22eb` (RTX 5060 HDMI) | `0x040300` | **`300000`** (`HDAudioNVIDIA`) | 不匹配（因严格限定 `0x7f508086`） | 归属 `NMXAudio`（绝不被 `VoodooHDA_BL` 抢占） |
| 未来上游若仅放宽 `0x04010000&0xffff0000` | `0x040100` | `5000` (`HDAudio`) | **`99000`** | `VoodooHDA_BL` 仍稳赢，无冲突 |
| 未来上游若新增 `8086:7f50` 专用匹配且得分 `> 99000` | `0x040100` | `> 99000` | `99000` | 会切换至 `NMXAudio`；届时应禁用 `VoodooHDA_BL.kext` 或使用 `nmxaudio=0`/`nmxaudio=2` 明确仲裁 |

> **关键约束**：`VoodooHDA_BL.kext` 的 `IOPCIMatch` 必须保持严格为 `0x7f508086`，切勿改写为通用类匹配（如 `0x04030000&0xffff0000`），否则可能抢占 `10de:22eb` 并与 `NMXAudio` 冲突。

---

## 4. `1401` / NullMoth 更新与 OpenCore `EFI/OC` vs `/Library/Extensions` AuxKC 的交互

审计 `/Applications/1401.app/Contents/Resources/nullmoth-setup.sh`、`nullmoth-uninstall.sh` 与 `/Library/NullMoth/bootguard.sh` 后确认：

### 4.1 两种注入路径的区别

| 维度 | 1401 / NullMoth 栈（GPU + `NMXAudio`） | 本项目 `VoodooHDA_BL.kext` |
|---|---|---|
| 存放位置 | `/Library/Extensions/*.kext` + `/Library/GPUBundles/` | `EFI/OC/Kexts/VoodooHDA_BL.kext` |
| 加载机制 | 重建 `/Library/KernelCollections/AuxiliaryKernelExtensions.kc`（`schg` 不可变标记） | OpenCore 引导期注入（`MinKernel 25.0.0`, `MaxKernel 25.99.99`） |
| SIP / `AuxKC` 依赖 | 强依赖 `csr-active-config` 与 `kmutil create -n aux` | 不修改 `/Library/Extensions`，不触发 `kmutil` |
| `1401` 卸载脚本影响 | `nullmoth-uninstall.sh` 移除 `NVRM`/`NVAccel`/`NVRMFB`/`NVRMAGDC`/`NVPrimarySelector`/`NMXAudio`/`NMIntelFB`/`NMGopFB`/`NMTrustList` 并重建 AuxKC | 完全不受影响 |

### 4.2 `1401` 更新时对 `EFI/OC/config.plist` 的修改行为

- `nullmoth-setup.sh` **会**读写 OpenCore `config.plist`，主要触及：
  - `NVRAM.Add.7C436110-AB2A-4BBB-A880-FE41995C9F82.boot-args`：仅移除 `DROP_ARGS`（`nv_disable=1`、`-wegnoegpu`）并按需追加 `WANT_ARGS`（如 `nvfb=1`、`nvaccel=1`、`nvfbheads=4`、`-nvkmsnosmooth`、`amfi_get_out_of_my_way=0x1`、`amfi=0x80`、`ipc_control_port_options=0` 等）。**未知自定义参数（如 `voodoo-layout-id=18`）会被保留。**
  - `NVRAM.Add.<GUID>.csr-active-config`：按位 OR `SIP_BITS = 0x0A43`（小端字节 `<430a0000>`）。
  - `NVRAM.Delete.<GUID>`：确保包含 `boot-args` 与 `csr-active-config`，使 OpenCore 每次启动重写。
  - `Misc.Security.SecureBootModel`、`UEFI.Quirks.ResizeGpuBars`、`Booter.Quirks.ResizeAppleGpuBars`、`Kernel.Block`（以及 `osupdate` 流程中的临时 `-nvoff`）。
- 不会删除 `Kernel.Add` 中的 `VoodooHDA_BL.kext`。但建议每次升级 `1401` 或 macOS 后执行一次 `scripts/check-audio.sh` 复核 `boot-args` 与 `VoodooHDA_BL` 加载状态。
- 本项目脚本 `speaker/config-patch.py` 也必须遵循对等原则：**保留所有 GPU / 显示 / 亮度 / Wi-Fi / SIP 相关键值与 `boot-args` 不变**。

### 4.3 `csr-active-config = 0x0A43` 与 `bootguard` / `lastgood` 机制

- 本机当前 `csr-active-config` 为 `430a0000`（小端 `0x0A43`），由 `1401`（`SIP_BITS=$((0x0A43))`）按以下 XNU `csr.h` 位组合：
  - `0x0001` (`CSR_ALLOW_UNTRUSTED_KEXTS`) — 关闭 Kext 签名限制
  - `0x0002` (`CSR_ALLOW_UNRESTRICTED_FS`) — 关闭文件系统保护
  - `0x0040` (`CSR_ALLOW_UNRESTRICTED_NVRAM`) — 关闭 NVRAM 保护
  - `0x0200` (`CSR_ALLOW_UNAPPROVED_KEXTS`) — 允许未批准的第三方 kext
  - `0x0800` (`CSR_ALLOW_UNAUTHENTICATED_ROOT`) — 允许未认证根卷
  与本机 `csrutil status` 输出（Kext Signing / Filesystem Protections / NVRAM Protections 为 disabled）一致。
- `/Library/NullMoth/bootguard.sh` 在每次启动时监控 `WindowServer` 进程稳定性 45 秒及 `WindowServer*.ips` 崩溃报告数，并检查 `sysctl -n debug.nvaccelfb == 1`；确认桌面稳定后清除 `nullmoth-nv-starts` / `nullmoth-ws-loop`、写入 `nullmoth-nv-ok=1`，并在 `/Library/NullMoth/bootguard.log` 记录 `this start counts as good`（当前最近 5 次启动均正常通过，`/Library/NullMoth/lastgood.log` 显示 `keeping it`）。
- 音频侧改动位于 OpenCore 注入层，**不会**被 `bootguard.sh` 当作显卡崩溃回滚；若音频 kext 自身引发早期 kernel panic，需依赖 OpenCore 备份与 `scripts/rollback-speaker-efi.sh` 恢复（见 [README.md](../README.md)）。
- **注意**：`1401` 自身的 `nullmoth-setup.sh --update finish` 在收尾时会重建 AuxKC 并自动重启，因此若同时升级 1401 与调试音频，应**分步进行**，不要在音频未验证前叠加 1401 升级。

---

## 5. 向上游 `1401` / NullMoth 贡献 Arrow Lake-HX `8086:7f50` + SST DMIC 的检查清单

- [ ] **PCI 类码与精确匹配**：在 `NMXAudio`（或独立 Intel DSP 子驱动）中确认是否对 `class-code 0x040100` 开放按 VID:DID 白名单匹配（如 `8086:7f50`），保持低于/高于 `VoodooHDA_BL` 的显式 `IOProbeScore` 策略，并确保与 `HDAudioNVIDIA` (`10de:*`, `300000`) 互不干扰。
- [ ] **支持 `nmxaudio=` 显式开关与子设备隔离**：当用户选择 OpenCore 注入 `VoodooHDA_BL` 时，可通过 `nmxaudio=2` 仅保留 NVIDIA HDMI/DP，避免双驱动竞争同一 `IOPCIDevice`。
- [ ] **验证 `NMXAudio` 本机加载状态**：向上游反馈在 RTX 5060 (`10de:2d59` / `10de:22eb`) + macOS `26.7.3` (`25G342`) + `1401 3.4.1` 下，`com.nullmoth.NMXAudio` 已进入 AuxKC 但未出现在 `kmutil showloaded` / `pci10de,22eb` 的原因（需在启动早期收集 `NMXAudio` 日志确认是否被 `boot guard` 或 `probe` 跳过）。
- [ ] **Realtek ALC287 / Legion `17aa:3d73` (codec subsys `17aa:3908`) 扬声器与内置麦克风修复**：整理 `docs/01-speaker-diagnosis.md` 与 `docs/02-voodoohda-tuning.md` 中经过 live `vhda_msgbuf` 验证的节点拓扑、混音/音量修复项与 `VoodooHDA_BL` 参数（注：Windows 注册表逆向证实本机内置麦克风阵列走 ALC287 `NID 18` 而非 `IntcDMic`，见 `docs/03-windows-dmic-re.md`），确认可复现后再上游化。
- [ ] **Arrow Lake-HX SST/OED DMIC 固件与版权边界**：绝不向上游仓库提交 Intel/Realtek 专有 `.bin`/`.sys`/`.oec`；仅提供：
  - 基于 `dmic/firmware-manifest.json` 的哈希与版本元数据；
  - 清晰的本地提取说明（或由用户端合法提取）；
  - 经实机验证的 IPC4 握手、拓扑加载、PDM DMIC 网关参数及 CoreAudio 桥接实现（参见 `docs/03-windows-dmic-re.md`、`docs/04-dsp-topology-analysis.md`、`docs/05-dmic-architecture.md`）。
- [ ] **macOS 26 Tahoe 与 AuxKC 回归测试**：覆盖 cold boot、睡眠唤醒（D0i3/S0ix）、音频热插拔、音量/静音滑块、与 `bootguard.sh` 共存，以及 `1401` 升级/卸载无残留。
