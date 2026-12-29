#!/usr/bin/env python3
"""Read-only dry-run verification script for Lenovo Legion Y7000P 2025 (IAX10) UTBMap.kext.

Validates:
1. plutil -lint and bundle layout (codeless injector matching USBToolBox.kext 1.2.0).
2. Strict macOS <= 15 ports/controller limit, unique 4-byte LE port/usb-port-number,
   port-count >= max(port), valid UsbConnector values.
3. All live internal USB devices on XHCI are mapped as UsbConnector = 255.
4. Live read-only IOKit IOServiceGetMatchingServices check against the running macOS 26 kernel:
   - Exact 1:1 match on PC02.XHCI (8086:7f6e) and PC00.TXHC (8086:7ec0)
   - Zero match on PC00.TDM0 (8086:7ec2, USB4 NHI) and wrong SMBIOS model
5. Read-only inspection + dry-run diff preview against /Volumes/OCBOOT/EFI/OC/config.plist.
"""

from __future__ import annotations

import ctypes
import os
import plistlib
import struct
import subprocess
import sys

KEXT_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "UTBMap.kext")
PLIST_PATH = os.path.join(KEXT_PATH, "Contents", "Info.plist")
OCBOOT_CONFIG = "/Volumes/OCBOOT/EFI/OC/config.plist"
OCBOOT_UTB_PLIST = "/Volumes/OCBOOT/EFI/OC/Kexts/USBToolBox.kext/Contents/Info.plist"

EXPECTED_MODEL = "MacBookPro16,4"
EXPECTED_INTERNAL_PORTS = {
    2: ("17ef:f006", "ZEPHYR Idea5003 (Lenovo internal MCU)"),
    4: ("048d:c195", "ITE Device(8258) (internal RGB/KBD HID)"),
    11: ("04f2:b828", "Chicony Integrated Camera"),
    14: ("0489:e111", "MediaTek MT7925 Bluetooth"),
}
EXPECTED_CONTROLLER_TARGETS = {
    "MacBookPro16,4-TXHC": "IOService:/AppleACPIPlatformExpert/PC00/AppleACPIPCI/TXHC@D/TXHC@0d000000",
    "MacBookPro16,4-XHCI": "IOService:/AppleACPIPlatformExpert/PC02/AppleACPIPCI/XHCI@14/XHCI@14000000",
}
VALID_CONNECTORS = {0, 3, 8, 9, 10, 255}


class Verifier:
    def __init__(self) -> None:
        self.failures: list[str] = []
        self.warnings: list[str] = []

    def ok(self, msg: str) -> None:
        print(f"[PASS] {msg}")

    def warn(self, msg: str) -> None:
        self.warnings.append(msg)
        print(f"[WARN] {msg}")

    def fail(self, msg: str) -> None:
        self.failures.append(msg)
        print(f"[FAIL] {msg}")

    def check(self, cond: bool, ok_msg: str, fail_msg: str) -> None:
        if cond:
            self.ok(ok_msg)
        else:
            self.fail(fail_msg)


def _iokit_match_personality(personality: dict, override_model: str | None = None) -> list[str]:
    """Run read-only IOServiceGetMatchingServices with the personality's matching keys."""
    iokit = ctypes.cdll.LoadLibrary("/System/Library/Frameworks/IOKit.framework/IOKit")
    cf = ctypes.cdll.LoadLibrary("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")

    cf.CFStringCreateWithCString.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_uint32]
    cf.CFStringCreateWithCString.restype = ctypes.c_void_p
    cf.CFDictionarySetValue.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p]
    iokit.IOServiceMatching.argtypes = [ctypes.c_char_p]
    iokit.IOServiceMatching.restype = ctypes.c_void_p
    iokit.IOServiceGetMatchingServices.argtypes = [ctypes.c_uint32, ctypes.c_void_p, ctypes.POINTER(ctypes.c_uint32)]
    iokit.IOServiceGetMatchingServices.restype = ctypes.c_int
    iokit.IOIteratorNext.argtypes = [ctypes.c_uint32]
    iokit.IOIteratorNext.restype = ctypes.c_uint32
    iokit.IOObjectRelease.argtypes = [ctypes.c_uint32]
    iokit.IORegistryEntryGetPath.argtypes = [ctypes.c_uint32, ctypes.c_char_p, ctypes.c_char_p]
    iokit.IORegistryEntryGetPath.restype = ctypes.c_int

    def cfstr(text: str) -> ctypes.c_void_p:
        return cf.CFStringCreateWithCString(None, text.encode("utf-8"), 0x08000100)

    def build_dict(spec: dict, model_override: str | None = None) -> ctypes.c_void_p:
        d = iokit.IOServiceMatching(spec["IOProviderClass"].encode("utf-8"))
        for key in ("IONameMatch", "IOPCIPrimaryMatch", "IOPCIClassMatch", "IOPathMatch"):
            if key in spec:
                cf.CFDictionarySetValue(d, cfstr(key), cfstr(str(spec[key])))
        model_val = model_override if model_override is not None else spec.get("model")
        if model_val is not None:
            cf.CFDictionarySetValue(d, cfstr("model"), cfstr(str(model_val)))
        if "IOParentMatch" in spec:
            parent_d = build_dict(spec["IOParentMatch"])
            cf.CFDictionarySetValue(d, cfstr("IOParentMatch"), parent_d)
        return d

    match_dict = build_dict(personality, model_override=override_model)
    iterator = ctypes.c_uint32(0)
    kr = iokit.IOServiceGetMatchingServices(0, match_dict, ctypes.byref(iterator))
    if kr != 0:
        raise RuntimeError(f"IOServiceGetMatchingServices failed with kr={kr}")

    paths: list[str] = []
    try:
        while True:
            svc = iokit.IOIteratorNext(iterator.value)
            if not svc:
                break
            try:
                buf = ctypes.create_string_buffer(512)
                iokit.IORegistryEntryGetPath(svc, b"IOService", buf)
                paths.append(buf.value.decode("utf-8"))
            finally:
                iokit.IOObjectRelease(svc)
    finally:
        iokit.IOObjectRelease(iterator.value)
    return paths


