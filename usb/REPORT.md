# Lenovo Legion Y7000P 2025 (IAX10) — Dedicated macOS 26.7.3 USB Port Map Report

- **Target Hardware**: Lenovo Legion Y7000P 2025 (`IAX10`), Intel Core Ultra 7 255HX (Arrow Lake-HX), Intel 800-Series PCH
- **Target OS / SMBIOS**: macOS 26.7.3 Tahoe (`25G342`, Darwin 25.6.0), `MacBookPro16,4`
- **USB Stack**: `USBToolBox.kext` `1.2.0` (`REL-Jun 13 2025-15:09:49`) + dedicated `UTBMap.kext` (replacing `UTBDefault.kext`)
- **Deliverables**:
  - `UTBMap.kext` (`UTBMap.kext/Contents/Info.plist`, `plutil -lint` clean, codeless injector)
  - `verify_usb_map.py` (read-only dry-run verification & live IOKit matcher check)
  - `REPORT.md` (this document)

---

## 1. Root-Cause Audit of Current `UTBDefault.kext` Configuration

Live inspection of `ioreg`, `/Volumes/OCBOOT/EFI/OC/config.plist`, `USBToolBox.kext` `1.2.0`, and OEM firmware ACPI tables exposed **three active defects** in the temporary `UTBDefault.kext` setup:

1. **All 4 PCH USB 3.2 SuperSpeed ports (`SS02`–`SS05`) are completely dropped by macOS's 15-port limit.**
   - `PC02.XHCI` (`8086:7f6e`) exposes 26 hardware ports (`HS01`–`HS14` = `0x01`–`0x0E`, `USR1`–`USR2` = `0x0F`–`0x10`, `SS01`–`SS10` = `0x11`–`0x1A`).
   - Under `UTBDefault.kext` (which strips ACPI ports and injects no map) with `XhciPortLimit = False`, macOS enumerates ports `0x01`–`0x0F` (`HS01`–`HS14` + `USR1`), consuming all 15 slots with USB 2.0 ports.
   - Live `ioreg` confirms `XHCI@14000000` is degraded to `UsbHostControllerProtocolRevision = 2.0` with **zero** `AppleUSB30XHCIPort` nodes. Every USB-A port and the PCH 10Gbps USB-C port currently fall back to USB 2.0 (480 Mbps).
2. **All 4 internal USB devices are misclassified as external removable ports (`USBPortType = 0`).**
   - Live `IOPMrootDomain` `DriverPMAssertionsDetailed` shows bogus `com.apple.usb.externaldevice.*` assertions held by:
     - `14200000` (`HS02`, `17ef:f006` `ZEPHYR / Idea5003` — internal Lenovo Legion MCU)
     - `14400000` (`HS04`, `048d:c195` `ITE Device(8258)` — internal keyboard/RGB HID controller)
     - `14b00000` (`HS11`, `04f2:b828` `Chicony Integrated Camera`)
     - `14e00000` (`HS14`, `0489:e111` `MediaTek MT7925 Bluetooth`)
   - Setting `UsbConnector = 255` (Internal) on these 4 ports causes macOS 26.7.3 `AppleUSBHostPort::getPortTypeFromDictionary` to return `2` (`Internal`), eliminating external-device sleep/eject misclassification and improving Bluetooth & S3/sleep hygiene.
3. **`UTBDefault.kext` wrongly matches the USB4 Host Router `PC00.TDM0` (`8086:7ec2`, PCI class `0x0c0340`).**
   - `UTBDefault.kext` uses `IOPCIClassMatch = 0x0c030000&0xffff0000`, which matches `0x0c0340` (`TDM0`) in addition to `0x0c0330` (`XHCI`, `TXHC`).
   - Live `ioreg` shows a dangling `USBToolBox` service attached to `TDM0@D,2` with `ACPI removed by USBToolBox = True` waiting indefinitely for an `AppleUSBHostController` that `TDM0` never spawns.

---

## 2. Primary Evidence Sources

All port assignments were cross-verified across **four independent sources** (all inspected strictly read-only):

