# Userland GPU Rendering Efficiency Audit (`NVMTLDriver` / `RenderBox` / `NVK` / Shader Translator)

**Target System**: Lenovo Legion Y7000P 2025 (IAX10), Intel Core Ultra 7 255HX, NVIDIA GeForce RTX 5060 Laptop GPU (`10de:2d59`, GB206-B, SM120 Blackwell, 8 GiB VRAM, PCIe 5.0 x8, 8 GiB BAR1, 26 SMs, measured `bw_probe2` R+W `263.1 GB/s`), built-in display `1600x1000 HiDPI (3200x2000) @ 240Hz`, macOS 26.7.3 (`25G342`), NullMoth `v3.4.1`.

**Strict Read-Only Verification**: Zero modifications were made to `/Library/GPUBundles`, `/Library/Extensions`, `OCBOOT`, `AuxKC`, NVRAM, or `/Library/GPUBundles/nvmtl/nvrm610.conf`. Live hashes verified unchanged before and after all tests:
- `/Library/GPUBundles/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver`: `bcb41ef66fb153317570301360e4ed170397ca4545ad517043251f000d205689`
- `/Library/GPUBundles/NVMTLDriver.bundle/Contents/MacOS/libnvmtl_translate.dylib`: `077a87417c725c7b366b5e4feb41739eaf94c28ed147b02e483d2183764b6eeb`
- `/Library/GPUBundles/nvmtl/libvulkan_nouveau.dylib`: `aea0ff958931fc728b7282c9bc1400180787bfcea8c2c8717949bf2f3101c1c0`
- `/Library/GPUBundles/nvmtl/nvrm610.conf`: `4e6b41214e8d2af503f254b51f3fd3e0f1579bb9d817c3a598451b12ebbd49b8`

---

## 1. Executive Summary & Ranked Recommendations

All measurements below use **5-round paired alternating `A/B / B/A` microbenchmarks** with warmup and pixel-hash verification (see `run_ab_suite.py`, `ab_layer1.json`, `ab_driver.json`, `ab_ablation.json`, `ab_layer3.json`) plus live `sample` CPU profiling (`rb_steady_sample.txt` vs `rb_patched_sample.txt`).

| Rank | Layer & Candidate | Primary Bottleneck Solved | Measured Gain (5-round paired A/B median) | `NMTrust` / Rebuild Impact | Verdict |
|---:|---|---|---|---|---|
| **1** | **L1 Config**: `NVMTL_SURF_IMPORT_CACHE=1` | Per-frame IOSurface VRAM import RM ioctl storm (`NVMTLDevice.m:1556`, `nvmtl_vk.c:2884`) | **`-69.4%` to `-74.3%` wall**, **`-78.9%` CPU** on 4× `1600x1000` IOSurface wrap (`1.371 -> 0.420 ms`), bit-exact `0xff194c7f` | **None** (config-only, 0 hash changes) | **KEEP (P0)** |
| **2** | **L3 Translator Patch**: Fragment pixel-coord linear HW filter (`OpImageSampleExplicitLod(0.0)`) | 4× `OpImageFetch` software bilinear emulation on 24 live macOS Tahoe fragment shaders (`sample.rs:215, 901`) | **`-70.00%` GPU wall (`41.60 -> 12.48 ms`, 3.33× faster)** on `3200x2000` 8-pass 7-tap blur; **`0/4096`** mip-bleed; `99.37%` exact / `100%` `±1` LSB | Rebuilds `libnvmtl_translate.dylib` (**+1 hash** in `NMTrustList`) | **KEEP (P0 GPU)** |
| **3** | **L2 `plugin/` Patch P7**: Fence-safe transient optimal image park (`nvmtl_img_park`) | `685/1112` samples (`62%`) of real 3200x2000 `RenderBox` in `newTextureWithDescriptor:` (`nvk_AllocateMemory` + `nvk_BindImageMemory2`) | **`-43.66%` wall**, **`-62.39%` CPU** isolated on real macOS 26 `RenderBox` `3200x2000` (`1.223 -> 0.689 ms`); bit-exact pixels; `60/60` async stress pass | Rebuilds `NVMTLDriver` (**+1 hash** in `NMTrustList`) | **KEEP (P0 CPU/RM)** |
| **4** | **L2 `plugin/` Patches P1–P6**: Cached `gpu_addr` + fast `nvmtl_address_snapshot`, inline `NVMTLFunction` ivars, skip unused `vkCreateFramebuffer` on `vkCmdBeginRendering`, POD pixel-sampler cache, witness-certified `VkDescriptorSet` recycle + `bindtable` pool + CTZ scan + dynamic-state elision, `TOP_OF_PIPE` barrier stage | Draw-encoding hotspots (`nvmtl_address_snapshot`, `nvmtlBindSamplerPipeline`, `objc_getAssociatedObject`, `nvmtlSamplerPipeline`, `nvk_AllocateDescriptorSets`, `vkCreateFramebuffer`) | **`-9.63%` wall**, **`-44.03%` CPU** on 640-draw Metal UI (`11.18 -> 10.11 ms`, `2.71 -> 1.52 ms` CPU); combined P1–P7 on real `3200x2000` `RenderBox`: **`-48.5%` wall / `-64.0%` CPU** (`-59.6%` wall / `-73.0%` CPU steady-state, `761 -> 1884 FPS`), bit-exact | Same `NVMTLDriver` binary as P7 | **KEEP (P0 CPU)** |
| **5** | **L1 Config**: `NVMTL_DESC_BATCH=8` (if NOT deploying L2 P5) | Over-allocating/freeing 32 descriptor sets per CB when `RenderBox` uses 9 and `CoreImage` uses 2–7 (`nvmtl_vk.c:4266`) | **`-2.65%` to `-3.06%` wall**, **`-0.87%` to `-2.95%` CPU** across `rb_live`, `ci_blur`, `metal m1` | **None** (config-only; superseded by L2 P5) | **KEEP (config-only)** |
| **6** | **L1 Config**: `NVRM_EVENT_WAIT=1` (already live) | CPU busy-spin on GPU fence completion (`nvk-macos.patch:9755`) | Disabling (`1->0`) raises CPU **`+33.1%` (RenderBox), `+49.1%` (CoreImage), `+90.5%` (Metal)** with no wall gain | **None** (already enabled) | **KEEP (already live)** |
| **7** | **L1 Config (Scoped/Optional)**: `NVMTL_NO_ORDER_BARRIER=1` + `NVMTL_IMAGE_LAYOUT_GENERAL=1` | Unconditional `WFI + FLUSH_SHADER_DATA` after every dispatch/render pass (`nvmtl_vk.c:4062, 7109, 8258`) defeating `NVMTL_HAZARD_DISPATCH=1` | **`-39.86%` to `-44.42%` wall** on 32–64 independent compute dispatches (`0.502 -> 0.279 ms`), `-1.94%` on 16-pass Metal UI; **neutral (`~0%`)** on serial `rb_live`/`ci_blur` | **None** — **CAVEAT**: risky globally for games using untracked bindless heaps (Cyberpunk 2077, `nvmtl_vk.c:4047`) | **OPTIONAL / SCOPED** |

