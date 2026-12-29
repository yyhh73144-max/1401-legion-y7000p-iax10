#!/usr/bin/env python3
"""Coordinated, idempotent OpenCore config.plist patcher for Plan 2 + Plan 3.

Applies all approved OpenCore edits in a single atomic pass without clobbering
sibling entries or touching PlatformInfo/SMBIOS/ACPI/DeviceProperties:
  1. NVRAM -> Add -> 7C436110-... -> boot-args: append bt-transport-override=0
     and nmxaudio=2 (preserving all existing boot-args, no duplicates).
  2. Kernel -> Add[BtRpaFix.kext]: pin MinKernel=25.0.0, MaxKernel=25.99.99,
     Comment 0.2.0.
  3. Kernel -> Add[UTBDefault.kext / UTBMap.kext]: disable UTBDefault.kext,
     enable UTBMap.kext directly after USBToolBox.kext.
  4. Kernel -> Add[VoodooHDA_BL.kext]: set Enabled=False (file kept on disk).
  5. Kernel -> Add[VoodooI2C*]: assert VoodooI2C + 3 PlugIns + VoodooI2CHID +
     LegionI2CArrowLake remain enabled in proper load order.
"""

from __future__ import annotations

import argparse
import copy
import difflib
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

OCBOOT_PREFIX = "/Volumes/OCBOOT"
APPLE_NVRAM_GUID = "7C436110-AB2A-4BBB-A880-FE41995C9F82"

REQUIRED_PRESERVED_BOOT_ARGS = (
    "nvfb=1",
    "nvaccel=1",
    "nvfbhidpi=1",
    "nvrmtgp=1",
    "nvrmgps=1",
    "nvrmnvpcf=1",
)
TARGET_BOOT_ARGS = (
    ("bt-transport-override=", "bt-transport-override=0"),
    ("nmxaudio=", "nmxaudio=2"),
)
REQUIRED_NVRAM_DELETE = ("boot-args", "bluetoothExternalDongleFailed")

BTRPA_BUNDLE = "BtRpaFix.kext"
BTRPA_MIN_KERNEL = "25.0.0"
BTRPA_MAX_KERNEL = "25.99.99"
BTRPA_COMMENT = (
    "BtRpaFix 0.2.0: MT7925 BLE RPA Filter Accept List and PHY wait bypass (Tahoe)"
)

USBTOOLBOX_BUNDLE = "USBToolBox.kext"
UTBDEFAULT_BUNDLE = "UTBDefault.kext"
UTBMAP_BUNDLE = "UTBMap.kext"
UTBMAP_ENTRY = {
    "Arch": "Any",
    "BundlePath": UTBMAP_BUNDLE,
    "Comment": "UTBMap 1.0: Dedicated Legion Y7000P 2025 (IAX10) USB port map (XHCI 13/15 + TXHC 1/15)",
    "Enabled": True,
    "ExecutablePath": "",
    "MaxKernel": "",
    "MinKernel": "",
    "PlistPath": "Contents/Info.plist",
}
UTBDEFAULT_COMMENT = (
    "DISABLED: replaced by dedicated UTBMap.kext (file kept on disk for rollback)"
)

VOODOOHDA_BL_BUNDLE = "VoodooHDA_BL.kext"
VOODOOHDA_BL_COMMENT = (
    "DISABLED: migrated to /Library/Extensions/VoodooHDA.kext (LE) "
    "to fix IOAudioFamily duplicate-class clash blocking NMXAudio & AppleUSBAudio"
)

REQUIRED_ENABLED_I2C_BUNDLES = (
    "VoodooI2C.kext/Contents/PlugIns/VoodooI2CServices.kext",
    "VoodooI2C.kext/Contents/PlugIns/VoodooGPIO.kext",
    "VoodooI2C.kext",
    "VoodooI2C.kext/Contents/PlugIns/VoodooInput.kext",
    "VoodooI2CHID.kext",
    "LegionI2CArrowLake.kext",
)


def is_ocboot_path(path: Path) -> bool:
    try:
        resolved = str(path.resolve())
    except OSError:
        resolved = str(path)
    return resolved == OCBOOT_PREFIX or resolved.startswith(OCBOOT_PREFIX + "/")


def lint_xml_bytes(raw: bytes) -> None:
    with tempfile.NamedTemporaryFile(prefix="oc-unified-lint-", suffix=".plist", delete=False) as tf:
        tf.write(raw)
        tmp_path = tf.name
    try:
        proc = subprocess.run(
            ["/usr/bin/plutil", "-lint", tmp_path],
            capture_output=True,
            text=True,
            encoding="utf-8",
            check=False,
        )
        if proc.returncode != 0:
            raise RuntimeError(f"plutil -lint failed: {proc.stdout.strip()} {proc.stderr.strip()}")
    finally:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)


