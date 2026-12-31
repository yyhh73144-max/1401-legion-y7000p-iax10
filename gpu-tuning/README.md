# RTX 5060 Laptop (GB206-B) GPU Rendering Efficiency & Tuning (`NullMoth 3.4.1`)

针对 **Lenovo Legion Y7000P 2025 (`IAX10`) + RTX 5060 Laptop (`10de:2d59`, GB206-B, 8 GiB VRAM/BAR1) + CSOT `1600×1000 HiDPI (3200×2000) @ 240Hz`** 在 macOS 26.7.3 Tahoe + NullMoth `3.4.1` 上的用户态与内核态渲染优化，**严格保留 HiDPI 锐利字体、240Hz 刷新率、12-bit 亮度曲线与 `NMTrust` 完整代码签名兼容**。

> **合规声明**：本目录**仅包含原创补丁（`.patch`）、基准测试源码与审计报告**，不包含任何编译后的 NullMoth 二进制文件。请基于官方 NullMoth `v3.4.1` 源码树按需打补丁构建。

---

## 一、零编译立即可用配置

### 1. `/Library/GPUBundles/nvmtl/nvrm610.conf`
在保留官方默认项的基础上，推荐启用：
```ini
# --- my settings, kept on update ---
NVRM_EVENT_WAIT=1
NVMTL_HAZARD=1
NVMTL_HAZARD_DISPATCH=1
NVMTL_SURF_IMPORT_CACHE=1
```
- `NVMTL_SURF_IMPORT_CACHE=1`：消除每帧 IOSurface 重复导入的 RM ioctl 风暴（实测 4×`1600×1000` IOSurface 包装耗时 **`-69.5%`**、CPU **`-78.2%`**，位级一致）。
- 若未编译下方 `04-nvmtl-plugin-perf-v2.patch`，可在 `nvrm610.conf` 临时加 `NVMTL_SURFIN_UPLOAD=cpu` 解除 Chromium/Electron 滚动阻塞。

### 2. 内核态 `sysctl` 与 `boot-args`
- `sysctl -w debug.nvaccel_pageoff_unlocked_wait=1`：消除 `100.9 ms` 级别的 `IOGraphicsAccelerator2` 锁优先级反转超时（可通过 LaunchDaemon 持久化）。
- `boot-args` 保留 `nvfbhidpi=1 nvfb10bit=1 nvfbvrr=1 nvfbdsr=1 nvfbheads=4`，并可开启 `nvrmtgp=1`（动态 AC/DC TGP 功耗控制；`nvrmgps=1 nvrmnvpcf=1` 建议在实机测试睡眠/唤醒稳定后保留）。
- 显示模式推荐使用 **`1600×1000 HiDPI (3200×2000) @ 240.00Hz`**（对比 2560×1600 的 5120×3200 渲染缓冲节省约 42% 显存与像素填充，同时保持 2× HiDPI 清晰字体与满血 240Hz）。

---

## 二、源码补丁清单（基于 NullMoth `v3.4.1`，均支持 `patch -p1`）