**Combined Full-Stack Result (Stock v3.4.1 `-O2` vs Staged `P1–P7` + `Layer 3` Translator, 5-round paired A/B):**
- **Real macOS 26 `RenderBox.framework` `3200x2000` HiDPI** (`rb_live_bench`): `1.276 -> 0.649 ms/frame` (**`-49.14%` wall**, bit-exact 35-frame pixel hash `0x5431d5782dcfba9`; **`-59.6%` steady-state at 1,884 FPS** across 4,000 frames, bit-exact pixel hash `0x1a21aa646c06359d`), **`-64.0%` to `-73.0%` CPU**.
- **Fullscreen `3200x2000` 8-pass 7-tap Pixel-Sampler GPU Blur** (`bench_rb_metal mode=2`): `42.023 -> 12.583 ms/frame` (**`-70.06%` wall, 3.34× speedup**), `-68.74%` CPU.
- **Combined `3200x2000` UI Compositor + Blur + Compute** (`bench_rb_metal mode=0`): `4.667 -> 3.433 ms/frame` (**`-26.44%` wall**), **`-45.71%` CPU**.
- **640-Draw CPU-Heavy Metal UI** (`bench_rb_metal mode=1`): `11.177 -> 8.028 ms/frame` (**`-28.17%` wall**), **`-42.99%` CPU**.

---

## 2. Layer 1: Zero-Rebuild Configuration Audit (`nvrm610.conf`)

Live `/Library/GPUBundles/nvmtl/nvrm610.conf` currently sets:
`NVMTL_VRAM_WS_NONIMAGE_MB=0`, `NVMTL_VRAM_HEADROOM_MB=256`, `NVMTL_RES2_WS=1`, `NVMTL_GSUB_HOSTPTR_LIFT=1`, `NVMTL_NAK_ARR_SCRATCH=0`, `NVRM_EVENT_WAIT=1`, `NVMTL_HAZARD=1`, `NVMTL_HAZARD_DISPATCH=1`.

### 2.1 Measured Paired Alternating A/B Results (`ab_layer1.json`, 5 rounds each, pixel-hash verified)