1. **Live macOS 26.7.3 `ioreg`** (`IOService`, `IOACPIPlane`, `IOUSB`): exact PCI topology (`PC00/TXHC@D`, `PC00/TDM0@D,2`, `PC02/XHCI@14`), enumerated ports, and 5 live USB devices.
2. **OEM Motherboard ACPI Tables** extracted read-only from this machine's UEFI firmware backup (`/Volumes/OCBOOT/BackupSbb.bin` LZMA sections) + `/Volumes/OCBOOT/EFI/OC/ACPI/DSDT.aml`:
   - `SSDT_08_INTEL_xh_arls0.aml` (`5,296 bytes`) — verified byte-for-byte identical to the live OEM `SSDT-22` referenced by `config.plist` patches #6–#9 (`HS02` @ `0x82e`, `HS05` @ `0x8ee`, `HS11` @ `0xa70`, `HS14` @ `0xb32`, each `count = 1`).
   - `SSDT_02_INTEL_TcssSsdt.aml` (`39,615 bytes`) — defines `\_SB.PC00.TXHC.RHUB` (`HS01=0x01`, `SS01=0x02`, `SS02=0x03`, `SS03=0x04`, `SS04=0x05`) and `usb4-host-interface` on `SS01`.
   - `SSDT_10_Intel__UsbCTabl.aml` (`4,988 bytes`) & live `IOACPIPlane:/_SB/UBTC@1` — confirms exactly 2 physical USB-C UCSI connectors (`CR01@2`, `CR02@3`).
   - `DSDT.aml` — confirms `PC02.XHCI.RHUB` port addressing: `USRA(n) = PU2C + n`, `SSPA(n) = PU2C + 2 + n`.
3. **Windows 11 `SYSTEM` Registry Hive** (`/Volumes/Win11Pro X64/Windows/System32/config/SYSTEM`, read-only):
   - Recorded `LocationPaths` (`ACPI(_SB_)#ACPI(PC02)#ACPI(XHCI)#ACPI(RHUB)#ACPI(...)`), `Port_#XXXX.Hub_#0001`, `Capabilities` (`Removable` bit), and raw ACPI `_PLD` buffers across months of real peripheral history — including **SanDisk 3.2Gen1 (`0781:5591`) on `Port_#0021` (`ACPI(SS05)`)**, which mathematically proves `PU2C = 14`, `USR1 = 15`, `USR2 = 16`, `SS01 = 17` (`0x11`) .. `SS05 = 21` (`0x15`) (`14 + 2 + 5 = 21`), AND proves byte-for-byte identical `_PLD` between `HS07` and `SS05`.
4. **Binary Disassembly of macOS 26.7.3 (`25G342`) `BootKernelExtensions.kc` & `USBToolBox.kext` `1.2.0`**:
   - Proves exact Tahoe property contract and synchronous `AppleUSBXHCIPCI` probe path (detailed in Section 5).

---

## 3. Controller Breakdown

| Controller | PCI VID:DID / Class | PCI BDF | ACPI Path | Hardware Ports | Mapped Ports (Limit 15) | `port-count` | Notes |
|---|---|---|---|---:|---:|---:|---|
| **`PC02.XHCI`** (`MacBookPro16,4-XHCI`) | `8086:7f6e` / `0x0c0330` | `80:14.0` | `\_SB.PC02.XHCI` | 26 (`0x01`–`0x1A`) | **13 / 15** (9 HS + 4 SS) | `21` (`0x15`) | Arrow Lake-HX PCH XHCI; 2 spare slots |
| **`PC00.TXHC`** (`MacBookPro16,4-TXHC`) | `8086:7ec0` / `0x0c0330` | `00:0D.0` | `\_SB.PC00.TXHC` | 3 (`0x01`–`0x03`) | **1 / 15** (1 SS) | `2` (`0x02`) | CPU Integrated TCSS / Thunderbolt 4 XHCI |
| `PC00.TDM0` *(excluded)* | `8086:7ec2` / `0x0c0340` | `00:0D.2` | `\_SB.PC00.TDM0` | N/A | **0 (not matched)** | N/A | USB4 Host Router (NHI); no longer hijacked |

