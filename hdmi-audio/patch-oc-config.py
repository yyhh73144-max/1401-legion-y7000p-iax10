#!/usr/bin/env python3
"""
Idempotent OpenCore config.plist patcher for migrating built-in audio from
VoodooHDA_BL.kext (EFI, embeds IOAudioFamily) to VoodooHDA.kext (LE in /Library/Extensions)
so com.apple.iokit.IOAudioFamily, com.nullmoth.NMXAudio (10de:22eb HDMI/DP), and
com.apple.driver.AppleUSBAudio can load cleanly.

Defaults to --dry-run (never modifies files unless --apply is passed).
"""

import argparse
import copy
import difflib
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile

APPLE_BOOT_GUID = "7C436110-AB2A-4BBB-A880-FE41995C9F82"
DEFAULT_CONFIG = "/Volumes/OCBOOT/EFI/OC/config.plist"
NMXAUDIO_ARG = "nmxaudio=2"


def format_plist_xml(data: dict) -> bytes:
    return plistlib.dumps(data, fmt=plistlib.FMT_XML, sort_keys=False)


def lint_xml_bytes(raw: bytes) -> None:
    with tempfile.NamedTemporaryFile(prefix="oc-config-lint-", suffix=".plist", delete=False) as tf:
        tf.write(raw)
        tmp_path = tf.name
    try:
        res = subprocess.run(["/usr/bin/plutil", "-lint", tmp_path], capture_output=True, text=True)
        if res.returncode != 0:
            raise RuntimeError(f"plutil -lint failed: {res.stdout.strip()} {res.stderr.strip()}")
    finally:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)


def patch_config(cfg: dict, rollback: bool = False) -> tuple[dict, list[str]]:
    new_cfg = copy.deepcopy(cfg)
    changes: list[str] = []

    # 1. Toggle VoodooHDA_BL.kext in Kernel -> Add (keep entry for fast rollback)
    ka = new_cfg.get("Kernel", {}).get("Add", [])
    vhda_bl_found = False
    for entry in ka:
        if str(entry.get("BundlePath", "")).lower() == "voodoohda_bl.kext":
            vhda_bl_found = True
            target_enabled = True if rollback else False
            if entry.get("Enabled") != target_enabled:
                entry["Enabled"] = target_enabled
                changes.append(f"Kernel.Add[VoodooHDA_BL.kext].Enabled: {not target_enabled} -> {target_enabled}")
            if not rollback:
                new_comment = (
                    "DISABLED: migrated to /Library/Extensions/VoodooHDA.kext (LE) "
                    "to fix IOAudioFamily duplicate-class clash blocking NMXAudio & AppleUSBAudio"
                )
            else:
                new_comment = "VoodooHDA 3.7.0 BL for 8086:7f50 + ALC287 (BIOS pins, VolumeChangeFix+MuteFix)"
            if entry.get("Comment") != new_comment:
                entry["Comment"] = new_comment
                changes.append("Kernel.Add[VoodooHDA_BL.kext].Comment updated")

    if not vhda_bl_found:
        changes.append("NOTE: VoodooHDA_BL.kext entry not found in Kernel.Add (nothing to toggle)")

    # 2. Update NVRAM -> Add -> boot-args (add/remove nmxaudio=2, preserve all other args)
    nv = new_cfg.setdefault("NVRAM", {})
    nv_add = nv.setdefault("Add", {}).setdefault(APPLE_BOOT_GUID, {})
    cur_ba = str(nv_add.get("boot-args", ""))
    tokens = cur_ba.split()

    if not rollback:
        filtered = [t for t in tokens if not t.startswith("nmxaudio=")]
        filtered.append(NMXAUDIO_ARG)
        new_ba = " ".join(filtered)
        if new_ba != cur_ba:
            nv_add["boot-args"] = new_ba
            changes.append(f"NVRAM.Add[{APPLE_BOOT_GUID}].boot-args: ensured {NMXAUDIO_ARG}")
        nv_del = nv.setdefault("Delete", {}).setdefault(APPLE_BOOT_GUID, [])
        if "boot-args" not in nv_del:
            nv_del.append("boot-args")
            changes.append(f"NVRAM.Delete[{APPLE_BOOT_GUID}]: added boot-args")
    else:
        filtered = [t for t in tokens if t != NMXAUDIO_ARG]
        new_ba = " ".join(filtered)
        if new_ba != cur_ba:
            nv_add["boot-args"] = new_ba
            changes.append(f"NVRAM.Add[{APPLE_BOOT_GUID}].boot-args: removed {NMXAUDIO_ARG}")

    return new_cfg, changes


def main() -> int:
    ap = argparse.ArgumentParser(description="Patch OpenCore config.plist for VoodooHDA LE + NMXAudio coexistence")
    ap.add_argument("--config", default=DEFAULT_CONFIG, help=f"Path to OpenCore config.plist (default: {DEFAULT_CONFIG})")
    ap.add_argument("--apply", action="store_true", help="Write changes atomically (default is dry-run)")
    ap.add_argument("--dry-run", action="store_true", help="Show unified diff without modifying config.plist (default)")
    ap.add_argument("--rollback", action="store_true", help="Reverse changes (re-enable VoodooHDA_BL.kext, remove nmxaudio=2)")
    ap.add_argument("--diff-out", help="Optional path to save the unified diff (UTF-8)")
    args = ap.parse_args()

    if args.apply and args.dry_run:
        print("ERROR: --apply and --dry-run are mutually exclusive", file=sys.stderr)
        return 2

    with open(args.config, "rb") as f:
        orig_raw = f.read()
    orig_cfg = plistlib.loads(orig_raw)
    new_cfg, changes = patch_config(orig_cfg, rollback=args.rollback)

    # Validate XML roundtrip and plutil -lint
    new_raw = format_plist_xml(new_cfg)
    roundtrip = plistlib.loads(new_raw)
    if roundtrip != new_cfg:
        raise RuntimeError("XML roundtrip mismatch")
    lint_xml_bytes(new_raw)

    # Generate unified diff against original text (UTF-8)
    orig_lines = orig_raw.decode("utf-8").splitlines(keepends=True)
    new_lines = new_raw.decode("utf-8").splitlines(keepends=True)
    diff_text = "".join(
        difflib.unified_diff(
            orig_lines,
            new_lines,
            fromfile=f"{args.config} (before)",
            tofile=f"{args.config} (after)",
            n=3,
        )
    )

    if args.diff_out:
        with open(args.diff_out, "w", encoding="utf-8") as df:
            df.write(diff_text)

    mode = "ROLLBACK" if args.rollback else "PATCH"
    print(f"=== {mode} SUMMARY ({'APPLY' if args.apply else 'DRY-RUN'}) ===")
    if changes:
        for c in changes:
            print(f"  - {c}")
    else:
        print("  - Already up to date (no changes needed)")

    if diff_text:
        print("\n=== UNIFIED DIFF ===")
        print(diff_text, end="")

    if args.apply:
        tmp_path = args.config + ".hdmi-audio-new"
        with open(tmp_path, "wb") as f:
            f.write(new_raw)
        shutil.copymode(args.config, tmp_path)
        os.replace(tmp_path, args.config)
        print(f"\nOK: atomically updated {args.config} (plutil -lint passed)")
    else:
        print("\nDRY-RUN OK: no files were modified (plutil -lint passed on generated XML)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