| Candidate Knob | Workload | Baseline Wall | Candidate Wall | Wall Δ | Baseline CPU | Candidate CPU | CPU Δ | Pixel Hash | Verdict |
|---|---|---:|---:|---:|---:|---:|---:|---|---|
| `NVMTL_SURF_IMPORT_CACHE=1` | `bench_iosurface_wrap` | 1.371 ms | **0.420 ms** | **-69.37%** | 1.011 ms | **0.213 ms** | **-78.93%** | Exact | **KEEP** |
| `SURF_IMPORT_CACHE+HOST_PAGES` | `bench_iosurface_wrap` | 1.363 ms | 0.350 ms | -74.32% | 1.013 ms | 0.209 ms | -79.37% | Exact | DROP extra flag (same as IC alone) |
| `SURF_IMPORT_CACHE+PLANE_SEED` | `bench_iosurface_wrap` | 1.336 ms | 0.345 ms | -74.18% | 1.008 ms | 0.210 ms | -79.17% | Exact | DROP extra flag (same as IC alone) |
| `NVMTL_DESC_BATCH=8` | `rb_live_bench` | 1.246 ms | **1.213 ms** | **-2.65%** | 1.612 ms | 1.598 ms | -0.87% | Exact | **KEEP** (if no L2 P5) |
| `NVMTL_DESC_BATCH=8` | `bench_rb_metal m1` | 11.275 ms | 11.215 ms | -0.53% | 2.681 ms | **2.602 ms** | **-2.95%** | Exact | **KEEP** (if no L2 P5) |
| `NVMTL_DESC_BATCH=8` | `bench_ci_blur` | 3.371 ms | **3.268 ms** | **-3.06%** | 1.362 ms | 1.338 ms | -1.76% | Exact | **KEEP** (if no L2 P5) |
| `NVMTL_NO_ORDER_BARRIER=1` | `bench_barrier_drain` (32 disp) | 0.296 ms | **0.178 ms** | **-39.86%** | 0.148 ms | 0.138 ms | -6.76% | Exact | **OPTIONAL (scoped)** |
| `NVMTL_NO_ORDER_BARRIER=1` | `bench_barrier_drain` (64 disp) | 0.502 ms | **0.279 ms** | **-44.42%** | 0.211 ms | 0.205 ms | -2.84% | Exact | **OPTIONAL (scoped)** |
| `NVMTL_NO_ORDER_BARRIER=1` | `bench_rb_metal m1` (16 pass) | 11.244 ms | **11.026 ms** | **-1.94%** | 2.630 ms | 2.667 ms | +1.41% | Exact | **OPTIONAL (scoped)** |
| `NVMTL_NO_ORDER_BARRIER=1` | `rb_live_bench` / `ci_blur` | 1.185 / 3.297 | 1.218 / 3.338 | +2.8% / +1.2% | 1.586 / 1.356 | 1.604 / 1.372 | +1.1% / +1.2% | Exact | Neutral on serial passes |
| `NVMTL_IMAGE_LAYOUT_GENERAL=1` | `rb_live` / `ci_blur` / `m0` | 1.243 / 3.478 / 4.658 | 1.212 / 3.490 / 5.083 | -2.5% / +0.4% / +9.1%* | 1.627 / 1.369 / 1.059 | 1.612 / 1.352 / 1.058 | -0.9% / -1.2% / -0.1% | Exact | Superseded by L2 P6 |
| `NVMTL_PRIVATE_POOL+IMAGE_POOL=1` | `rb_live` / `ci_blur` | 1.209 / 3.295 | 1.226 / 3.328 | +1.4% / +1.0% | 1.610 / 1.360 | 1.610 / 1.362 | 0.0% / +0.2% | Exact | **DROP** (placebo >4 MiB) |
| `NVMTL_GDQ_RES=1` | `rb_live` / `ci_blur` | 1.261 / 3.323 | 1.270 / 3.352 | +0.7% / +0.9% | 1.616 / 1.371 | 1.629 / 1.377 | +0.8% / +0.4% | Exact | **DROP** |
| `NVRM_EVENT_WAIT` (`1 -> 0`) | `rb_live` / `ci_blur` / `m0` | 1.236 / 3.335 / 4.692 | 1.178 / 3.523 / 4.668 | -4.7% / +5.6% / -0.5% | 1.615 / 1.361 / 1.077 | **2.149 / 2.029 / 2.052** | **+33% / +49% / +91%** | Exact | **KEEP `=1`** |
| `NVMTL_ASYNC_TEX_UPLOAD=1` | `rb_live` / `ci_blur` | 1.237 / 3.329 | 1.178 / 3.347 | -4.8% / +0.5% | 1.623 / 1.390 | 1.586 / 1.369 | -2.3% / -1.5% | Exact | **OPTIONAL** (GL texture upload heavy apps) |
| `NVK_CMDMEM_RECYCLE=1` | `rb_live` / `metal m1` | 1.290 / 11.284 | 1.265 / 11.170 | -1.9% / -1.0% | 1.622 / 2.651 | 1.612 / 2.600 | -0.6% / -1.9% | Exact | Marginal (noise floor vs slab) |

*\*`metal m0` wall spread had ±8% GPU P-state boost wobble across short 30-frame runs (`[4.62..5.59]`); CPU was flat `-0.09%`.*

### 2.2 Exact Mechanisms & Safety Notes for Layer 1
1. **`NVMTL_SURF_IMPORT_CACHE=1`** (`NVMTLDevice.m:1556-1645`, `nvmtl_import_cache.h:1-89`, `nvmtl_vk.c:2884-2920`):
   - **Mechanism**: Every frame CoreAnimation / WindowServer wraps an app's backing `IOSurface` in a new `MTLTexture`. With the cache off (default), `nvmtl_ic_get` falls through to `nvmtl_vk_surface_vram` -> `open("/dev/null")` + `vkAllocateMemory(ImportFd)` + `vkCreateBuffer` + `vkBindBufferMemory` + `vkFreeMemory` on destroy (4 kernel RM round-trips per surface per frame). With `NVMTL_SURF_IMPORT_CACHE=1`, wrappers of the same live surface share one import (2s idle TTL, 64 MiB single-surface cap on 8 GB VRAM).
   - **Security/Correctness**: The old predictable-cookie vulnerability (`pid<<32|counter`) was fixed in v3.4.1 using 64-bit `arc4random_buf` (`NVMTLDevice.m:1621`, `docs/REDTEAM-USERSPACE.md:79`). Zero visual artifacts, zero `NMTrust` impact.
