# Kernel GPU Rendering & Display Compositing Efficiency Audit (`NVRM` / `NVRMFB` / `NVAccel` / `NVRMAGDC`)

**Target System**: Lenovo Legion Y7000P 2025 (IAX10), Intel Core Ultra 7 255HX, NVIDIA GeForce RTX 5060 Laptop GPU (`10de:2d59`, GB206-B, 8 GiB VRAM, PCIe 5.0 x8, 8 GiB Resizable BAR1), CSOT MNG007DA6-2 eDP panel (`0e77:1659`, native `2560x1600 @ 240Hz`, active `1600x1000 HiDPI (3200x2000) @ 240.000Hz`, `modeID=0x80001002`, `pixelClock=1,142,400,000 Hz`), macOS 26.7.3 (`25G342`).

**Audit Scope & Read-Only Guarantee**: Strictly read-only on `/Library/`, `/Volumes/OCBOOT`, `AuxKC`, NVRAM, and `nvrm610.conf`. All microbenchmarks, patches, unit tests, and test-compiled kext prototypes live exclusively under `${POLISH_DIR:-$HOME/1401-legion-polish}/gpu-kernel/`.

---

## 1. Live Stack Inventory & Source Mapping

| Live Kext (`/Library/Extensions/`) | Version | Live UUID | Live Binary SHA-256 (verified unchanged) | Authoritative 3.4.1 Source |
|---|---|---|---|---|
| `com.nullmoth.NVRM` | `3.4.1` | `FA52C2BF-7C50-3211-9C6F-5DE431276E25` | `3e8402571f74d32d4e5e041870247557340bdab99db123c1e1649e609d173980` | `$HOME/1401-gpu-tuning/src/nvrm-patched/` (live `os-xnu.cpp` log-limit + hint cursor on top of `kexts/NVRM/`) |
| `com.nullmoth.NVRMFB` | `3.4.1` | `5892338C-F15B-3AE5-9C17-216802745621` | `fdd5f29b67ba0316f185acd01eb9802635227396602f8e3fb9d47e1ac8939ca6` | `<NULLMOTH_3.4.1_SRC>/kexts/NVRMFB/fb/nvrm-fb.cpp` + **138-byte live 12-bit brightness v3 binary patch** (`patch_nvrmfb.py`) |
| `com.nullmoth.NVAccel` | `3.4.1` | `E8D701C8-FB9C-3EA2-8BF3-F439DDAE6A76` | `e2782daf6f487b53d467b149ad72949c18a146414f1dfd54242ff448ed3b619e` | `<NULLMOTH_3.4.1_SRC>/kexts/NVRM/accel/nvrm-accel.cpp` (`NM_TAHOE=1`) |
| `com.nullmoth.NVRMAGDC` | `3.4.1` | `059E615B-FDE1-32F7-8B95-1758F5CEA849` | `50cbf34d...` (stock) | `<NULLMOTH_3.4.1_SRC>/kexts/NVRMAGDC/nvrm-agdc.cpp` |
| `com.nullmoth.NMTrust` | `1.0.0` | `235AA6DA-1C5B-3800-8FF3-7B0039F9DBCF` | stock | Allow-list (`NMTrustList.kext`) hashes **only userland plugin libraries/bundles** (`tools/test_nmtrust_list.py:4-8`), **not kexts**. |

> **Critical Source Tree Trap Avoided**: `kexts/NVRM/fb/nvrm-fb.cpp` (1,662 lines) and `kexts/NVRM/agdc/` (198 lines) are stale legacy copies. Live `3.4.1` builds `NVRMFB` from `kexts/NVRMFB/fb/nvrm-fb.cpp` (5,854 lines) and `NVRMAGDC` from `kexts/NVRMAGDC/nvrm-agdc.cpp` (363 lines). Every line citation below refers to the authoritative live trees.

---

## 2. Live Telemetry & Microbenchmark Baseline

### 2.1 Live Kernel `sysctl` Baseline (~24m uptime + 5.027s idle delta)

| Counter | Cumulative Value | 5.027s Idle Delta (Rate) | Key Observation |
|---|---:|---:|---|
| `debug.nvrm_isr_count` / `nvrm_isr_handled` | `245,179` / `232,199` (`-> 306,310` / `289,503`) | `+515` (`102.4/s`) / `+499` (`99.25/s`) | Non-stall GPU interrupts |
| `debug.nvrm_kms_timer_executed` (`max_depth=14`) | `233,262` (`-> 290,623`) | `+499` (`99.25/s`) | **EXACT 1.00:1 with `isr_handled`** |
| `debug.nvrm_evt_posts` | `5,292,000` (`-> 7,077,078`) | `+15,469` (`3,076.9/s`) | **EXACT 31.00× `isr_handled`** (32 live `IOAccelDevice2` clients) |
| `debug.nvrm_evt_waits` | `432,192` (`-> 510,477`) | `+688` (`136.9/s`) | >95% of `evt_posts` wake zero sleepers |
| `debug.nvrmfb_vram_grants` / `releases` | `11,351` (`16.31 GB`) / `11,194` (`15.90 GB`) | `+16` (`3.18/s`, `+29.2 MB`) / `+4` | **EXACT 1:1 with `nvaccel_vm_alloc` (`11,351`)** |
| `debug.nvrmfb_vram_mapped_bytes` / `budget` / `display` | `407 MiB` / `4,096 MiB` / `62.75 MiB` | — | `65,798,144 B` display = 2× HiDPI scanout (`65.5 MB`) + cursor (`0.26 MB`) |
| `debug.nvrmfb_flip_n` / `flip_us_sum` / `flip_us_max` | `11,695` / `2,214,038 us` / **`3,770 us`** | — | Avg `submitConfig` = `189.3 us`; **max spike `3.77 ms` (~90% of a 240Hz frame!)** |
| `debug.nvrmfb_flip_latch_deferred` / `waits` / `late` | `11,693` / `0` / `0` | — | `nvrmFlipLatchMode` auto-defers at 240Hz (`period <= 7 ms`) |
| `debug.nvaccel_iop_flips` / `hit` / `miss` / `30bit` / `l10r` | `11,690` / `11,690` / `5` / `0` / `0` | — | 99.96% zero-copy BGRA8 flips; `src_res=0`; `iop_30bit=0` |
| `debug.nvaccel_surface_gpu_marks` / `waits` / `timeouts` / `max_us` | `67,214` / `11,685` / **`2`** / **`100,983 us`** | — | Two 100ms stalls while `nvaccel_pageoff_unlocked_wait = 0` |
| `debug.nvrmfb_agdc_cmds` / `refused` | `143` / `117` | `0/s` | Boot/modeset only — zero steady-state cost |