def main() -> int:
    v = Verifier()
    print("=== 1. Plist Syntax & Bundle Integrity ===")
    v.check(os.path.isfile(PLIST_PATH), f"Found {PLIST_PATH}", f"Missing {PLIST_PATH}")
    if not os.path.isfile(PLIST_PATH):
        return 1

    # Codeless injector must not ship an executable binary.
    macos_dir = os.path.join(KEXT_PATH, "Contents", "MacOS")
    v.check(not os.path.exists(macos_dir), "Codeless kext verified (no Contents/MacOS binary)", f"Unexpected binary dir: {macos_dir}")

    lint = subprocess.run(["plutil", "-lint", PLIST_PATH], capture_output=True, text=True)
    v.check(lint.returncode == 0, f"plutil -lint passed: {lint.stdout.strip()}", f"plutil -lint failed: {lint.stdout} {lint.stderr}")

    with open(PLIST_PATH, "rb") as f:
        plist = plistlib.load(f)

    v.check(plist.get("CFBundleIdentifier") == "com.dhinakg.USBToolBox.injector",
            "CFBundleIdentifier matches USBToolBox injector contract",
            f"Unexpected CFBundleIdentifier: {plist.get('CFBundleIdentifier')}")
    v.check(plist.get("OSBundleRequired") == "Root",
            "OSBundleRequired = Root",
            f"Unexpected OSBundleRequired: {plist.get('OSBundleRequired')}")
    v.check("com.dhinakg.USBToolBox.kext" in plist.get("OSBundleLibraries", {}),
            f"OSBundleLibraries declares com.dhinakg.USBToolBox.kext ({plist['OSBundleLibraries']['com.dhinakg.USBToolBox.kext']})",
            "OSBundleLibraries missing com.dhinakg.USBToolBox.kext")

    if os.path.isfile(OCBOOT_UTB_PLIST):
        with open(OCBOOT_UTB_PLIST, "rb") as f:
            utb_info = plistlib.load(f)
        v.ok(f"OCBOOT USBToolBox.kext present: version={utb_info.get('CFBundleVersion')} compat={utb_info.get('OSBundleCompatibleVersion')}")
    else:
        v.warn(f"OCBOOT USBToolBox.kext not mounted at {OCBOOT_UTB_PLIST}")

    live_model = subprocess.check_output(["sysctl", "-n", "hw.model"], text=True).strip()
    v.check(live_model == EXPECTED_MODEL, f"Live SMBIOS hw.model = {live_model}", f"SMBIOS mismatch: {live_model} != {EXPECTED_MODEL}")

    print("\n=== 2. Controller & Port Map Schema Validation ===")
    personalities = plist.get("IOKitPersonalities", {})
    v.check(set(personalities.keys()) == set(EXPECTED_CONTROLLER_TARGETS.keys()),
            f"Exact 2 XHCI personalities defined: {sorted(personalities.keys())}",
            f"Unexpected personalities: {sorted(personalities.keys())}")

    xhci_port_map: dict[int, tuple[str, int]] = {}
    for pname, pers in sorted(personalities.items()):
        v.check(pers.get("CFBundleIdentifier") == "com.dhinakg.USBToolBox.kext",
                f"{pname}: CFBundleIdentifier = com.dhinakg.USBToolBox.kext",
                f"{pname}: wrong CFBundleIdentifier {pers.get('CFBundleIdentifier')}")
        v.check(pers.get("IOClass") == "USBToolBox" and pers.get("IOMatchCategory") == "USBToolBox",
                f"{pname}: IOClass/IOMatchCategory = USBToolBox",
                f"{pname}: bad IOClass/IOMatchCategory")
        v.check(pers.get("IOProviderClass") == "AppleUSBXHCIPCI",
                f"{pname}: IOProviderClass = AppleUSBXHCIPCI (synchronous pre-createPorts probe)",
                f"{pname}: unexpected IOProviderClass {pers.get('IOProviderClass')}")
        v.check(pers.get("model") == EXPECTED_MODEL,
                f"{pname}: model = {EXPECTED_MODEL}",
                f"{pname}: bad model {pers.get('model')}")

        merge = pers.get("IOProviderMergeProperties", {})
        pc_raw = merge.get("port-count")
        ports = merge.get("ports", {})
        v.check(isinstance(pc_raw, bytes) and len(pc_raw) == 4,
                f"{pname}: port-count is 4-byte LE data ({struct.unpack('<I', pc_raw)[0] if isinstance(pc_raw, bytes) and len(pc_raw)==4 else 'invalid'})",
                f"{pname}: invalid port-count {pc_raw!r}")
        port_count_val = struct.unpack("<I", pc_raw)[0] if isinstance(pc_raw, bytes) and len(pc_raw) == 4 else 0

        v.check(1 <= len(ports) <= 15,
                f"{pname}: mapped port count = {len(ports)}/15 (within macOS 15-port limit)",
                f"{pname}: port count {len(ports)} violates 1..15 limit")

        seen_nums: set[int] = set()
        max_num = 0
        for port_name, pdict in sorted(ports.items()):
            p_raw = pdict.get("port")
            u_raw = pdict.get("usb-port-number")
            conn = pdict.get("UsbConnector")
            if not (isinstance(p_raw, bytes) and len(p_raw) == 4 and p_raw == u_raw):
                v.fail(f"{pname}.{port_name}: port and usb-port-number must both be identical 4-byte LE data")
                continue
            pnum = struct.unpack("<I", p_raw)[0]
            max_num = max(max_num, pnum)
            if pnum in seen_nums:
                v.fail(f"{pname}.{port_name}: duplicate port number {pnum}")
            seen_nums.add(pnum)
            if not isinstance(conn, int) or conn not in VALID_CONNECTORS:
                v.fail(f"{pname}.{port_name}: invalid UsbConnector {conn!r}")
            if pname == "MacBookPro16,4-XHCI":
                xhci_port_map[pnum] = (port_name, conn)

        v.check(port_count_val >= max_num and port_count_val == max_num,
                f"{pname}: port-count ({port_count_val}) == max mapped port ({max_num})",
                f"{pname}: port-count ({port_count_val}) != max mapped port ({max_num})")

    print("\n=== 3. Internal Device Verification (UsbConnector = 255) ===")
    for pnum, (vidpid, desc) in sorted(EXPECTED_INTERNAL_PORTS.items()):
        entry = xhci_port_map.get(pnum)
        v.check(entry is not None and entry[1] == 255,
                f"Port 0x{pnum:02x} ({entry[0] if entry else '?'}) {vidpid} {desc} -> UsbConnector = 255",
                f"Port 0x{pnum:02x} {vidpid} {desc} missing or not UsbConnector=255 (got {entry})")

    # Cross-check live ioreg connected devices on XHCI
    raw_usb = subprocess.check_output(["ioreg", "-a", "-r", "-c", "AppleUSBHostController", "-l"])
    ctrls = plistlib.loads(raw_usb)
    for ctrl in ctrls:
        if ctrl.get("IORegistryEntryName") != "XHCI":
            continue
        for ch in ctrl.get("IORegistryEntryChildren", []):
            pbytes = ch.get("port", b"")
            if len(pbytes) != 4:
                continue
            pnum = struct.unpack("<I", pbytes)[0]
            for dev in ch.get("IORegistryEntryChildren", []):
                if dev.get("IOObjectClass") == "IOUSBHostDevice":
                    vid = dev.get("idVendor", 0)
                    pid = dev.get("idProduct", 0)
                    prod = dev.get("kUSBProductString", "?")
                    mapped = xhci_port_map.get(pnum)
                    v.check(mapped is not None,
                            f"Live device {vid:04x}:{pid:04x} ({prod}) on XHCI port 0x{pnum:02x} covered by {mapped[0]} (UsbConnector={mapped[1]})",
                            f"Live device {vid:04x}:{pid:04x} ({prod}) on XHCI port 0x{pnum:02x} is NOT covered by UTBMap!")

    print("\n=== 4. Live Read-Only IOKit Personality Matching Verification ===")
    for pname, pers in sorted(personalities.items()):
        matches = _iokit_match_personality(pers)
        expected = [EXPECTED_CONTROLLER_TARGETS[pname]]
        v.check(matches == expected,
                f"{pname} matched exactly 1 live controller: {matches[0]}",
                f"{pname} match mismatch: got {matches}, expected {expected}")
        # Negative test: wrong SMBIOS model must match 0 services
        wrong_matches = _iokit_match_personality(pers, override_model="MacPro7,1")
        v.check(len(wrong_matches) == 0,
                f"{pname} negative test (model=MacPro7,1) matched 0 controllers",
                f"{pname} leaked match on wrong model: {wrong_matches}")

    # Verify TDM0 is never matched by either personality
    all_matched = []
    for pers in personalities.values():
        all_matched.extend(_iokit_match_personality(pers))
    v.check(all("TDM0" not in p for p in all_matched),
            "PC00.TDM0 (8086:7ec2 USB4 NHI) matched 0 personalities (fixes UTBDefault bug)",
            f"TDM0 unexpectedly matched: {all_matched}")

    print("\n=== 5. Read-Only OCBOOT config.plist Compatibility & Dry-Run Diff ===")
    if os.path.isfile(OCBOOT_CONFIG):
        with open(OCBOOT_CONFIG, "rb") as f:
            oc = plistlib.load(f)
        k_add = oc.get("Kernel", {}).get("Add", [])
        utb_idx = next((i for i, k in enumerate(k_add) if k.get("BundlePath") == "USBToolBox.kext" and k.get("Enabled")), None)
        def_idx = next((i for i, k in enumerate(k_add) if k.get("BundlePath") == "UTBDefault.kext" and k.get("Enabled")), None)
        v.check(utb_idx is not None, f"OCBOOT config.plist has USBToolBox.kext enabled at Kernel.Add[{utb_idx}]", "USBToolBox.kext not enabled in OCBOOT config.plist")
        v.check(def_idx is not None and utb_idx is not None and utb_idx < def_idx,
                f"OCBOOT config.plist has UTBDefault.kext at Kernel.Add[{def_idx}] after USBToolBox.kext[{utb_idx}]",
                f"Unexpected USBToolBox/UTBDefault ordering: utb={utb_idx}, default={def_idx}")
        xpl = oc.get("Kernel", {}).get("Quirks", {}).get("XhciPortLimit")
        v.check(xpl is False, "OCBOOT Kernel.Quirks.XhciPortLimit = False", f"XhciPortLimit is {xpl} (must be False on macOS 26)")

        acpi_on = {a.get("Path") for a in oc.get("ACPI", {}).get("Add", []) if a.get("Enabled")}
        v.check("SSDT-USBX.aml" in acpi_on, "OCBOOT SSDT-USBX.aml enabled (3000mA power properties)", "SSDT-USBX.aml missing")
        v.check("SSDT-USB-Reset.aml" in acpi_on, "OCBOOT SSDT-USB-Reset.aml enabled", "SSDT-USB-Reset.aml missing")

        print("\n--- Dry-Run Kernel -> Add Change Preview (NO files modified) ---")
        print(f"  - DISABLE / REMOVE: Kernel.Add[{def_idx}] BundlePath='UTBDefault.kext'")
        print(f"  + ADD / ENABLE:     Kernel.Add[{def_idx}] BundlePath='UTBMap.kext', ExecutablePath='', PlistPath='Contents/Info.plist', Enabled=True")
        print("  = KEEP UNCHANGED:   USBToolBox.kext (1.2.0), SSDT-USBX.aml, SSDT-USB-Reset.aml, LegionITEKbdFix.kext, XhciPortLimit=False")
    else:
        v.warn(f"OCBOOT config.plist not accessible at {OCBOOT_CONFIG}")

    print("\n=== Summary ===")
    print(f"Failures: {len(v.failures)}, Warnings: {len(v.warnings)}")
    if v.failures:
        for fmsg in v.failures:
            print(f"  ERROR: {fmsg}")
        return 1
    print("ALL DRY-RUN CHECKS PASSED.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
