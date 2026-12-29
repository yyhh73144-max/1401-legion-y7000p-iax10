# Lenovo Legion Y7000P 2025 (IAX10) — Bluetooth Root-Cause Analysis & Minimal Staged Fix

- **Host**: Lenovo Legion Y7000P 2025 (IAX10), Intel Core Ultra 7 255HX, SMBIOS `MacBookPro16,4` (`board-id = Mac-A61BADE1FDAD7B05`)
- **OS**: macOS 26.7.3 Tahoe (`25G342`, Darwin 25.6.0, `x86_64`)
- **Bluetooth Controller**: Foxconn / MediaTek MT7925 USB Bluetooth (`0489:E111`, `1161:57617`, `Wireless_Device@14e00000`, USB port `HS14`)
- **Target Binary Audited**: `/usr/sbin/bluetoothd` (`x86_64`, UUID `17104431-FB09-31F1-9DFF-A4EE18356314`) & `/usr/sbin/BlueTool`
- **Audit Scope**: Strictly read-only inspection of `/Volumes/OCBOOT`, `/Library/Logs/DiagnosticReports/`, live `ioreg`, unified logs, `nvram`, and all 5 loaded BT kext binaries. All deliverables staged exclusively inside `${POLISH_DIR:-$HOME/1401-legion-polish}/bluetooth/`.

---

## 1. Executive Summary

Bluetooth on this machine suffered **997 `bluetoothd` crash-loop failures** (rate-limited to **76 saved `.ips` crash reports** in `/Library/Logs/DiagnosticReports/`) over a single day (`2026-12-29 01:49..13:25`), leaving Bluetooth completely unusable until a full cold power cycle.

Static disassembly of `/usr/sbin/bluetoothd` (`25G342`) and all 5 loaded Bluetooth kexts (`WTLWirelessBt`, `BlueToolFixup`, `LegionBtFix`, `BtLeDlFix`, `BtRpaFix`), correlated against all 76 `.ips` reports and 55,127 unified log error lines, proves a **four-layer causal chain** — **NOT** a byte-level kext collision:

1. **UART Transport Misconfiguration & 997-Crash Multiplier (`MacBookPro16,4` `board-id`)**:
   - `bluetoothd` `FindTransportType()` (`0x10014cc3e`) maps `Mac-A61BADE1FDAD7B05` (`MacBookPro16,4`) to **`3` (`UART` / `H4BC`)** and caches it globally in `gCachedTransport` (`0x100b1b1d0`) via `dispatch_once` (`GetTransport()` at `0x10014c7ef`).
   - `BlueToolFixup` 2.7.2 disables automatic board-id patching on Darwin ≥ 23 unless `-btlfxboardid` is passed. Consequently, **all 44 callers of `GetTransport()` inside `bluetoothd`** believe this machine has an internal Broadcom UART Bluetooth chip on `/dev/cu.BLTH`.
   - Even on a healthy cold boot (`15:31:12`), `system_profiler SPBluetoothDataType` misreports `Transport: UART`, and `bluetoothd` fires failing `IOBluetoothHCIUserClient` UART ACPI `HIDShim` traps (`SetBTRBOff`, `SetBTLPOff`, `SetBTRS`, `SetBTPU`, all `0xE00002C7`). Whenever USB `0489:E111` misses a boot/wake window or fails once, `bluetoothd` falls back to `H4BC` UART, hangs 15 s opening non-existent `/dev/cu.BLTH`, and aborts with `EXC_GUARD` at `bluetoothd+0x1595f6` (`Transport layer initialization failed`) every 16 seconds.