### 2.2 `vramGrant` Scaling Microbenchmark (`iosurf_grant_bench.m`)

Every `IOSurface` + Metal texture creation calls `NVVidMemory::allocPhysical` -> `NVRMNVDAFramebuffer::vramGrant` (holding global `NVRMDisplayGate` across `allocateMemory` + `mapMemory(KERNEL)` [`os_map_kernel_space`] + CPU WC BAR1 `nvu_zero_wide` + uncached readback):

| Surface Size | Bytes | Create p50 | Create p95 | Render+Dirty p50 | Implied BAR1 Zero Slope | % of 240Hz Frame (`4,167 us`) Held Under `NVRMDisplayGate` |
|---|---:|---:|---:|---:|---:|---:|
| `128x128` | `0.06 MiB` | `165.0 us` | `205.0 us` | `189.0 us` | fixed baseline (~155 us) | `4.0%` |
| `512x512` | `1.00 MiB` | `316.0 us` | `349.0 us` | `196.0 us` | `161 us/MiB` | `7.6%` |
| `1024x1024` | `4.00 MiB` | `818.0 us` | `845.0 us` | `214.0 us` | `166 us/MiB` | `19.6%` |
| `1920x1080` | `7.91 MiB` | `1,286.0 us` | `1,547.0 us` | `290.0 us` | `143 us/MiB` | `30.9%` |
| `2560x1600` | `15.62 MiB` | `2,293.0 us` | `2,363.0 us` | `277.0 us` | `137 us/MiB` | `55.0%` |
| **`3200x2000` (HiDPI)** | **`24.41 MiB`** | **`4,309.0 us`** | **`4,392.0 us`** | `390.0 us` | **`170 us/MiB` (~5.9–6.2 GiB/s WC)** | **`103.4%` (>1 full 240Hz frame!)** |

### 2.3 Paired Alternating A/B Cross-Thread `NVRMDisplayGate` Contention (`kernel_hotspot_bench.m`)

3 interleaved rounds (`A_SOLO` vs `B_CONTEND`: Thread 1 creates `128x128` probe IOSurfaces while Thread 2 runs `3200x2000` `vramGrant` at ~18–19/s):

| Round / Condition | Probe `128x128` p50 | p90 | p95 | p99 / max | Stalls `>1 ms` | Stalls `>3 ms` |
|---|---:|---:|---:|---:|---:|---:|
| R1 `A_SOLO` | `219.1 us` | `257.8 us` | `285.7 us` | `428.4 us` | `0 / 80` | `0 / 80` |
| R1 `B_CONTEND` | `228.8 us` | **`2,488.5 us`** | **`3,130.0 us`** | **`4,953.7 us`** | **`12 / 80`** | **`5 / 80`** |
| R2 `A_SOLO` | `208.8 us` | `239.8 us` | `250.4 us` | `336.2 us` | `0 / 80` | `0 / 80` |
| R2 `B_CONTEND` | `232.5 us` | **`2,979.8 us`** | **`3,879.1 us`** | **`4,907.3 us`** | **`11 / 80`** | **`7 / 80`** |
| R3 `A_SOLO` | `222.5 us` | `251.3 us` | `266.8 us` | `300.3 us` | `0 / 80` | `0 / 80` |
| R3 `B_CONTEND` | `204.0 us` | **`3,955.2 us`** | **`4,834.8 us`** | **`5,162.1 us`** | **`14 / 80`** | **`8 / 80`** |

- Across all 3 paired rounds: **`p95` degrades `11×–18.1×`** (`267 us -> 3,130–4,835 us`), **`max` hits `5.16 ms` (`124%` of a 240Hz frame)**, and **`37/240` (15.4%) stall >1 ms** (`0/240` solo).
- Because `NVRMNVDAFramebuffer::flipToMemory` (`nvrm-fb.cpp:5140`) and `cursorApply` (`nvrm-fb.cpp:2802`) acquire the **exact same global `NVRMDisplayGate`**, every 240Hz WindowServer flip suffers identical `3–5 ms` priority-inversion stalls during any app's large HiDPI IOSurface allocation.

### 2.4 Rapid GPU Submit Storm (`kernel_hotspot_bench.m` Section 3, N=1000 submits on reused surface)