2. **`NVMTL_NO_ORDER_BARRIER=1`** (`nvmtl_vk.c:4055-4067, 7109, 7191, 7212, 8258, 9635`) — **Smoking Gun + Honest Caveat**:
   - **Mechanism**: Even with live `NVMTL_HAZARD=1` + `NVMTL_HAZARD_DISPATCH=1`, `nvmtl_order_barrier(c)` runs unconditionally after EVERY compute dispatch and render pass (`rb_diag.log:199`). Disassembly of live `/Library/GPUBundles/nvmtl/libvulkan_nouveau.dylib` (`_nvk_cmd_flush_wait_dep`, `0xe69f3–0xe6e80`) proves `srcStage = COMPUTE_SHADER | COLOR_ATTACHMENT_OUTPUT` + `srcAccess = VK_ACCESS_SHADER_WRITE_BIT` emits `NV9097_INVALIDATE_SHADER_CACHES(WFI=1, DATA=1)` (`0x80140087`), completely defeating `NVMTL_HAZARD_DISPATCH=1` on independent dispatches (`-44.42%` when removed).
   - **Correctness/Risk**: Passed `test_hazard_correctness` (25 rounds of RAW/WAR/WAW render→compute→compute→render→indirect, `0` mismatches). **HOWEVER**, `nvmtl_vk.c:4047` documents that games writing through untracked bindless device pointers / heaps without `useResource:`/`MTLFence` (e.g., Cyberpunk 2077) can fault or over-light without `nvmtl_order_barrier`. Therefore, **do NOT disable globally in `nvmtl_vk.c`**; keep it as an explicit opt-in knob for desktop/native Metal workflows or per-process `NVMTL_PROCESS_ENV=1`.
3. **Why `NVMTL_IMAGE_POOL=1` is a placebo on 3200x2000 RenderBox**: `NVMTL_POOL_MAX = 4 MiB` (`nvmtl_vk.c:1698, 11385`), whereas a `3200x2000` BGRA8 surface is `25.6 MiB` and a `1600x1000` layer is `6.4 MiB`. Even below 4 MiB, `image_pool_bind` still calls `vkCreateImage` + `vkBindImageMemory` (`nvk_BindImageMemory2`, 2 RM ioctls). Solved completely by **Layer 2 Patch P7**.

---

## 3. Layer 2: `NVMTLDriver` (`plugin/`) Source Patches (P1–P7)

Staged unified patch: [`patches/nvmtl_plugin_perf.patch`](gpu-metal/patches/nvmtl_plugin_perf.patch) (cleanly applies via `patch --dry-run -p1` to stock NullMoth `v3.4.1`).
Staged release binary: [`staged/NVMTLDriver`](gpu-metal/staged/NVMTLDriver) — SHA-256 `3fa60384559981a2d89a74710d49c5f5547b64ed56527b80142de6c42420a56a`, **`0` compiler warnings**, **`minos 15.0`**, `sdk 26.5`, `-O2 -DNVMTL_RELEASE=1`, ad-hoc signed (`codesign --verify --strict` OK, `Identifier=com.nullmoth.NVMTLDriver`), verified `NVMTL_FLAVOR=release` with `0` dev-request strings.

### 3.1 Patch Breakdown & Exact `file:line` Mechanisms

- **P1 — Cached `nvk_buffer.gpu_addr` + Fast `nvmtl_address_snapshot`** (`nvmtl_vk.h:26`, `nvmtl_vk.c:3255, 4026, 4396, 11043`):
  - Stock `nvmtl_address_snapshot` called `nvmtl_vk_buffer_address(&g_dummyBuf)` (`vkGetBufferDeviceAddress`) up to 32× per stage (64 Vulkan calls/draw), re-queried `page->buffer`'s VA every snapshot, scanned 128 `nvmtl_slot` structs (4 KiB) even with 0 textures bound, and performed 192 uncoalesced scalar WC stores directly to `page->buffer.map`.
  - Fix: C11 acquire/release cached `gpu_addr` keyed by `gpu_addr_buf == b->buf`; hoisted `dummy_va`; tracked `tex_bound[2][2]` bitmask in `nvmtl_bind_slot`; staged all 192 words in a cacheable stack buffer and burst-copied with one `memcpy`.
- **P2 — Inline `NVMTLFunction` Caches & `_lastRetainedSel`** (`NVMTLObjects.h:75, 304`, `NVMTLEmbedded.m:167, 234, 281`, `NVMTLObjects.m:1196, 4183`, `nvmtl_vk.c:4865`):
  - Stock `nvmtl_bind_embedded` took 4 global ObjC runtime locks per draw via `objc_getAssociatedObject` (`nvmtl_static_samplers` + `nvmtl_embedded_plan` × 2 stages), and `nvmtlBindSamplerPipeline` inserted `selected` into `_cb->_resources` on every draw.
  - Fix: Direct acquire/release ivars (`_staticSamplers`, `_embeddedPlan`, `_spvFnv`) on `NVMTLFunction`, zero-work fast-return in `nvmtl_bind_embedded` when empty and `!nvmtl_vk_has_parked_samplers`, and `_lastRetainedSel` fast-path on `NVMTLRenderCommandEncoder`.
- **P3 — Skip Unused `vkCreateFramebuffer` / `nvmtl_rp_variant` on `vkCmdBeginRendering`** (`nvmtl_vk.c:7815-7895`):
  - Stock `nvmtl_vk_cmd_begin_pass` unconditionally created/retained/destroyed a `VkFramebuffer` and locked `g_rpv_lock` in `nvmtl_rp_variant` even when `use_dyn` (`NVMTL_HAZARD=1` + `vkCmdBeginRendering`) never used `c->fb` or `VkRenderPass`.
  - Fix: Bypass framebuffer creation, retention, destruction, and `nvmtl_rp_variant` when `use_dyn == 1`, preserving attachment layout updates identically.