2. **NVRAM Failure Latch (`bluetoothExternalDongleFailed = 0x01`)**:
   - At `08:52:07`, after an S3 sleep/wake wedged the MT7925 chip, `bluetoothd` (PID `1510`) opened `0489:E111`, discarded 9,263+ stale ACL packets, timed out EP0 control transfers (`0xe00002d6`, `OI_DHCI_READ_LOCAL_VER_INFO_OPCODE` `STATUS 621`), crashed at `bluetoothd+0x159793` (`HCI initialization failed`), and **latched `bluetoothExternalDongleFailed = 0x01` in NVRAM** (`0x100159444 -> 0x10014bfc6 -> 0x1001d14e4`).
   - At `0x1001d1bfe`, `bluetoothd` unconditionally skips `Found_USB_Dongle()` whenever `bluetoothExternalDongleFailed == 0x01` (disassembly of `0x1001d1a65..0x1001d1aa3` proves `bluetoothHostControllerSwitchBehavior=always` does **not** bypass this latch), locking `bluetoothd` into a **3.5-hour nonstop crash loop (`08:52..12:21`, ~800 crashes, 59 `.ips` files)**.
3. **MT7925 S3 Sleep Wedge & Broken USB Port Classification**:
   - Disassembly of `WTLWirelessBt` 0.15.5 (`pmHandler` at `0x3550`) proves it ONLY invokes `funcOff()` on `kIOMessageSystemWillRestart` (`0xe0000310`) and `kIOMessageSystemWillPowerOff` (`0xe0000250`) — **never** on `kIOMessageSystemWillSleep` (`0xe0000280`). Likewise `WTLWireless::setPowerState` (`0x58c0`) is an empty `return 0` stub.
   - Across S3 sleep, `XHCI@14000000` suffers power loss (`hardwareExceptionThreadCallGated: 0x00000100`), leaving MT7925 wedged across S3 wake AND across **two subsequent warm reboots** (`12:29`, `12:41`, failing USB enumeration `8× 0xe00002bc -> persistent enumeration failures`) until a full cold power-off before `13:25`.
   - Meanwhile `SSDT-USB-Reset.aml` + `USBToolBox` 1.2.0 + `UTBDefault.kext` strip ACPI from `XHCI@140000` (`"ACPI removed by USBToolBox" = Yes`), rendering `config.plist` `ACPI->Patch[7]` (`SSDT-22 HS14 _UPC`) **100% dead** and leaving HS14 (`0489:E111`) typed as **`USBPortType = 0` (External Type-A)** instead of **`255` (Internal)**.
4. **Configuration & Kext Safety Gap (`BtRpaFix.kext`)**:
   - The 5 BT kexts have **zero byte-offset collisions**, and `BtRpaFix` 0.2.0's code cave (`0x100aa2ee0..0x100aa2ffb`) and data table (`0x100b52e70..0x100b52ff4`) sit cleanly in unused `__TEXT`/`__DATA` tail padding (past `__DATA,__common` end `0x100b52e30`).
   - However, `Kernel->Add[38]` (`BtRpaFix.kext`) is **missing `MinKernel`/`MaxKernel`** (unlike `LegionBtFix` and `BtLeDlFix`, which are pinned to `25.0.0..25.99.99`) and carries a stale comment (`BtRpaFix 0.1.0`), posing an acute crash/memory-corruption hazard on any future macOS 27+ upgrade.
   - Additionally, `BtLeDlFix`'s `len26` patch (`0x100216585`) is semantically subsumed by `BtRpaFix`'s `phy_wait_bypass` (`0x100216694`) in the same function (`ReadRemoteUsedFeaturesCB`), and `BtLeDlFix`'s Extended Advertising Sets cause non-fatal `STATUS 712` (`0x0C Command Disallowed`) rejections on legacy advertising commands (`LE_Read_Advertising_Channel_Tx_Power`, periodic `LE_Set_Random_Address`).

### Minimal Staged Fix Summary

| Target | Change | Purpose |
|---|---|---|
| `NVRAM -> Add -> 7C436110-... -> boot-args` | Append `bt-transport-override=0` (preserving all existing tokens verbatim) | Native Apple `bluetoothd` boot-arg (`0x10014c8a7`) forcing `GetTransport()` (`gCachedTransport`) from `3` (`UART`) → `0` (`USB`) across all 44 call sites, eliminating `H4BC` `/dev/cu.BLTH` fallback, `HIDShim` UART ACPI traps (`0xE00002C7`), and `Transport: UART` misreporting — with **zero** additional userspace binary patching |
| `Kernel -> Add[38]` (`BtRpaFix.kext`) | Set `MinKernel = "25.0.0"`, `MaxKernel = "25.99.99"`, update `Comment` to `BtRpaFix 0.2.0: ...` | Prevents Tahoe-specific `__TEXT`/`__DATA` cave injection from corrupting `bluetoothd` on macOS 27+ upgrades |
| Cross-domain (owned by sibling tasks) | `usb-mapper`: `UTBMap.kext` with HS14 `UsbConnector = 255` (Internal); `sleep-hardener`: disable broken S3 idle sleep until `VoodooI2C` panic + upstream `WTLWirelessBt::pmHandler` `0xe0000280` `funcOff()` are fixed | Fixes root physical-layer S3 wedge and USB internal classification |