def update_boot_args(raw_args: str) -> str:
    tokens = raw_args.split()
    for req in REQUIRED_PRESERVED_BOOT_ARGS:
        if req not in tokens:
            raise RuntimeError(f"Expected live boot-arg missing before patch: {req}")

    for prefix, target in TARGET_BOOT_ARGS:
        tokens = [t for t in tokens if not t.startswith(prefix)]
        tokens.append(target)

    # Confirm deduplication and preservation.
    for req in REQUIRED_PRESERVED_BOOT_ARGS:
        if req not in tokens:
            raise RuntimeError(f"Preserved boot-arg unexpectedly lost: {req}")
    for prefix, target in TARGET_BOOT_ARGS:
        matches = [t for t in tokens if t.startswith(prefix)]
        if matches != [target]:
            raise RuntimeError(f"Unexpected boot-arg state for {prefix}: {matches}")
    return " ".join(tokens)


def find_unique_kext_index(kernel_add: list[dict], bundle_path: str) -> int:
    idxs = [i for i, e in enumerate(kernel_add) if e.get("BundlePath") == bundle_path]
    if len(idxs) != 1:
        raise RuntimeError(f"Expected exactly 1 Kernel.Add entry for {bundle_path}, found {len(idxs)}")
    return idxs[0]


def apply_unified_patch(orig_cfg: dict) -> tuple[dict, list[str]]:
    cfg = copy.deepcopy(orig_cfg)
    changes: list[str] = []

    # 1. NVRAM boot-args & Delete guards
    nv_add = cfg.get("NVRAM", {}).get("Add", {}).get(APPLE_NVRAM_GUID)
    if not isinstance(nv_add, dict) or "boot-args" not in nv_add:
        raise RuntimeError(f"NVRAM.Add[{APPLE_NVRAM_GUID}].boot-args missing")
    old_ba = str(nv_add["boot-args"])
    new_ba = update_boot_args(old_ba)
    if new_ba != old_ba:
        nv_add["boot-args"] = new_ba
        changes.append("NVRAM.Add.boot-args: ensured bt-transport-override=0 and nmxaudio=2")

    nv_del = cfg.setdefault("NVRAM", {}).setdefault("Delete", {}).setdefault(APPLE_NVRAM_GUID, [])
    for key in REQUIRED_NVRAM_DELETE:
        if key not in nv_del:
            nv_del.append(key)
            changes.append(f"NVRAM.Delete[{APPLE_NVRAM_GUID}]: ensured {key}")

    # 2. Kernel -> Add
    kernel_add = cfg.get("Kernel", {}).get("Add")
    if not isinstance(kernel_add, list):
        raise RuntimeError("Kernel.Add is not a list")

    # 2a. Pin BtRpaFix.kext to Tahoe 25.0.0..25.99.99 and update comment to 0.2.0
    btrpa_idx = find_unique_kext_index(kernel_add, BTRPA_BUNDLE)
    btrpa = kernel_add[btrpa_idx]
    if btrpa.get("MinKernel") != BTRPA_MIN_KERNEL:
        btrpa["MinKernel"] = BTRPA_MIN_KERNEL
        changes.append(f"Kernel.Add[{BTRPA_BUNDLE}].MinKernel -> {BTRPA_MIN_KERNEL}")
    if btrpa.get("MaxKernel") != BTRPA_MAX_KERNEL:
        btrpa["MaxKernel"] = BTRPA_MAX_KERNEL
        changes.append(f"Kernel.Add[{BTRPA_BUNDLE}].MaxKernel -> {BTRPA_MAX_KERNEL}")
    if btrpa.get("Comment") != BTRPA_COMMENT:
        btrpa["Comment"] = BTRPA_COMMENT
        changes.append(f"Kernel.Add[{BTRPA_BUNDLE}].Comment -> 0.2.0")
    if btrpa.get("Enabled") is not True:
        raise RuntimeError(f"{BTRPA_BUNDLE} is unexpectedly disabled")

    # 2b. Disable UTBDefault.kext and place enabled UTBMap.kext right after USBToolBox.kext
    utbdef_idx = find_unique_kext_index(kernel_add, UTBDEFAULT_BUNDLE)
    utbdef = kernel_add[utbdef_idx]
    if utbdef.get("Enabled") is not False:
        utbdef["Enabled"] = False
        changes.append(f"Kernel.Add[{UTBDEFAULT_BUNDLE}].Enabled -> False")
    if utbdef.get("Comment") != UTBDEFAULT_COMMENT:
        utbdef["Comment"] = UTBDEFAULT_COMMENT
        changes.append(f"Kernel.Add[{UTBDEFAULT_BUNDLE}].Comment updated")

    # Remove any existing UTBMap.kext entries so placement directly after USBToolBox.kext is exact.
    existing_utbmap = [i for i, e in enumerate(kernel_add) if e.get("BundlePath") == UTBMAP_BUNDLE]
    if len(existing_utbmap) > 1:
        raise RuntimeError(f"Duplicate {UTBMAP_BUNDLE} entries found: {len(existing_utbmap)}")
    usbtb_idx = find_unique_kext_index(kernel_add, USBTOOLBOX_BUNDLE)
    if kernel_add[usbtb_idx].get("Enabled") is not True:
        raise RuntimeError(f"{USBTOOLBOX_BUNDLE} is unexpectedly disabled")

    if existing_utbmap:
        cur_idx = existing_utbmap[0]
        cur_entry = kernel_add[cur_idx]
        if cur_idx != usbtb_idx + 1 or cur_entry != UTBMAP_ENTRY:
            kernel_add.pop(cur_idx)
            usbtb_idx = find_unique_kext_index(kernel_add, USBTOOLBOX_BUNDLE)
            kernel_add.insert(usbtb_idx + 1, copy.deepcopy(UTBMAP_ENTRY))
            changes.append(f"Kernel.Add[{UTBMAP_BUNDLE}]: normalized directly after {USBTOOLBOX_BUNDLE}")
    else:
        kernel_add.insert(usbtb_idx + 1, copy.deepcopy(UTBMAP_ENTRY))
        changes.append(f"Kernel.Add[{UTBMAP_BUNDLE}]: inserted directly after {USBTOOLBOX_BUNDLE}")

    # 2c. Disable VoodooHDA_BL.kext (keep entry and file on disk for instant rollback)
    vhda_idx = find_unique_kext_index(kernel_add, VOODOOHDA_BL_BUNDLE)
    vhda = kernel_add[vhda_idx]
    if vhda.get("Enabled") is not False:
        vhda["Enabled"] = False
        changes.append(f"Kernel.Add[{VOODOOHDA_BL_BUNDLE}].Enabled -> False")
    if vhda.get("Comment") != VOODOOHDA_BL_COMMENT:
        vhda["Comment"] = VOODOOHDA_BL_COMMENT
        changes.append(f"Kernel.Add[{VOODOOHDA_BL_BUNDLE}].Comment updated")

    # 2d. Verify VoodooI2C stack & plugins stay enabled in valid order
    i2c_indices = {}
    for bp in REQUIRED_ENABLED_I2C_BUNDLES:
        idx = find_unique_kext_index(kernel_add, bp)
        if kernel_add[idx].get("Enabled") is not True:
            raise RuntimeError(f"Required I2C kext disabled: {bp}")
        i2c_indices[bp] = idx
    if not (
        i2c_indices["VoodooI2C.kext/Contents/PlugIns/VoodooI2CServices.kext"]
        < i2c_indices["VoodooI2C.kext"]
        and i2c_indices["VoodooI2C.kext/Contents/PlugIns/VoodooGPIO.kext"]
        < i2c_indices["VoodooI2C.kext"]
        and i2c_indices["VoodooI2C.kext"] < i2c_indices["VoodooI2CHID.kext"]
    ):
        raise RuntimeError("VoodooI2C kext load order invariant violated")

    return cfg, changes


