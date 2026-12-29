# RTX 5060 HDMI/DP 音频（`com.nullmoth.NMXAudio` on `10de:22eb`）未加载根因分析与暂存修复方案

- **机型 / 系统**：Lenovo Legion Y7000P 2025 (IAX10)，Intel Core Ultra 7 255HX，RTX 5060 Laptop GPU（`10de:2d59`，音频功能 `10de:22eb`，PCI `2:0:1`，class `0x040300`），macOS 26.7.3 Tahoe (`25G342`, Darwin `25.6.0`)
- **内置声卡**：Intel Arrow Lake-HX Audio DSP `HDAS@1F,3`（`8086:7f50`，subsys `17aa:3d73`，class `0x040100`）+ Realtek ALC287（`10ec:0287`），当前由 OpenCore 注入的 `VoodooHDA_BL.kext` (3.7.0) 驱动
- **工作目录**：`${POLISH_DIR:-$HOME/1401-legion-polish}/hdmi-audio/`（严格只读系统卷、`/Library/`、`AuxKC`、`/Volumes/OCBOOT` 与 NVRAM，所有产物均暂存且仅执行 dry-run / 离线验证）

---

## 1. 一句话根因结论

`com.nullmoth.NMXAudio`（1.0.0）本身完全适配 `10de:22eb` 且已正确编入 `AuxiliaryKernelExtensions.kc`，**唯一阻止其加载的根因是 OpenCore 早期注入的 `VoodooHDA_BL.kext`（BootLoader 变体）静态内嵌了 `IOAudioFamily` 的 C++ 类（`IOAudioControl`、`IOAudioDevice`、`IOAudioEngine` 等），导致系统原生 `com.apple.iokit.IOAudioFamily`（740.1，位于 `SystemKernelExtensions.kc`）在启动时因 `OSMetaClass` 类名冲突（`0xdc00400a`）启动失败，进而连带阻塞所有依赖 `IOAudioFamily` 的内核扩展加载——包括 `com.nullmoth.NMXAudio`、`com.apple.driver.AppleUSBAudio` 和 `com.apple.driver.AudioAUUC`（均报 `0xdc008015`）。**

### 修复方案摘要
将内置 ALC287 声卡驱动从 **OpenCore EFI 中的 `VoodooHDA_BL.kext`（静态内嵌 `IOAudioFamily`）** 迁移为 **暂存构建并验证通过的 `/Library/Extensions/VoodooHDA.kext`（`LE` 变体，动态链接系统 `com.apple.iokit.IOAudioFamily`，保留 100% 相同的 ALC287 调优参数并合入 `legion.patch` 内核越界写修复）**，配合 OpenCore 禁用 `VoodooHDA_BL.kext` 并追加 `nmxaudio=2`（双保险仅限 NVIDIA HDMI/DP）。此方案**零影响**内置 ALC287 扬声器/耳机/麦克风、零触碰 `NVRMFB.kext`（12-bit 亮度 v3 补丁）与 `NVRM.kext`（`os_map_kernel_space` 补丁），同时一并恢复 RTX 5060 HDMI/DP 音频与全部 USB 音频设备（`AppleUSBAudio`）。

---

## 2. 实证链（Live Kernel Log / 二进制 / `ioreg` / 历史时间线）

### 2.1 当前启动内核日志铁证（`2026-12-29 15:30:58` 启动）

来自 `/usr/bin/log show --start "2026-12-29 15:30:55" --end "2026-12-29 15:32:00"`：

