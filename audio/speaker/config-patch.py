#!/usr/bin/env python3
"""Idempotent OpenCore config.plist patcher for Legion Y7000P 2025 IAX10 audio.

Configures VoodooHDA_BL.kext (3.7.0, 8086:7f50 + ALC287 10ec:0287) for macOS
Tahoe (Darwin 25.x), disables conflicting audio kexts (AppleALC / SimpleHDA /
other VoodooHDA entries), updates `voodoo-layout-id` in NVRAM boot-args (removes
it by default when --layout 0 so Info.plist LayoutId=0 / BIOS pins apply), and
preserves every unrelated config.plist key and boot-arg verbatim.
"""

from __future__ import annotations

import argparse
import copy
import difflib
import os
import plistlib
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

NVRAM_APPLE_GUID = "7C436110-AB2A-4BBB-A880-FE41995C9F82"
TARGET_BUNDLE = "VoodooHDA_BL.kext"
TARGET_EXEC = "Contents/MacOS/VoodooHDA_BL"
TARGET_PLIST = "Contents/Info.plist"
TARGET_ARCH = "x86_64"
TARGET_MIN_KERNEL = "25.0.0"
TARGET_MAX_KERNEL = "25.99.99"
TARGET_COMMENT = (
    "VoodooHDA 3.7.0 BL for 8086:7f50 + ALC287 (BIOS pins, VolumeChangeFix+MuteFix)"
)
CONFLICT_MARKERS = ("applealc", "simplehda", "voodoohda")


def is_target_entry(entry: dict[str, Any]) -> bool:
    return str(entry.get("BundlePath", "")).strip() == TARGET_BUNDLE


def is_conflicting_entry(entry: dict[str, Any]) -> bool:
    if is_target_entry(entry):
        return False
    bundle = str(entry.get("BundlePath", "")).lower()
    exe = str(entry.get("ExecutablePath", "")).lower()
    return any(marker in bundle or marker in exe for marker in CONFLICT_MARKERS)


def build_target_entry(layout: int) -> dict[str, Any]:
    comment = TARGET_COMMENT
    if layout > 0:
        comment = (
            f"VoodooHDA 3.7.0 BL for 8086:7f50 + ALC287 "
            f"(layout {layout}, VolumeChangeFix+MuteFix)"
        )
    return {
        "Arch": TARGET_ARCH,
        "BundlePath": TARGET_BUNDLE,
        "Comment": comment,
        "Enabled": True,
        "ExecutablePath": TARGET_EXEC,
        "MaxKernel": TARGET_MAX_KERNEL,
        "MinKernel": TARGET_MIN_KERNEL,
        "PlistPath": TARGET_PLIST,
    }


def patch_config(cfg: dict[str, Any], layout: int) -> tuple[dict[str, Any], list[str]]:
    new_cfg = copy.deepcopy(cfg)
    actions: list[str] = []

    kernel = new_cfg.setdefault("Kernel", {})
    kernel_add = kernel.setdefault("Add", [])
    if not isinstance(kernel_add, list):
        raise ValueError("Kernel.Add is not a list")

    found_target = False
    for idx, entry in enumerate(kernel_add):
        if not isinstance(entry, dict):
            continue
        if is_target_entry(entry):
            found_target = True
            desired = build_target_entry(layout)
            if entry != desired:
                kernel_add[idx] = desired
                actions.append(f"Updated Kernel.Add[{idx}] ({TARGET_BUNDLE})")
        elif is_conflicting_entry(entry) and entry.get("Enabled") is True:
            entry["Enabled"] = False
            actions.append(
                f"Disabled conflicting Kernel.Add[{idx}] ({entry.get('BundlePath')})"
            )

    if not found_target:
        kernel_add.append(build_target_entry(layout))
        actions.append(f"Appended Kernel.Add[{len(kernel_add) - 1}] ({TARGET_BUNDLE})")

    nvram = new_cfg.setdefault("NVRAM", {})
    nvram_add = nvram.setdefault("Add", {})
    apple_add = nvram_add.setdefault(NVRAM_APPLE_GUID, {})
    if not isinstance(apple_add, dict):
        raise ValueError(f"NVRAM.Add.{NVRAM_APPLE_GUID} is not a dict")

    orig_boot_args = str(apple_add.get("boot-args", ""))
    tokens = orig_boot_args.split()
    kept_tokens = [tok for tok in tokens if not tok.startswith("voodoo-layout-id=")]
    if layout > 0:
        kept_tokens.append(f"voodoo-layout-id={layout}")
    new_boot_args = " ".join(kept_tokens)

    if new_boot_args != orig_boot_args:
        apple_add["boot-args"] = new_boot_args
        if layout > 0:
            actions.append(f"Set voodoo-layout-id={layout} in NVRAM boot-args")
        else:
            actions.append("Removed stale voodoo-layout-id=* from NVRAM boot-args")

        nvram_delete = nvram.setdefault("Delete", {})
        apple_delete = nvram_delete.setdefault(NVRAM_APPLE_GUID, [])
        if not isinstance(apple_delete, list):
            raise ValueError(f"NVRAM.Delete.{NVRAM_APPLE_GUID} is not a list")
        if "boot-args" not in apple_delete:
            apple_delete.append("boot-args")
            actions.append(f"Added boot-args to NVRAM.Delete.{NVRAM_APPLE_GUID}")

    return new_cfg, actions


