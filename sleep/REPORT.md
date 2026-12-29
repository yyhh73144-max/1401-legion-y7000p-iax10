# Lenovo Legion Y7000P 2025 (IAX10) — End-to-End Sleep/Wake Audit & Anti-Sleep-Death Hardening Report

- **Machine**: Lenovo Legion Y7000P 2025 IAX10, Intel Core Ultra 7 255HX (Arrow Lake-HX, 20 logical CPUs), NVIDIA GeForce RTX 5060 Laptop GPU (`10de:2d59`, GB206-B, 8 GB VRAM, PCIe 5.0 x8, BAR1 resized 64 MB → 8192 MB @ `0x3fc00000000`)
- **OS / SMBIOS**: macOS 26.7.3 Tahoe (`25G342`, XNU `25.6.0`), `MacBookPro16,4` (`Mac-A61BADE1FDAD7B05`)
- **Graphics Stack**: NullMoth `3.4.1` (`NVRM.kext` with `os_map_kernel_space` cursor/rate-limit patch; `NVRMFB.kext` with 12-bit eDP DPCD brightness v3 patch `fdd5f29b...`; `NVAccel.kext` & `NVRMAGDC.kext` stock; `OCBOOT/EFI/OC/config.plist` stages `nvrmtgp=1 nvrmgps=1 nvrmnvpcf=1` for next boot)
- **Audit Scope**: Read-only forensic audit of live `pmset`, `ioreg`, `sysctl`, diagnostic crash/panic reports, `OCBOOT` ACPI/EFI kexts, and NullMoth `v3.4.1` kernel source (`<NULLMOTH_3.4.1_SRC>/`). Zero live system modifications were performed.

---

## 1. Executive Verdict & Sleep-Death Blocker Summary

**Can this laptop perform S3 Normal Sleep and Wake?**
**YES — proven twice on live hardware today** (`pmset -g log`: `2026-12-29 01:28:01 → 01:49:16` [1275 s] and `08:21:27 → 08:51:32` [1805 s], both woke cleanly to desktop with RTX 5060 GB206-B + macOS 26.7.3).

**Can a `pmset` policy alone 100% guarantee zero sleep-death on manual S3 right now?**
**HONEST VERDICT: NO — `pmset` hardening eliminates 4 of the 5 major sleep-death triggers (Hibernation/Standby S4 mismatch, DarkWake/PowerNap/WOMP loops, 1-minute Battery S3 thrashing, and TTY DarkWake hangs), cutting real-world exposure dramatically, but ONE proven kernel-level wake-panic blocker STILL EXISTS in live `VoodooI2C.kext 2.9.1` (`Kernel-2026-12-29-081658.panic`), and ONE staged boot-arg set (`nvrmgps=1 nvrmnvpcf=1`) has not yet been wake-tested on this EC.**

### Ranked Sleep-Death Blockers & Hazards