def verify_isolation(orig_cfg: dict, new_cfg: dict) -> None:
    """Assert no top-level section outside Kernel.Add and NVRAM was altered."""
    for top_key in set(orig_cfg) | set(new_cfg):
        if top_key in ("Kernel", "NVRAM"):
            continue
        if orig_cfg.get(top_key) != new_cfg.get(top_key):
            raise RuntimeError(f"Isolation violation: top-level key {top_key!r} changed")

    for k_sub in set(orig_cfg["Kernel"]) | set(new_cfg["Kernel"]):
        if k_sub == "Add":
            continue
        if orig_cfg["Kernel"].get(k_sub) != new_cfg["Kernel"].get(k_sub):
            raise RuntimeError(f"Isolation violation: Kernel.{k_sub} changed")

    for nv_sub in set(orig_cfg["NVRAM"]) | set(new_cfg["NVRAM"]):
        if nv_sub in ("Add", "Delete"):
            continue
        if orig_cfg["NVRAM"].get(nv_sub) != new_cfg["NVRAM"].get(nv_sub):
            raise RuntimeError(f"Isolation violation: NVRAM.{nv_sub} changed")

    for guid in set(orig_cfg["NVRAM"]["Add"]) | set(new_cfg["NVRAM"]["Add"]):
        if guid != APPLE_NVRAM_GUID:
            if orig_cfg["NVRAM"]["Add"].get(guid) != new_cfg["NVRAM"]["Add"].get(guid):
                raise RuntimeError(f"Isolation violation: NVRAM.Add[{guid}] changed")
            continue
        for k in set(orig_cfg["NVRAM"]["Add"][guid]) | set(new_cfg["NVRAM"]["Add"][guid]):
            if k == "boot-args":
                continue
            if orig_cfg["NVRAM"]["Add"][guid].get(k) != new_cfg["NVRAM"]["Add"][guid].get(k):
                raise RuntimeError(f"Isolation violation: NVRAM.Add[{guid}].{k} changed")

    # Verify UTBMap placement invariant.
    ka = new_cfg["Kernel"]["Add"]
    usbtb = find_unique_kext_index(ka, USBTOOLBOX_BUNDLE)
    utbmap = find_unique_kext_index(ka, UTBMAP_BUNDLE)
    if utbmap != usbtb + 1:
        raise RuntimeError(f"UTBMap.kext index ({utbmap}) != USBToolBox.kext + 1 ({usbtb + 1})")


