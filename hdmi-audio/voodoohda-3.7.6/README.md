# VoodooHDA 3.7.6（混合模式音频修复）

基于 `KSLengYu/VoodooHDA-Legion` (`v3.7.6`) 的 `IAX10` 混合模式 ALC287 + Arrow Lake `8086:7f50` 音频调优说明与补丁：

- `CGCTL 0x48` bit 6 与 `extdpAudioWake(1 → 0)` 同步复位，消除加载后 `chk=00008000` 导致的持续电流声与爆音。
- `Info-Legion.plist` 配置 `LayoutId=13`、`InhibitCache=false`、`VolumeChangeFix=false`、`MuteFix=false`，并在 `MixerValues` 中设置 **`Line=0`**（消除空置 3.5 mm 接口 `nid 25` 的 `+20 dB` 底噪增益）。
- `OSBundleLibraries` 补齐 `com.apple.kpi.bsd`（`sysctl_register_oid` 依赖）。
- 实机验证（用户确认）：无爆音、无电流音，扬声器播放正常；配套 `legion-hybrid-latency.patch` 见本目录。