| Priority | Subsystem | Root Cause (Verified Evidence) | Trigger / Failure Mode | Mitigated by `pmset`? | Permanent Fix |
|---|---|---|---|---|---|
| **P0 (PROVEN PANIC)** | **`VoodooI2C 2.9.1`** (`I2C1@15,1`, UUID `49691D8A...`) | Confirmed live crash in [`Kernel-2026-12-29-081658.panic`](file:///Library/Logs/DiagnosticReports/Retired/Kernel-2026-12-29-081658.panic): during S3 wake (`02:41:18 → 08:16:58`), CPU 0 inside `VoodooI2CControllerDriver::setPowerState(1)+0x46` (`0x696a`) → `toggleBusState(1)+0x3a` (`0x612e`, writes `IC_ENABLE=1` before masking `IC_INTR_MASK`) took a shared IO-APIC IRQ (GSI `0x21`, flags `0x07`) → `IOSharedInterruptController::handleInterrupt` → `VoodooI2CControllerDriver::handleInterrupt+0x1c` (`0x59a8`) called `nub->disableInterrupt(0)` → `IOSharedInterruptController::disableInterrupt+0x5b` → **`_lck_spin_lock_grp` spinlock timeout panic (`timeout: 1440000000`, `lock owner active on CPU -1`)**. Note: `pmset -g log` misattributed this panic to `RP21(IONVMeController),RP01()` only because those parallel wake threads were still running when CPU 0 deadlocked. | Intermittent hard kernel panic + reboot on S3 wake (especially unattended/long sleeps). | **Partial only**: eliminating DarkWakes & 1-min battery auto-sleep drastically lowers wake count; `--mode no-idle-sleep` eliminates all idle S3. **Manual S3 / lid close remains exposed until `VoodooI2C.kext` is patched.** | Patch `VoodooI2C 2.9.1`: (1) mask `IC_INTR_MASK` (`0x30`) & `initialiseBus()` *before* `toggleBusState(1)` in `setPowerState(1)`, and (2) remove `disableInterrupt`/`enableInterrupt` from primary IRQ context in `handleInterrupt` (or move to `IOFilterInterruptEventSource`), keeping `VoodooI2CPCILakeController` compatibility with `LegionI2CArrowLake 1.1.0`. |
| **P0 (CONFIG BLOCKER)** | **Hibernation / Standby S4 Mismatch** (`pmset` vs OpenCore vs NullMoth) | Live `pmset -g custom` has `hibernatemode 3` + `standby 1` (`standbydelaylow 10800` [3 h], `standbydelayhigh 86400` [24 h], `/var/vm/sleepimage` 1.0 GB). Meanwhile `OCBOOT/EFI/OC/config.plist` has **`Misc -> Boot -> HibernateMode = None`**, and NullMoth [`SLEEP-WAKE.md`](<NULLMOTH_SRC>/docs/SLEEP-WAKE.md#L76) explicitly states hibernation (`hibernatemode` 3/25) is untested (`NVRM` saves VRAM in pageable RAM assuming S3 power retention, [`os-xnu2.cpp:1370-1456`](<NULLMOTH_SRC>/kexts/NVRM/os-xnu2.cpp#L1370-L1456)). | Any sleep > 3 h (battery ≤ 50%) or > 24 h transitions S3 → S4, powering off RAM; OpenCore `HibernateMode=None` cannot resume the image → cold boot / data loss / black-screen hang. | **YES — 100% eliminated** by `hibernatemode 0` + `standby 0`. | Apply `apply-sleep-policy.sh` (`hibernatemode 0`, `standby 0`). |
| **P0 (CONFIG BLOCKER)** | **DarkWake / PowerNap / WOMP / ProximityWake / Scheduled RTC Wakes** | Live AC has `powernap 1`, `womp 1`, `proximitywake 1`, `tcpkeepalive 1`, `ttyskeepawake 1`; `pmset -g assertions` shows live `Kernel Assertion id=507 (0x100=MAGICWAKE, en1, IOSkywalkNetworkBSDClient)`; `pmset -g log` shows 4–5 scheduled RTC wakes per sleep (`dasd`, `mDNSResponder`, `calaccessd`, `osanalytics`, `photoanalysisd`) and `Notification Wake Back to Sleep` (`08:21:27`). `WTLWirelessNativeIf::getSYSTEM_SLEEP_CONFIG` (`0xdda0`) returns `kIOReturnUnsupported` (`0xe00002c7`), and `bluetoothd` is actively crashing (`ExcUserFault_bluetoothd`). | Unattended midnight DarkWakes spin up GPU/NVMe/Wi-Fi/I2C in the dark, multiplying `VoodooI2C` panic odds, stalling `AirPort configd` (`5523 ms`), and risking `DarkWake Exit Failure` hangs. | **YES — 100% eliminated** by `powernap 0`, `womp 0`, `proximitywake 0`, `tcpkeepalive 0`, `ttyskeepawake 0`, `networkoversleep 0`, + `pmset schedule cancelall`. | Apply `apply-sleep-policy.sh`. |
| **P1 (HIGH RISK)** | **NVRM S3 Suspend Latency vs 30 s `IOPMrootDomain` Timeout** | Measured `NVRM::setPowerState(0)` already took **`9,785 ms`** (`01:49:16`) and **`14,318 ms`** (`08:51:32`) at light desktop VRAM (~400–600 MB). With `PreserveVideoMemoryAllocations=1` ([`NVRM.cpp:2042`](<NULLMOTH_SRC>/kexts/NVRM/NVRM.cpp#L2042)), `rm_power_management(STANDBY)` copies **all** live VRAM into 4 MB kernel chunks (`os_write_file`). Heavy 3D/AI sessions using 3–6 GB of the 8 GB VRAM can push `SetState(0)` past XNU's 30 s timeout. `Kernel -> Quirks -> PowerTimeoutKernelPanic = True` suppresses the panic, meaning `IOPMrootDomain` could cut PCIe power mid-VRAM-copy → `GPU LOST` on wake (`nvrm-pm = lost`). | Black screen / frozen compositor (`nvrm-pm = lost`) after sleeping with multi-GB VRAM allocated. | **Partial**: eliminating 1-min battery auto-sleep and AC idle sleep prevents surprise mid-workload S3. | Keep AC `sleep 0`; close multi-GB GPU workloads before manual S3; watch `NVRM driver is slow(msg: SetState to 0)` durations in `pmset -g log`. |
| **P1 (HIGH RISK)** | **Battery `sleep 1` (1-Minute Aggressive Auto-Sleep)** | Live Battery `pmset -g custom` has `sleep 1`, `displaysleep 2` (system attempts full S3 *before* display sleep!). | Constant 60-second S3/wake thrashing on battery → 10–14 s GPU VRAM dump every minute + high `VoodooI2C` panic exposure. | **YES — 100% eliminated** by raising Battery `displaysleep 5` and `sleep 15` (or `sleep 0` in `--mode no-idle-sleep`). | Apply `apply-sleep-policy.sh`. |
| **P1 (NEXT-BOOT UNTESTED)** | **Staged `nvrmtgp=1 nvrmgps=1 nvrmnvpcf=1` + EC `_DSM` on Wake** | `OCBOOT/EFI/OC/config.plist` stages `nvrmtgp=1 nvrmgps=1 nvrmnvpcf=1` for next boot. `IOACPIPlane:/_SB/NPCF` (`NVDA0820`, `_STA=15`) is live in ACPI. `nvrmtgp=1` has proper `nvrm_power_suspend()`/`resume()` ([`nvrm_power.cpp:104-117`](<NULLMOTH_SRC>/kexts/NVRM/nvrm_power.cpp#L104-L117)), **but** `nvrmgps=1` and `nvrmnvpcf=1` evaluate Lenovo firmware `_DSM` methods ([`os-xnu2.cpp:1621-1683`](<NULLMOTH_SRC>/kexts/NVRM/os-xnu2.cpp#L1621-L1683)) that can contend on `EC0` mutexes alongside `SMCBatteryManager` / `YogaSMC` / `LegionECMode` during `rm_power_management(RESUME)`. | Untested on S3 resume on this board; potential RM/GSP resume stall if firmware `_DSM` blocks on EC lock. | **No** (boot-arg gated). | Verify via Safe Test Protocol after next reboot; if wake stalls, drop `nvrmgps=1 nvrmnvpcf=1` first while keeping `nvrmtgp=1`. |
| **P2 (MEDIUM)** | **`WTLWireless 0.15.5` (`MT7925`) & `WTLWirelessBt` No-Op Sleep** | Disassembly proves `WTLWireless::setPowerState` (`0x58c0`) is an **empty 4-instruction no-op (`xor eax, eax; ret`)** — it never quiesces DMA or firmware before S3 (`quiesce()` runs only on shutdown/stop). After S3, Wi-Fi recovers via `stallService()` (`MtkStallSec=8`, 3 command timeouts → chip reset & FW reload). `WTLWirelessBt::pmHandler` (`0x3550`) only handles shutdown/restart (`0xe0000310`/`0xe0000250`), ignoring sleep/wake. | 8–15 s Wi-Fi reconnect lag after wake; `AirPort configd` 5.5 s sleep delay; DarkWake WoW intolerance. | **Mitigated**: disabling PowerNap/WOMP/TCPKeepAlive removes DarkWake Wi-Fi stress. | Keep `powernap 0`, `womp 0`, `tcpkeepalive 0`, `proximitywake 0`; wait for upstream `WTLWireless` proper S3 quiesce/resume. |

---

## 2. Historical Sleep/Wake Forensics (`pmset -g log` & Crash Reports)

From live `pmset -g log` (boot `2026-12-29 00:57:42` through `15:55:14`):

1. **Cycle 1 — `01:28:01 → 01:49:16` (21 min 15 s, AC 87%) — PASSED**
   - Trigger: `Idle Sleep`, `TCPKeepAlive=active`.
   - Scheduled RTC wakes queued: 5 (`dasd SleepService`, `dasd TimerPlugin`, `mDNSResponder`, `powerd CSPNEvaluation`, `powerd UserWake`).
   - Sleep delays: `com.apple.apsd (1513 ms)`, `com.apple.bluetooth.sleep (1524 ms)`, **`NVRM SetState(0) (9785 ms)`**.
   - Wake trigger: `Wake from Normal Sleep [CDNVA] : due to PWRB/Lid Open`.
   - Wake delays: `en0 DidChangeState(1) (608 ms)`, `ApplePS2Controller SetState(2) (1245 ms)`, `AppleUSB20XHCIPort SetState(3) (1250 ms)`, **`NVRM SetState(1) (2174 ms)`**.
2. **Cycle 2 — `02:41:18 → 08:16:58` (5 h 35 m, AC 87%) — KERNEL PANIC ON WAKE**
   - Trigger: `Software Sleep pid=204`, `TCPKeepAlive=active`, `hibmode=3`, 4 unattended RTC wakes queued (`03:11`, `04:42`, `06:44`, `07:59`).
   - Failure logged by `powerd` after reboot: `Failure during wake: RP21(IONVMeController),RP01() : Some drivers failed to handle setPowerState panic`.
   - **True root cause proven by [`Kernel-2026-12-29-081658.panic`](file:///Library/Logs/DiagnosticReports/Retired/Kernel-2026-12-29-081658.panic)**:
     - Uptime `4978.2 s`, `Sleep` `4972.9 s`, `Wake` `4973.2 s` → panicked **~5.0 s after wake** (exact XNU spinlock timeout).
     - `Hibernation exit count: 0` (woke from S3, not S4).
     - CPU 0 backtrace: `VoodooI2CControllerDriver::setPowerState+0x46` → `toggleBusState+0x3a` → `_hndl_allintrs` → `AppleAPICInterruptController::handleInterrupt` → `IOSharedInterruptController::handleInterrupt+0xa3` → `VoodooI2CControllerDriver::handleInterrupt+0x1c` → `IOSharedInterruptController::disableInterrupt+0x5b` → `_lck_spin_lock_grp` timeout panic!
3. **Cycle 3 — `08:21:27 → 08:51:32` (30 min 5 s, AC 87%) — PASSED**
   - Trigger: `Notification Wake Back to Sleep` (already caused by unattended notification wake!), `TCPKeepAlive=active`.
   - Sleep delays: `com.apple.apsd (1486 ms)`, `com.apple.bluetooth.sleep (1518 ms)`, **`AirPort configd plug-in (5523 ms)`**, `powerd (5528 ms)`, `NVRMFramebuffer SetState(0) (374 ms)`, **`NVRM SetState(0) (14318 ms)`**.
   - Wake trigger: `Wake from Normal Sleep [CDNVA] : due to RTC/HID Activity`.
   - Wake delays: `en0 (489 ms)`, `AppleUSB20XHCIPort (374 ms)`, `ApplePS2Controller (1222 ms)`, **`NVRM SetState(1) (1622 ms)`**.
4. **Bonus Finding — `shutdown_stall_*.shutdownStall` (Every Reboot)**
   - Decoded binary spindumps (`153020`, `122818`) prove every shutdown stall report is caused by userspace `launchd` dirty-transaction / DriverKit exit delays (`duetexpertd` holding 22 `os_transaction_t` blocks, `IOUserBluetoothSerialManager` [pid 766], `akd`, `adb`) — **NOT** an `NVRM` kernel hang (`NVRM::systemWillShutdown` caps GPU quiesce at 8 s, [`NVRM.cpp:2218`](<NULLMOTH_SRC>/kexts/NVRM/NVRM.cpp#L2218)). Do not confuse these with sleep-death.

---

## 3. Subsystem-by-Subsystem Audit

### 3.1 GPU & Display Pipeline (`NVRM 3.4.1`, `NVRMFB 3.4.1`, `NVAccel 3.4.1`, `NVRMAGDC 3.4.1`)

- **Power Tree & Ordering (`NVRM.cpp:925-945`, `2328-2389`, `2481-2597`)**:
  - `NVRM` joins the IOKit PM tree under `GFX0@0` (`RP01@6/IOPP/GFX0@0`), reporting `nvrm-pm = running` (absent `-nvrmnopm`).
  - **Suspend (`gpuSuspend`)**: `nvrm_power_suspend()` → `notifyFramebuffers(0)` → `nvkms_xnu_suspend()` (shuts heads down cleanly while GSP still answers) → `nv_xnu_pm_close(10000)` (drains in-flight RM ioctls/calls) → `rm_stop_user_channels()` → `pciSaveForSleep()` (saves PCI command, BAR0–5, **Resizable BAR extended cap `0x15` controls** for 8192 MB BAR1, and `RP01` bridge prefetchable windows `0x18..0x2c`) → `rm_power_management(NV_PM_ACTION_STANDBY)` (saves all VRAM via `PreserveVideoMemoryAllocations=1` to 4 MB pageable chunks in [`os-xnu2.cpp:1376-1456`](<NULLMOTH_SRC>/kexts/NVRM/os-xnu2.cpp#L1376-L1456), unloads GSP-RM) → disables MSI.
  - **Resume (`gpuResume`)**: `nv_xnu_pm_take()` (transfers RM gate ownership to wake thread so `nvKmsResume` does not self-deadlock) → `pciRestoreAfterWake()` (restores `RP01` 64-bit prefetchable window, ReBAR 8 GB size with MEM decode off per PCIe 7.8.6, and BARs) → `gpuAnswers()` (`PMC_BOOT_0` sanity check) → `enableAspmL1()` (currently no-op without `nvrmaspm=1`) → enables MSI → `rm_power_management(NV_PM_ACTION_RESUME)` (reboots GB206-B GSP via FSP, restores VRAM from pageable chunks) → `rm_restart_user_channels()` → `nvkms_xnu_resume()` → `nv_xnu_pm_open()` → `nvrm_power_resume()` → `notifyFramebuffers(1)`.
- **Framebuffer Wake (`NVRMFB/fb/nvrm-fb.cpp:5051-5064`, `5520-5675`)**:
  - `NVRMNVDAFramebuffer::setPowerState` checks `rmGpuReady()` (`NVRMGpuReady`) before calling NVKMS, avoiding `nvEvoMakeRoom` spin loops if IOGraphics wakes before `NVRM`.
  - Failed wake commits retry up to 8× (`250..2000 ms`, `wakeRetry()`).
  - `familyDidWake()` runs under `fWakeGate` on the framebuffer workloop: delivers `kIOFBNotifyDidWake(true)`, balances `fWillSleepOff` with `N × kIOFBNotifyDidWake(false)` (crucial so `IOGraphicsAccelerator2` does not stay disabled), delivers `kIOFBNotifyDidPowerOn`, sets `pagingState = true`, and wakes `WindowServer` on `fServerConnect`.
- **Accelerator Sticky VRAM (`NVRM/accel/nvrm-accel.cpp:1276-1367`)**:
  - `debug.nvaccel_vm_sticky = 1` (live confirmed) parks freed surface VRAM during `deallocPhysical` and hands the exact same VRAM back on `allocPhysical`, preventing the black-desktop-with-cursor wake bug.
  - `nvAccelFlipOutcome` ([`nvrm-accel.cpp:2464-2470`](<NULLMOTH_SRC>/kexts/NVRM/accel/nvrm-accel.cpp#L2464-L2470)) maps `kIOReturnNotReady` during display/system sleep to `kNvFlipAsleep` cleanly without stalling WindowServer.
- **Custom Live Patches Audited**:
  1. **`NVRM.kext` `os_map_kernel_space` patch** ([`nvrm-patched/os-xnu.cpp:336-446`](file://$HOME/1401-gpu-tuning/src/nvrm-patched/os-xnu.cpp#L336-L446)): Adds `nv_xnu_maps_hint` ring cursor and throttles `kprintf` logging under `nv_xnu_maps_lock`. **Sleep/wake impact: None (strictly positive — reduces lock hold time).**
  2. **`NVRMFB.kext` 12-bit brightness v3 patch** ([`blob_v3.S`](../brightness/blob_v3.S), SHA `fdd5f29b...`): Replaces only the 138-byte eDP DPCD `0x721..0x723` encoding inside `NVRMBacklightHandler::applyFire` (`p ∈ [5, 100]` → 12-bit `V ∈ [61, 4095] = 0x003D..0x0FFF`). Preserves all callee-saved registers (`rbx, rbp, r12..r15`) and does not alter `setPowerState`/`setHeadPower`/`reflip`/`familyDidWake`. **Sleep/wake impact: Safe** — wake brightness restoration runs through `IODisplay` → `doIntegerSet` → `applyFire` → `nvrmEdpSet` → `blob_v3` with zero wrap-to-black risk.
- **Staged Boot-Args (`nvrmtgp=1 nvrmgps=1 nvrmnvpcf=1`) Assessment**:
  - `nv_is_chassis_notebook()` ([`os-xnu.cpp:217-222`](<NULLMOTH_SRC>/kexts/NVRM/os-xnu.cpp#L217-L222)) **already returns `NV_TRUE`** on the current boot because `AppleSmartBattery` is present (`bat == true`). Thus staging these boot-args does *not* flip `bIsNotebook` for the first time.
  - `nvrmtgp=1`: `nvrm_power.cpp` pauses its 5 s poll thread and waits for any in-flight tick on `nvrm_power_suspend()`, then resets `gTgpState = -1` and re-applies TGP 2 s after `nvrm_power_resume()`. Cleanly designed.
  - `nvrmgps=1` & `nvrmnvpcf=1`: Open `_DSM` routing ([`nvrm_dsm_route.h`](<NULLMOTH_SRC>/kexts/NVRM/nvrm_dsm_route.h), [`os-xnu2.cpp:1621-1683`](<NULLMOTH_SRC>/kexts/NVRM/os-xnu2.cpp#L1621-L1683)) to `IOACPIPlane:/_SB/PC00/RP01@60000/PXSX@0` and `IOACPIPlane:/_SB/NPCF` (`NVDA0820`, verified present with `_STA=15`). Because firmware AML `_DSM` can take EC mutexes while RM holds API/GPU locks during resume, these two flags **must be validated on a clean test S3 cycle after next boot** before trusting unattended sleep.

### 3.2 Verdict on `nvrtd3=1` + `nvrtd3res` (Runtime D3cold)

**VERDICT: DO NOT ENABLE (`nvrtd3=1` / `nvrtd3res` MUST REMAIN UNSET).**

Three independent proofs from live hardware and NullMoth source:
1. **No Active iGPU / dGPU-Primary Topology**: `OCBOOT/EFI/OC/config.plist` disables Intel iGPU (`PciRoot(0x0)/Pci(0x2,0x0): disable-gpu=True`); live IOReg confirms `debug.nvaccel_igpu = 0`, `debug.nvaccel_heads_published = 1`, and the internal CSOT eDP panel is driven directly by `RTX 5060` (`NVRMNVDAFramebuffer` head 0).
2. **Policy Cannot Trigger (`NVRM.cpp:2400-2414`, `nv_rtd3_policy.h:28-32`)**: `rtd3Heads()` counts whether *any* `NVRMNVDAFramebuffer` service exists in IORegistry (always `≥ 1` even during display sleep), and `WindowServer` continuously holds `NVAccel`/`NVRM` user clients (`clients ≥ 1`). Thus `nv_rtd3_may_power_off()` will **always refuse** (`a display head is lit`). Enabling `nvrtd3=1` yields **0 W power savings** while adding a 1 Hz kernel `thread_call` (`nv_rtd3_poll`) scanning `IOService::getMatchingServices` every second.
3. **No `_PR3` in DSDT + Permanent Black-Screen Hazard**: `DSDT.aml` contains **0 `_PR3` entries**. Evaluating a platform `_OFF` power resource under the sole display GPU on a non-hybrid MUX-dGPU laptop risks irreversible PCIe link drop (`NV_RTD3_TICK_WAKE_FAILED: the GPU stays unreachable`).

### 3.3 I2C Touchpad Stack (`VoodooI2C 2.9.1`, `VoodooI2CHID`, `LegionI2CArrowLake`, `SSDT-TPD0-APIC.aml`)

- **`VoodooI2C.kext 2.9.1` (UUID `49691D8A-EA92-32CE-A2FD-24AD6DDF45A6`) — P0 SLEEP-DEATH BLOCKER**:
  - Proven live wake panic (`Kernel-2026-12-29-081658.panic`) + disassembly proof:
    - `I2C1@15,1` (`8086:7F4D`) uses shared level-triggered IO-APIC GSI `0x21` (`<2100000007000000>` → `IOSharedInterruptController`); `I2C0@15` has no interrupt (`IOInterruptSpecifiers = ()`).
    - `VoodooI2CControllerDriver::handleInterrupt` (`0x5992..0x5aea`) calls `nub->disableInterrupt(0)` at `0x59a8` and `nub->enableInterrupt(0)` at `0x5ae7` **directly from primary hardware interrupt context**, acquiring `IOSharedInterruptController`'s internal spinlock (`_lck_spin_lock_grp`).
    - `VoodooI2CControllerDriver::setPowerState(1)` (`0x6924..0x6995`) calls `toggleBusState(1)` (`IC_ENABLE=1` at `0x6965`) **before** `initialiseBus()` (`0x696d`) and **before** clearing `IC_INTR_MASK` (`writeRegister(0, 0x30)` at `0x6972`).
    - On wake (`08:16:58`), an IRQ fired inside `toggleBusState(1)` on CPU 0 → `handleInterrupt` called `IOSharedInterruptController::disableInterrupt` → spinlock timeout panic (`14400025836 ticks`).
- **`VoodooI2CHID.kext` (custom build)**: Disassembly (`lookupQuirks` `0x18a4..0x18b7`, `setPowerState` `0x1a6e..0x1b2a`) confirms `ELAN06FA` (`0x04f3:0x327e`) matches quirk `0x20` (`RESET_ON_RESUME`) and runs `resetHIDDeviceGated()` on wake. Sound.
- **`SSDT-TPD0-APIC.aml`**: Wraps `_WAK → ZWAK` and re-runs `TPDF()` on S3 (`Arg0 == 3`) and S4 (`Arg0 == 4`) to restore PCH `PGPI` pad `0x1408` IO-APIC GSI `0x20` routing. Sound.

### 3.4 Wireless & Bluetooth (`WTLWireless 0.15.5`, `WTLWirelessNative`, `WTLWirelessBt`, `BlueToolFixup` + BT Fix Kexts)

- **`WTLWireless 0.15.5` (`MT7925`, `RP08/PXSX@0`, `acpi-wake-type=2`)**:
  - `WTLWireless::setPowerState` (`0x58c0`) is an empty no-op (`xor eax, eax; ret`). No sleep quiesce or resume reload is hooked to power states (`quiesce()` is called only from `systemWillShutdown` / `stop`).
  - Post-wake recovery relies on `stallService()` (`MtkStallSec = 8`, 3 firmware command timeouts → chip reset + firmware reload + rejoin).
  - `WTLWirelessNative` (`en1`, `IOSkywalkNetworkBSDClient`) holds `Kernel Assertion id=507 (0x100=MAGICWAKE)` while `womp=1`/`powernap=1`, returns `kIOReturnUnsupported` from `getSYSTEM_SLEEP_CONFIG`, and stalled `AirPort configd` by `5,523 ms` entering Sleep #3.
- **`WTLWirelessBt` (`0489:E111` on `XHCI@14e00000`) & `bluetoothd`**:
  - `WTLWirelessBt::pmHandler` (`0x3550`) handles only shutdown/restart (`0xe0000310`/`0xe0000250`), ignoring sleep/wake.
  - `com.apple.bluetooth.sleep` delayed every sleep by `1.52 s`, and `bluetoothd` is suffering frequent `ExcUserFault` crashes (tracked by `bt-fixer`).
  - **Hardening**: `powernap 0`, `womp 0`, `tcpkeepalive 0`, `proximitywake 0`, `networkoversleep 0` completely disable DarkWake/WoW/BT-wake interaction with both stacks.

### 3.5 Ethernet (`RealtekRTL8111 3.0.4`, `en0`, `RP07/PXSX@0`)

- `en0` is unplugged (`status: inactive`), `disableASPM=Yes`, `acpi-wake-type=2`.
- Disassembly (`RTL8111::setPowerStateSleepAction` `0x70cf6..0x70d59`, `setWakeOnMagicPacket` `0x6dbae`): when `womp=1`, sets PCI PMCSR PME_En (`0x8103`); when `womp=0`, cleanly transitions to pure D3hot (`& 0x7efc | 0x3`) without PME. Wake latency `489–608 ms` (healthy). `RP07`'s `GPRW(0x6B)` is already blocked by `SSDT-GPRW.aml`.

### 3.6 Audio (`VoodooHDA_BL 3.7.0` ALC287 & `NMXAudio`)

- **`VoodooHDA_BL 3.7.0`** (`HDAS@1F,3`, `IOPCIMatch=0x7f508086`, `LayoutId=0`): Disassembly (`0x1fa50`, `0x21b50`, `0x21ff0`) confirms full `suspend()` / `resume()` path (clears Intel TCSEL `0x44`, calls `disablePCIeNoSnoop`, resets HDA controller, powers up FGs, calls `mixerResume`). Zero slow-ack entries in Sleep #1/#3. Minor risk: verify speaker output is not muted after S3 wake (`LayoutId=0` has no extra wake verbs).
- **`NMXAudio`** (`10de:22eb`): `NMXAudio::setPowerState` (`0x1b2a0`) delegates cleanly to `_nmx_port_power` and returns `kIOPMAckImplied`.

### 3.7 ACPI Wake Sources & USB (`DSDT.aml`, `SSDT-GPRW`, `SSDT-FIXSHUTDOWN`, `UTBDefault`, `LID0`, `PWRB`)

- **Native S3**: `DSDT.aml` defines `_S3_ = {5, 0, 0, 0}` (`@0xa27f0`); macOS `IOPMrootDomain` reports `IOSleepSupported = Yes`, `AppleClamshellCausesSleep = Yes`.
- **`SSDT-FIXSHUTDOWN.aml` (`_PTS → ZPTS`)**: Clears `\_SB.PC02.XHCI.PMEE = 0` and `\_SB.PC00.TXHC.PMEE = 0` on **both S3 (`Arg0 == 3`) and S5 (`Arg0 == 5`)** — preventing USB PME instant wake.
- **`SSDT-GPRW.aml` (`GPRW → XPRW`)**: Blocks GPEs **`0x6D`, `0x6B`, `0x0D`, `0x89`** (covering `RP01`, `RP07`, `RP08`, `RP13`, `RP21`, and `XHCI` active paths).
  - **Audit Note (Future EFI Watchpoint)**: `DSDT.aml` also references unblocked GPEs **`0x69` (29 calls)**, `0x72`, `0x85`, `0x86`, `0x8A`, `0x8C`, `0x8E`, `0xC0`, `0xC1`, `0xC7`. None caused instant wake during Sleep #1 (21 min) or Sleep #3 (30 min), but if instant wake ever occurs after BIOS/USB changes, extend `SSDT-GPRW` to include the offending GPE.
- **USB Wake Assertions**: Five devices on `XHCI@14000000` (`Idea5003`, `VGN DragonFly F1 SE`, `Wireless_Device` BT, `Integrated Camera`, `ITE Device(8258)`) carry `Kernel Assertion 0x4=USB` under generic `UTBDefault.kext` (`AppleUSB20XHCIPort` wake `374–1250 ms`). Switching to the dedicated `UTBMap.kext` (`usb-mapper` track) with proper `UsbConnector=255` internal port markings will further harden USB S3 wake.
- **`LID0` (`AppleACPILid`) & `PWRB` (`AppleACPIButton`, `acpi-wake-type=1`)**: Verified working (`due to PWRB/Lid Open`).

### 3.8 EC / SMC / CPU / NVMe (`YogaSMC`, `LegionCpuPower`, `LegionECMode`, `CpuTscSync`, `NVMeFix`)

- **`LegionCpuPower 0.4.3`** (`sleepWakeHandler` `0xe80`) & **`LegionECMode 2.0.3`** (`sleepWakeHandler` `0x10b0`): Both react *only* to `kIOMessageSystemHasPoweredOn` (`0xe0000300`) by setting an atomic flag (`gHwpWakePending` / `gWakePending`), deferring HWP and MCHBAR PL1/PL2 refresh to their 5 s / 3 s async timers. Zero blocking work on the PM thread. `-legioncpunopl` cleanly avoids MCHBAR write contention.
- **`YogaSMC 1.5.3`** (`REL-153-2026-12-29`): Standard `setPowerState` implementations on `YogaSMC`/`YogaVPC`/`IdeaWMIYoga`; `EC Capability = Basic`.
- **`CpuTscSync 1.1.2`** + `UEFI -> Quirks -> TscSyncTimeout = 500000`: Keeps Arrow Lake-HX 20-core TSC synchronized across S3 resume (`machdep.tsc.deep_idle_rebase = 1`).
- **`NVMeFix 1.1.4`** + **`UMIS RPJYJ1T24MML1AWY`** (`RP21`, boot macOS SSD, FW `1.0L06C1`) + **`ZHITAI TiPlus7100s 2TB`** (`RP13`, FW `ZTA25003`): Both drives run `"apst" = Yes` and survived Sleep #1 and Sleep #3 with zero slow-ack warnings. (`RP21` in the `08:16:58` wake-failure summary was a collateral casualty of the `VoodooI2C` CPU 0 spinlock deadlock.)

---

## 4. Recommended Anti-Sleep-Death `pmset` Policy

All keys below are verified against `pmset -g cap` and `pmset -g custom` on this exact `MacBookPro16,4` / macOS 26.7.3 system (note: unsupported keys such as `autopoweroff` or `gpuswitch` are intentionally omitted).

| Key | Current AC | Current Battery | **Recommended (`balanced`) AC** | **Recommended (`balanced`) Battery** | **`no-idle-sleep` Mode (Pre-VoodooI2C-Fix)** | Rationale |
|---|---|---|---|---|---|---|
| `hibernatemode` | `3` | `3` | **`0`** | **`0`** | **`0`** | Pure S3 RAM-only sleep. Eliminates conflict with OpenCore `HibernateMode=None` and untested NullMoth S4 hibernation; stops 1 GB `/var/vm/sleepimage` writes. |
| `standby` | `1` | `1` | **`0`** | **`0`** | **`0`** | Blocks automatic S3 → S4 deep-standby transition after 3 h / 24 h. |
| `powernap` | `1` | `0` | **`0`** | **`0`** | **`0`** | Eliminates unattended maintenance DarkWakes (`dasd`, `apfs`, `photoanalysisd`). |
| `tcpkeepalive` | `1` | `1` | **`0`** | **`0`** | **`0`** | Stops periodic DarkWake network keep-alives that wake `WTLWireless` (`MT7925`) & `NVRM`. *(Expected `pmset` warning about Find My Mac is normal.)* |
| `womp` | `1` | `0` | **`0`** | **`0`** | **`0`** | Clears `MAGICWAKE` on `en1` (`WTLWirelessNative`) and PCI PME_En on `en0` (`RTL8111`). |
| `proximitywake` | `1` | `0` | **`0`** | **`0`** | **`0`** | Disables Bluetooth proximity DarkWakes (`WTLWirelessBt` / `bluetoothd` crash hazard). |
| `ttyskeepawake` | `1` | `1` | **`0`** | **`0`** | **`0`** | Per NullMoth `SLEEP-WAKE.md`, prevents open SSH/TTY sessions from turning Sleep into a DarkWake hang. |
| `networkoversleep` | `0` | `0` | **`0`** | **`0`** | **`0`** | Keeps network sleep-proxy disabled. |
| `displaysleep` | `10` | `2` | **`10`** | **`5`** | AC `10` / Bat `5` | Safe DPMS panel power-off via `NVRMFB::setHeadPower`; saves battery without triggering S3. |
| `sleep` | `0` | **`1`** | **`0`** | **`15`** | **AC `0` / Bat `0`** | AC stays `0` (display sleep only, no surprise mid-workload GPU S3). Battery `1` → `15` stops 60 s S3 thrashing (`no-idle-sleep` sets Battery `0` until `VoodooI2C 2.9.1` is patched). |
| `disksleep` | `10` | `10` | **`10`** | **`10`** | **`10`** | Matches macOS default and avoids `pmset` validation warning when `sleep > 0`; harmless on NVMe + `NVMeFix`. |
| `halfdim` | `1` | `1` | **`1`** | **`1`** | **`1`** | Preserves smooth pre-sleep dimming through 12-bit brightness v3 handler. |
| `lessbright` | — | `1` | — | **`1`** | Bat `1` | Preserves slight battery dim without changing user target. |
| `Scheduled wakes` | 2 pending (`AutoWake.plist`) | — | **`pmset schedule cancelall`** | — | **`pmset schedule cancelall`** | Clears queued `calaccessd` / `osanalytics` RTC wake timers. |

### Staged Scripts (Ready to Review — NOT Executed)

- Apply script: [`${POLISH_DIR:-$HOME/1401-legion-polish}/sleep/apply-sleep-policy.sh`](sleep/apply-sleep-policy.sh)
  - Preview without root or changes: `bash ${POLISH_DIR:-$HOME/1401-legion-polish}/sleep/apply-sleep-policy.sh --dry-run`
  - Ultra-safe mode until `VoodooI2C 2.9.1` is patched (Battery `sleep 0` too): `sudo bash ${POLISH_DIR:-$HOME/1401-legion-polish}/sleep/apply-sleep-policy.sh --mode no-idle-sleep`
  - Standard hardened mode (AC `sleep 0`, Battery `sleep 15`): `sudo bash ${POLISH_DIR:-$HOME/1401-legion-polish}/sleep/apply-sleep-policy.sh --mode balanced`
  - Automatically snapshots `pmset -g custom`, `pmset -g sched`, and `/Library/Preferences/com.apple.PowerManagement*.plist` with SHA-256 checksums into `backups/<timestamp>/` (linked via `backups/latest`) before modifying anything, and verifies all anti-sleep-death invariants immediately after applying.
- Instant rollback script: [`${POLISH_DIR:-$HOME/1401-legion-polish}/sleep/rollback-sleep-policy.sh`](sleep/rollback-sleep-policy.sh)
  - Preview: `bash ${POLISH_DIR:-$HOME/1401-legion-polish}/sleep/rollback-sleep-policy.sh --dry-run`
  - Restore latest backup immediately via `pmset`: `sudo bash ${POLISH_DIR:-$HOME/1401-legion-polish}/sleep/rollback-sleep-policy.sh`
  - Fallback if no backup exists yet: `sudo bash ${POLISH_DIR:-$HOME/1401-legion-polish}/sleep/rollback-sleep-policy.sh --factory-snapshot` (restores exact `2026-12-29` pre-audit settings).

---

## 5. Safe Staged Test Protocol (Zero-Surprise Verification)

> **Prerequisite**: Before Stage 2–4, save all open work and note whether `VoodooI2C 2.9.1` has been patched yet (while unpatched, there is a documented residual wake-panic risk on S3 exit).

### Pre-Flight Checklist (Read-Only)
1. Apply hardened policy (`apply-sleep-policy.sh`) and verify:
   ```bash
   pmset -g custom
   pmset -g sched
   pmset -g assertions
   ioreg -r -c NVRM -d 1 | grep -E 'nvrm-pm|nvrm-bar1'
   sysctl debug.nvaccel_vm_sticky debug.nvrm_pm_waited debug.nvaccel_vm_parked debug.nvaccel_vm_unparked
   ```
   **Must confirm**: `hibernatemode 0`, `standby 0`, `powernap 0`, `tcpkeepalive 0`, `womp 0`, `proximitywake 0`, `ttyskeepawake 0` on BOTH AC and Battery; `nvrm-pm = running`; `debug.nvaccel_vm_sticky = 1`; `pmset -g sched` empty; no `0x100=MAGICWAKE` assertion on `en1`.
2. After next reboot with staged `nvrmtgp=1 nvrmgps=1 nvrmnvpcf=1`, first verify clean boot stability (`sysctl debug.nvrm_tgp_state debug.nvrm_tgp_ac debug.nvrm_tgp_last_status`) before entering Stage 1.

### Stage 1 — Display Sleep (DPMS) Only (Zero S3 Risk)
- Trigger display sleep only: `pmset displaysleepnow` (wait 60 s, press a key / move trackpad).
- **Pass criteria**: Screen goes completely black (backlight off), wakes smoothly in < 2 s at the exact prior 12-bit brightness level, 240 Hz HiDPI intact, no black windows, `nvrm-pm = running`.

### Stage 2 — Short Controlled S3 Sleep (3 Minutes, AC, Light VRAM < 1 GB)
- Close heavy 3D/AI apps and close SSH sessions; verify `debug.nvrmfb_vram_mapped_bytes` < 1 GiB.
- Trigger Apple Menu → Sleep (or close lid for 3 minutes). Confirm fans/LED enter S3 pulse (no instant wake within 10 s).
- Wake via power button or lid open.
- **Verify immediately**:
  ```bash
  pmset -g log | grep -iE 'Sleep |Wake |DarkWake|Failure|Kernel Client Acks' | tail -n 30
  ioreg -r -c NVRM -d 1 | grep nvrm-pm
  sysctl debug.nvrm_pm_waited debug.nvaccel_vm_parked debug.nvaccel_vm_unparked debug.nvrm_tgp_state debug.nvrm_tgp_last_status
  ls -lt /Library/Logs/DiagnosticReports/ | head -n 10
  ```
- **Pass criteria**:
  1. `Wake from Normal Sleep [CDNVA]` with `Dark Wake Count: 0`, zero `Failure` lines, zero new `.panic` files.
  2. `NVRM SetState(0)` < 20,000 ms (safe headroom below 30,000 ms) and `SetState(1)` < 5,000 ms.
  3. `nvrm-pm = running`; desktop renders smoothly at 240 Hz with prior 12-bit brightness; touchpad (`ELAN06FA`) moves smoothly; speakers (`VoodooHDA_BL`) play audio cleanly; Wi-Fi (`WTLWireless`) reconnects within ~10–15 s; if `nvrmtgp=1` active, `debug.nvrm_tgp_state = 1` within 5 s of wake.

### Stage 3 — Medium S3 Sleep (30 Minutes, AC + Battery)
- Repeat Stage 2 for 30 minutes on AC, then 15 minutes on Battery.
- **Pass criteria**: Zero DarkWakes during the entire sleep window, zero battery drain anomaly (< 2%/hr), instant desktop recovery, zero panics.

### Stage 4 — Long / Overnight S3 Soak (4+ Hours, ONLY AFTER `VoodooI2C 2.9.1` Fix)
- Verify 4+ hours sleep (previously where Standby S4 at 3 h and unattended DarkWakes triggered the `02:41 → 08:16` wake panic).
- **Pass criteria**: `Dark Wake Count: 0`, `Hibernation exit count: 0`, clean single wake on lid open/power button.

### Abort & Rollback Triggers
- If `NVRM SetState(0)` exceeds `22,000 ms` on light load, or `nvrm-pm` reports `lost`, or wake hangs after enabling `nvrmgps=1 nvrmnvpcf=1`:
  1. Roll back `pmset` instantly via `sudo bash ${POLISH_DIR:-$HOME/1401-legion-polish}/sleep/rollback-sleep-policy.sh` (or keep `--mode no-idle-sleep` so no idle S3 happens).
  2. If hang started only after staging `nvrmgps=1 nvrmnvpcf=1`, remove `nvrmgps=1 nvrmnvpcf=1` from `OCBOOT/EFI/OC/config.plist` while preserving `nvrmtgp=1` and re-test Stage 2.
  3. Never add `nvrtd3=1` or `-nvrmnopm` (`-nvrmnopm` disables NVRM sleep support and guarantees wake black-screen).