- `wall = 0.072 s` (`13,973 submits/s`), `submit+wait p50 = 67.7 us`, `p95 = 77.1 us`, `p99 = 104.1 us`, `max = 481.5 us`.
- `isr_hdl = +1,002` (`1.00/submit`), `kms_timers = +1,002` (**exact `1.00/isr_hdl`**), **`evt_posts = +32,064` (exact `32.00/isr_hdl`, `448,022/s`!)**, `evt_waits = +13` (**99.96% of `nv_post_event` `thread_wakeup` calls had zero sleeping waiters**).

---

## 3. Ranked Kernel & Compositing Findings

### Finding #1 [P0 — Highest Display-Pacing Impact]: `NVRMFB` `vramGrant` / `flipToMemory` Quadruple Bottleneck
- **Exact Root Causes (`NVRMFB/fb/nvrm-fb.cpp` & `nvrm-allocation-table.h`)**:
  1. **Synchronous CPU BAR1 zero-fill inside `NVRMDisplayGate`**: `vramGrant()` (`nvrm-fb.cpp:4850, 4977-4980`) holds global `NVRMDisplayGate` (`IORecursiveLock`, `nvrm-fb.cpp:66-71`) across `nvu_zero_wide(kva, want)` (`rep stosq` over PCIe BAR1 WC at `~160 us/MiB`) plus synchronous uncached BAR1 readback (`q[0]`). One `3200x2000` HiDPI surface stalls the display gate for **`4.31 ms` (>1 full 240Hz frame)**, blocking `flipToMemory()` (`5140`) and `cursorApply()` (`2802`).
  2. **Redundant `advanceFlipEpoch()` invalidates all 16 `fFlipCache` slots on every `vramGrant`/`vramRelease`**: `vramGrant` (`4992`) and `vramRelease` (`5036`) increment global `gFlipEpoch` (`974-985`), and `flipToMemory` (`5166`) requires `fFlipCache[i].epoch == epoch` **even though** `gAllocations` (`nvrm-allocation-table.h:7-19`) already assigns a strictly monotonic never-repeating 64-bit `cookie` (`nextCookie++`), `flipToMemory` already validates `gAllocations.size(mem, cookie)` (`5142`), and `fFlipCache[i].cookie == cookie` (`5166`) is already checked! Under active load (`40–62 grants/s + 40–62 releases/s = 80–124 epoch bumps/s`), WindowServer's own 2–3 swapchain surfaces repeatedly miss `fFlipCache`, forcing `priorFlipState()` wait (`5177`), `destroySurface` (`5186`), `freeMemory` (`5187`), `dupMemory` (`5190`), and `createSurface` (`5195`) — **4 GSP RM RPCs + `gKmsLock` per miss** right inside the 240Hz flip critical path!
  3. **Per-flip 16.5 KiB `IOMalloc`/`IOFree` churn**: `flipToMemory` (`5198-5201, 5233`) calls `IOMalloc(sizeof *cfg)` + `IOMalloc(sizeof *rep)` + `IOFree` on **every single 240Hz flip**. Verified exact struct sizes against OGKM 620.70.06 headers: **`sizeof(NvKmsKapiRequestedModeSetConfig) = 16,904 bytes`** (>16 KiB `kalloc` zone boundary!) and `sizeof(NvKmsKapiModeSetReplyConfig) = 136 bytes` — **4.06 MB/s** of large-zone kernel heap allocations on the display flip critical path.
  4. **Unbounded 4,096-entry linear scan in `NVRMAllocationTable`**: `gAllocations` (`nvrm-fb.cpp:87`, `nvrm-allocation-table.h:11-28`) scans all `4,096` slots (`96 KiB`) on every `insert()` duplicate check even when only ~150 allocations are live.
