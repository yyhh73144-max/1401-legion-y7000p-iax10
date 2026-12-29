# 02 — VoodooHDA 3.7.0 vs 3.7.1 对比与调优方案

## 1. 变体与版本选择（`BL` 3.7.0 vs 3.7.1）

| 对比项 | `VoodooHDA_BL.kext` 3.7.0（当前/选用） | `VoodooHDA_BL.kext` 3.7.1 |
| --- | --- | --- |
| Mach-O 文件大小 | `635,768` bytes (`x86_64`) | `635,768` bytes (`x86_64`) |
| `LC_UUID` | `AD83BA25-5C12-31D3-8E7D-BBE1DA2CBEF0` | `4B742673-410E-3CD1-8E7E-929B74C34B6C` |
| 二进制差异 | 基准 | 全文件仅 **17 字节**不同：`0x0004d8..0x0004e7`（UUID 16B）+ `0x067f14`（`'0' -> '1'` 版本号） |
| 代码与 ALC 引脚表 | 基准 | 完全一致（字节级相同） |
| 上游 `Info.plist` | 已精简为单 personality `IOPCIMatch=0x7f508086` | 重新带回 `VoodooHDA-HDMI`（`0x04000000&0xfffc0000` / `0xAA001002&0xfe00ffff`）、`IONameMatch=HDAS` 及示例 `NodesToPatch` |
| `legion.patch` 越界检查 | **未包含** | **未包含** |

关键核验结论：
1. **选择 3.7.0 原二进制不动，仅调整 `Info.plist`**：3.7.0 与 3.7.1 代码完全一致，3.7.0 已在本机 macOS 26.7.3 (25G342) 上通过 OpenCore 注入稳定加载（`kexts-loaded.txt:11`），无需引入 UUID 变更或上游 HDMI personality 风险。
2. **关于 `WTLAudio` 的 BL vs LE 说明**：`WTLAudio` 因担心 `IOAudioFamily` 重名而使用 `/Library/Extensions` 的 `LE` 变体；本机实测 `VoodooHDA_BL.kext`（内嵌 `IOAudioFamily`）经 OpenCore 注入已正常注册并挂起 `VoodooHDAEngine`，且无需改动 `/Library/Extensions` 或重建 AuxKC。
3. **安全提示（`legion.patch`）**：反汇编 `audioCtlOssMixerSet`（`0x22943..0x2294d`）与 `changeSliderValue`（`0x25560..0x2558f`）证实，3.7.0 与 3.7.1 均**没有**对 `dev`/`sliderNum < SOUND_MIXER_NRDEVICES` 做边界检查（`VoodooHDAUserClient` 可达越界写）。后续如需加固，应基于源码应用 `legion.patch` 自行编译。
4. **`IOPCIMatch` 严格限制**：必须保持 `0x7f508086`，绝不使用 `IONameMatch=HDAS` 或 `IOPCIClassMatch=0x04030000`，确保永不抢占 NVIDIA RTX 5060 HDMI (`10de:22eb`)。

## 2. ALC287 (`0x10ec0287`) 内置 Layout 核查

二进制 `gALCConfigEntries`（`0x4a1a0`, 每条 19B, 共 655 条）中 `0x10ec0287` 仅包含 **3 个 layout**（无 `18`）：

| Layout | 主要引脚差异 | Extra/Wake Verbs | 是否适配本机 (`17aa:3d73` / `3908`) |
| --- | --- | --- | --- |
| `11` | Speaker 在 `nid 23(0x17)`，Mic `nid 25(0x19)` 改为 `Line-in` | `0x02170c02` | 否（本机 `nid 23` 未接） |
| `13` | `nid 18` 改为 `0x90a00140`（Analog, `misc=1`），`nid 25` 改为 `Line-in` (`0x03811030`) | `0x01470c02`, `0x02170c02` | 劣于 BIOS（会把 3.5mm 麦改成 Line-in；EAPD 已是 `0x02`） |
| `21` | Mic 在 `nid 26(0x1a)`，`nid 25` 改为 `Line-in` | 5 条 verb 含 `0x01970724/0x01a70720/0x02170883` | 否（本机 `nid 26` 未接） |
| **`0`（BIOS 默认）** | `nid 18`=`0x90a60140`、`nid 20`=`0x90170110`、`nid 25`=`0x03a11030`、`nid 33`=`0x03211020` | 无 | **最佳**（EAPD 已开、3.5mm 麦类型正确、无 seq 撞号） |

## 3. 调优后的 `Info.plist` 变更与依据