| 补丁 | 目标模块 | 核心优化与实测收益 |
| --- | --- | --- |
| [`01-nvrm-hotpath.patch`](patches/01-nvrm-hotpath.patch) | `kexts/NVRM` (`NVRM.kext`) | Dekker 屏障消除 >95% 的 ISR `thread_wakeup` 风暴；消除 `kms_timers` 1:1 `thread_call` 分配抖动；`os_map_kernel_space` 日志限流与 `nv_xnu_maps_hint` 紧凑游标；`gNvClients` 扫描缩减 130×；释放 256 MiB 诊断隔离内存。 |
| [`02-nvrmfb-flip-vramgrant.patch`](patches/02-nvrmfb-flip-vramgrant.patch) | `kexts/NVRMFB` (`NVRMFB.kext`) | 将 `4.31 ms` 的 BAR1 CPU 清零移出全局 `NVRMDisplayGate`（11–18× 降低 240Hz 锁竞争，含 `gGpuStandby` + RAII 守卫 + `stop()` 屏障）；修复 `advanceFlipEpoch` 缓存抖动与 `240/s × 16.9 KiB` 堆分配；**原生 C++ 内置 CSOT `0e77:1659` 12-bit 亮度 v3 曲线（切勿再运行旧二进制补丁 `patch_nvrmfb.py`）**。 |
| [`03-nvaccel-polish.patch`](patches/03-nvaccel-polish.patch) | `kexts/NVRM/accel` (`NVAccel.kext`) | 缓存 240/s 异步翻转与 `NVRM_SS_FN_RM` 的 `OSSymbol`。 |
| [`04-nvmtl-plugin-perf-v2.patch`](patches/04-nvmtl-plugin-perf-v2.patch) | `plugin/` (`NVMTLDriver`) | **P1–P7**（`gpu_addr` 缓存、内联 `NVMTLFunction` 缓存、跳过 `vkCreateFramebuffer`、POD 采样器缓存、`VkDescriptorSet` 回收、`TOP_OF_PIPE` 屏障、围栏安全 `nvmtl_img_park` 纹理复用）实测 `3200×2000` RenderBox **`-48.5% ~ -59.6%` 耗时 / `-64% ~ -73%` CPU**；**v2 新增**：普通 App（Antigravity/Chrome/Electron/视频播放器）默认走异步 `nvmtlSurfaceIn` 上传（12×`512×512` 滚动瓦片主线程耗时从 `12.2–24.9 ms` 降至 **`1.50–1.68 ms`**，**`0/40`** 误差），同时仅 `WindowServer` 保留零拷贝主机页导入（带 `NVMTL_SURFIN_UPLOAD=host` 逃生开关与 `NVMTL_SURFIN_ORDERED` WAR 屏障）。 |
| [`05-translator-frag-pixel-hw-filter.patch`](patches/05-translator-frag-pixel-hw-filter.patch) | `translator/` (`libnvmtl_translate.dylib`) | 将片元 2D 浮点 `ClampToEdge` `MipFilter::None` 像素双线性采样下沉为硬件 `OpImageSampleExplicitLod(0.0)`：8-pass 模糊提速 **3.0–3.3×（`-65% ~ -70%`）**；1:1 HiDPI 文字/细线 **`0 / 6,400,000` 像素差异（100% 位级一致）**；`0/4096` mip 串层；自带 `NVMTL_NO_PIXEL_HW_FILTER=1` 开关。 |
| [`06-nvmtl-plugin-perf-v5.patch`](patches/06-nvmtl-plugin-perf-v5.patch) | `plugin/` (`NVMTLDriver`) | **完整版 P1–P19（基于原版 `v3.4.1`，替代 `04`）**：在 `v2`（P1–P7 + 异步表面上传）基础上新增 **P8–P18**（内存/图像绑定 `O(1)` 哈希索引、全进程异步 `surface-in`、IOSurface 线性格式缓存、`ipark` 64 槽扩容、不可变像素采样字典复用、`newTiledTextureWithBytesNoCopy` 优化、64 条纹监视器锁 + 位图、`NVMTLFunction`/静态采样器快速路径、64 槽 `_mru` 过滤表、Release 下关闭无用计数、小纹理 16 MiB 池化与空闲段合并、`mfence` 移出按行循环）以及 **P19（JBR/Android Studio NPOT 暗块修复）**。对比 `v3`：`rb_live` **`-9.28%` wall / `-6.60%` CPU**，`metal m1` **`-14.66%` wall / `-14.06%` CPU**，`metal m2` **`-11.74%` wall / `-12.30%` CPU**，`iosurf_wrap` **`-39.58%` wall**；对比 `v4` 全 7 项像素哈希一致、无性能回归。 |
| [`07-nvmtl-jbr-uv-bias.patch`](patches/07-nvmtl-jbr-uv-bias.patch) | `plugin/` (`NVMTLDriver`) | **独立最小补丁 P19（可单独用于原版 `v3.4.1` 或 `v4`）**：修复 **Android Studio / JetBrains IDE（JBR Lanai）** 圆角卡片、按钮、选中高亮出现 `16×16 pt` 透明暗块的问题。根因为 JBR 对实心内块在 `256×160` 非 2 次幂 `A8Unorm` 上采样常量整数角 `(0.875, 0.800)`，GB206 将 `0.80000001f * 160` 向下舍入至 `y=127`（空 `0x00`）。补丁仅对 JBR `frag_txt*` 掩码着色器来自 `Location 0` 的 `OpImageSampleImplicitLod` UV 加 `(+1e-6f, +1e-6f)`（保留 `frag_txt_tp` 的 `Location 1` 平铺坐标），不依赖 FNV 哈希，带 `NVMTL_NO_JBR_UV_BIAS=1` 开关。RTX 5060 实测 `256×160` `bad=128/160 -> 0/160`、`4×200` `bad=188/200 -> 0/200`，实机界面已验证恢复正常。 |
| [`11-nvrmfb-standby-hotplug-v2.patch`](patches/11-nvrmfb-standby-hotplug-v2.patch) | `kexts/NVRMFB/` | `nvfbstandby=1` `MXDS=2` 预留离线 `fb1`、HDMI 拔插 `headOff()` 重训 SCDC 根治重插无信号、内屏 `keepfront=1` 与同模式跳过根治登录屏霓虹闪烁；配套头文件 [`nvrmfb-standby/nvrmfb_standby.h`](nvrmfb-standby/nvrmfb_standby.h)。 |
| [`12-nvrmfb-hotplug-v3-flicker-fix.patch`](patches/12-nvrmfb-hotplug-v3-flicker-fix.patch) | `kexts/NVRMFB/` | **增量补丁（合在 `11` 之上，hotplug-v3 闪屏收敛）**：P0 消除 `audioFire()` 引发的 `notifyConnectionChanged(0)` 风暴与 `6×300 ms` fallback-04 重试；P1 在 `switchMode()` 中按有效视频信号时序（`nvrmfbSameSignalTimings`）判等并配合 `fHeadActive` 跳过重复 `headOff()`；P2 补齐 `IOMalloc` 失败时的 `fHdrActive` 回滚以及 `NVRMModeSwitchSkipped` / `NVRMConnectNotifies` 诊断计数。 |

