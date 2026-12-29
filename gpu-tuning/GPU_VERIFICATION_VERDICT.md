# Unified Adversarial GPU Rendering Efficiency Verification Verdict

**Target**: Lenovo Legion Y7000P 2025 (IAX10), Core Ultra 7 255HX, RTX 5060 Laptop GPU (`10de:2d59`, GB206-B, 8 GiB VRAM, 8 GiB BAR1), CSOT `0e77:1659` `1600x1000 HiDPI (3200x2000) @ 240Hz`, macOS 26.7.3 (`25G342`), NullMoth `v3.4.1`.

**Overall Status**: **BOTH TRACKS PASS (0 remaining defects)** after adversarial source/binary review, defect pushback (#53, #56), fixes (#54, #57), and full independent re-verification.

**Read-Only Integrity Confirmed** (live SHA-256 bit-identical before & after):
- `/Library/GPUBundles/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver`: `bcb41ef66fb153317570301360e4ed170397ca4545ad517043251f000d205689`
- `/Library/GPUBundles/NVMTLDriver.bundle/Contents/MacOS/libnvmtl_translate.dylib`: `077a87417c725c7b366b5e4feb41739eaf94c28ed147b02e483d2183764b6eeb`
- `/Library/GPUBundles/nvmtl/libvulkan_nouveau.dylib`: `aea0ff958931fc728b7282c9bc1400180787bfcea8c2c8717949bf2f3101c1c0`
- `/Library/GPUBundles/nvmtl/nvrm610.conf`: `4e6b41214e8d2af503f254b51f3fd3e0f1579bb9d817c3a598451b12ebbd49b8`
- `/Library/Extensions/NVRM.kext/Contents/MacOS/NVRM`: `3e8402571f74d32d4e5e041870247557340bdab99db123c1e1649e609d173980`
- `/Library/Extensions/NVRMFB.kext/Contents/MacOS/NVRMFB` (12-bit brightness v3): `fdd5f29b67ba0316f185acd01eb9802635227396602f8e3fb9d47e1ac8939ca6`
- `/Library/Extensions/NVAccel.kext/Contents/MacOS/NVAccel`: `e2782daf6f487b53d467b149ad72949c18a146414f1dfd54242ff448ed3b619e`

---

## 1. Defects Caught & Verified Fixed During Adversarial Review

### `gpu-kernel-fb` (#52 → #53 → #54) — **PASS**
1. **[FIXED — CRITICAL]** `NVRMFB` `vramGrant()` originally checked `fHeadSlept`, which `setHeadPower(false)` sets during display-only DPMS sleep while GPU & macOS stay awake — replaced with dedicated `gGpuStandby` toggled strictly on `NVRMGpuPower(0)/(2)` vs `(1)` under `NVRMDisplayGate`.
2. **[FIXED — CRITICAL]** `NVRMFB` `gVramZeroInFlight` originally decremented before `gate.relock()` & post-relock cleanup, and `stop()` called `nvrmDrainVramZeroers()` without a `NVRMDisplayGate` barrier — fixed via RAII `VramZeroGuard` declared before `NVRMDisplayGate gate` (unlocks gate before decrementing in-flight count, zero deadlock, zero UAF/suspend window), pre-unlock `fStopping || gGpuStandby` recheck, `{ NVRMDisplayGate gate; }` barrier in `stop()`, and timeout logging.
3. **[FIXED — MEDIUM]** `NVRMFB` lazy `fFlipCache` pruning advanced `fFlipPruneGen` even when a dead slot was still `fFrontSurf` (leaking 24.4 MiB VRAM pin) — fixed with `hasDeferredDead`.
4. **[FIXED — HIGH]** `NVRM` `nv_post_event()` originally called `nv_xnu_chat()` unconditionally before rare `k` checks (adding 2 global `LOCK XADD`s at `448k/s` and exhausting the shared 1,500-msg boot budget) — fixed by short-circuiting on rare integer conditions first.
5. **[FIXED — HYGIENE]** Restored `WindowServer`/privilege check order in `nvSurfGpuEscape`, switched static cached `OSSymbol*` to `withCString`, and accurately documented upstream `kapi.err` C-flag warning.
6. **Binary & Safety Gates**: `0` `___x86_return_thunk`, `0` added KPI imports (`NVRM` `489/489`, `NVRMFB` `508/508`, `NVAccel` `872/872` resolved against BootKC+SystemKC), `test_unit_patches` bit-exact `0..105` parity with `blob_v3.S`, live EDID `0e 77 59 16` + `applyFire` `0xfc2`/`0xffffb165`/`0x3d` verified.

### `gpu-metal-nvk` (#55 → #56 → #57) — **PASS**
1. **[FIXED — MEDIUM/HIGH]** P7 `ipark_try_park()` called `nvmtl_im_parked()` after releasing `g_ipark_lock` (racing with `ipark_take()`/`ipark_drain_all()`) — moved inside `g_ipark_lock -> g_sl_lock` (leaf lock, deadlock-free) and added `nvmtl_fx_image_gone()` to `ipark_dispose()`.
2. **[FIXED — MEDIUM]** P7 lacked OOM drain retry in `nvmtl_vk_alloc_image_mem()` and idle-process TTL sweep (`256 MiB` stranded per idle process) — added OOM `ipark_drain_all()` retry before `res2`/sysmem spill and lock-free-guarded `ipark_reap_aged()` inside `nvmtl_image_grace_reap()`.
3. **[FIXED — MEDIUM]** `staged/NVMTLDriver` was unsigned (would drift SHA-256 against `NMTrustList` when signed at install) — ad-hoc signed with `Identifier=com.nullmoth.NVMTLDriver` (`codesign --verify --strict` OK, SHA `3fa60384...` in `staged/SHA256SUMS`, with explicit post-bundle-sign `NMTrustList` reminder).
4. **[FIXED — MINOR]** Guarded P4 `setThreadgroupMemoryLength:atIndex:` fast path with `!_cpixOverflow` and distinguished 35-frame (`0x5431d5782dcfba9`) vs 4000-frame (`0x1a21aa646c06359d`) `rb_live` hashes.
5. **Independent Verification**: `patch --dry-run -p1` clean on stock `v3.4.1`; `minos 15.0`; `0` `/Users/` leaks; `0` translator symbol diffs; `test_pixel_hw_filter` (`0/4096` mip-bleed, `99.37%` exact / `100% ±1` LSB 7-tap parity); independent `verify_hidpi_1to1` (`3200x2000` 1:1 HiDPI checkerboard+1px strokes: **`0/6,400,000` diffs, 100.000% bit-exact**, `1348 B` vs `3864 B` SPIR-V); `test_ipark_stress 60` (`0` mismatches); `test_hazard_correctness 15` (`0` mismatches); independent 3-round paired A/B reproduced `L1 SURF_IMPORT_CACHE` (`-69.52%` wall / `-78.19%` CPU), `L2+L3 rb_live` (`-50.58%` wall / `-56.70%` CPU, bit-exact `0x5431d5782dcfba9`), and `L3 metal m2` (`-64.95%` wall / `-40.18%` CPU).

---

## 2. Unified Ranked GPU Efficiency Verdict (KEEP vs OPTIONAL vs DROP)

### KEEP — Ranked by Impact-to-Risk Ratio & Recommended Rollout Order

| Rank | Layer & Change | Exact Expected Gain | Exact Risk & Deployment Requirements |
|---:|---|---|---|
| **1** | **Config (`nvrm610.conf`)**: `NVMTL_SURF_IMPORT_CACHE=1` (keep `NVRM_EVENT_WAIT=1`, `NVMTL_HAZARD=1`, `NVMTL_HAZARD_DISPATCH=1`; add `NVMTL_DESC_BATCH=8` only if skipping Rank 4) | **`-69.4%` to `-69.5%` wall**, **`-78.2%` to `-78.9%` CPU** on WindowServer/CoreAnimation IOSurface wraps (`1.39 -> 0.42 ms`, bit-exact) | **Lowest Risk**: 0 rebuilds, 0 `NMTrust` changes, 0 AuxKC changes, instant rollback (`arc4random_buf` cookie already fixed in v3.4.1). |
| **2** | **Live Kernel Tunable (`sysctl`)**: `debug.nvaccel_pageoff_unlocked_wait=1` | Eliminates `100.9 ms` `IOGraphicsAccelerator2` lock priority inversions (`nvaccel_surface_gpu_timeouts`) | **Very Low Risk**: live zero-rebuild test, instant rollback (`=0`). Validate under window capture / Dock / animation load. |
| **3** | **Userland Translator (`libnvmtl_translate.dylib`)**: `translator_frag_pixel_hw_filter.patch` (`OpImageSampleExplicitLod(0.0)`, SHA `af965b3c...`) | **`-65%` to `-70.0%` GPU wall (3.0–3.3× faster)** on 3200x2000 fragment pixel-linear blurs (24 live macOS Tahoe shaders); **`100.000%` bit-exact** on 1:1 HiDPI text/UI (`0/6.4M` diffs); `0/4096` mip-bleed; `99.37%` exact / `100% ±1` LSB on fractional blur | **Low Risk**: **+1 `NMTrustList` hash** (auto-isolated `spvcache`, runtime kill-switch `NVMTL_NO_PIXEL_HW_FILTER=1`, does not touch kernel/brightness/sleep). |
| **4** | **Userland Driver (`NVMTLDriver`)**: `nvmtl_plugin_perf.patch` P1–P7 (`staged/NVMTLDriver`, SHA `3fa60384...`) | **`-48.5%` to `-50.6%` wall** (`-59.6%` steady-state, `761 -> 1884 FPS`) & **`-64%` to `-73%` CPU** on real `3200x2000` `RenderBox` (bit-exact); **`-10.7%` wall / `-44.7%` CPU** on 640-draw Metal UI; eliminates `685->2` `newTextureWithDescriptor:` RM ioctl storm | **Low Risk**: **+1 `NMTrustList` hash** (recompute hash after final bundle `codesign` if re-signing `.bundle`; runtime opt-outs `NVMTL_NO_IMGREUSE=1` & `NVMTL_NO_SET_RECYCLE=1`; does not touch kernel/brightness/sleep). |
| **5** | **Kernel `NVRM.kext`**: `01-nvrm-hotpath.patch` (`staged/nvrm-build/NVRM.kext`, SHA `7ff6e525...`) | Eliminates >95% of `448k/s` ISR `thread_wakeup` storms, 100% of `1:1` ISR `thread_call_allocate`/`free` + 2nd hop on `kms_timers`, packs `nv_xnu_maps_high` (~150 vs 8192), shrinks `gNvClients` scan 130×, eliminates `sEsc` heap/spinlock churn, frees 256 MiB wired diagnostic quarantine | **Low Risk**: requires `AuxKC` rebuild (`--allow-missing-kdk --kernel /System/Library/Kernels/kernel`); **does NOT touch `NVRMFB`/12-bit brightness or `NMTrustList`**; 0 added KPI imports (`489/489`), 0 `___x86_return_thunk`. |
| **6** | **Kernel `NVRMFB.kext`**: `02-nvrmfb-flip-vramgrant.patch` (`staged/nvrmfb-build/NVRMFB.kext`, SHA `956fcc9c...`) | Removes `4.31 ms` `3200x2000` `nvu_zero_wide` stalls from `NVRMDisplayGate` (`11–18×` p95 contention reduction), eliminates `advanceFlipEpoch` `fFlipCache` thrash (4 GSP RM RPCs/miss), eliminates `240/s × 16.9 KiB` `IOMalloc`/`IOFree`, cuts `220/s` `vblFire` wakeups, shrinks `gAllocations` scan ~27× | **Medium Risk** (highest 240Hz frame-pacing win, but replaces `NVRMFB.kext`): native C++ CSOT `0e77:1659` 12-bit brightness v3 curve built-in & verified bit-for-bit `0..105` — **NEVER run `patch_nvrmfb.py` on this build**, keep live `fdd5f29b...` backup, and verify 5%..100% monotonic brightness + DPMS sleep/wake right after reboot. 0 `NMTrust` impact. |
| **7** | **Kernel `NVAccel.kext`**: `03-nvaccel-polish.patch` (`staged/nvaccel-build/NVAccel.kext`, SHA `b9a9e3e2...`) | Eliminates 240/s `OSSymbol` churn on async flips & `NVRM_SS_FN_RM` | **Very Low Risk** (small gain; bundle only if already rebuilding `AuxKC`). 0 KPI delta (`872/872`), 0 `___x86_return_thunk`, 0 `NMTrust` impact. |

### OPTIONAL / SCOPED
- `NVMTL_NO_ORDER_BARRIER=1`: **`-39.9%` to `-44.4%`** on 32–64 independent compute dispatches (`0.502 -> 0.279 ms`), neutral on serial `RenderBox`/`CoreImage`. Keep **opt-in / per-process only** — NOT global — due to documented untracked-bindless game risk (Cyberpunk 2077, `nvmtl_vk.c:4047`).
- Live `boot-args` (`nvfb10bit=1`, `nvfbvrr=1`, `nvfbdsr=1`, `nvfbheads=4`, `nvfbhidpi=1`): **KEEP AS-IS** — all verified zero steady-state per-frame cost (`nvfbhidpi=1` mandatory for crisp `1600x1000 HiDPI (3200x2000) @ 240Hz`).

### DROP / DO NOT TOUCH
- **Userland DROP**: `NVK_LOCAL_MAP_SYSMEM=0` (WS hang), `NVMTL_SHARED_VRAM=1` (WS VRAM instability), `NVMTL_FBFETCH_WS=1` (unqualified), `NVRM_EVENT_WAIT=0` (`+33%..+91%` CPU regression), `NVMTL_PRIVATE_POOL=1`/`NVMTL_IMAGE_POOL=1` (`<=4 MiB` placebo on HiDPI), `NVMTL_GDQ_RES=1`, `NVK_CMDMEM_RECYCLE=1`, `NVMTL_HOST_PAGES_SHARE=1`, `NVMTL_PLANE_SEED=1`.
- **Kernel DO NOT TOUCH**: `NVRMAGDC.kext` (143 cmds total, `0/s`), `NVRM.cpp:2022` `RmMsg=":"` (verified inert at runtime), `sampleFire`, `nvrm_power.cpp`, `os_get_cpu_count`/`number`, `os-xnu2.cpp` `nv_xnu_kmap_overlap`/`nv_pm_retire` safety guards, and **NEVER overwrite `/Library/Extensions/NVRMFB.kext` with stock 3.4.1**.