- **Note on `os_map_kernel_space` 13–50/s root cause**: `vramGrant` (`4902`) calls `fKms->mapMemory(fDev, m, NVKMS_KAPI_MAPPING_TYPE_KERNEL, &k)` (`NV04_MAP_MEMORY` -> `osMapGPU` -> `os_map_kernel_space`) and `vramRelease` (`5037`) calls `unmapMemory` -> `os_unmap_kernel_space` on every `NVVidMemory` grant/release because `vramGrant` currently obtains BAR1 `phys` via `fPhysForVa(k)` (`4916`) and needs `kva` for `nvu_zero_wide` (`4977`) and fallback copy/sample paths (`nvrm-accel.cpp:1520, 3126-3243`). Keeping `mapMemory` avoids ABI breakage while our `NVRM` (`os-xnu.cpp` tight high-water) + `NVRMFB` (unlocking gate during zero-fill) + userland `@gpu-metal-nvk` (`NVMTL_SURF_IMPORT_CACHE=1` + transient texture park) eliminate both its lock-contention and lookup-scan costs.
- **Safety / Brightness / NMTrust Risk**:
  - **CRITICAL BRIGHTNESS GUARD**: Live `/Library/Extensions/NVRMFB.kext` (`fdd5f29b...`) carries the 138-byte binary patch (`patch_nvrmfb.py`) for the CSOT MNG007DA6-2 (`0e77:1659`) 12-bit eDP backlight (`61..4095`, DPCD `0x722:0x723`). **Rebuilding `NVRMFB.kext` from stock source without folding in the 12-bit curve would break brightness (15× wrap-around!), and `patch_nvrmfb.py` will refuse any rebuilt binary because its offsets/SHA change.**
  - Our staged patch (`patches/02-nvrmfb-flip-vramgrant.patch`) **natively integrates the exact v3 12-bit curve** in `nvrm_edp_backlight.h` + EDID `0e77:1659` auto-detection in `publishBacklight()`, verified **bit-for-bit against `blob_v3.S` for all `p = 0..105`** and verified in compiled `applyFire` disassembly (`imull $0xfc2`, `addl $0x3d`, `0x722`/`0x723`).
  - **Concurrency / Sleep-Wake Safety**: `gate.unlock()` / `gate.relock()` wraps **only** `nvu_zero_wide` + canary readback while `mem` is still unpublished (not in `gAllocations`, not returned to `NVAccel`). GPU standby is tracked explicitly via a dedicated `gGpuStandby` atomic flag (`NVRMGpuPower(0)` and `(2)` set `1` under `NVRMDisplayGate`; `NVRMGpuPower(1)` clears `0` under `NVRMDisplayGate`) — **never `fHeadSlept`**, so display-only DPMS sleep while macOS/GPU stay awake continues to grant IOSurface VRAM normally! An RAII `VramZeroGuard` declared **before** `NVRMDisplayGate gate` increments `gVramZeroInFlight` before `gate.unlock()` (after re-checking `!fStopping && !gGpuStandby && fKms && fDev`) and decrements it **last** after `gate.relock()`, post-relock publish/cleanup, and final `gate` unlock. Both `NVRMGpuPower(0)/(2)` and `stop()` take/release `NVRMDisplayGate` as a barrier after setting `gGpuStandby=1` / `fStopping=1`, then call `nvrmDrainVramZeroers()` **outside** `NVRMDisplayGate` (logging if the 500 ms drain ever times out) — zero lock-order cycle (deadlock impossible), zero suspend/UAF window. `fFlipCache` dead-slot pruning runs before `submitConfig` (never after a deferred flip), tracks `hasDeferredDead` so `fFlipPruneGen` does not advance while a dead slot is still `fFrontSurf`/`surf` (freeing its `pin` on the next flip once no longer front), and never walks any other framebuffer's cache.
  - **NMTrust Risk**: None (`NMTrustList` does not hash kexts). Requires `AuxKC` rebuild (`kmutil create -n aux --allow-missing-kdk --kernel /System/Library/Kernels/kernel`).
- **Concrete Staged Patch**: [02-nvrmfb-flip-vramgrant.patch](gpu-kernel/patches/02-nvrmfb-flip-vramgrant.patch) (compiled clean, 0 warnings, 0 `___x86_return_thunk`, 508/508 `kmutil libraries` resolved).

---