- **P4 — Lock-Light Compact POD Pixel-Sampler Variant Cache (Render & Compute)** (`nvmtl_pix_samp_cache.h`, `NVMTLDevice.m:2726`, `NVMTLObjects.h:177, 300`, `NVMTLObjects.m:4073, 4573, 5110, 6610, 7090`):
  - Stock `nvmtlSamplerPipeline` serialized `NSJSONSerialization` + cloned `NSMutableDictionary` + contended on `@synchronized(_ps)` on encoder transitions (live `driver_ab` showed `varhit 0 varmiss 35`).
  - Fix: Pack pixel-sampler descriptors into a 12-byte POD `nvmtl_pix_samp_val` at `newSamplerStateWithDescriptor:` time; maintain bitmasked `nvmtl_rpix_key` / `nvmtl_cpix_key` on encoders; look up via an 8-slot `os_unfair_lock` MRU cache (`NVMTLRPixCache` / `NVMTLCPixCache`, deduplicated on concurrent cold miss) on pipelines. Falls back cleanly to full `NSDictionary` translator path only on true cold misses.
- **P5 — Witness-Certified `g_setLayout` Descriptor Set Recycle + `nvmtl_bindtable` Pool + CTZ Scan + Dynamic-State Elision** (`nvmtl_vk.h:77, 98, 141`, `nvmtl_vk.c:3268, 4499, 4619, 5264, 8396, 8559, 9912`):
  - Tags `nvk_setref.kind` (`0` = fetch/fcopy, `1` = `g_setLayout`, `2` = `g_glUniformLayout`); recycles `kind == 1` sets into a 512-entry stack under `g_desc_lock` **strictly when `nvmtl_keep_verdict(c->wseq) > 0`** (both fence AND GPU witness certified completion; unused `dcache` sets always safe; opt-out `NVMTL_NO_SET_RECYCLE=1`).
  - Pools up to 16 `nvmtl_bindtable` (`~57 KiB`) structs to avoid per-CB `medium_malloc`/`medium_free`.
  - Replaces 193-slot linear loop in `nvmtl_snapshot_set_md` with `__builtin_ctzll` bit-scan (`_Static_assert(NVMTL_STEX_BASE == 193)`).
  - Elides redundant per-draw `sample_pattern` push constants, `vkCmdSetPrimitiveTopology`/`RestartEnable`, `vkCmdBindIndexBuffer`, and `vkCmdBindVertexBuffers`/`2` (invalidated on pass begin/end, patch draws, and pipeline `vin_dyn` transitions).
- **P6 — Fix `srcStageMask` When `srcAccessMask == 0`** (`nvmtl_vk.c:9695`, `nvmtl_hazard.h:872`):
  - Uses `VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT` instead of `ALL_COMMANDS_BIT` when `srcA == 0` in `img_to` and blit pre-barriers, eliminating NVK's unconditional `WAIT_FOR_IDLE` (verified by `_nvk_cmd_flush_wait_dep` disassembly).
- **P7 — Fence-Safe Transient Optimal Private Image Park (`nvmtl_img_park`)** (`nvmtl_vk.h:37`, `nvmtl_vk.c:383-398, 1809-1988, 2178, 2534, 2678, 2945, 3005, 9065`):
  - Reuses complete `(VkImage, VkDeviceMemory, VkImageView)` bundles for single-owner private optimal colour textures (`<= 64 MiB`, park capped at `16` images / `256 MiB`, `2s` idle TTL; opt-out `NVMTL_NO_IMGREUSE=1`).
  - Excludes placed, pooled, sparse, buffer-alias/IOSurface, multisample, `viewStorage`, `up_token != 0`, and sysmem-spilled images.
  - **Fence safety & VRAM reclamation**: Records `seq = nvmtl_grace_seq_locked()` on park and marks `nvmtl_im_parked` under `g_ipark_lock -> g_sl_lock` before publishing; `ipark_take` ONLY hands out entries with `seq <= __atomic_load_n(&g_cmd_finished_seq, __ATOMIC_ACQUIRE)`. Full-park eviction prefers completed entries and refuses to drop in-flight images; `ipark_dispose` logs `nvmtl_fx_image_gone(..., NVMTL_FX_PARKED, NULL)` and routes any in-flight entry through `g_grace_head`. Aged entries (`> 2s`) are reaped from `nvmtl_image_grace_reap()` via lock-free-checked `ipark_reap_aged()`. Completed entries are drained both in `nvmtl_vk_vram_wall` and on `VK_ERROR_OUT_OF_DEVICE_MEMORY` in `nvmtl_vk_alloc_image_mem` (with retry BEFORE `res2` eviction or sysmem spill).

### 3.2 Before vs After Live `sample` Profile on Real macOS 26 `RenderBox` (`3200x2000` HiDPI, 4000 frames)