def serialize_and_validate(cfg: dict[str, Any], sort_keys: bool) -> bytes:
    data = plistlib.dumps(cfg, fmt=plistlib.FMT_XML, sort_keys=sort_keys)
    roundtrip = plistlib.loads(data)
    if roundtrip != cfg:
        raise ValueError("plistlib XML roundtrip mismatch")
    with tempfile.NamedTemporaryFile(prefix="oc-cfg-lint-", suffix=".plist", delete=False) as tf:
        tmp_path = tf.name
        tf.write(data)
    try:
        proc = subprocess.run(
            ["/usr/bin/plutil", "-lint", tmp_path],
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode != 0:
            raise ValueError(f"plutil -lint failed: {(proc.stderr or proc.stdout).strip()}")
    finally:
        try:
            os.unlink(tmp_path)
        except OSError:
            pass
    return data


def atomic_write(path: Path, data: bytes) -> None:
    mode = 0o644
    if path.exists():
        mode = path.stat().st_mode & 0o777
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=str(path.parent))
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp_name, mode)
        os.replace(tmp_name, path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def detect_sort_keys(raw: bytes, cfg: dict[str, Any]) -> bool:
    for candidate in (True, False):
        if plistlib.dumps(cfg, fmt=plistlib.FMT_XML, sort_keys=candidate) == raw:
            return candidate
    return True


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    p = argparse.ArgumentParser(
        description="Idempotently patch OpenCore config.plist for VoodooHDA_BL (ALC287)."
    )
    p.add_argument("--config", required=True, help="Path to input OpenCore config.plist")
    p.add_argument("--output", help="Write patched plist to this path instead of modifying --config")
    p.add_argument("--diff-out", help="Write unified diff to this file")
    p.add_argument("--dry-run", action="store_true", help="Do not modify any plist; print unified diff")
    p.add_argument(
        "--layout",
        type=int,
        default=0,
        help="voodoo-layout-id boot-arg value; 0 (default) removes stale voodoo-layout-id=*",
    )
    p.add_argument("--quiet", action="store_true", help="Suppress informational summary lines")
    return p.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    if args.layout < 0:
        print("error: --layout must be >= 0", file=sys.stderr)
        return 2

    cfg_path = Path(args.config)
    if not cfg_path.is_file():
        print(f"error: config not found: {cfg_path}", file=sys.stderr)
        return 1

    raw = cfg_path.read_bytes()
    orig_cfg = plistlib.loads(raw)
    if not isinstance(orig_cfg, dict):
        print("error: root plist object must be a dictionary", file=sys.stderr)
        return 1

    sort_keys = detect_sort_keys(raw, orig_cfg)
    orig_xml = serialize_and_validate(orig_cfg, sort_keys=sort_keys)
    new_cfg, actions = patch_config(orig_cfg, layout=args.layout)
    new_xml = serialize_and_validate(new_cfg, sort_keys=sort_keys)

    diff_lines = list(
        difflib.unified_diff(
            orig_xml.decode("utf-8").splitlines(keepends=True),
            new_xml.decode("utf-8").splitlines(keepends=True),
            fromfile=str(cfg_path),
            tofile=str(Path(args.output) if args.output else cfg_path),
        )
    )
    diff_text = "".join(diff_lines)

    if args.diff_out:
        diff_path = Path(args.diff_out)
        diff_path.parent.mkdir(parents=True, exist_ok=True)
        diff_path.write_text(diff_text, encoding="utf-8")

    if args.dry_run:
        if diff_text:
            sys.stdout.write(diff_text)
        elif not args.quiet:
            print("# No changes needed (already patched).", file=sys.stderr)
        if not args.quiet:
            summary = "; ".join(actions) if actions else "no changes"
            print(f"# dry-run validated (roundtrip + plutil -lint): {summary}", file=sys.stderr)
        return 0

    out_path = Path(args.output) if args.output else cfg_path
    out_path.parent.mkdir(parents=True, exist_ok=True)
    if out_path == cfg_path and new_xml == raw:
        if not args.quiet:
            print(f"No changes needed: {out_path}")
        return 0

    atomic_write(out_path, new_xml)
    proc = subprocess.run(
        ["/usr/bin/plutil", "-lint", str(out_path)],
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        print(f"error: post-write plutil -lint failed: {(proc.stderr or proc.stdout).strip()}", file=sys.stderr)
        return 1

    if not args.quiet:
        summary = "; ".join(actions) if actions else "copied unchanged"
        print(f"Patched {out_path} ({summary})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