---

## 4. Complete Port-by-Port Hardware Table & Honesty Audit

Physical chassis inventory of Lenovo Legion Y7000P 2025 (IAX10): **5 external USB connectors** (1× Thunderbolt 4 / USB4 Type-C, 1× USB-C 10Gbps DP+PD, 3× USB-A 5/10Gbps) + **4 internal USB 2.0 devices** (`Idea5003`, `ITE 8258`, `Integrated Camera`, `MT7925 Bluetooth`).

### 4.1 Controller 1: `PC00.TXHC` (`8086:7ec0`, `locationID = 0x0d000000`)

| Port | `_ADR` (Dec / Hex) | OEM ACPI `_UPC` / `_PLD` | Live macOS `ioreg` | Windows `SYSTEM` Hive | Action | `UsbConnector` | Verification Status |
|---|---|---|---|---|---|---:|---|
| `HS01` | `1` / `0x01` | `TcssSsdt`: `TUPC(0,0,0)` / `TPLD(0,0)` | Empty (`status=0`) | Never used | **Drop** | — | **Confirmed unused** (Intel TCSS silicon virtual USB2 stub; TB4 USB2 routes via `PC02.XHCI.HS01`) |
| **`SS01`** | **`2` / `0x02`** | `xh_arls0`: `TUPC(1,0x09,0)` / **`TPLD(1,0x01)`** (`TcssSsdt`: `usb4-host-interface`) | Empty (`AppleUSB30XHCIPort@0d200000`) | `ROOT_HUB30` present; no USB3 device logged | **Map** | **`9`** (Type-C + Sw) | **ACPI-confirmed; needs physical USB-C 3.x plug-in test** (exact `TPLD(1,1)` pair with `XHCI.HS01`) |
| `SS02` | `3` / `0x03` | `xh_arls0`: `GUPC(0,0xFF)` / `GPLD(0,0)` | Empty (`AppleUSB30XHCIPort@0d300000`) | Never used | **Drop** | — | **Confirmed unused** (only 1 TB4 port exists on Y7000P 2025 IAX10) |

### 4.2 Controller 2: `PC02.XHCI` (`8086:7f6e`, `locationID = 0x14000000`)