| Symbol (max inclusive samples) | Stock `-O2` (`rb_steady_sample.txt`) | Patched P1–P7 (`rb_patched_sample.txt`) | Reduction |
|---|---:|---:|---:|
| **`newTextureWithDescriptor:`** | **685** | **2** | **-99.7%** |
| **`nvk_BindImageMemory2`** | **362** | **0** | **-100.0%** |
| **`nvk_AllocateMemory`** | **111** | **0** | **-100.0%** |
| **`nvmtl_vk_image_destroy`** | **228** | **3** | **-98.7%** |
| **`nvmtlBindSamplerPipeline`** | **64** | **29** | **-54.7%** |
| **`objc_getAssociatedObject`** | **6** | **0** | **-100.0%** |
| **`nvmtl_address_snapshot`** | **21** | **3** | **-85.7%** |
| **`vk_common_GetBufferDeviceAddress`** | **5** | **0** | **-100.0%** |
| **`nvmtl_snapshot_set_c`** | **22** | **6** | **-72.7%** |
| **`nvk_AllocateDescriptorSets` / `Free`** | **3 / 3** | **0 / 0** | **-100.0%** |
| `nvmtl_gsub_finish` (sleeping on GPU) | 540 | 1227 | CPU now finishes encoding 3.7× faster |
| **Steady-State Result (4000 frames)** | **1.313 ms wall / 1.583 ms CPU (761.4 FPS)** | **0.531 ms wall / 0.427 ms CPU (1883.9 FPS)** | **-59.6% wall / -73.0% CPU (2.47× FPS)** |

### 3.3 Paired Driver A/B & Component Ablation (`ab_driver.json`, `ab_ablation.json`, 5 rounds each)

| Test | Stock / Base Wall | Patched Wall | Wall Δ | Base CPU | Patched CPU | CPU Δ | Pixel Hash |
|---|---:|---:|---:|---:|---:|---:|---|
| Stock vs P1–P7 [`rb_live 3200x2000`] | 1.274 ms | **0.656 ms** | **-48.51%** | 1.617 ms | **0.583 ms** | **-63.95%** | Exact |
| Stock vs P1–P7 [`metal m0 combined`] | 5.432 ms | **4.764 ms** | **-12.30%** | 1.054 ms | **0.581 ms** | **-44.88%** | Exact |
| Stock vs P1–P7 [`metal m1 640-draw`] | 11.256 ms | **10.047 ms** | **-10.74%** | 2.700 ms | **1.494 ms** | **-44.67%** | Exact |
| Stock vs P1–P7 [`metal m2 GPU blur`] | 41.056 ms | 41.235 ms | +0.44% | 0.915 ms | 0.824 ms | -9.95% | Exact |
| Ablate: Stock vs **P1–P6 only** [`metal m1`] | 11.182 ms | **10.105 ms** | **-9.63%** | 2.714 ms | **1.519 ms** | **-44.03%** | Exact |
| Ablate: Stock vs **P1–P6 only** [`rb_live`] | 1.216 ms | **1.185 ms** | **-2.55%** | 1.616 ms | **1.552 ms** | **-3.96%** | Exact |
| Ablate: **P1–P6 vs +P7 (imgpark)** [`rb_live`] | 1.223 ms | **0.689 ms** | **-43.66%** | 1.550 ms | **0.583 ms** | **-62.39%** | Exact |
| Ablate: **no-set-rec vs +P5 set-rec** [`metal m1`] | 10.256 ms | **10.127 ms** | **-1.26%** | 1.683 ms | **1.535 ms** | **-8.79%** | Exact |

**Correctness Stress Tests on Final Signed Staged `NVMTLDriver` (`3fa603845599`):**
- `test_hazard_correctness 20` (RAW/WAR/WAW render↔compute↔indirect): **`0` mismatches — PASS** (both default and `+NO_ORDER_BARRIER=1 +IMAGE_LAYOUT_GENERAL=1`).
- `test_ipark_stress 60` (60 frames, 6 concurrent in-flight async CBs releasing transient `1600x1000` private textures immediately after commit): **`0` mismatches — PASS**.

---

## 4. Layer 3: Shader Translator Patch (`libnvmtl_translate.dylib`)

Staged unified patch: [`patches/translator_frag_pixel_hw_filter.patch`](gpu-metal/patches/translator_frag_pixel_hw_filter.patch) (cleanly applies via `patch --dry-run -p1`).
Staged binary: [`staged/libnvmtl_translate.dylib`](gpu-metal/staged/libnvmtl_translate.dylib) — SHA-256 `af965b3c45be817da6ffec8583bea2faa9285318b5a9bed1291d5a3f377b039d`, `x86_64`, **`0` warnings**, **`0` build-machine path leaks**, ad-hoc signed.

### 4.1 Root Cause & Live Evidence on This Mac
- A read-only opcode scan of all 1,243 live cached SPIR-V shaders in `~/Library/Caches/nvmtl/spvcache` confirmed **24 real fragment shaders on this Mac emit 214 `OpImageFetch` software bilinear emulations (4–17 fetches per shader)**.
- In `translator/translator/src/passes/air_calls/images/sample.rs:896-905`, `pixel_linear_hw_coord` explicitly rejected `Stage::Fragment` (`None if ctx.stage == Stage::Fragment => return None`) because stock `sample.rs:218-225` recursively called `lower_sample` without forcing explicit LOD `0.0`, causing fragment shaders to emit `OpImageSampleImplicitLod` and pick wrong mip levels when sampling mipmapped textures (e.g., MetalFX `MFX_NORMALIZE`, because `NVMTLDevice.m:2745` creates pixel `VkSampler`s with `maxLod = VK_LOD_CLAMP_NONE`).
- **Fix (`sample.rs:214-245, 912-918`)**: Emit `OpSampledImage` + `push_image_sample_min_lod(..., Some(SampleLevel::Explicit(0.0f)), force_lod0=true, ...)` directly for 2D float `ClampToEdge` `MipFilter::None` pixel-coordinate linear samples with zero/no offset in **both** `Stage::Compute` and `Stage::Fragment`. Because `OpImageSampleExplicitLod(0.0)` never evaluates screen-space derivatives (`dUV/dx, dUV/dy`), Vulkan guarantees `λ = 0.0` (strictly mip level 0) regardless of `maxLod`.

