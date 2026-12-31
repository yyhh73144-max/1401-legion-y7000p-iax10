# Hybrid Graphics (Intel Xe-LPG + RTX 5060 RTD3 0W)

Lenovo Legion Y7000P 2025 (`IAX10`) BIOS 混合显示模式补丁集合（面向 `KSLengYu/WTLIntelGfx` 与 `KSLengYu/LYLegionHybrid` 上游源码）。

## 补丁列表

| 文件 | 上游仓库 | 说明 |
| --- | --- | --- |
| [`patches/01-xegfxintelfb-iax10-bl-sleep-240lrr.patch`](patches/01-xegfxintelfb-iax10-bl-sleep-240lrr.patch) | `WTLIntelGfx` (`kexts/XeGfxIntelFB/`) | PCH PWM 亮度记忆防滑落、息屏断背光、`MNG007DA6-2` `60/240 Hz` LRR，以及 **`MXDS(0)==2` 独显直连静默门控**（不增加 `xeintelfb-starts`、不挂 `PNLF`）。 |
| [`patches/02-wtlintelgfx-iax10.patch`](patches/02-wtlintelgfx-iax10.patch) | `WTLIntelGfx` (`kext/`, `plugin/`, `xkpi/`, `userland/`, `shim/`, `tools/`, `harness/`) | `IAX10` 适配 + **`XeGfx` `MXDS(0)==2` 静默门控** + **`sysctl -a` / `debug.xegfx_mux_status` 空指针 Panic 修复（`CR2=0x2e`）** + 3 处 `xkpi` `xg_drm_attached()` 守卫 + `XeMTLAppSurfaceHolds` 类名隔离 + `XeMTLDriver` `/System/` 通配符 `"*"` 防死锁与 `MXDS=2` 静默门控。 |
| [`patches/03-lylegionhybrid-iax10.patch`](patches/03-lylegionhybrid-iax10.patch) | `LYLegionHybrid` (`kext/`, `daemon/`) | 适配 `RTX 5060` (`10de:2d59`) 的 `LegionHybrid`、`legion-dgpu`（防污染备份）、`autostart-boot.sh` / `shutdown-quiesce.sh`（启动/关机原子清理通配符 `*`、兼容 `unified` 标记）与 `xegfx-displayd`（`MXDS=2` 启动等待与 `age>=15s` 延迟补齐 NVAccel 管道）。 |
| [`../deploy/legion-gpu-stack`](../deploy/legion-gpu-stack) | 独立运维脚本 | 可回滚的双模/统一栈管理脚本（`status` / `check` / `verify` / `gen-manifest` / `discrete` / `hybrid`），含 SIP/空间/锁/`config.plist` 语义/`NMTrustList` CDHash/`AuxKC inspect` 预检及 `EXIT/INT/TERM/HUP` 原子回滚。 |

## 实机验证状态（macOS 26.7.3 `25G342`）

- ✅ **核显主显 + `1600×1000 HiDPI @ 240Hz`**：`XeGfx 0.0.48` + `XeGfxAccel 0.9.20` + `XeGfxAGDC 0.1.2` + `XeGfxIntelFB 0.10.25`。
- ✅ **亮度记忆与 `Win+Shift+Power` 息屏彻底灭背光**：实机验证通过。
- ✅ **RTX 5060 RTD3 断电态**：`debug.legionhybrid_rtd3_state=3`、`off_count=1`、`on_count=0`、`rollbacks=0`、`RP01.PSTA=0x0`、`EC0.GATY=0x0`、`RP01 linkctl=0x0c10` (`LDIS=1`)、`NVRMUserClient=0`。
- ⏳ **`60 Hz / 240 Hz` 刷新率切换**：`MNG007DA6-2` 已确认 `DPCD 0x007=0xc0`（支持 `MSA_TIMING_PAR_IGNORED`）与 `DPCD 0x107=0x80`（已开启），新 `AuxKC`（`7A98BACE-19F1-5DE2-026F-C4800B20CFBA`）已编译并通过 `13/13` 校验，**待手动重启后在系统设置实测 `60 Hz / 240 Hz`**。

## 已知待处理项

1. **手动 `dgpu wake` (`D3cold → D0`) 偶发 Panic**：`NMXAudio::stop → nmx_audio_unpublish → IOService::detach`（`CR2=0x10` 空指针解引用），需在 `NMXAudio` 增加卸载保护。
2. **电池待机底耗**：`RP01` `linkstat` 在 `MEJ0+LDIS=1` 后仍读出 `0xb081`（无外置功率计实测）；同时 `i915_disable_display=1` 未接管 eDP PSR（`DPCD 0x070=0x01`），且 Arrow Lake `PC3..PC10=0`（Uncore `~9–10 W`）、`/Library/XeGfx/desktop/xeflip-off` 导致帧拷贝合成。