def parse_args() -> argparse.Namespace:
    ap = argparse.ArgumentParser(description="Coordinated Plan 2 + Plan 3 OpenCore config.plist patcher")
    ap.add_argument("--input", required=True, type=Path, help="Input OpenCore config.plist")
    ap.add_argument("--output", type=Path, default=None, help="Destination plist path")
    ap.add_argument("--in-place", action="store_true", help="Modify --input atomically in place")
    ap.add_argument("--dry-run", action="store_true", help="Validate and print unified diff only")
    ap.add_argument(
        "--allow-ocboot",
        action="store_true",
        help="Explicit safety gate required before writing inside /Volumes/OCBOOT",
    )
    ap.add_argument("--diff-out", type=Path, default=None, help="Optional UTF-8 file to save unified diff")
    return ap.parse_args()


def main() -> int:
    args = parse_args()
    if not args.input.is_file():
        print(f"ERROR: input plist not found: {args.input}", file=sys.stderr)
        return 2
    if args.in_place and args.output is not None:
        print("ERROR: specify either --output or --in-place, not both", file=sys.stderr)
        return 2

    target = args.input if args.in_place else args.output
    if not args.dry_run and target is None:
        args.dry_run = True

    if not args.dry_run and target is not None and is_ocboot_path(target) and not args.allow_ocboot:
        print(f"ERROR: refusing to write inside {OCBOOT_PREFIX} without --allow-ocboot", file=sys.stderr)
        return 3

    orig_raw = args.input.read_bytes()
    orig_cfg = plistlib.loads(orig_raw)
    new_cfg, changes = apply_unified_patch(orig_cfg)
    verify_isolation(orig_cfg, new_cfg)

    new_raw = plistlib.dumps(new_cfg, fmt=plistlib.FMT_XML, sort_keys=False)
    if plistlib.loads(new_raw) != new_cfg:
        raise RuntimeError("Plist XML round-trip mismatch")
    lint_xml_bytes(new_raw)

    # Idempotency check: patching the patched structure must produce 0 changes.
    second_cfg, second_changes = apply_unified_patch(new_cfg)
    if second_changes or second_cfg != new_cfg:
        raise RuntimeError(f"Idempotency check failed: {second_changes}")

    diff_text = "".join(
        difflib.unified_diff(
            orig_raw.decode("utf-8").splitlines(keepends=True),
            new_raw.decode("utf-8").splitlines(keepends=True),
            fromfile=f"a/{args.input.name}",
            tofile=f"b/{args.input.name}",
            n=3,
        )
    )

    if args.diff_out is not None:
        args.diff_out.parent.mkdir(parents=True, exist_ok=True)
        args.diff_out.write_text(diff_text, encoding="utf-8")

    mode_lbl = "DRY-RUN" if args.dry_run else "APPLY"
    print(f"=== Unified OpenCore config.plist Patch ({mode_lbl}) ===")
    if changes:
        for c in changes:
            print(f"  - {c}")
    else:
        print("  - Already in target Plan 2 + Plan 3 state (0 changes)")

    if diff_text:
        print("\n=== UNIFIED DIFF ===")
        sys.stdout.write(diff_text)

    if args.dry_run:
        print("\nOK: dry-run passed (plutil -lint + isolation + idempotency verified; no file written)")
        return 0

    assert target is not None
    target.parent.mkdir(parents=True, exist_ok=True)
    tmp_target = target.with_name(f".{target.name}.plan23-tmp.{os.getpid()}")
    try:
        tmp_target.write_bytes(new_raw)
        if target.exists():
            try:
                shutil.copymode(target, tmp_target)
            except OSError:
                pass
        lint_xml_bytes(tmp_target.read_bytes())
        os.replace(tmp_target, target)
    finally:
        if tmp_target.exists():
            tmp_target.unlink()

    lint_xml_bytes(target.read_bytes())
    print(f"\nOK: atomically updated {target} (plutil -lint + isolation verified)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