### 4.2 Correctness & Performance Proof (`ab_layer3.json`, 5 rounds each)
1. **Rust Unit Tests + `spirv-val`**: `cargo test pixel_linear` -> **`6 passed; 0 failed`**, including new `native_fragment_pixel_linear_2d_clamp_to_edge_uses_explicit_lod0_hw_filter` asserting `OpImageSampleExplicitLod`, `!OpImageSampleImplicitLod`, `!OpImageFetch`, `OpImageQuerySize`, `OpFDiv`, and `spirv-val`.
2. **Live RTX 5060 Silicon Mipmap-Bleed Regression Test (`test_pixel_hw_filter`)**: Samples a `512x512` mipmapped texture (mip 0 = pure green, mips 1..9 = pure red) at 8× minification (`dCoord/dx = 8` → implicit LOD 3) with both `constexpr` and runtime pixel-coordinate linear samplers:
   - **`MIP_BLEED_TEST constexpr_bad=0/4096 runtime_bad=0/4096 status=PASS`**.
3. **Visual Parity vs Software 4-Fetch (`NVMTL_NO_PIXEL_HW_FILTER=1`)**:
   - `256x256` RGBA8 7-tap fractional-offset blur (`262,144` bytes): **`260,486/262,144` (99.37%) byte-exact**, **`262,144/262,144` (100.00%) within `±1` LSB (`max_delta=1`, `mean_delta=0.00632 / 255`)** — expected 8-bit hardware TMU sub-texel weight quantization vs FP32 software interpolation.
4. **Paired 5-Round Alternating A/B GPU Measurements (`ab_layer3.json`)**:

| Comparison | Workload | Baseline Wall | Candidate Wall | Wall Δ | Baseline CPU | Candidate CPU | CPU Δ |
|---|---|---:|---:|---:|---:|---:|---:|
| **Isolated L3** (`NO_PIXEL_HW_FILTER=1` vs `0`) | `bench_rb_metal m2` (3200x2000 8-pass blur) | 41.598 ms | **12.478 ms** | **-70.00% (3.33×)** | 0.790 ms | **0.326 ms** | **-58.73%** |
| **Full Stack** (Stock vs P1–P7 + L3) | `bench_rb_metal m2` (GPU blur) | 42.023 ms | **12.583 ms** | **-70.06% (3.34×)** | 1.078 ms | **0.337 ms** | **-68.74%** |
| **Full Stack** (Stock vs P1–P7 + L3) | `bench_rb_metal m0` (combined UI) | 4.667 ms | **3.433 ms** | **-26.44%** | 1.048 ms | **0.569 ms** | **-45.71%** |
| **Full Stack** (Stock vs P1–P7 + L3) | `bench_rb_metal m1` (640-draw UI) | 11.177 ms | **8.028 ms** | **-28.17%** | 2.617 ms | **1.492 ms** | **-42.99%** |
| **Full Stack** (Stock vs P1–P7 + L3) | `rb_live_bench` (`3200x2000` RenderBox) | 1.276 ms | **0.649 ms** | **-49.14%** | 4.072* ms | **1.786* ms** | **-56.14%** |

*\*`rb_live` CPU in `ab_layer3.json` includes cold `spvcache` compilation on round 1 with isolated `HOME`; steady-state warmed CPU is `1.617 -> 0.583 ms` (`-63.95%`, `ab_driver.json`).*

---

## 5. Layer 4: Mesa `NVK` (`libvulkan_nouveau.dylib`) Audit Notes

Audited all `nvk/*.patch` files and disassembled live `/Library/GPUBundles/nvmtl/libvulkan_nouveau.dylib`:
- Already active in live binary: `NVK_CMDMEM_SLAB_KB=1024` (`nvk-slabdef.patch`), `NVRM_XNU_HUBS=4` (`nvk-hubfix.patch`), `NVMTL_GDQ_DQ=1`, `NVRM_610_BOOST=BURST` (`nvk-perf-boost-burst.patch`).
- Disassembly of `_nvk_cmd_flush_wait_dep` (`0xe69f3–0xe6e80`) + `_vk_expand_pipeline_stage_flags2` proved `ALL_COMMANDS_BIT` (`0x10000`) sets `WAIT_FOR_IDLE` even when `srcAccessMask == 0`, while `TOP_OF_PIPE_BIT` (`0x1`) does not — fixed cleanly in userland (**Patch P6**) without rebuilding Mesa.
- Disassembly of `_nvk_AllocateDescriptorSets` / `_nvk_FreeDescriptorSets` confirmed per-set `vk_object_zalloc` + `util_vma_heap_alloc`/`free` — eliminated completely in userland (**Patch P5**).
- `nvk_BindImageMemory2` performs 2 kernel RM VA/bind ioctls per transient texture create + `nvk_AllocateMemory` performs 3 — eliminated completely in userland (**Patch P7**), coordinating with `gpu-kernel-fb` (`#49`, `#52`).
- Minor upstream observation (no NVK rebuild justified): `nvk_AllocateMemory -> nvmtl_cfg_getenv -> snprintf` took 4/1112 samples in stock `rb_steady_sample.txt`, now `0` samples with Patch P7.

---

## 6. Explicit DROP / DO-NOT-ENABLE List