1. **T+0.85s（`15:30:59.85`）**：OpenCore 预链接注入的 `VoodooHDA_BL.kext`（`org.voodoo.driver.VoodooHDA` 3.7.0）先于 `SystemKC` / `AuxKC` 启动，绑定 `HDAS`（`8086:7f50`）并在内核全局 `OSMetaClass` 表中注册了其静态内嵌的 `IOAudioControl`、`IOAudioDevice`、`IOAudioEngine`、`IOAudioStream`、`IOAudioPort` 等类（`nm -m /Volumes/OCBOOT/EFI/OC/Kexts/VoodooHDA_BL.kext/Contents/MacOS/VoodooHDA_BL` 实证存在 `__GLOBAL__sub_I_IOAudioControl.cpp`、`__GLOBAL__sub_I_IOAudioDevice.cpp`、`__GLOBAL__sub_I_IOAudioEngine.cpp` 等，且 `OSBundleLibraries` 不含 `com.apple.iokit.IOAudioFamily`）。
2. **T+3.79s（`15:31:02.79`）**：`kernelmanagerd` 加载 `SystemKernelExtensions.kc` 与 `AuxiliaryKernelExtensions.kc`，`pci10de,22eb(0x100000384) (2:0:1)` 发布（`15:31:02.802898`），命中 `com.nullmoth.NMXAudio` 的 `HDAudioNVIDIA` personality。
3. **T+3.86s（`15:31:02.864612`）**：XNU 尝试加载 `com.nullmoth.NMXAudio` 及其依赖 `com.apple.iokit.IOAudioFamily`，**立即撞类失败**：
   ```text
   15:31:02.864612 kernel: OSMetaClass: Kext com.apple.iokit.IOAudioFamily class IOAudioControl is a duplicate;kext org.voodoo.driver.VoodooHDA already has a class by that name.
   15:31:02.864619 kernel: Kext com.apple.iokit.IOAudioFamily did not start (return code 0xdc00400a).
   15:31:02.864622 kernel: Kext com.apple.iokit.IOAudioFamily start failed (result 0xdc00400a).
   15:31:02.864624 kernel: Kext com.apple.iokit.IOAudioFamily failed to load (0xdc008017).
   15:31:02.864626 kernel: Dependency com.apple.iokit.IOAudioFamily of kext com.nullmoth.NMXAudio failed to load.
   15:31:02.864632 kernel: Can't remove kext com.apple.iokit.IOAudioFamily; services failed to terminate - 0xdc008018.
   15:31:02.864634 kernel: Kext com.nullmoth.NMXAudio failed to load (0xdc008015).
   15:31:02.864636 kernel: Failed to load kext com.nullmoth.NMXAudio (error 0xdc008015).
   ...
   15:31:03.025416 kernel: Couldn't alloc class "NMXAudio"
   ```
4. **连带受损的苹果原生驱动（同次启动完全相同错误 `0xdc008015`）**：
   - `com.apple.driver.AppleUSBAudio`（`15:31:03.017742` / `15:31:03.024651` -> `Couldn't alloc class "AppleUSBAudioComposite"`）：当前所有 USB 声卡/耳机/麦克风均失效。
   - `com.apple.driver.AudioAUUC`（`15:31:02.863413` 等 -> `Couldn't alloc class "AudioAUUCDriver"`）。
5. **为何 `kmutil showloaded` 中仍能看到 `IOAudioFamily (740.1)`**：
   - `15:31:02.864632` 显示 XNU 已将 `SystemKC` 中的 `IOAudioFamily` 映射入内存，启动失败（`0xdc00400a`）后尝试回滚移除时又因 `services failed to terminate - 0xdc008018` 无法卸载，故残留为一个未完成 `start` 的僵尸条目（refcount=3），无法满足任何依赖方。

### 2.2 同日历史时间线铁证（装 `VoodooHDA_BL` 前 `NMXAudio` 已实机跑通！）

统一日志与文件时间戳完整还原了故障引入过程：
- **`2026-12-29 00:01`**：NullMoth 3.4.1 安装 `/Library/Extensions/NMXAudio.kext` 并编入 `AuxKC`。
- **`2026-12-29 00:03–00:25`（未安装 `VoodooHDA_BL.kext` 时）**：`NMXAudio.kext` 正常加载并绑定 `02:00.1`（`10de:22eb`），`coreaudiod` 实际激活了输出设备 **`NMXAudio:02:00.1/0.0.1:out`**（`powerd` 日志实证）：
  ```text
  2026-12-29 00:25:42.016099+0800 powerd: Process coreaudiod.235 Released PreventUserIdleDisplaySleep "com.apple.audio.NMXAudio:02:00.1/0.0.1:out.context.preventuseridledisplaysleep" age:00:22:25
  ```