---

## 2. Forensic Evidence

### 2.1 Crash Report Inventory (`/Library/Logs/DiagnosticReports/`)

All **76** Bluetooth crash reports from `2026-12-29` were readable without root and parsed into **3 exact signatures**:

| Signature | `.ips` Count | Actual Log Crashes (`CBCrash`) | Exception & Exact PC | Root Mechanism |
|---|---:|---:|---|---|
| **Sig 1** (`ExcUserFault_bluetoothd-*.ips`, `01:49:28` + `08:52:24..13:24:11`) | **74** | **997** | `EXC_GUARD` (`GUARD_TYPE_USER` / `0x12`, `os_fault_with_payload`) @ **`bluetoothd+0x1595f6`** | `Transport layer initialization failed`: `H4BC` UART transport tried to open non-existent `/dev/cu.BLTH` for 15 s and faulted |
| **Sig 2** (`ExcUserFault_bluetoothd-2026-12-29-085207.ips`, PID `1510`) | **1** | **1** | `EXC_GUARD` (`GUARD_TYPE_USER` / `0x12`) @ **`bluetoothd+0x159793`** | `HCI initialization failed`: post-S3-wake wedged MT7925 (`0489:E111`) flooded 9,263+ stale ACL packets, timed out EP0 (`0xe00002d6`), returned `STATUS 621` on `Read_Local_Version_Info`, latched `bluetoothExternalDongleFailed=0x01` |
| **Sig 3** (`bluetoothd-2026-12-29-014927.ips`, PID `158`) | **1** | **1** | `EXC_BAD_ACCESS / SIGSEGV` (`KERN_INVALID_ADDRESS` at `0x20`) @ **`bluetoothd+0xedf59`** | S3 wake teardown race: `BTDeviceRemoved` cleared `0x20(%rbx)` while main thread dereferenced it during `_os_log_fault_impl` |

**Hourly `CBCrash` transport-init failure tally (`log show` `2026-12-29 00:00..15:30`, 55,127 total BT error lines)**:
- `01:00` → 1 crash (`01:49:28`, PID `6308` raced ahead of `WTLWirelessBt` re-enumeration at `01:49:16.178`, recovered on PID `6357` at `01:49:30.117`)
- `08:00` → 30 crashes (started `08:52:24` immediately after `08:52:07` Sig 2 latched `bluetoothExternalDongleFailed=0x01`)
- `09:00` → 221 crashes (continuous 16 s loop under NVRAM latch)
- `10:00` → 223 crashes (continuous 16 s loop under NVRAM latch)
- `11:00` → 223 crashes (continuous 16 s loop under NVRAM latch)
- `12:00` → 215 crashes (NVRAM cleared on warm reboot at `12:29` and `12:41`, but MT7925 stayed wedged on USB: `8× 0xe00002bc -> persistent enumeration failures`)
- `13:00` → 84 crashes (ended only after a **full cold power-off** before `13:25:19.639`, when `Local Device Address xx xx xx xx xx xx` came back up)
- **Total**: **997** `Transport layer initialization failed` crashes + 1 `HCI initialization failed` + 1 `SIGSEGV`.

### 2.2 Live Hardware, `ioreg`, `system_profiler`, and Current Boot State (`15:31:12` Cold Boot)