| Knob / Idea | Reason to DROP |
|---|---|
| `NVK_LOCAL_MAP_SYSMEM=0` | **DO NOT ENABLE**: Hangs WindowServer GFX channel (`nvk-macos.patch:11230`). |
| `NVMTL_SHARED_VRAM=1` | **DO NOT ENABLE globally**: Causes VRAM pressure / instability in WindowServer (`nvmtl_app_profile.h:66`). |
| `NVMTL_FBFETCH_WS=1` | **DO NOT ENABLE**: Unqualified on desktop WindowServer (`nvmtl_vk.c:4656`). |
| `NVRM_EVENT_WAIT=0` | **DO NOT DISABLE**: Measured `+33%` to `+91%` CPU regression across all workloads (`ab_layer1.json`). |
| `NVMTL_PRIVATE_POOL=1` / `NVMTL_IMAGE_POOL=1` | **DROP**: Placebo (`+1.0%` to `+1.4%`) on `RenderBox`/`CoreImage` because `NVMTL_POOL_MAX = 4 MiB` misses 6.4–25.6 MiB HiDPI surfaces and still runs `nvk_BindImageMemory2`. |
| `NVMTL_GDQ_RES=1` | **DROP**: Measured `+0.7%` to `+0.9%` neutral/slower on `rb_live` and `ci_blur`. |
| `NVMTL_HOST_PAGES_SHARE=1` / `NVMTL_PLANE_SEED=1` | **DROP**: Zero additional gain over `NVMTL_SURF_IMPORT_CACHE=1` alone on VRAM-shared single-plane surfaces. |
| `NVK_CMDMEM_RECYCLE=1` | **DROP**: Within noise floor (`-1.0%` to `-1.9%`) on top of already-active 1024 KB cmdmem slabs. |

---

## 7. Risk, Compatibility & `NMTrust` Summary

- **HiDPI `3200x2000` Crisp Fonts & `240Hz` Refresh**: 100% preserved. Zero resolution/scaling/display-mode changes; `rb_live_bench` renders real CoreText HiDPI text at `3200x2000` scale `2.0` with bit-exact output.
- **`NVRMFB` 12-bit Brightness v3 & Sleep/Wake**: Untouched (userland-only changes; `NVRM`/`NVRMFB`/`NVAccel`/`AuxKC`/`OCBOOT` untouched).
- **`NMTrust` 16-Hash Allow-List**:
  - **Layer 1 (`nvrm610.conf`: add `NVMTL_SURF_IMPORT_CACHE=1`, and `NVMTL_DESC_BATCH=8` if not deploying L2)**: **0 hash changes** (zero rebuild, instant rollback).
  - **Layer 2 (`staged/NVMTLDriver`, ad-hoc signed `com.nullmoth.NVMTLDriver`, SHA `3fa603845599...`)**: **1 hash update** in `NMTrustList` (note: if the entire `NVMTLDriver.bundle` is re-signed at install time, compute and record the **post-sign** Mach-O SHA-256 into `NMTrustList`; rollback = restore backup `bcb41ef6...`).
  - **Layer 3 (`staged/libnvmtl_translate.dylib`, SHA `af965b3c45be...`)**: **1 hash update** in `NMTrustList` (automatic SHA-256 `spvcache` isolation; runtime escape hatch `NVMTL_NO_PIXEL_HW_FILTER=1`; rollback = restore backup `077a8741...`).

---

## 8. Reproducible Artifacts & Verification Commands (`${POLISH_DIR:-$HOME/1401-legion-polish}/gpu-metal/`)

- **Patches**:
  - `patches/nvmtl_plugin_perf.patch` (`patch --dry-run -p1` verified on stock `v3.4.1`)
  - `patches/translator_frag_pixel_hw_filter.patch` (`patch --dry-run -p1` verified on stock `v3.4.1`)
- **Staged Binaries & Checksums**:
  - `staged/NVMTLDriver`, `staged/libnvmtl_translate.dylib`, `staged/SHA256SUMS`
- **Reproducible Benchmarks & Correctness Suites**:
  - `rb_live_bench.m` / `rb_live_bench` (real macOS 26 `RenderBox.framework` `3200x2000` HiDPI + CoreText + blur)
  - `bench_rb_metal.m` / `bench_rb_metal` (pure Metal 3200x2000 UI compositor, modes `0/1/2`)
  - `bench_iosurface_wrap.m` / `bench_iosurface_wrap` (4× `1600x1000` IOSurface wrap/render/readback)
  - `bench_ci_blur.m` / `bench_ci_blur` (`1600x1000` CoreImage `CIGaussianBlur` + `CIColorControls`)
  - `bench_barrier_drain.m` / `bench_barrier_drain` (32–64 independent compute dispatches)
  - `test_hazard_correctness.m` / `test_hazard_correctness` (RAW/WAR/WAW render↔compute↔indirect)
  - `test_ipark_stress.m` / `test_ipark_stress` (60-frame 6-in-flight async transient texture torture test)
  - `test_pixel_hw_filter.m` / `test_pixel_hw_filter` (`MFX_NORMALIZE` 8×-minification mipmap-bleed + 7-tap parity test)
  - `run_ab_suite.py` (`--suite layer1|driver|ablation`)
- **Raw Data & Live Profiles**:
  - `ab_layer1.json`, `ab_driver.json`, `ab_ablation.json`, `ab_layer3.json`
  - `rb_steady_sample.txt` (stock) vs `rb_patched_sample.txt` (patched), `rb_diag.log`