| Port | `_ADR` (Dec / Hex) | OEM `xh_arls0` `_UPC` / `_PLD` | Live macOS `ioreg` | Windows `SYSTEM` Hive | Physical Role / Companion | Action | `UsbConnector` | Verification Status |
|---|---|---|---|---|---|---|---:|---|
| **`HS01`** | **`1` / `0x01`** | `TUPC(1,0x09,0)` / **`TPLD(1,0x01)`** (Oval 8×3mm, GrpPos=1) | Empty | Not logged | External **Thunderbolt 4 Type-C** (USB 2.0 half; paired with `TXHC.SS01`) | **Map** | **`9`** | **ACPI-confirmed; needs physical USB-C 2.0 plug-in test** |
| **`HS02`** | **`2` / `0x02`** | `GUPC(0,0xFF)` / `GPLD(0,0)` (Internal) | **`17ef:f006` `ZEPHYR / Idea5003`** (12M) | `Port_#0002`, `cap=0x90` (non-removable), `_PLD UserVis=0` | **Internal Lenovo Legion MCU (`Idea5003`)** *(see Note A)* | **Map** | **`255`** | **Confirmed (Live + Win + ACPI)** |
| `HS03` | `3` / `0x03` | `GUPC(0,0xFF)` / `GPLD(0,0)` | Empty | Never used | Unrouted | **Drop** | — | **Confirmed unused** |
| **`HS04`** | **`4` / `0x04`** | `GUPC(0,0xFF)` / `GPLD(0,0)` (Internal) | **`048d:c195` `ITE Device(8258)`** (12M) | `Port_#0004`, `cap=0x80` (non-removable), `_PLD UserVis=0` | **Internal ITE 8258 Keyboard/RGB HID** | **Map** | **`255`** | **Confirmed (Live + Win + ACPI)** |
| `HS05` | `5` / `0x05` | `GUPC(0,0xFF)` / `GPLD(0,0)` | Empty (`connectCount=0`) | Never used | Unrouted on IAX10 *(see Note B)* | **Drop** | — | **Confirmed unused on this unit** |
| **`HS06`** | **`6` / `0x06`** | `GUPC(1,0x09)` / **`TPLD(1,0x06)`** (Oval 8×3mm, GrpPos=6) | Empty | Multiple phones & VGN `3554:fb51` (`cap=0x94`, `_PLD Oval 8×3mm`) | External **USB-C 10Gbps PD+DP** (USB 2.0 half; paired with `XHCI.SS02`) | **Map** | **`9`** | **Confirmed (Win + ACPI); needs post-reboot macOS plug-in test** |
| **`HS07`** | **`7` / `0x07`** | `GUPC(1,0x00)` / **`GPLD(1,0x07)`** (GrpPos=7) | Empty | X23 Pro, Xbox pad, Xiaomi 15, Pad 6 Pro (`_PLD` identical to `SS05`) | External **USB-A #1** (USB 2.0 half; paired with `XHCI.SS05`) | **Map** | **`3`** | **Confirmed (Win + ACPI); needs post-reboot macOS plug-in test** |
| **`HS08`** | **`8` / `0x08`** | `GUPC(1,0x00)` / **`GPLD(1,0x08)`** (GrpPos=8) | **`3554:fb50` `VGN DragonFly F1 SE`** (12M) | VGN mouse, OnePlus Ace 5 Pro, Xiaomi 17 Pro (`GrpPos=8`) | External **USB-A #2** (USB 2.0 half; paired with `XHCI.SS04`) | **Map** | **`3`** | **Confirmed (Live + Win + ACPI)** |
| `HS09` | `9` / `0x09` | `GUPC(0,0xFF)` / `GPLD(0,0)` | Empty | Never used | Unrouted | **Drop** | — | **Confirmed unused** |
| **`HS10`** | **`10` / `0x0A`** | `GUPC(1,0x00)` / **`GPLD(1,0x0A)`** (GrpPos=10) | Empty | VGN mouse, Xiaomi 15, Redmi K70, Mi 11 Pro (`GrpPos=10`) | External **USB-A #3** (USB 2.0 half; paired with `XHCI.SS03`) | **Map** | **`3`** | **Confirmed (Win + ACPI); needs post-reboot macOS plug-in test** |
| **`HS11`** | **`11` / `0x0B`** | `GUPC(0,0xFF)` / `GPLD(0,0)` + **`Device(CAM0)`** | **`04f2:b828` `Integrated Camera`** (480M) | `Port_#0011`, `ACPI(HS11)#ACPI(CAM0)`, `cap=0x90`, `UserVis=0` | **Internal Chicony Webcam (`CAM0`)** | **Map** | **`255`** | **Confirmed (Live + Win + ACPI)** |
| `HS12` | `12` / `0x0C` | `GUPC(0,0xFF)` / `GPLD(0,0)` | Empty | Never used | Unrouted | **Drop** | — | **Confirmed unused** |
| `HS13` | `13` / `0x0D` | `GUPC(0,0xFF)` / `GPLD(0,0)` | Empty | Never used | Unrouted | **Drop** | — | **Confirmed unused** |
| **`HS14`** | **`14` / `0x0E`** | `GUPC(0,0xFF)` / `GPLD(0,0)` + BT `_DSM`/`_PRR` | **`0489:e111` `Wireless_Device`** (480M) | `Port_#0014`, `BTHUSB`, `cap=0x90`, `UserVis=0` | **Internal MediaTek MT7925 Bluetooth** | **Map** | **`255`** | **Confirmed (Live + Win + ACPI)** |
| `USR1` | `15` / `0x0F` | *(DSDT `USRA(1)=15`, no `_UPC`/`_PLD`)* | Empty | Never used | Intel USBr virtual port 1 | **Drop** | — | **Confirmed unused (virtual)** |
| `USR2` | `16` / `0x10` | *(DSDT `USRA(2)=16`, no `_UPC`/`_PLD`)* | Cut off (>15) | Never used | Intel USBr virtual port 2 | **Drop** | — | **Confirmed unused (virtual)** |
| `SS01` | `17` / `0x11` | `GUPC(0,0xFF)` / `GPLD(0,0)` | Cut off (>15) | Never used | Unrouted (TB4 SS is on `TXHC.SS01`) | **Drop** | — | **Confirmed unused** |
| **`SS02`** | **`18` / `0x12`** | `GUPC(1,0x09)` / **`TPLD(1,0x06)`** (Oval 8×3mm, GrpPos=6) | Cut off (>15) | Not logged | External **USB-C 10Gbps PD+DP** (USB 3.2 Gen 2 half; paired with `HS06`) | **Map** | **`9`** | **ACPI-confirmed; needs physical USB-C 3.x plug-in test** |
| **`SS03`** | **`19` / `0x13`** | `GUPC(1,0x00)` / **`GPLD(1,0x0A)`** (GrpPos=10) | Cut off (>15) | Not logged | External **USB-A #3** (USB 3.2 half; paired with `HS10`) | **Map** | **`3`** | **ACPI-confirmed; needs physical USB 3.x plug-in test** |
| **`SS04`** | **`20` / `0x14`** | `GUPC(1,0x00)` / **`GPLD(1,0x08)`** (GrpPos=8) | Cut off (>15) | Not logged | External **USB-A #2** (USB 3.2 half; paired with `HS08`) | **Map** | **`3`** | **ACPI-confirmed; needs physical USB 3.x plug-in test** |
| **`SS05`** | **`21` / `0x15`** | `GUPC(1,0x00)` / **`GPLD(1,0x07)`** (GrpPos=7) | Cut off (>15) | **`0781:5591` SanDisk 3.2Gen1** (`Port_#0021`, `ACPI(SS05)`, `_PLD` == `HS07`) | External **USB-A #1** (USB 3.2 half; paired with `HS07`) | **Map** | **`3`** | **Confirmed (Win USB 3.2 + ACPI); needs post-reboot macOS SuperSpeed test** |
| `SS06`–`SS10` | `22`–`26` / `0x16`–`0x1A` | `GUPC(0,0xFF)` / `GPLD(0,0)` | Cut off (>15) | Never used | Unrouted | **Drop** | — | **Confirmed unused** |