### Finding #2 [P0 — Highest ISR / CPU Overhead, Lowest Deployment Risk]: `NVRM` `nv_post_event` 32× ISR-Context `thread_wakeup` Broadcast Storm
- **Exact Root Cause**:
  - Every Metal client (`32` live `IOAccelDevice2` processes) allocates `NV01_EVENT_OS_EVENT` on global `NV2080_NOTIFIERS_GRAPHICS | NV01_EVENT_NONSTALL_INTR` (`nvk-macos.patch:11116-11119`).
  - On every GPU non-stall interrupt, `rm_isr_bh` -> `osEventNotificationWithInfo` (`os.c:1689-1748`) walks all ~32 clients and calls `nv_post_event()` (`NVRM.cpp:2996-3009`), which **unconditionally** calls `thread_wakeup((event_t)&c->fEvtSeq)` (acquiring XNU's global waitq spinlock with interrupts disabled), executes `kprintf` every `16,384` calls (up to `15–27×/s` in ISR under burst load!), and triggers `OSReportWithBacktrace` at posts `1000`, `100000`, `1000000`.
- **Live Evidence**:
  - Idle 5s: `evt_posts = 3,076.9/s` = **exact `31.00×`** `isr_handled = 99.25/s`.
  - Active burst (`kernel_hotspot_bench`, N=1000): `evt_posts = +32,064` (**exact `32.00×`**, **`448,022/s`**) vs `evt_waits = +13` — **99.96% of `thread_wakeup` calls woke zero threads!**
  - `@gpu-metal-nvk` #49 independently proved `NVRM_EVENT_WAIT=1` must stay ON (disabling it spikes userland CPU `+33%..+91%`), making kernel-side wakeup elision essential.
- **Minimal Patch Design (`patches/01-nvrm-hotpath.patch`)**:
  - Add per-client `volatile SInt32 fEvtWaiters = 0` in `NVRMUserClient`.
  - Pair `sWaitEvent` (`OSIncrementAtomic(&me->fEvtWaiters)` -> `assert_wait_timeout` -> `OSAddAtomic(0, &me->fEvtSeq) != seen` -> `thread_block` -> `OSDecrementAtomic(&me->fEvtWaiters)`) with `nv_post_event` (`OSIncrementAtomic(&c->fEvtSeq)` -> only call `thread_wakeup` when `OSAddAtomic(0, &c->fEvtWaiters) > 0`).
  - **Dekker SC Proof**: Both sides execute locked RMW (`LOCK XADD`, full MFENCE on x86_64) before reading the opposite variable -> mathematically impossible to miss a wakeup. Zero new KPI symbols. Short-circuit the cheap integer condition **before** `nv_xnu_chat()` (`if ((k == 999 || ...) && nv_xnu_chat())` and `if ((k < 4 || ((k + 1) & 0x3FFF) == 0) && nv_xnu_chat())`) because `nv_xnu_chat()` (`os-xnu2.cpp:589-593`) atomically increments the shared 1,500-msg boot budget on every call.
  - *(Cross-boundary follow-up for `@gpu-metal-nvk`)*: Lazy `NV01_EVENT_OS_EVENT` allocation per process only on first `sWaitEvent` would also eliminate the 32× RM event-list traversal before `nv_post_event`.
- **Safety / Brightness / NMTrust Risk**: **Very Low**. Isolated to `NVRM.kext` (does NOT touch `NVRMFB`/brightness or `NMTrustList`). Preserves live `os-xnu.cpp` `os_map_kernel_space` log rate-limit.

---

### Finding #3 [P0 — Very Low Risk]: `NVRM` `os-nvkms-xnu.cpp` `kms_timer_start(..., usec=0)` Allocates/Frees `thread_call_t` + Double-Hops 1:1 With Every GPU Interrupt
- **Exact Root Cause**: `os-nvkms-xnu.cpp:409-437`. RM interrupt callbacks (`NonStallInterruptCallback` at `nvkms-rm.c:4310`, `RgVBlankCallback` at `5451`, `RGLine1InterruptCallback` at `5161`) call `nvkms_alloc_timer_with_ref_ptr(..., usec=0)` on every GPU interrupt. `kms_timer_start()` allocates a Mach `thread_call_t` (`thread_call_allocate`), schedules `kms_timer_fire` (hop #1), which enqueues onto `gKmsTimerHead` and enters `gKmsTimerWorker` (hop #2), then `kms_timer_release` calls `thread_call_free` — every single interrupt!
- **Live Evidence**: `debug.nvrm_kms_timer_executed` matches `debug.nvrm_isr_handled` **EXACTLY `1.00:1`** (`+499/+499` idle, `+1,002/+1,002` active benchmark, `290,623` cumulative, `max_depth=14`, up to `1,100–14,000/s` active).
- **Minimal Patch Design (`patches/01-nvrm-hotpath.patch`)**:
  - When `usec == 0`, keep `t->call = NULL`, enqueue `t` directly onto `gKmsTimerHead`/`gKmsTimerTail` under `gKmsTimerQueueLock`, and call `thread_call_enter(gKmsTimerWorker)` directly (**0 `thread_call_allocate`/`thread_call_free`, 1 hop instead of 2**).
  - Guard `kms_timer_release` (`if (t->call) thread_call_free(t->call);`) and `nvkms_free_timer` (`if (t->call && thread_call_cancel(t->call)) kms_timer_release(t);` — safe because `nvkms_free_timer` holds `gKmsLock`, so `kms_timer_execute` sees `t->cancel == NV_TRUE` under `gKmsLock` and frees `t`).
- **Safety / Brightness / NMTrust Risk**: **Very Low**. Isolated to `NVRM.kext`.

---

### Finding #4 [P1 — Very Low Risk]: `NVRM` Linear-Scan & Per-Escape Hot-Path Overhead (`os-xnu.cpp`, `NVRM.cpp`, `os-xnu2.cpp`)
Four surgical, zero-risk fixes bundled into [01-nvrm-hotpath.patch](gpu-kernel/patches/01-nvrm-hotpath.patch):
1. **Fix `nv_xnu_maps_hint` forward-drift bug in live `nvrm-patched/os-xnu.cpp:364-375, 428-458`**:
   - In the currently running `NVRM` patch, `nv_xnu_maps_hint = (i + 1) % 8192` advances monotonically whenever maps briefly outpace unmaps, permanently pushing `nv_xnu_maps_high` toward `8,192` (already `1,066+` in earlier logs) and NEVER shrinking it — causing `os_unmap_kernel_space`, `nv_xnu_phys_for_kernel_va`, and `nv_xnu_kmap_overlap` to scan `1,066–8,192` slots linearly.
   - **Fix**: Maintain `nv_xnu_maps_hint` as a lowest-free-slot lower bound (`if (i < nv_xnu_maps_hint) nv_xnu_maps_hint = i;` on unmap) and shrink `nv_xnu_maps_high` from top using atomic acquire/release — keeps active high-water tightly packed to live mappings (~150 slots, **7×–54× smaller scans**).
2. **`NVRM.cpp:320, 471-472, 2751` — O(32,768) `gNvClients` scan under global `gNvClientsLock`**:
   - `nv_xnu_lookup_fd` executes up to **two** linear scans over `NV_XNU_MAX_CLIENTS = 32,768` (`256 KiB`) on every fd-taking RM call (`NV04_MAP_MEMORY`, `NV04_DUP_OBJECT`, etc.), amplified by `@gpu-metal-nvk` #49's per-frame IOSurface import storm. `initWithTask` also scans all `32,768` slots.
   - **Fix**: Maintain `gNvClientsHigh` tight upper bound under `gNvClientsLock` (~250 live slots = `2 KiB`, **~130× smaller scan**, fits in L1 cache).
3. **`NVRM.cpp:3061-3087, 3091, 3191` — Per-escape heap alloc/free + double spinlock scan + `OSSymbol` churn**:
   - Every escape (including millions of 48-byte `NVRM_ESC_SURF_DIRTY` / `GPU_MARK` calls!) performs `kern_os_malloc(size)` + `memset` + `kern_os_free`, constructs `NvMapPendingScope` (acquiring global `gNvMapPendingLock` spinlock and linearly scanning `gNvMapPending[64]` **twice** even when `cmd` is not an RM ioctl!), and calls `OSSymbol::withCStringNoCopy(NVACCEL_SS_FN)` + `release()`.
   - **Fix**: `uint8_t stackBuf[256]` fast path in `sEsc`, move `NvMapPendingScope` into the `default:` RM ioctl branch only, and CAS-cache `sSurfShareSym` once via `OSSymbol::withCString`.
4. **`os-xnu2.cpp:153, 272-312, 653, 1163-1194` — Unconditional 256 MB / 2s diagnostic quarantine on `nv_free_pages()`**:
   - Even when `nvrmdiag=0` (every normal boot, where all quarantine/watch sysctls are unregistered and `nv_pg_still_mapped` at `os-xnu2.cpp:653` returns `false` unconditionally because `nv_pv_head == NULL`), `nv_free_pages()` still calls `nv_q_put(a)`, which `IOMalloc`s a snapshot buffer, reads the entire freed buffer, pins up to **256 MiB of wired RAM for 2 seconds**, and re-reads the buffer on drain (`kernel_hotspot_bench` measured a `9.36 ms` `p95` spike on `16 MiB` shared buffer churn).
   - **Fix**: Gate `nv_q_put()` snapshot/hold/re-read, `nv_q_init()`, and `nv_watch_range()` behind `nv_diag_on()` (`nvrmdiag=1`), while **unconditionally keeping** `nv_xnu_kmap_overlap()` and `nv_pm_retire()` active (the real safety guards against freeing kernel-mapped sysmem!).

---

### Finding #5 [P1 — Zero-Rebuild Live Tunable + Tiny `NVAccel` Polish]: `debug.nvaccel_pageoff_unlocked_wait = 0` Priority Inversion -> 100 ms `surface_gpu_timeouts`
- **Exact Root Cause (`accel/nvrm-accel.cpp:1828-1845, 2278-2305`)**:
  - When any CPU `IOSurfaceLock` triggers `NVResource::pageoff` while WindowServer's GPU is still rendering that surface (`nvSurfIsPending(sid)`), `pageoff` calls `nvSurfWaitReady(sid)` (**up to 100 ms**) **while holding the global `IOGraphicsAccelerator2` lock** because `gPoUnlocked = 0` by default (`nvrm-accel.cpp:1834`).
  - Every concurrent `NVVidMemory::allocPhysical`, `NVRM_ESC_SURF_DIRTY` (non-trylock), or VRAM import stalls behind that lock; if WindowServer's completion path blocks on the lock before clearing the pending mark, the entire accelerator deadlocks until the 100 ms timeout fires.
- **Live Evidence**: `debug.nvaccel_surface_gpu_waits = 11,685`, **`debug.nvaccel_surface_gpu_timeouts = 2`**, **`debug.nvaccel_surface_gpu_wait_max_us = 100,983 us` (101 ms!)**, `debug.nvaccel_pageoff_unlocked_wait = 0`.
- **Action**:
  - **Live zero-rebuild test first**: NullMoth already implemented safe object retention (`holdRes`, `holdAccel`) + post-relock re-read (`nvrm-accel.cpp:2286-2301`) behind RW sysctl `debug.nvaccel_pageoff_unlocked_wait=1`. Validate live (`sudo sysctl debug.nvaccel_pageoff_unlocked_wait=1`) under heavy window capture / Dock / animation workloads and monitor `nvaccel_pageoff_unlocked_waits` and `nvaccel_surface_gpu_timeouts` (instant rollback via `=0`).
  - Staged [03-nvaccel-polish.patch](gpu-kernel/patches/03-nvaccel-polish.patch) CAS-caches `"nvFlipToSurfacePure"` (`nvrm-accel.cpp:2484`, called 240×/s) and `NVRM_SS_FN_RM` (`2208`) via `OSSymbol::withCString` (preserving `WindowServer`/privilege check order in `nvSurfGpuEscape`).

---

### Finding #6 [P2 — Low Risk]: `NVRMFB` `vblFire` Watchdog Timer Runs at 240 Hz Even When Hardware VBlank Is Active
- **Exact Root Cause (`NVRMFB/fb/nvrm-fb.cpp:3042-3081`)**: Once `hwVblIntr` registers and delivers real hardware vblanks (`hwLive == true`), `vblFire` still re-arms `fVblTimer` every `vblPeriodAbs()` (**240 Hz = 4.167 ms**), taking `NVRMCallReference` retain/release + `IOSimpleLockLockDisableInterrupt(fFlipCacheLock)` (`scheduleCall`) 240×/sec to do nothing.
- **Fix (included in [02-nvrmfb-flip-vramgrant.patch](gpu-kernel/patches/02-nvrmfb-flip-vramgrant.patch))**: Back off `fVblTimer` to `50 ms` (`20 Hz`) whenever `hwLive && fHwVblCb != nullptr` — cuts **220 unnecessary timer wakeups/sec** while preserving instant fallback within 50 ms if hardware vblank ever stops.

---

## 4. `boot-args` Runtime Cost Audit (`nvfb10bit=1 nvfbvrr=1 nvfbdsr=1 nvfbheads=4`)

Every flag was verified in live `ioreg` (`IOFBTimingRange` 240B binary decode) + live `sysctl` + `NVRMFB/fb/nvrm-fb.cpp` / `NVRM.cpp`:

| Boot-Arg | Exact Code Path | Live Hardware / `ioreg` / `sysctl` Evidence | Steady-State Runtime Cost | Verdict |
|---|---|---|---|---|
| **`nvfb10bit=1`** | `nvrm-fb.cpp:3242, 3996, 4539` (`gTenBit`, `X2B10G10R10` boot scanout, `IOFBTimingRange` 10bpc) | Live `IOFBTimingRange[57] = 0x00060001` (`RGB444`, `8bpc \| 10bpc`). Live flips: **`nvaccel_iop_flips = 11,690`**, `nvaccel_iop_30bit = 0`, `nvaccel_iop_l10r = 0` — `flipToMemory` (`5189`) always scans out zero-copy `X8R8G8B8` BGRA8 IOSurfaces. | **Zero per-frame cost** (only sets `fSurf` format once on mode switch; active zero-copy flips are 8-bit BGRA8). | **Keep or optional** — no performance cost; harmless to leave on. |
| **`nvfbvrr=1`** | `nvrm-fb.cpp:1415, 2392, 4522, 5376-5405` (`vrrAllowed`, `kIORangeSupportsVRR`) | Live `IOFBTimingRange[13] = 0x00000011` (`SeparateSyncs \| VRR` -> CSOT eDP **does** expose VRR range). Per-flip cost in `submitConfig` (`2392`) is 2 struct field assignments when `fVrrOn == true`. | **Zero CPU/GPU cost** (negotiated at modeset; no per-frame overhead). | **Keep** — zero overhead, enables ProMotion/VRR capability if desired. |
| **`nvfbdsr=1`** | `nvrm-fb.cpp:3802-3807, 4348-4385, 4460` | Shares exact same `2×` scanout cap as `nvfbhidpi=1` (`nvrmfb_vram_display_bytes = 65,798,144 B` = 62.75 MiB regardless). Only appends extra DSR timings (`NVRMDetailedTimings = 80`) at boot/modeset. | **Zero per-frame cost** (100% boot-time mode list only). **`nvfbhidpi=1` MUST stay** for `1600x1000 HiDPI (3200x2000) @ 240Hz`. | **Keep** (or remove `nvfbdsr=1` only if trimming Displays list; never touch `nvfbhidpi=1`). |
| **`nvfbheads=4`** | `NVRM.cpp:123-143`, `nvrm-fb.cpp:3310-3325` | Publishes 4 `NVRMDisplay` nubs; heads 1–3 exit `start()` immediately as spare hotplug nubs (`nvaccel_heads_published = 1`, `nvaccel_iop_ok_h1..h3 = 0`). | **Zero per-frame cost** (needed for external DP/HDMI hotplug). | **Keep** — zero runtime cost; required for multi-monitor hotplug. |

---

## 5. Audited & Verified **DO NOT TOUCH** (False Positives Ruled Out)

1. **`NVRMAGDC.kext` (`kexts/NVRMAGDC/nvrm-agdc.cpp`)**: Only `143` commands total since boot (`0/s` steady-state). Zero hot-path cost — **DO NOT TOUCH**.
2. **`NVRM.cpp:2022` `rm_write_registry_string(..., "RmMsg", ":", 1)`**: Initially looked suspicious because live `NVRM` has `5,133` calls to `_nvDbg_Printf` and `PDB_PROP_SYS_DEBUGGER_DISABLED == 0`. **Verified inert at runtime**: `nvDbgInitRmMsg(NULL)` is called **only once** inside `rm_init_rm()` (`osinit.c:275`, invoked at `NVRM.cpp:2016`), **before** `NVRM.cpp:2022` writes `"RmMsg"`. Thus `RmMsg[0] == '\0'` at runtime and `_nvDbgRmMsgCheck` fast-returns (`nvlog_printf.c:999`), confirmed by `0` RM log lines in live unified log. Still a latent landmine if reordered, so note for upstream hygiene, not an active perf win.
3. **`NVRMFB` `sampleFire` (`nvrm-fb.cpp:2508, 3380`)**: Properly gated off behind `nvfbsample=1` boot-arg — **DO NOT TOUCH**.
4. **`NVRM` `os_get_cpu_count()=4` / `os_get_cpu_number()=0` (`os-xnu.cpp:58-59`)**: Only referenced via `os.c:2187, 2192` — benign on x86_64 RM core, no hot-path lock contention observed — **DO NOT TOUCH**.
5. **`NVRM` `nvrm_power.cpp` (`nvrmtgp=1`, 5s poll) & `NVAccel` `tempTimerFired` (250ms single MMIO read) / `utilTimerFired` (1s)**: Negligible (<0.01% CPU); `nvrm_power.cpp` already has clean suspend/resume — **DO NOT TOUCH**.
6. **`NVRM` `os-xnu2.cpp` `nv_xnu_kmap_overlap` & `nv_pm_retire`**: Active kernel-panic safety guards preventing freeing sysmem pages still mapped in kernel VA — **MUST REMAIN UNCONDITIONALLY ENABLED** (our patch only gates the diagnostic 256 MB/2s late-write snapshot `nv_q_put`).
7. **Live `/Library/Extensions/NVRMFB.kext` binary patching**: **NEVER** overwrite `/Library/Extensions/NVRMFB.kext` with stock 3.4.1 or unpatched source; always either keep live `fdd5f29b...` untouched or deploy a build with the verified native 12-bit CSOT `0e77:1659` curve (and immediately verify brightness 5%..100% monotonic without wrap-around after reboot).

---

## 6. Deployment Risk Matrix & Recommended Rollout Order

| Phase | Target | Patch / Tunable | Expected Measured Gain | Kernel / Sleep / Brightness / NMTrust Risk |
|---|---|---|---|---|
| **Stage 1 (Live, zero reboot)** | Live sysctl | `sudo sysctl debug.nvaccel_pageoff_unlocked_wait=1` | Eliminates 100 ms `IOGraphicsAccelerator2` lock priority inversions (`surface_gpu_timeouts`) | **Very Low** (instant live rollback `=0`; no kext/AuxKC change) |
| **Stage 2 (Safest kext win)** | `NVRM.kext` | [01-nvrm-hotpath.patch](gpu-kernel/patches/01-nvrm-hotpath.patch) | Cuts >95% of `448k/s` ISR `thread_wakeup` storms, eliminates 100% of `thread_call_allocate`/`free` & 2nd hop on `1:1` ISR `kms_timers`, keeps `nv_xnu_maps_high` packed (~150 vs 8192), cuts `gNvClients` scan 130×, removes heap/spinlock churn on `sEsc`, frees 256 MiB wired quarantine RAM | **Very Low** — **does NOT touch `NVRMFB`/brightness**, 0 added KPI imports (`- withCStringNoCopy`), 0 `___x86_return_thunk`, 489 resolved (`0` unresolved) in `kmutil libraries`, 0 NMTrust impact |
| **Stage 3 (Highest 240Hz frame-pacing win)** | `NVRMFB.kext` | [02-nvrmfb-flip-vramgrant.patch](gpu-kernel/patches/02-nvrmfb-flip-vramgrant.patch) | Removes `4.3 ms` `nvu_zero_wide` stalls from `NVRMDisplayGate` (`11–18×` p95 contention reduction), eliminates `advanceFlipEpoch` `fFlipCache` thrash (4 GSP RM RPCs per miss), removes `240/s × 16.9 KiB` `IOMalloc`/`IOFree`, cuts `220/s` `vblFire` wakeups, shrinks `gAllocations` scan ~27× | **Medium** — replaces `NVRMFB.kext` (native C++ 12-bit CSOT `0e77:1659` v3 brightness built-in & unit-tested bit-for-bit `0..105`; `patch_nvrmfb.py` must NOT be re-run on it). Keep backup of live `fdd5f29b...` for instant rollback. 0 NMTrust impact. |
| **Stage 4 (Optional polish)** | `NVAccel.kext` | [03-nvaccel-polish.patch](gpu-kernel/patches/03-nvaccel-polish.patch) | Removes 240/s `OSSymbol` churn on async zero-copy flips & `NVRM_SS_FN_RM` | **Very Low** — 0 added/removed KPI imports, 872/872 `kmutil` resolved |

*(Cross-boundary synergy with `@gpu-metal-nvk` #49)*: Enabling `NVMTL_SURF_IMPORT_CACHE=1` + transient texture park in userland directly cuts the `NVRM_ESC_SURF_VRAM` + `vramGrant` call rate, while Stage 2 (`NVRM`) + Stage 3 (`NVRMFB`) make every remaining kernel escape, GPU interrupt, and HiDPI surface allocation non-blocking for 240Hz compositing.

---

## 7. Staged Artifacts & Verification Record

All staged files reside strictly in `${POLISH_DIR:-$HOME/1401-legion-polish}/gpu-kernel/`:

- **Audit Report**: [KERNEL_GPU_AUDIT.md](gpu-kernel/KERNEL_GPU_AUDIT.md)
- **Unified Patches**:
  - [01-nvrm-hotpath.patch](gpu-kernel/patches/01-nvrm-hotpath.patch) (against live `nvrm-patched/`)
  - [02-nvrmfb-flip-vramgrant.patch](gpu-kernel/patches/02-nvrmfb-flip-vramgrant.patch) (against stock 3.4.1 `NVRMFB/`, includes native C++ 12-bit CSOT `0e77:1659` v3 brightness)
  - [03-nvaccel-polish.patch](gpu-kernel/patches/03-nvaccel-polish.patch) (against stock 3.4.1 `NVAccel`)
- **Test-Compiled Staged Kexts & Manifest**:
  - [staged/SHA256SUMS](gpu-kernel/staged/SHA256SUMS)
  - `staged/nvrm-build/NVRM.kext` (`7ff6e525...`, `0` C++ / `warn_ceiling.sh` warnings [upstream `build_nvrm.sh` emits 1 driver-flag warning in `kapi.err` passing `-fapple-kext` to `.c` `nvrm_kapi_fields.c`], `0` `___x86_return_thunk`, `489` resolved / `0` unresolved in `kmutil libraries`, `0` added imports vs live)
  - `staged/nvrmfb-build/NVRMFB.kext` (`956fcc9c...`, `0` warnings, `0` `___x86_return_thunk`, `508` resolved / `0` unresolved in `kmutil libraries`, `0` added imports vs live [`- _OSCompareAndSwap64`], `applyFire` disassembly verified `0xfc2` / `0x3d` / `0x722` / `0x723`)
  - `staged/nvaccel-build/NVAccel.kext` (`b9a9e3e2...`, `NM_TAHOE=1`, `0` warnings, `0` `___x86_return_thunk`, `872` resolved / `0` unresolved in `kmutil libraries`, `0` import delta vs live)
- **Benchmarks & Unit Tests**:
  - [iosurf_grant_bench.m](gpu-kernel/iosurf_grant_bench.m) (size-scaling `vramGrant` latency & event-post storm)
  - [kernel_hotspot_bench.m](gpu-kernel/kernel_hotspot_bench.m) (3× paired alternating A/B `NVRMDisplayGate` contention, `MTLBuffer` shared quarantine probe, 1000-submit ISR/KMS-timer/event ratios)
  - [test_unit_patches.cpp](gpu-kernel/test_unit_patches.cpp) (`ALL UNIT TESTS PASSED`: 0..105 bit-for-bit `blob_v3.S` parity + `NVRMAllocationTable` `highWater`/cookie invariants)
- **Read-Only Integrity Confirmed**: Live `/Library/Extensions/{NVRM,NVRMFB,NVAccel}.kext` SHA-256 hashes verified bit-for-bit identical before and after audit.
