# 01 — 扬声器音量异常与内置麦克风诊断

机型：Lenovo Legion Y7000P 2025 IAX10（Ultra 7 255HX / Arrow Lake-HX，RTX 5060）
系统：macOS 26.7.3 Tahoe (25G342)，1401 / NullMoth 3.4.1，当前注入 `VoodooHDA_BL.kext` 3.7.0。

> [!IMPORTANT]
> 关键修正：本机声卡 Codec 实际为 **Realtek ALC287 (`0x10ec0287`)**，不是旧配置假设的 ALC257 (`0x10ec0257`)。

## 1. 控制器与 Codec 身份

| 项目 | 实测值 | 证据来源 |
| --- | --- | --- |
| PCI 控制器 | `HDAS@1F,3` (`8086:7f50`, `class-code 0x040100`, DSP 模式) | `ioreg-audio-pci.txt` |
| PCI 子系统 ID | `17aa:3d73` (`PCI Subvendor: 0x3d7317aa`) | `vhda_msgbuf.txt:9` |
| HDA Codec ID | `0x10ec0287` (`Vendor: 0x10ec`, `Device: 0x0287`) | `vhda_msgbuf.txt:4-6` |
| Revision / Stepping | `0x00` / `0x02` | `vhda_msgbuf.txt:7-8` |
| Codec 子系统 ID（Windows） | `17AA:3908`（`HDXLVSST.inf:124`, `ForceSST=1`） | `@win-dmic-re` 注册表核验（板消息 #7） |
| Audio FG | `nid=1`, `startNode=2`, `endNode=38`（共 36 个节点） | `vhda_msgbuf.txt:12` |
| GPIO | `0x40000005`（`NumGPIO=5`, `GPIUnsol=1`） | `vhda_msgbuf.txt:17` |

## 2. 引脚与拓扑（BIOS 默认 vs Patch 后）

由于 `VoodooHDA_BL` 3.7.0/3.7.1 内置表 `gALCConfigEntries` 中 `0x10ec0287` **不存在 layout 18**，旧的 `LayoutId=18` 与 `voodoo-layout-id=18` 完全未生效，实际一直回退到 BIOS 引脚：

| NID | Pin Config | 设备类型 / 连接 | Assoc / Seq | 追踪路径与状态 | 证据行 |
| --- | --- | --- | --- | --- | --- |
| `18 (0x12)` | `0x90a60140` | Microphone Fixed Digital Internal (`NoPresenceDetect`) | `as=4 seq=0` | `-> nid 35 -> ADC 8`, `OSS: monitor`, `PinCtl 0x20 IN`, `InAmp 0x00270300`（`+0/+30dB`, 4 档）, 当前 `[0x02 0x02]` | `18, 86, 505-517` |
| `20 (0x14)` | `0x90170110` | Speaker Fixed Analog Internal (`NoPresenceDetect`) | `as=1 seq=0` | `-> DAC 2`, `EAPD 0x02`, `PinCtl 0x40 OUT`, `OutAmp 0x80000000`（仅静音）, 当前 `[0x00 0x00]` | `20, 88, 531-546` |
| `25 (0x19)` | `0x03a11030` | Microphone Jack 1/8 Left（3.5mm 麦） | `as=3 seq=0` -> 合并 `as=4 seq=1` | `-> nid 35 -> ADC 8`, `OSS: mic`, `PinCtl 0x25 IN VREFs`, `InAmp 0x00270300`, 当前 `[0x02 0x02]` | `23, 91, 97, 586-598` |
| `33 (0x21)` | `0x03211020` | Headphones Jack 1/8 Left（3.5mm 耳机） | `as=2 seq=0` -> 合并 `as=1 seq=1` | `-> DAC 2`, `EAPD 0x02`, `PinCtl 0xc0 HP OUT`, `OutAmp 0x80000000`（仅静音）, 当前 `[0x00 0x00]` | `28, 95-96, 664-680` |
| `19,23,24,26,27,30` | `0x40000000` / `0x411111f0` | 未连接，已 `[DISABLED]` | `0` / `15` | 禁用（注：`252-253` 行对禁用节点 `23/27` 解除静音无实际影响） | `19,21-22,24-25,27,87,89-90,92-94,252-253` |
| `11 (0x0b)` | vendor widget | Realtek vendor widget | — | 被 `DisableInputMonitor=true` 禁用（`VHDevice NID=11 disabled for Realtek by user info.list`） | `41` |
| `29 (0x1d)` | beep widget | PC 蜂鸣器 | `-2` | `0x00400400 -> 0x00700400`, `OSS: speaker` | `26, 636-641` |

Jack sensing 自动合并结果（`vhda_msgbuf.txt:96-118, 148-176`）：
- `Association 0 (1) out`: `nid=20 seq=0`（扬声器）+ `nid=33 seq=1`（耳机），均走 **`DAC 2`**（48 kHz, 16/20/24-bit）。**无 seq 撞号，无双 DAC 拆分**。
- `Association 1 (4) in`: `nid=18 seq=0`（内置麦）+ `nid=25 seq=1`（3.5mm 麦），均经 `nid=35`（`audio mixer`，conn 0/3/4 均为 `[0x00 0x00]` 未静音）走 **`ADC 8`**（44.1/48/96/192 kHz, 16/20/24-bit）。`ADC 7` 因 `nid=25` 无通路被回退（`147` 行）。

## 3. `Speaker (Analog)` 音量 / 滑块 / 音质异常的根因

### 根因 1：`Master Volume (OSS: vol)` 仅挂 mute-only 引脚，未挂 `DAC 2` 增益