- **`2026-12-29 00:22`**：执行 `audio-fix/install-audio.sh` 将 `VoodooHDA_BL.kext` 写入 `/Volumes/OCBOOT/EFI/OC/Kexts/` 与 `config.plist`。
- **`2026-12-29 00:26` 重启起至今（含 `00:39`、`00:42`、`15:30:58`）**：每次启动均触发 `OSMetaClass` `IOAudioControl` 重名冲突，`NMXAudio` 与 `AppleUSBAudio` 全部加载失败（`0xdc008015`）。
- **外部佐证**：`<WTLAudio>/docs/HOW-IT-WORKS.md`（针对同款 Legion 5 15IAX10 `8086:7f50` + macOS 26.7）明确指出：
  > *"`BL`: Apple's IOAudioFamily 740.1 source compiled into the kext... On Tahoe that would register IOAudioEngine, IOAudioStream and the other class names a second time next to the real IOAudioFamily (still in the kernel collection, used by USB audio and HDMI audio), and whichever loads second fails."*

### 2.3 Live `ioreg` 与 AuxKC 状态核验

- **AuxKC**：`kmutil inspect -a x86_64 -A /Library/KernelCollections/AuxiliaryKernelExtensions.kc` 确认 `com.nullmoth.NMXAudio 1.0.0`（UUID `1737D9F3-C9D8-3D72-ACCF-514C4C18FE48`）在集合中，且 `syspolicyd` 在 `15:31:02.324333` 记录 `Kernel Extension ALLOWED`，`kernelmanagerd` 在 `15:31:02.332257` 记录 `approved`。
- **`pci10de,22eb@0,1`**（`/RP01/IOPP/pci10de,22eb`，`pcidebug = "2:0:1"`）：
  - `vendor-id = <de100000>` (`0x10de`)，`device-id = <eb220000>` (`0x22eb`)，`class-code = <00030400>` (`0x040300`)，`IODeviceMemory = 0x84000000 (16 KB)`。
  - `CHILDREN: []`（无任何驱动附着）。
- **`HDAS@1F,3`**（`pcidebug = "128:31:3"`）：
  - `vendor-id = <86800000>` (`0x8086`)，`device-id = <507f0000>` (`0x7f50`)，`class-code = <00010400>` (`0x040100`，DSP 模式)。
  - `CHILDREN: [VoodooHDADevice]`（`org.voodoo.driver.VoodooHDA` 3.7.0，提供 Speaker / Headphones / Mic）。
- **`BootKC` vs `SystemKC`**：`kmutil inspect` 确认 `com.apple.iokit.IOAudioFamily (740.1)` 与 `com.apple.iokit.IOGraphicsFamily (600)` 仅位于 `SystemKernelExtensions.kc`（Pageable KC），不在 `BootKernelExtensions.kc`。这也是 `VoodooHDA_LE` 必须安装于 `/Library/Extensions` + `AuxKC`（而不能由 OpenCore 预链接注入）的底层原因。

---

## 3. 逐项排查与排除项核验