| 键 | 原值 | 新值 | 是否由 `vhda_msgbuf`/反汇编实证 |
| --- | --- | --- | --- |
| `IOPCIMatch` | `0x7f508086` | `0x7f508086` | 必须严格匹配，避开 `10de:22eb` |
| `LayoutId` | `18` | `0` | 实证：`0x10ec0287` 无 layout 18，BIOS 引脚优于 11/13/21 |
| `VoodooHDAEnableVolumeChangeFix` | `false` | **`true`** | 实证：把输出滑块从 mute-only `vol` 切至 `pcm` (`DAC 2`, 88 档) |
| `VoodooHDAEnableMuteFix` | `false` | **`true`** | 实证：静音/取消静音切至 `pcm`，避免污染 `Main` |
| `VoodooHDAEnableHalfVolumeFix` | `false` | `false` | 实证：`0x22c53` 仅对 `dev=0` 生效，切至 `pcm` 后无用 |
| `VoodooHDAEnableHalfMicVolumeFix` | `false` | `false` | `0x22c33` 仅作用于 `nid 25` 外置麦 |
| `MixerValues.Main` | （缺失 -> `0`） | **`100`** | 实证：缺失会归零，避免与 `pcm` 相乘变无声 |
| `MixerValues.PCM` | `95` | **`80`** | 安全启动电平（`coreaudiod` 启动后由系统滑块接管） |
| `MixerValues.Mic` | （缺失 -> `0`） | **`75`** | 消除 `nid 25` 外置麦 `0` 默认值 |
| `MixerValues.Monitor` | （缺失 -> `0`） | **`75`** | 消除 `nid 18` 内置麦 `0` 默认值（**不保证修复 DMIC 无声**） |
| `MixerValues.Speaker` | （缺失 -> `0`） | `0` | 保持 `nid 29` PC 蜂鸣静音 |
| `MixerValues.Rec` / `iMix` | `95` / `95` | `85` / `85` | 适当降低模拟输入叠加增益，留出余量 |
| `MixerValues.iGain` | `0` | `0` | 无控件绑定 `igain` |
| `Boost` | `1` | **`0`** | 实证：`0x3d5f0` 跳过 `mulss 1.0f` 循环 |
| `DisableInputMonitor` | `true` | `true` | 实证：仅禁用 Realtek `NID 11`，不影响 `nid 18` 录音 |
| `NodesToPatch` | `[]` | `[]` | 实证：无引脚冲突或死扬声器引脚，无需猜测性 patch |
| `VoodooHDAVerboseLevel` | `2` | `2` | 保留用于重启后 `vhda_msgbuf` 验证 |

### 已知副作用与注意事项

1. **`VolumeChangeFix=true` 的输入滑块副作用**：反汇编 `volumeChangeHandler` 输入分支（`0x2bd64..0x2bfde`）显示，开启 `VolumeChangeFix=true` 后拖动**麦克风输入滑块**会循环把 `0..24` 全部 OSS 设备（包含 `Main=0` 与 `PCM=4`）设为该滑块值，导致扬声器音量被临时改写，重新拉一下输出滑块即可恢复。
2. **`VolumeChangeFix=true` 的输出曲线**：`audioCtlOssMixerSet`（`0x22c43..0x22d0a`）会在 `dev=4` 上启用 `ilerp(offset>>1, offset, t)`，把 `nid 2` (`offset=87`, `-65.25..0 dB`) 的 `1..100` 滑块映射为 **`43..87`（`-33.00..0.00 dB`）**，`0` 档静音。这正好避开了 `-65..-33 dB` 听不见的死区。
3. **`config.plist` 变更**：`speaker/config-patch.py` 移除过期 `voodoo-layout-id=18` boot-arg，更新 `Kernel.Add[40]` 注释为 ALC287，保留所有 GPU/显示/亮度/Wi-Fi/AMFI 参数不变。完整 diff 见 `speaker/dry-run-diff.txt`。

## 4. 在线检查 vs 需重启项

- **无需重启（仅检查）**：
  - `osascript -e 'get volume settings'` 查看当前系统音量与静音状态；在旧 kext 下拖动滑块仅在 `0` 与 `1..100` 间切换静音。
  - `shasum -a 256 -c speaker/SHA256SUMS` 与 `plutil -lint speaker/VoodooHDA_BL.kext/Contents/Info.plist`。
  - `python3 speaker/config-patch.py --dry-run --config diagnostics/current-oc-config.plist`。
- **必须重启生效**：
  - OpenCore 注入新 `EFI/OC/Kexts/VoodooHDA_BL.kext`（更新后的 `Info.plist`）与 `EFI/OC/config.plist`（移除 `voodoo-layout-id=18`）。
  - 本方案不修改 `/Library/Extensions` 或 AuxKC，不触发 `kmutil` 重建。
- **重启后验收重点**：
  1. `Speaker (Analog)` 音量滑块在 `10% / 50% / 100%` 呈现连续平滑音量变化，`0%` 与静音键有效且取消静音后音量不归零。
  2. `ioreg -r -c VoodooHDADevice` 确认 `VoodooHDAEnableVolumeChangeFix = Yes`、`VoodooHDAEnableMuteFix = Yes`、`LayoutId = 0`。
  3. 用 `vhda_msgbuf` 核对 `nid 2 Output val` 随系统滑块线性变化且 `nid 20` 不再异常固定在 `-3.00 dB`。
  4. 测试 `Microphone (Digital)` 是否随 `Monitor=75` 有电平；若仍无声，转交 `win-dmic-re` / `dmic-driver` 的 `ForceSST`/OED 路线继续跟进。
