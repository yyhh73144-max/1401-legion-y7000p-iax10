# VoodooHDA 3.7.6（混合/独显统一音频与空闲底噪根治）

基于 `KSLengYu/VoodooHDA-Legion` (`v3.7.6`) 的 `IAX10` ALC287 + Arrow Lake `8086:7f50` 音频调优说明与补丁：

- `CGCTL 0x48` bit 6 与 `extdpAudioWake(1 → 0)` 同步复位，消除加载后 `chk=00008000` 导致的持续电流声与爆音。
- **空闲功放自动断电（speaker-idle-buzz-fix）**：在 `Info-Legion.plist` 中配置 `LayoutId=13`、`InhibitCache=true`、`oGain=0`、`SAMPLE_OFFSET/LATENCY=256`，并在 `VoodooHDAEngine` / `VoodooHDADevice` / `Parser` 中加入：
  - 按需功放管理（2 秒空闲宽限计时器，播放前 `mute → EAPD ON → 20 ms → unmute`，停止后 `mute → 15 ms → EAPD OFF`，彻底消除空闲扬声器底噪与开关爆音）；
  - 按 association 隔离 EAPD 控制（`nid 20` 扬声器与 `nid 33` 耳机互不干扰），唤醒时同步复位 `oGain=0`。
- **双麦克风恢复（mic-fix，零回环不引入底噪）**：ALC287（`0x10ec0287`）同时承载内置麦克风（`nid 18 → 36 → ADC 7`）与 3.5 mm 耳机麦（`nid 25 → 35 → ADC 8`）：
  - `Info-Legion.plist` 设置 `Rec=85`（`+23.25 dB`）、`Line=34`（`+10 dB` 并恢复 `nid 25` `VREF=0x25` 偏置）、`iMix=100`（`ADC 8` 必须的单位系数；已验证 `nid 35 → DAC 2/3` 无回环），严格保持 `DisableInputMonitor=true`、`Monitor=0`、`iGain=0`、`Speaker=0`；
  - `VoodooHDAEngine` 新增 `resolveInputOssDev()`，将两路输入引擎的 macOS 音量滑块与静音开关正确绑定到 `SOUND_MIXER_RECLEV`（原版硬编码 `SOUND_MIXER_MIC` 导致调节无效）。
  - 首次重启后需在系统设置 → 声音 → 输入中确认 `Line In` 与 `Internal Microphone` 处于未静音状态（旧 `DeviceSettings.plist` 可能残留 `mute=1`）。
- `OSBundleLibraries` 补齐 `com.apple.kpi.bsd`（`sysctl_register_oid` 依赖）。
- 如需为 NVIDIA HDMI/DP（`NMXAudio`）启用 macOS 原生音量滑块与静音控制，请配合上层目录的 [`../patch-nmxaudio-hdmi-volume.py`](../patch-nmxaudio-hdmi-volume.py)（5 字节 SSE 软件音量补丁）。
- 实机验证（用户确认）：扬声器/耳机无爆音、无空闲电流底噪，HDMI/DP 音量调节正常；配套 `legion-hybrid-latency.patch` 见本目录。