| 排查项 | 检查对象 / 证据位置 | 核验结果 | 是否为阻塞原因 |
| --- | --- | --- | --- |
| `NMXAudio` `Info.plist` 匹配规则 | `/Library/Extensions/NMXAudio.kext/Contents/Info.plist` | `HDAudioNVIDIA`：`IOPCIClassMatch=0x04030000&0xffff0000` + `IOPCIMatch=0x000010de&0x0000ffff`，`IOProbeScore=300000`，精确匹配 `10de:22eb` | 否（正常） |
| `NMXAudio::probe` 启动参数门控 | 反汇编 `NMXAudio` `0x1a7a0..0x1a97c` | 读取 `version_major`：Darwin 25（`0x19`，即 macOS 26）**默认放行**无需 `nmxaudio=`；仅在 `-nvoff`、`nmxaudio=0` 或 `nmx-audio=0` 时退出；对 `vendor == 0x10de`（`0x1a8fd`）即使设 `nmxaudio=2` 或存在 `alcid`/`alcverbs` 也**无条件放行** | 否（正常） |
| `10de:22eb` PCI ID 支持 | 反汇编 `_hdac_probe` (`0x149a0..0x14ba0`) 与 `_hdac_devices` (`0x497e0`) | `_hdac_devices[134]` 为 `0xffff10de`（`"NVIDIA"` 通配项），结合 `class==0x04 && subclass==0x03` 返回 `BUS_PROBE_GENERIC (-100)`，命名为 `"NVIDIA (0x22eb) HDA Controller"`；且 `00:03–00:25` 已实机跑通 | 否（无需补丁） |
| `NMHDA` 与 `nmhdavol=1` | `kexts/NMHDA/nmhda.cpp:27-38`、`docs/DISPLAY-AUDIO-VOLUME.md`、反汇编 `NMXAudioEngine::initHardware` (`0x19b75`) | `NMHDA` 与 `nmhdavol=1` 仅用于 macOS 15 补丁 `AppleHDA.kext`；macOS 26 已移除 `AppleHDA.kext`。`NMXAudio`（FreeBSD `snd_hda`）自带 `NMXAudioEngine::volumeChanged` / `muteChanged`（日志串 `", volume by software"`），**不需要** `nmhdavol=1` | 否（不适用） |
| Boot-guard 熔断状态 | `nvram -p`、`/Library/NullMoth/bootguard.log`、反汇编 `attachThread` (`0x1ae9e..0x1af27`) | NVRAM 中不存在 `nullmoth-audio-attaching`；`bootguard.log` 全部正常；`NMXAudio` 未到 `probe`/`start` 阶段即因依赖失败退出 | 否（干净） |
| `kernelmanagerd` `"restricted lookup table"` 报错 | `log show` `15:31:02.34..15:31:02.52` | AuxKC 中全部 9 个非苹果签名/ad-hoc kext（含已正常加载的 `NVRM`、`NVRMFB`、`NVAccel`、`NVRMAGDC`）均输出完全相同的报错，属于 macOS 26 对 ad-hoc AuxKC 扩展的常态日志 | 否（非根因） |
| `AppleGFXHDA.kext` 抢占 | `/System/Library/Extensions/AppleGFXHDA.kext/Contents/Info.plist` | 仅匹配特定 AMD (`1002:AAF8/...`) 与旧 Intel (`8086:9DC8/...`) PCI ID，绝不匹配 `10de:22eb` 或 `8086:7f50` | 否（无冲突） |

---

## 4. 冲突分析与架构取舍

### 4.1 为何无法在“保持 `VoodooHDA_BL.kext` 原封不动加载”的前提下启动 `NMXAudio`
- XNU 的 `OSMetaClass` 类注册表为内核全局唯一命名空间。只要 `VoodooHDA_BL.kext`（静态内嵌 `IOAudioControl` 等类）在早期启动时加载，`com.apple.iokit.IOAudioFamily` 必然因 `kOSMetaClassDuplicateClass (0xdc00400a)` 无法启动。
- `NMXAudio.kext` 为 NullMoth 闭源二进制（`v3.4.1` 仓库不含其源码，见 `docs/PROVENANCE.md:39`），直接动态导入超过百个 `com.apple.iokit.IOAudioFamily` 符号。即使理论上尝试绕过 `NMXAudio` 的依赖，`com.apple.driver.AppleUSBAudio` 与 `AudioAUUC` 依然持续损坏。
- 因此，**将 `VoodooHDA` 从 `BL`（内嵌 `IOAudioFamily`）切换为 `LE`（链接系统 `IOAudioFamily`）** 是唯一彻底、无 hack、符合 XNU/IOKit 规范的根治方案。

### 4.2 双驱动共存与零冲突矩阵（迁移为 `VoodooHDA.kext` LE 后）

| 硬件设备 | PCI ID / Class | 归属驱动 | 防冲突机制 |
| --- | --- | --- | --- |
| Intel Arrow Lake-HX Audio DSP + Realtek ALC287 | `8086:7f50` / `0x040100` | `org.voodoo.driver.VoodooHDA` (`LE`, `/Library/Extensions/VoodooHDA.kext`) | 仅保留单 personality `VoodooHDA`（已删除 `VoodooHDA-HDMI` 与 `IONameMatch=HDAS`），`IOPCIMatch=0x7f508086` 严格锁死 |
| NVIDIA RTX 5060 HDMI/DP HDA | `10de:22eb` / `0x040300` | `com.nullmoth.NMXAudio` (`/Library/Extensions/NMXAudio.kext`) | `Info.plist` 仅匹配 `0x04030000&0xffff0000`（不会碰 `0x040100`）；**额外加 `nmxaudio=2`** 双保险强制 `NMXAudio::probe` 拒绝一切非 `0x10de` 控制器 |
| 公共音频框架 | — | `com.apple.iokit.IOAudioFamily` (740.1, `SystemKC`) | 唯一实例，同时服务 `VoodooHDA (LE)`、`NMXAudio`、`AppleUSBAudio`、`AudioAUUC` |