> **安装提醒**：更新 `/Library/GPUBundles/NVMTLDriver.bundle` 后，必须**先深签 `.bundle`**，再运行 [`../deploy/build-nmtrust-list.py`](../deploy/build-nmtrust-list.py) 基于最终签名后的文件重建 `/Library/Extensions/NMTrustList.kext`（16/16 CDHash 匹配），并严格使用 `--repository /Library/Extensions` 重建 `/Library/KernelCollections/AuxiliaryKernelExtensions.kc`（切勿指向临时目录）。

---

## 三、明确禁止开启的选项（本机实测已否决）

| 选项 | 禁止原因（实机/源码实证） |
| --- | --- |
| `NVENCVT_BLACKWELL_AV1DEC=1` | RTX 5060 Blackwell (`0xcfb0`) 缺少公开 AV1/VP9 方法表：实测 AV1 `av1dec_tu` 卡死超时，VP9 每帧 `error notifier 0xffff` + `1000 ms` 超时（`-12909`）。保持关闭，H.264/HEVC 继续走内置 NVDEC（实测 1080p HEVC `~937 FPS`），AV1/VP9 走 20 核 CPU 软解。 |
| `nvrtd3=1` | 独显直连且 DSDT 无 `_PR3`，零省电且存在永久黑屏风险。 |
| `NVK_LOCAL_MAP_SYSMEM=0` / `NVMTL_SHARED_VRAM=1` / `NVMTL_FBFETCH_WS=1` | 导致 WindowServer 通道挂起或显存不稳定。 |
| `NVRM_EVENT_WAIT=0` | 导致 CPU 占用暴增 `+33% ~ +91%` 且无帧率收益。 |
| `NVMTL_NO_ORDER_BARRIER=1`（全局） | 仅适合独立 Compute 进程按需开启，全局开启可能导致无追踪 bindless 游戏渲染异常。 |

---

## 四、完整审计报告与基准测试

- 统一对抗审查结论：[`GPU_VERIFICATION_VERDICT.md`](GPU_VERIFICATION_VERDICT.md)
- 用户态 Metal / Translator / NVK 审计：[`AUDIT_REPORT.md`](AUDIT_REPORT.md)
- 内核态 NVRM / NVRMFB / NVAccel 审计：[`KERNEL_GPU_AUDIT.md`](KERNEL_GPU_AUDIT.md)
- 基准与正确性测试源码：[`benchmarks/`](benchmarks/)