`vhda_msgbuf.txt:319-328`：
- `Master Volume (OSS: vol)`：`control 8 (nid 20 out)` + `control 15 (nid 33 out)` —— 两者均为 `Output amp: 0x80000000`（`mute=1 step=0 size=0 offset=0`，**无增益步进**）。
- `PCM Volume (OSS: pcm)`：`control 0 (nid 2 out)`（`0x00025757`, `mute=0 step=87 size=2 offset=87`, `-65.25/+0 dB`, 88 档）+ `control 8` + `control 15`。

反汇编 `VoodooHDA_BL` `volumeChangeHandler`（`0x2bffd..0x2c07f`）：
- 当前 `VoodooHDAEnableVolumeChangeFix = false`（`0x1b4 == 0`），系统音量滑块调用 `audioCtlOssMixerSet(pcm, 0 [SOUND_MIXER_VOLUME], val, val)`。
- 结果：`0` 档静音，`1..100` 档全部只是取消静音；`nid 2` 增益始终锁死在 `MixerValues.PCM = 95` 对应的 `0x53`（`(87*95+50)//100 = 83`, **`-3.00 dB`**，`vhda_msgbuf.txt:385`）。
- 与实测现象完全吻合：`volume-settings.txt` 显示 `output volume:1, output muted:false`，此时 `nid 20` 为 `[0x00 0x00]`（未静音），实际输出仍为约 `-3 dB` 的近满幅音量，既无法调小也易破音。

### 根因 2：`MixerValues` 缺少 `Main`（及 `Mic`/`Monitor`/`Speaker`），会触发隐性 `0` 默认值

反汇编 `initMixerDefaultValues`（`0x24010..0x241c8`）与 `_MixerValueNamesBind`（`0x659b0`）：
- 当 `Info.plist` **存在** `MixerValues` 字典时，未显式列出的键使用 `_MixerValueNamesBind` 中的默认字段，**全部为 `0`**（只有整个 `MixerValues` 字典不存在时才会走 `0x241cd` 回退表 `Main=80, PCM=95, Mic=50, iMix=70, Rec=75, Monitor=75`）。
- 当前 `current-voodoohda-info.plist` 只写了 `PCM=95, Rec=95, iGain=0, iMix=95`，因此 `Main`, `Mic`, `Monitor`, `Speaker` 均被初始化为 `0`。
- **关键联动风险**：开启 `VoodooHDAEnableVolumeChangeFix=true` + `MuteFix=true` 后，若未显式设置 `Main=100`，`audioCtlOssMixerSet` 会计算 `lvol = left[0] * left[4] / 100`，可能直接把输出乘 `0` 变完全无声。

### 根因 3：`MuteFix=false` 与 `VolumeChangeFix=true` 不匹配

反汇编 `muteChangeHandler`（`0x2c114`, `0x2c185`）：
- `MuteFix=false` 时静音/取消静音操作 `dev=0`（`Main`），取消静音会把 `Main` 写成当前滑块值，再与 `PCM` 相乘造成音量平方衰减或静默；`MuteFix=true` 时静音/取消静音改走 `dev=4`（`PCM`），保持 `Main=100` 不被污染。

### 附加核验项

- `IOAudioLevelControlMinDB = 18446744073708142592`：有符号 32 位为 `-1409024`（`0xffea8000`），即 IOFixed `-21.50 dB`，系 `VoodooHDAEngine`（`0x2acfb`）硬编码值，不代表 `nid 2` 的真实范围（`-65.25..0 dB`）。
- `Boost = 1`：反汇编 `clipOutputSamples`（`0x3d5f0..0x3d635`）显示仅在 `Boost != 0` 时对 Float32 样本执行 `mulss (float)Boost`；`Boost=1` 等价于乘 `1.0f`，改为 `0` 可跳过无效循环。
- `Noise = 0`：`0x1dcb5..0x1dcef` 映射至 `0x46a0` -> `channel->noiseLevel = 0`，正常。
- `nid 8` 当前输入值 `[0x39 0x39]` = `57/63`（`+25.50 dB`），精确等于 `Rec(95) * iMix(95) / 100 = 90% -> (63*90+50)//100 = 57`。

## 4. `Microphone (Digital)` 的真实映射

结合 `@win-dmic-re` 对 Windows 分区注册表的取证（板消息 #7）：
- 本机 `ControlSet001\Enum\INTELAUDIO` **未枚举 `IntcDMic`**，仅枚举了 `IntcOED`（`8086:7F50`）与 `RTKVHD64`（`10EC:0287&SUBSYS_17AA3908`）。
- Windows 活动内置麦克风（`麦克风阵列`, 2ch 48kHz 32-bit）为 **`rtmicarwave`（挂在 ALC287 上）**，即 macOS 中 `vhda_msgbuf.txt` 的 **`nid 18` (`0x90a60140`, Fixed Digital Mic, `OSS: monitor`)**。
- `DisableInputMonitor=true` **并非**禁用 `nid 18` 录音：反汇编 `0x2ef43..0x2ef7a` 确认它只禁用 Realtek `NID 11`（IDT `27` / AD `32`）。
- 当前 `vhda_msgbuf.txt` 中 `nid 18`（`[0x02 0x02]`, `+20 dB`）、`nid 35` conn 4（`[0x00 0x00]`）、`nid 8`（`[0x39 0x39]`）均已上电且未静音，但仍录不到声音。已排除的软件缺口：`MixerValues` 漏配了 `Monitor` 与 `Mic`（默认为 `0`）。尚待验证的硬件/固件缺口：`ForceSST=1`（`IntcOED` / Realtek 私有 verb / GPIO 或 `AIODatTableIndex=765`）是否参与 DMIC 时钟与通道使能——因此本次 `speaker/` 调优**不宣称已修复内置麦克风**，仅补全 `Monitor=75` / `Mic=75` 消除 `0` 默认值。