### 4.3 对现有关键补丁与安全子系统的零回归核验

1. **内置 ALC287 声卡行为 1:1 保持（并修复内核 OOB 漏洞）**：
   - 暂存的 `staged/VoodooHDA.kext` 基于 `CloverHackyColor/VoodooHDA` 审计提交 `beb415a15eca37c5aedb30c1cac95851cce53c96`（v3.7.0）+ `WTLAudio` 的 `legion.patch` 编译。
   - `IOKitPersonalities.VoodooHDA` 除 `Comment` 外，**与当前实机 `VoodooHDA_BL.kext` 的全部 ALC287 调优键逐项 100% 一致**：`IOPCIMatch=0x7f508086`、`IOProbeScore=99000`、`LayoutId=0`、`VoodooHDAEnableVolumeChangeFix=true`、`VoodooHDAEnableMuteFix=true`、`MixerValues={Main:100, PCM:80, Mic:75, Monitor:75, Rec:85, iMix:85, Speaker:0, iGain:0}`、`DisableInputMonitor=true`、`Boost=0`、`Noise=0`、`AllowMSI=true`、`Vectorize=true`、`NodesToPatch=[]`、`VoodooHDAVerboseLevel=2`。
   - 额外收益：已通过 `otool -tV` 反汇编证实 `legion.patch` 的内核越界检查生效：`changeSliderValue`（`0xab34: cmpb $0x18, %dl; ja`）与 `audioCtlOssMixerSet`（`0xd055: cmpl $0x18, %edx; ja`）消除了 `VoodooHDAUserClient` 的 230 字节内核越界写隐患。
2. **`NVRMFB.kext`（12-bit 亮度 v3 补丁）与 `NVRM.kext`（`os_map_kernel_space` 补丁）绝对保护**：
   - `apply-hdmi-audio-fix.sh` 绝不修改或覆盖这两个 kext，并在 `AuxKC` 重建前后严格校验实时 SHA-256：
     - `NVRMFB`: `fdd5f29b67ba0316f185acd01eb9802635227396602f8e3fb9d47e1ac8939ca6`
     - `NVRM`: `3e8402571f74d32d4e5e041870247557340bdab99db123c1e1649e609d173980`
   - `VoodooHDADevice.cpp:795-800` 证实 `VoodooHDAFramebufferNotifier` 仅对 ATI/AMD HDMI codec 实例化，在 ALC287 上永不触发，绝不干扰 `NVRMFB`。
3. **`NMTrust` / `NMTrustList` 与 SIP**：
   - `kexts/NMTrust/nmtrust.cpp:138-145` 证实 `NMTrust` 仅拦截 `/Library/GPUBundles/` 与 Preboot `GPUBundles` 的用户态库校验，不涉及 `/Library/Extensions/` kext 加载。
   - 当前实机 NVRAM 与 OpenCore 均已设置 `csr-active-config = 0x0A43`（`C%0a%00%00` / `QwoAAA==`），与 NullMoth AuxKC 体系完全兼容。

---

## 5. 验证 HDMI/DP 音频是否必须物理连接外接显示器？

必须分两个阶段明确区分：