- **`ioreg` USB Device (`Wireless_Device@14e00000`)**:
  - `idVendor = 0x0489` (`1161`), `idProduct = 0xE111` (`57617`), `bDeviceClass = 0xEF` (`239`), `locationID = 0x14e00000`
  - Port `HS14@14e00000`: **`USBPortType = 0`** (External Type-A — WRONG; must be `255` Internal), parent `XHCI@14000000` shows `"ACPI removed by USBToolBox" = Yes` (`UTBDefault.kext` active)
  - `WTLWirelessBt` (0.15.5) attached on Interface 0: `MtkBtState = "ready"`, firmware `BT_RAM_CODE_MT7925_1_1_hdr.bin` (`20260813113236`), upload elapsed `1246 ms`
- **`system_profiler SPBluetoothDataType` (current cold boot)**:
  - `Address: XX:XX:XX:XX:XX:XX`, `State: On`, `Chipset: THIRD_PARTY_DONGLE`, `Firmware Version: v9736 c4881`, `Vendor ID: 0x004C`, **`Transport: UART`** (wrong — actually USB `0489:E111`!)
- **Current Boot Log Anomalies (`15:31:12..15:59:10`, PID `159`)**:
  - `15:31:12.352 BlueTool: Skip Bluetooth automatic firmware update` (`BlueToolFixup` active)
  - `IOBluetoothHCIUserClient` UART ACPI `HIDShim` traps fail (`SetBTRBOff`, `SetBTLPOff`, `SetBTRS`, `SetBTPU`, all `0xE00002C7`) due to `GetTransport() == 3` (`UART`)
  - `15:31:12.499 Read LE Advertising TX power failed STATUS 712` (`LE_Read_Advertising_Channel_Tx_Power` `0x2007` rejected by MT7925 with `0x0C Command Disallowed` because Extended Advertising Sets are enabled by `BtLeDlFix`)
  - `15:49:00.271` & `15:59:10` (every ~17m48s): `Failed to rotate or change the Address with status STATUS 712` (`LE_Set_Random_Address` `0x2005`, cmd `0xa5` at `0x10021a695`) followed by `Advertising NC stop failed: BT_ERROR_ALREADY_NOT_DISCOVERABLE` (non-fatal side effect of `BtLeDlFix` Extended Advertising Sets)

### 2.3 Key Disassembly Proofs (`/usr/sbin/bluetoothd` `25G342`)