> **Note A (`HS02` vs old `config.plist` patch #9 comment)**: Existing `config.plist` patch #9 was commented `SSDT-22 HS02 _UPC (USB-A port)`. Live `ioreg`, Windows `SYSTEM` hive (`Capabilities=0x90`, non-removable, `_PLD UserVisible=0`), and OEM `xh_arls0.aml` (`GUPC(0,0xFF)`) prove `HS02` is actually the **internal Lenovo Legion MCU (`17ef:f006`, `ZEPHYR / Idea5003`)**, NOT an external USB-A port. It is mapped as `UsbConnector = 255`.
>
> **Note B (`HS05` vs old `config.plist` patch #6)**: Existing `config.plist` patch #6 touched `HS05 _UPC`, likely inherited from another Legion SKU template (e.g., optional IR camera/fingerprint). On this Y7000P 2025 IAX10, `HS05` is `GUPC(0,0xFF)` in `xh_arls0.aml`, has `connectCount=0` in live macOS `ioreg`, and has zero device history in Windows. All 5 external ports and 4 internal devices are already accounted for; `PC02.XHCI` still retains 2 spare slots (`13/15`) if a different SKU ever needs `HS05`.

---

## 5. Technical Verification Against macOS 26.7.3 & `USBToolBox.kext` `1.2.0`

Disassembly of `/Volumes/OCBOOT/EFI/OC/Kexts/USBToolBox.kext/Contents/MacOS/USBToolBox` (`REL-Jun 13 2025-15:09:49`) and `/System/Library/KernelCollections/BootKernelExtensions.kc` (macOS 26.7.3 `25G342`) verified the exact runtime contract:

1. **Synchronous, race-free matching (`IOProviderClass = AppleUSBXHCIPCI`)**:
   - `USBToolBox::probe()` explicitly checks `checkClassHierarchy(provider, "AppleUSBHostController")` (`0x238e`). When matched directly on `AppleUSBXHCIPCI`, `USBToolBox` sets `this->controller = provider`, resolves `this->pciDevice = provider->getParentEntry(gIOServicePlane)`, stamps `"UTB Version"`, runs `removeACPIPorts()`, calls `mergeProperties(nullptr)` **synchronously inside `AppleUSBHostController::registerService()` before `AppleUSBXHCI::createPorts()`**, balances `retain()`/`release()`, and returns `nullptr` (leaving no resident stub).
   - Combining `IOProviderClass = AppleUSBXHCIPCI`, `IONameMatch = XHCI` / `TXHC`, `model = MacBookPro16,4`, and `IOParentMatch = { IOProviderClass = IOPCIDevice, IOPCIPrimaryMatch = 0x7f6e8086 / 0x7ec08086 }` guarantees exact 1:1 controller matching, enforces SMBIOS `MacBookPro16,4`, eliminates the `waitForMatchingService` thread race of `IOPCIDevice` personalities, and **never matches `PC00.TDM0` (`8086:7ec2`)**.
   - Verified live on the running kernel via read-only `IOServiceGetMatchingServices` in `verify_usb_map.py`.
2. **macOS 26.7.3 Tahoe port property schema**:
   - `AppleUSBXHCIPCI::getPortPropertyTable` (`0xffffff8002f607c8`) and `AppleUSBHostPort::getPortNumberFromDictionary` (`0xffffff8002e1185d`) require **`usb-port-number`** as 4-byte little-endian `OSData` (matching Apple's own macOS 26.7.1 `AppleUSBHostPlatformProperties.kext`).
   - `AppleUSBHostPort::getPortTypeFromDictionary` (`0xffffff8002e11988`) checks `usb-port-type` only if `OSData`; otherwise falls through to **`UsbConnector`** (`OSNumber`), mapping `255 -> 2 (Internal)`, `9 -> 5 (Type-C)`, `3 -> 0 (Standard USB-A)`.
   - `UTBMap.kext` supplies **`port`** (4-byte LE `<data>`), **`usb-port-number`** (identical 4-byte LE `<data>`), and **`UsbConnector`** (`<integer>`), matching both Apple's native Tahoe schema and `USBToolBox.kext` `1.2.0` (`fixMapForTahoe()`).

---

## 6. Installation, Post-Reboot Validation, and Rollback Plan

> **Safety reminder**: Never modify `/Volumes/OCBOOT` without backing up `config.plist` and `Kexts/` first, and keep a known-good backup EFI on a USB flash drive. Do not modify `/Library/Extensions` or `AuxKC` (`UTBMap.kext` is a codeless OpenCore injector — zero impact on `NMTrust`, `NVRMFB` 12-bit brightness v3, `VoodooHDA_BL`, or `VoodooI2CHID`/`YogaSMC`).

### 6.1 Pre-Install Dry Run (No System Changes)
```bash
python3 ${POLISH_DIR:-$HOME/1401-legion-polish}/usb/verify_usb_map.py
```

### 6.2 Installation Steps (Manual, User-Approved)
1. Back up current EFI:
   ```bash
   cp /Volumes/OCBOOT/EFI/OC/config.plist "/Volumes/OCBOOT/EFI/OC/config.plist.before-utbmap-$(date +%Y%m%d-%H%M%S)"
   ```
2. Copy `UTBMap.kext` into `/Volumes/OCBOOT/EFI/OC/Kexts/`:
   ```bash
   cp -R ${POLISH_DIR:-$HOME/1401-legion-polish}/usb/UTBMap.kext /Volumes/OCBOOT/EFI/OC/Kexts/UTBMap.kext
   ```
3. In `/Volumes/OCBOOT/EFI/OC/config.plist` -> `Kernel -> Add`:
   - **Keep `USBToolBox.kext` enabled** (must remain BEFORE `UTBMap.kext`).
   - **Disable `UTBDefault.kext`** (`Enabled = false`) — NEVER enable both `UTBDefault.kext` and `UTBMap.kext` simultaneously (they share `CFBundleIdentifier = com.dhinakg.USBToolBox.injector`).
   - **Add `UTBMap.kext`** right after `USBToolBox.kext`:
     - `BundlePath`: `UTBMap.kext`
     - `ExecutablePath`: `""` (empty string)
     - `PlistPath`: `Contents/Info.plist`
     - `Enabled`: `true`
   - **Keep unchanged**: `Kernel -> Quirks -> XhciPortLimit = false`, `SSDT-USBX.aml`, `SSDT-USB-Reset.aml`, `SSDT-FIXSHUTDOWN.aml`, `SSDT-GPRW.aml`, `LegionITEKbdFix.kext`, and ACPI patches `#0`–`#5`. *(Optional follow-up cleanup only after verifying boot: ACPI patches `#6`–`#9` are redundant once `UTBMap.kext` + `SSDT-USB-Reset.aml` are active.)*
4. Lint `/Volumes/OCBOOT/EFI/OC/config.plist` (`plutil -lint`), then reboot.

### 6.3 Post-Reboot Verification & Physical Plug-In Checklist
After rebooting with `UTBMap.kext`:
1. Confirm controller enumeration and port types:
   ```bash
   ioreg -c AppleUSBHostController -l -w 0 | grep -E "AppleUSB(20|30)XHCIPort|UsbHostControllerProtocolRevision|UsbConnector|usb-port-number|locationID|kUSBProductString|USBPortType"
   ```
   - `XHCI@14000000` must report **`UsbHostControllerProtocolRevision = 3.2`** with **13 ports** (`9` × `AppleUSB20XHCIPort` + `4` × `AppleUSB30XHCIPort` on `SS02`–`SS05`).
   - `TXHC@0d000000` must report **1 port** (`SS01` @ `0x02`, `UsbConnector = 9`).
   - `TDM0@D,2` must **NOT** have `USBToolBox` attached or `ACPI removed by USBToolBox = Yes`.
   - `HS02` (`17ef:f006`), `HS04` (`048d:c195`), `HS11` (`04f2:b828`), `HS14` (`0489:e111`) must report `UsbConnector = 255` and `USBPortType = 2` (internal), and **no longer** hold `com.apple.usb.externaldevice.*` assertions in `IOPMrootDomain`.
2. **Physical plug-in tests for ACPI-confirmed unplugged ports**:
   - Plug a USB 3.x (5/10Gbps) drive into each of the **3 USB-A ports** (`HS07/SS05`, `HS08/SS04`, `HS10/SS03`) and confirm `5 Gbps` / `10 Gbps` SuperSpeed link on `SS05`, `SS04`, `SS03`.
   - Plug both a USB 2.0 and a USB 3.x (10Gbps) device (in both orientations) into the **PCH USB-C 10Gbps port** (`HS06/SS02`) and confirm enumeration on `HS06` (2.0) and `SS02` (3.x).
   - Plug both a USB 2.0 and a USB 3.x device (in both orientations) into the **Thunderbolt 4 / USB4 Type-C port** (`XHCI.HS01` / `TXHC.SS01`) and confirm enumeration on `PC02.XHCI HS01` (2.0) and `PC00.TXHC SS01` (3.x).
   - Confirm internal Bluetooth (`HS14`), internal keyboard/RGB (`HS04`), and internal webcam (`HS11`) remain fully operational (without touching webcam hardware).

### 6.4 Instant Rollback Plan
If any USB regression occurs:
1. Restore the timestamped `config.plist.before-utbmap-*` backup (re-enabling `UTBDefault.kext` and disabling `UTBMap.kext`) or remove `/Volumes/OCBOOT/EFI/OC/Kexts/UTBMap.kext`.
2. Emergency boot-arg bypass (without touching EFI files): add `-utbmapoff` in OpenCore NVRAM/boot-args to make `USBToolBox.kext` skip injecting `UTBMap.kext`'s port map for a single boot.