1. **阶段一：驱动加载、控制器附着与 CoreAudio 设备注册 — 不需要物理连接外接显示器**
   - 即使当前仅连接内置 eDP 面板（`MNG007DA6-2`，`SPDisplaysDataType` 实证无外接屏），只要解除 `IOAudioFamily` 类冲突，重启后即可立即验证：
     - `kmutil showloaded` 同时出现 `com.apple.iokit.IOAudioFamily (740.1)`、`org.voodoo.driver.VoodooHDA (3.7.0)`、`com.nullmoth.NMXAudio (1.0.0)`；
     - `ioreg -rn "pci10de,22eb"` 下出现 `NMXAudio` / `NMXAudioDevice` / `NMXAudioEngine` 子节点；
     - `system_profiler SPAudioDataType` 同时列出内置 Realtek（Voodoo）设备和 NVIDIA `NMXAudio` 输出设备（已由 `2026-12-29 00:03–00:25` 无外接屏运行期记录的 `NMXAudio:02:00.1/0.0.1:out` 实证）；
     - 顺带验证内核日志不再出现任何 `OSMetaClass ... duplicate` 或 `AppleUSBAudio ... 0xdc008015` 报错。
2. **阶段二：ELD 协商、声道/采样率切换与实际 HDMI/DP 声音播放 — 必须物理连接支持音频的外接 HDMI/DP 显示器**
   - 反汇编 `NMXAudio` 的 `_hdaa_eld_handler`（`0xeec0..0xf003`）显示，其通过 HDA verb `0xF0900`（`GET_PIN_SENSE`）检查 Presence Detect（bit 31）和 ELD Valid（bit 30，`0x40000000`），仅当外部 HDMI/DP 接收端完成链路训练、由 NVKMS/GPU 硬件写入 ELD 后才读取 `0xF2E08` ELD 数据块（包含 CEA Short Audio Descriptors、支持的 PCM 声道数和采样率）。
   - 无物理 HDMI/DP 显示器接入时，TMDS/DP 音频流无接收端，无法验证真实发声、多口 pin 映射（pin 04/05/06/07）、热插拔重连及 `NMXAudio` 软件音量滑块衰减效果。

---

## 6. 暂存产物与离线验证记录

全部产物位于 `${POLISH_DIR:-$HOME/1401-legion-polish}/hdmi-audio/`：

| 文件 / 目录 | 职责 |
| --- | --- |
| `staged/VoodooHDA.kext` | 编好并 ad-hoc 签名的 `VoodooHDA 3.7.0 LE`（`x86_64`, `382,528 B`, UUID `650D6071-888E-3167-B4D7-0FDDB1498D75`），动态链接 `IOAudioFamily`，含 `legion.patch` + ALC287 调优 `Info.plist` |
| `staged/SHA256SUMS` | `VoodooHDA` 二进制（`11b1d3be...`）与 `Info.plist`（`59eb6dcd...`）SHA-256 校验文件 |
| `build-voodoohda-le.sh` | 可复现构建与离线自检脚本（锁定上游提交 `beb415a` + `patches/legion.patch` + `patches/kmod_info.c`） |
| `patch-oc-config.py` | 幂等 OpenCore `config.plist` 补丁脚本（默认 `--dry-run`，支持 `--apply` / `--rollback`，禁用 `VoodooHDA_BL.kext` 并追加 `nmxaudio=2`） |
| `dry-run-oc-config.diff` | 对实机 `/Volumes/OCBOOT/EFI/OC/config.plist` 的 dry-run 统一 diff（仅 2 处变更，完整保留 `nvrmtgp=1 nvrmgps=1 nvrmnvpcf=1` 及全部现有参数） |
| `apply-hdmi-audio-fix.sh` | 暂存安装脚本（默认 `--dry-run`；`--apply` 时先在 `/var/tmp` 预检 `kmutil create -n aux`、备份 `AuxKC` 和 `config.plist`、前后校验 `NVRMFB`/`NVRM` SHA-256） |
| `rollback-hdmi-audio-fix.sh` | 暂存一键回滚脚本（默认 `--dry-run`；`--apply` 时移除 `/Library/Extensions/VoodooHDA.kext`、恢复/重建 `AuxKC` 并恢复 `VoodooHDA_BL.kext`） |
| `verify-logs/` | `kmutil-libraries.txt`、`kmutil-libraries-summary.txt`、`undefined.txt`、`legion-patch-check.asm` |