1. **`GetTransport()` (`0x10014c7ef`) & `FindTransportType()` (`0x10014cc3e`)**:
   - `FindTransportType()` reads `IODeviceTree:/` `board-id`, searches the 14-entry USB table (`0x100a73960..0x100a73b00`, entry #0 = `Mac-F60DEB81FF30ACF6`), then searches the 27-entry UART table (`0x100a73b20..0x100a73e60`), matching `Mac-A61BADE1FDAD7B05` at `0x100a73e20` → returns **`3` (`UART`)**.
   - `dispatch_once` initializer `0x10014c80c` then reads `kern.bootargs` via `sysctlbyname` (`0x10014c87b`), tokenizes for **`bt-transport-override`** (`0x10014c8a7`), validates `val < 12` (`0x10014c8f3`), logs `"transport override from boot-arg: %llu"` (`0x10014c95c`), and stores the value directly into `gCachedTransport` (`0x100b1b1d0`, at `0x10014c969`).
   - **44 call sites** across `bluetoothd` call `GetTransport()` (`0x10014c7ef`) to read `gCachedTransport`. Without `bt-transport-override=0`, `gCachedTransport` remains `3` (`UART`) for the entire daemon lifetime even after `SelectTransport()` (`0x1001d1662`) switches `gActiveTransport` (`0x100b1cc38`) to `0` (`USB`)!
2. **NVRAM Latch & `gUseInternalController` (`0x100b1aed0`)**:
   - On HCI init failure with a third-party USB dongle (`0x1001593d9..0x100159444`), `bluetoothd` logs `"ERROR -- Third Party USB Bluetooth dongle failed initialization. Switching to internal Bluetooth module"` and calls `SetExternalDongleFailed(1)` (`0x10014bfc6 -> 0x1001d14e4`), writing `bluetoothExternalDongleFailed = <01>` to `IODeviceTree:/options`.
   - On subsequent restarts, `SelectTransport()` (`0x1001d1bfe`) checks `bluetoothExternalDongleFailed == 0x01` and **skips `Found_USB_Dongle()` (`0x1000e996f`)**.
   - Critically, `gUseInternalController` (`0x100b1aed0`, located in `__DATA,__data`) has static initial value **`0x01` (`TRUE`)** and is only cleared to `0` (`FALSE`) at `0x1000e9e23` inside `Found_USB_Dongle()`. When `Found_USB_Dongle()` is skipped, `bm3_usb::GetProductAndVendorID` (`0x1000ee6dd`) looks exclusively for `USB Product Name == "Bluetooth USB Host Controller"` (`0x1000ee5b5`) rather than external BT dongles (`0x1000ee759`).
   - **Implication**: `config.plist`'s existing `NVRAM -> Delete` (`bluetoothExternalDongleFailed`, `bluetoothInternalControllerInfo`) + `NVRAM -> Add` (`00` / 14×`00`) is **essential** to ensure any runtime latch is wiped on reboot, AND avoiding S3 wake wedges is essential to prevent the latch from triggering mid-session.
3. **`WTLWirelessBt` 0.15.5 Sleep Handler Gap**:
   - `WTLWirelessBt::pmHandler` (`0x3550`) checks `messageType == 0xe0000310` (`kIOMessageSystemWillRestart`) and `0xe0000250` (`kIOMessageSystemWillPowerOff`) to call `funcOff()`, then returns `0`. It contains **no branch for `0xe0000280` (`kIOMessageSystemWillSleep`)**.
   - `WTLWireless::setPowerState` (`0x58c0`) in the parent Wi-Fi kext is `xorl %eax, %eax; retq` (no-op).

---

## 3. Complete 5-Kext Conflict & Patch-Site Matrix (`bluetoothd` `25G342`)

All 5 loaded BT kexts were disassembled and every patch site was verified in the live `bluetoothd` Mach-O image (`Kernel->Add[34..38]`):

| Load Order | Kext & Version | Bundle ID | `config.plist` Kernel Pin | Verified Live Patch Sites (`bluetoothd` / `BlueTool`) | Byte Conflict? | Semantic Interaction / Risk | Verdict |
|---|---|---|---|---|---|---|---|
| `Add[34]` | `WTLWirelessBt.kext` `0.15.5` | `org.watchthelight.WTLWireless.Bt` | `Min=21.0.0`, `Max=""` | Kernel USB driver on `0489:E111` ifc 0; uploads `BT_RAM_CODE_MT7925_1_1_hdr.bin` (`1246 ms`). (`bluetoothd` only ships `MT7922` loader at `0x1000ead4c`.) | None | Missing `kIOMessageSystemWillSleep` (`0xe0000280`) in `pmHandler` (`0x3550`) → MT7925 wedges on S3 sleep | **KEEP** (required FW loader; document upstream S3 fix) |
| `Add[35]` | `BlueToolFixup.kext` `2.7.2` | `as.acidanthera.BlueToolFixup` | `Min=""`, `Max=""` | `BlueTool`: `kSkipUpdateFilePathOriginal` → `boot.efi`. `bluetoothd`: `0x1000e9d18` (`0x0a5c` VID bypass), `0x10033b7a7` / `0x1003795f1` / `0x10037980d` (`0x07cf` chipset bypass), `0x1001e3bb7` (8× NOP `0x176f` check). Board-id patch off on Darwin ≥ 23. | None | None. (`-btlfxallowanyaddr` and `-btlfxnvramcheck` patterns have 0 hits on Tahoe.) | **KEEP** (required; do **not** enable `-btlfxboardid`) |
| `Add[36]` | `LegionBtFix.kext` `0.3.0` | `org.watchthelight.LegionBtFix` | `Min=25.0.0`, `Max=25.99.99` | `0x1006cfb16`: `0f b6 c8` → `b1 01 90` (forces `usePublicAddress=1`, `Own_Address_Type=0x00` for LE connect). `0x100458140`: `74 25` → `eb 25` (bypasses BT clock link lookup failure). | None | Cleanly orthogonal to `BtRpaFix` (`LegionBtFix` forces *local initiator* public addr; `BtRpaFix` maps *remote peer* RPAs in FAL) | **KEEP** |
| `Add[37]` | `BtLeDlFix.kext` `1.4.0` | `com.itlmt7925.btledlfix` | `Min=25.0.0`, `Max=25.99.99` | `0x100216585` (`len26` in `ReadRemoteUsedFeaturesCB`: skip EDL wait); `0x1004101a4` (`enableBTSpecAdvertisingSets=1`); `0x100511249` (5× NOP legacy adv-addr helper); `0x1001fa6a7` (6× NOP so `0x1001f75bb` resends adv-set random addr). `kLenOriginal` (macOS 15) has 0 hits. | None | **Overlap**: `0x100216585` is semantically subsumed by `BtRpaFix` `0x100216694` (`0x10f` bytes later in same function; harmlessly idempotent). **Side effect**: Extended Advertising causes non-fatal `STATUS 712` on legacy `0x2007` TX-power read and 17m48s `0x2005` addr rotation (optional toggle: `-btledlfxnoadv`). | **KEEP** (needed for BLE Extended Advertising / Continuity) |
| `Add[38]` | `BtRpaFix.kext` `0.2.0` | `org.local.BtRpaFix` | **`Min=""`, `Max=""` (UNSAFE!)**; stale comment `"BtRpaFix 0.1.0"` | Injects 284B `gCaveBlob` at `0x100aa2ee0..0x100aa2ffb` (`__TEXT` tail slack), uses 388B RPA table at `0x100b52e70..0x100b52ff4` (`__DATA` tail slack, safely past `__DATA,__common` end `0x100b52e30`). Hooks `0x1002234d2` (save RPA), `0x10023567c` (add FAL), `0x10023599c` (rem FAL), `0x100235c80` (clr FAL), and `0x100216694` (`phy_wait_bypass`: `74` → `eb`). | None | **HIGH upgrade risk**: Unpinned hardcoded Mach-O cave/data offsets will crash or corrupt `bluetoothd` on macOS 27+ unless pinned to `25.0.0..25.99.99`. Safe on Tahoe `25G342`. | **KEEP + PIN** `25.0.0..25.99.99` |

---

## 4. Design Decision: `bt-transport-override=0` vs `-btlfxboardid`

| Criterion | `bt-transport-override=0` (**Chosen**) | `-btlfxboardid` (`BlueToolFixup`, Rejected) |
|---|---|---|
| Mechanism | Native Apple `bluetoothd` boot-arg (`0x10014c8a7`) setting `gCachedTransport = 0` (`USB`) | `BlueToolFixup` patches `Mac-F60DEB81FF30ACF6` → `Mac-A61BADE1FDAD7B05` in `bluetoothd` (`0x100a73960`) AND 4 sites in `/usr/sbin/BlueTool` (`0x360f0`, `0x4b124`, `0x902d0`, `0xa811c`) |
| Fixes all 44 `GetTransport()` callers, `Transport: UART → USB`, and `HIDShim` ACPI traps | **Yes** | **Yes** |
| Extra binary patching of system daemons | **None** | Patches 4 Broadcom PID-table entries (`0x828f`/`0x828d`) in `/usr/sbin/BlueTool` unnecessarily (`BlueTool` already skips updates via `BlueToolFixup`) |
| Self-verifying log signature | Logs `"transport override from boot-arg: 0"` | Silent binary substitution |
| Resilience across Tahoe point updates | Parses `kern.bootargs` directly; zero pattern fragility | Depends on `Mac-F60DEB81FF30ACF6` staying in Apple's board-id table |

### Explicit Non-Changes (Out of Scope / Verified Already Optimal)
- **`Kernel -> Quirks -> ExtendBTFeatureFlags = False`**: Keep `False` (legacy pre-Monterey `IOBluetoothFamily` Broadcom quirk; irrelevant on Tahoe `bluetoothd` + MT7925).
- **`NVRAM -> Delete` & `NVRAM -> Add` (`bluetoothExternalDongleFailed = 00`, `bluetoothInternalControllerInfo = 00*14`)**: Already correctly present in `/Volumes/OCBOOT/EFI/OC/config.plist` so every reboot clears any runtime `0x01` latch.
- **`ACPI -> Patch[7]` (`SSDT-22 HS14 _UPC`) & `UTBDefault.kext`**: Owned by `usb-mapper` (`${POLISH_DIR:-$HOME/1401-legion-polish}/usb/`). **Coordination note**: `SSDT-USB-Reset.aml` + `USBToolBox` 1.2.0 strip ACPI from `XHCI@140000`, making Patch #7 dead; `usb-mapper`'s newly staged `UTBMap.kext` (`#48`) already configures `HS14` (`0x0E` / `0x14e00000`, `0489:E111`) with **`UsbConnector = 255` (Internal)**, resolving external-port mis-typing and bogus `com.apple.usb.externaldevice.*` PM assertions.
- **Sleep / `pmset` / `VoodooI2C`**: Owned by `sleep-hardener` (`${POLISH_DIR:-$HOME/1401-legion-polish}/sleep/`). Avoid S3 sleep until both `VoodooI2C 2.9.1` wake spinlock panic and upstream `WTLWirelessBt::pmHandler` (`0xe0000280` `kIOMessageSystemWillSleep` → `funcOff()`) are resolved.
- **Unrelated subsystems**: Zero modifications to `WTLWireless` / `WTLWirelessNative` (Wi-Fi), `VoodooHDA_BL` / `NMXAudio`, `NVRMFB` / `nvrm*` boot-args (`nvrmtgp=1 nvrmgps=1 nvrmnvpcf=1` preserved verbatim), `LegionECMode`, or `AuxKC` / `/Library/Extensions`.

---

## 5. Exact Proposed Changes & Staged Files

All deliverables live strictly inside `${POLISH_DIR:-$HOME/1401-legion-polish}/bluetooth/`:

1. `REPORT.md` — this root-cause, conflict-audit, and operations report.
2. `patch-oc-bt-config.py` — idempotent, UTF-8, `plutil -lint` + semantic-invariant verified patcher supporting `--mode apply|revert` and `--dry-run` (refuses writes inside `/Volumes/OCBOOT` without `--allow-ocboot`).
3. `apply-bt-fix.sh` — safe Bash 3.2 installer (`--dry-run` by default; `--apply` creates a SHA-256 verified timestamped backup before applying).
4. `rollback-bt-fix.sh` — safe Bash 3.2 rollback script (`--dry-run` by default; restores SHA-256 verified backup or performs an exact semantic revert preserving unrelated post-fix edits).
5. `dry-run-oc-config.diff` — exact 4-line unified diff verified against live `/Volumes/OCBOOT/EFI/OC/config.plist`.

### Preview of the Exact `config.plist` Diff (4 Lines Changed Out of 3,673)
- `Kernel -> Add[38]` (`BtRpaFix.kext`):
  - `Comment`: `"BtRpaFix 0.1.0"` → `"BtRpaFix 0.2.0: MT7925 BLE RPA Filter Accept List and PHY wait bypass (Tahoe)"`
  - `MinKernel`: `""` → `"25.0.0"`
  - `MaxKernel`: `""` → `"25.99.99"`
- `NVRAM -> Add -> 7C436110-AB2A-4BBB-A880-FE41995C9F82 -> boot-args`:
  - Appends ` bt-transport-override=0` to the end of the existing `boot-args` string without altering any other token.

---

## 6. Deployment, Rollback & Emergency Recovery

### 6.1 Apply (Dry-Run First, Then Explicit Apply)
```bash
# 1. Preview exact diff (read-only)
${POLISH_DIR:-$HOME/1401-legion-polish}/bluetooth/apply-bt-fix.sh --dry-run

# 2. Apply with SHA-256 verified backup
${POLISH_DIR:-$HOME/1401-legion-polish}/bluetooth/apply-bt-fix.sh --apply

# 3. Full COLD SHUTDOWN (Apple Menu -> Shut Down, wait 10s, power on)
#    Do NOT use warm Restart if MT7925 is currently wedged on USB.
```

### 6.2 Rollback Plan
```bash
# Option A (Preferred): Restore exact SHA-256 verified backup created by apply-bt-fix.sh
${POLISH_DIR:-$HOME/1401-legion-polish}/bluetooth/rollback-bt-fix.sh --dry-run --backup <backup-file>
${POLISH_DIR:-$HOME/1401-legion-polish}/bluetooth/rollback-bt-fix.sh --apply   --backup <backup-file>

# Option B: Semantic revert (safe even after other config.plist edits such as UTBMap/NMXAudio)
${POLISH_DIR:-$HOME/1401-legion-polish}/bluetooth/rollback-bt-fix.sh --dry-run
${POLISH_DIR:-$HOME/1401-legion-polish}/bluetooth/rollback-bt-fix.sh --apply
```
If boot ever fails from OpenCore (extremely unlikely since `bt-transport-override=0` is a userspace `bluetoothd` boot-arg and `BtRpaFix` stays enabled on Darwin 25.6.0), OpenCore boot picker or recovery shell can copy the backup plist back to `/Volumes/OCBOOT/EFI/OC/config.plist`.

### 6.3 Live Emergency Recovery (If MT7925 Ever Wedges Before Upstream `WTLWirelessBt` S3 Fix)
- If `nvram bluetoothExternalDongleFailed` shows `%01` while USB `0489:E111` is still healthy (`ioreg -rn WTLWirelessBt` shows `MtkBtState = "ready"`):
  `sudo nvram bluetoothExternalDongleFailed=%00 && sudo killall -9 bluetoothd`
- If `0489:E111` vanished or fails USB enumeration (`0xe00002bc`): a **full cold shutdown** (power off completely for 10 seconds, then power on) is required to reset the MT7925 silicon; warm reboots do **not** cut USB standby rail power to HS14.

---

## 7. Post-Reboot Verification Checklist

After applying the staged patch and performing a cold reboot, run these read-only checks:

1. **Boot-arg & NVRAM clean**:
   - `sysctl -n kern.bootargs | grep -o 'bt-transport-override=0'` → prints `bt-transport-override=0`
   - `nvram bluetoothExternalDongleFailed` → `%00`
2. **Native USB Transport Active (No UART Fallback / No `HIDShim` Traps)**:
   - `system_profiler SPBluetoothDataType` → confirms **`Transport: USB`** (changed from `UART`), `State: On`, `Address: XX:XX:XX:XX:XX:XX`, `Firmware Version: v9736 c4881`
   - `/usr/bin/log show --last 5m --predicate 'process == "bluetoothd"' | grep -E 'transport override|HIDShim|Transport layer initialization failed|HCI initialization failed'`
     - Expect `"transport override from boot-arg: 0"` (if logged at info/debug) and **0** `HIDShim` `0xE00002C7` errors and **0** `CBCrash` faults.
3. **Zero New Crash Reports**:
   - `ls -lt /Library/Logs/DiagnosticReports/*bluetoothd* | head -n 5` → no new `.ips` files after boot timestamp.
4. **All 5 BT Kexts Loaded & `BtRpaFix` Pinned**:
   - `kmutil showloaded --list-only | grep -E 'WTLWirelessBt|BlueToolFixup|LegionBtFix|BtLeDlFix|BtRpaFix'` → all 5 loaded cleanly.
   - `ioreg -rn WTLWirelessBt | grep MtkBtState` → `"MtkBtState" = "ready"`.
5. **Functional BLE & Classic Pairing Test**:
   - Pair and reconnect a BLE peripheral (verifying `LegionBtFix` public initiator + `BtRpaFix` RPA FAL reconnect + `BtLeDlFix` data-length/extended advertising) and an A2DP/HFP audio device (no regression to `VoodooHDA_BL`/`NMXAudio` or Wi-Fi `WTLWireless`).
   - *(Optional diagnostic)*: Only if periodic `STATUS 712` (`Failed to rotate or change the Address`) causes trouble with a specific BLE device, test adding `-btledlfxnoadv` to `boot-args` (disables `BtLeDlFix` Extended Advertising Sets; trades off Continuity/AirDrop extended advertising).