### 已执行的离线验证（全部通过）
1. **符号链接与无撞类检查**：
   - `nm -m` 确认 `staged/VoodooHDA.kext` **0 个**本地定义的 `IOAudio*` 类（仅外部导入）。
   - `nm -u` 确认 **0 个** `___x86_return_thunk`、`__cxa_*`、`__Unwind_*`、`__gxx_*` 符号。
   - `kmutil libraries -p staged/VoodooHDA.kext --undef-symbols` 实证 **591/591 个未定义符号 100% 解析**于当前 macOS 26.7.3 (`25G342`) 系统集合：
     - `191` -> `com.apple.iokit.IOAudioFamily (740.1)`
     - `4` -> `com.apple.iokit.IOGraphicsFamily (600)`
     - `5` -> `com.apple.iokit.IOPCIFamily (2.9)`
     - `293` -> `com.apple.kpi.iokit (25.6.0)`
     - `96` -> `com.apple.kpi.libkern (25.6.0)`
     - `2` -> `com.apple.kpi.mach (25.6.0)`
2. **格式与签名**：`otool -hv` = `MH_KEXT_BUNDLE` (`X86_64`)，`plutil -lint` = `OK`，`codesign --verify --strict` = 通过，`shasum -a 256 -c staged/SHA256SUMS` = `OK`。
3. **脚本语法与幂等回滚测试**：`bash -n`（3 个脚本）、`python3 -m py_compile`、`apply-hdmi-audio-fix.sh --dry-run`、`rollback-hdmi-audio-fix.sh --dry-run` 全部通过；对临时副本执行 `patch-oc-config.py --apply` -> 二次 `--apply`（无变更幂等）-> `--rollback` 实证恢复后 plist 与原文件完全一致。

---

## 7. 应用步骤、重启后验收与一键回滚

> **当前未修改任何系统文件、AuxKC、NVRAM 或 OCBOOT。** 待用户准备应用并重启时按以下操作执行：

### 7.1 应用修复
```bash
# 1. 先执行只读预检（可随时运行）
bash ${POLISH_DIR:-$HOME/1401-legion-polish}/hdmi-audio/apply-hdmi-audio-fix.sh --dry-run

# 2. 正式安装（自动预检 AuxKC、备份、校验 NVRMFB/NVRM SHA-256、更新 OCBOOT config.plist）
sudo bash ${POLISH_DIR:-$HOME/1401-legion-polish}/hdmi-audio/apply-hdmi-audio-fix.sh --apply

# 3. 手动重启（新 AuxKC 首次启动略慢属正常现象）
sudo reboot
```

### 7.2 重启后验收清单
```bash
# 1. 确认 IOAudioFamily、VoodooHDA (LE)、NMXAudio 全部加载且无报错
kmutil showloaded --no-kernel-components | grep -E 'IOAudioFamily|VoodooHDA|NMXAudio|NVRMFB|NVRM'

# 2. 确认无 OSMetaClass 重复类错误、无 0xdc008015 失败
log show --last 5m --predicate 'processID == 0 AND (eventMessage CONTAINS "IOAudioFamily" OR eventMessage CONTAINS "NMXAudio" OR eventMessage CONTAINS "AppleUSBAudio")'

# 3. 确认内置 ALC287 与 NVIDIA NMXAudio 同时出现在 CoreAudio 列表
system_profiler SPAudioDataType

# 4. 确认 pci10de,22eb 与 HDAS 各自附着正确驱动
ioreg -r -n "pci10de,22eb" -d 2
ioreg -r -c VoodooHDADevice -d 1

# 5. 物理验证（接上支持音频的 HDMI/DP 显示器）：
#    在「系统设置 -> 声音 -> 输出」选择 NMXAudio HDMI/DP 输出并播放音频，确认发声正常且音量滑块可调；
#    同时确认内置扬声器音量滑块、静音、12-bit 屏幕亮度调节均无退化。
```

### 7.3 一键回滚
```bash
# 使用 apply 时生成的备份目录（或省略 --backup 让脚本干净重建 AuxKC）
sudo bash ${POLISH_DIR:-$HOME/1401-legion-polish}/hdmi-audio/rollback-hdmi-audio-fix.sh --apply --backup ${POLISH_DIR:-$HOME/1401-legion-polish}/hdmi-audio/backups/<TIMESTAMP>
sudo reboot
```
