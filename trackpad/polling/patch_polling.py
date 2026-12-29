#!/usr/bin/env python3
"""幂等修改 OpenCore config.plist 的 VoodooI2C 轮询参数，保留其余所有键值。"""

import argparse
import copy
import difflib
import os
import plistlib
import stat
import subprocess
import sys
import tempfile
from pathlib import Path

OC_NVRAM_GUID = "7C436110-AB2A-4BBB-A880-FE41995C9F82"
POLLING_ARG = "-vi2c-force-polling"
APIC_SSDT_PATH = "SSDT-TPD0-APIC.aml"
FORBIDDEN_ADDED_TOKENS = ("amfi", "voodoo-layout-id=18")


def validate_xml_and_plutil(raw_bytes, label):
    parsed = plistlib.loads(raw_bytes)
    with tempfile.NamedTemporaryFile(prefix="oc-lint-", suffix=".plist", delete=False) as tmp:
        tmp_path = Path(tmp.name)
        tmp.write(raw_bytes)
        tmp.flush()
    try:
        proc = subprocess.run(
            ["plutil", "-lint", str(tmp_path)],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
        )
        if proc.returncode != 0:
            detail = (proc.stderr or proc.stdout).strip()
            raise ValueError(f"plutil -lint failed for {label}: {detail}")
    finally:
        try:
            tmp_path.unlink()
        except OSError:
            pass
    return parsed


def atomic_write(target_path, payload, preserve_mode=None):
    target_path = Path(target_path)
    target_path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(
        prefix=f".{target_path.name}.",
        suffix=".tmp",
        dir=str(target_path.parent),
    )
    tmp_path = Path(tmp_name)
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(payload)
            handle.flush()
            os.fsync(handle.fileno())
        if preserve_mode is not None:
            os.chmod(tmp_path, preserve_mode)
        os.replace(tmp_path, target_path)
    except Exception:
        try:
            tmp_path.unlink()
        except OSError:
            pass
        raise


def update_boot_args(cfg, mode):
    nvram_add = cfg.setdefault("NVRAM", {}).setdefault("Add", {})
    oc_vars = nvram_add.get(OC_NVRAM_GUID)
    if not isinstance(oc_vars, dict):
        raise ValueError(f"missing NVRAM/Add/{OC_NVRAM_GUID} dict in config.plist")

    old_raw = oc_vars.get("boot-args", "")
    if not isinstance(old_raw, str):
        raise ValueError(f"boot-args must be string, got {type(old_raw).__name__}")

    tokens = old_raw.split()
    old_set = set(tokens)
    if mode == "polling":
        if POLLING_ARG not in tokens:
            tokens.append(POLLING_ARG)
    elif mode == "apic":
        tokens = [tok for tok in tokens if tok != POLLING_ARG]
    else:
        raise ValueError(f"unsupported mode: {mode}")

    # 守卫：绝不自动注入任何 amfi* 或 voodoo-layout-id=18 参数
    added = [tok for tok in tokens if tok not in old_set]
    for tok in added:
        low = tok.lower()
        if any(bad in low for bad in FORBIDDEN_ADDED_TOKENS):
            raise RuntimeError(f"refusing to add forbidden boot-arg token: {tok}")

    new_raw = " ".join(tokens)
    changed = new_raw != old_raw
    if changed:
        oc_vars["boot-args"] = new_raw
    return changed, old_raw, new_raw


def find_apic_ssdt_entry(cfg):
    entries = cfg.get("ACPI", {}).get("Add", [])
    if not isinstance(entries, list):
        return None
    for entry in entries:
        if isinstance(entry, dict) and entry.get("Path") == APIC_SSDT_PATH:
            return entry
    return None


def main():
    parser = argparse.ArgumentParser(
        description="Idempotently toggle -vi2c-force-polling in OpenCore config.plist."
    )
    parser.add_argument("--config", required=True, help="Input OpenCore config.plist path")
    parser.add_argument(
        "--output",
        help="Output plist path (defaults to in-place update of --config when not --dry-run)",
    )
    parser.add_argument("--diff-out", help="Write unified diff (UTF-8) to this path")
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Validate and emit diff without modifying target plist",
    )
    parser.add_argument(
        "--mode",
        choices=("polling", "apic"),
        default="polling",
        help="Target mode: 'polling' adds -vi2c-force-polling; 'apic' removes it",
    )
    parser.add_argument(
        "--disable-apic-ssdt",
        action="store_true",
        help=(
            "Disable ACPI/Add SSDT-TPD0-APIC.aml (polling mode only; "
            "WARNING: does NOT override DSDT TPD0._CRS SBFI GSI 0x20)"
        ),
    )
    parser.add_argument("--quiet", action="store_true", help="Suppress non-error messages")
    args = parser.parse_args()

    if args.mode == "apic" and args.disable_apic_ssdt:
        print("error: --disable-apic-ssdt cannot be combined with --mode apic", file=sys.stderr)
        return 2

    cfg_path = Path(args.config)
    if not cfg_path.is_file():
        print(f"error: config file not found: {cfg_path}", file=sys.stderr)
        return 1

    original_bytes = cfg_path.read_bytes()
    original_mode = stat.S_IMODE(cfg_path.stat().st_mode)

    try:
        original_cfg = validate_xml_and_plutil(original_bytes, str(cfg_path))
    except (plistlib.InvalidFileException, ValueError) as exc:
        print(f"error: invalid input plist: {exc}", file=sys.stderr)
        return 1

    # 以规范化的 plistlib 输出作为 diff 基准，避免无意义格式抖动
    baseline_bytes = plistlib.dumps(original_cfg, fmt=plistlib.FMT_XML, sort_keys=False)
    updated_cfg = copy.deepcopy(original_cfg)

    try:
        boot_changed, old_ba, new_ba = update_boot_args(updated_cfg, args.mode)
    except (ValueError, RuntimeError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    ssdt_entry = find_apic_ssdt_entry(updated_cfg)
    ssdt_changed = False
    if args.disable_apic_ssdt:
        if ssdt_entry is None:
            if not args.quiet:
                print(
                    f"warning: {APIC_SSDT_PATH} not found in ACPI/Add; nothing to disable",
                    file=sys.stderr,
                )
        elif ssdt_entry.get("Enabled", False):
            ssdt_entry["Enabled"] = False
            ssdt_changed = True
        if not args.quiet:
            print(
                "warning: disabling SSDT-TPD0-APIC.aml alone does NOT force Polling mode! "
                "DSDT TPD0._CRS still returns SBFI (GSI 0x20 <= 0x2f) when OSYS < 0x07DC, "
                "so VoodooI2C 2.9.1 returns early in getDeviceResources() without checking "
                "-vi2c-force-polling, while PGPI pad 0x1408 loses APIC routing.",
                file=sys.stderr,
            )
    elif args.mode == "polling" and not args.quiet:
        if ssdt_entry is not None and ssdt_entry.get("Enabled", False):
            print(
                "warning: SSDT-TPD0-APIC.aml remains enabled (safe). Note: on Y7000P IAX10 "
                "where DSDT TPD0._CRS returns SBFI (GSI 0x20 <= 0x2f), VoodooI2C 2.9.1 "
                "validateAPICInterrupt() returns kIOReturnSuccess at 0x2054 before reading "
                "-vi2c-force-polling (0x209c); true Polling also requires overriding TPD0._CRS.",
                file=sys.stderr,
            )
    elif args.mode == "apic" and not args.quiet:
        if ssdt_entry is not None and not ssdt_entry.get("Enabled", False):
            print(
                f"warning: {APIC_SSDT_PATH} is currently disabled in ACPI/Add; "
                "re-enable it or restore from backup for working APIC interrupts.",
                file=sys.stderr,
            )

    new_bytes = plistlib.dumps(updated_cfg, fmt=plistlib.FMT_XML, sort_keys=False)
    try:
        roundtrip_cfg = validate_xml_and_plutil(new_bytes, "patched-output")
    except (plistlib.InvalidFileException, ValueError) as exc:
        print(f"error: validation failed for patched plist: {exc}", file=sys.stderr)
        return 1

    if roundtrip_cfg != updated_cfg:
        print("error: XML roundtrip mismatch after serialization", file=sys.stderr)
        return 1

    old_lines = baseline_bytes.decode("utf-8").splitlines(keepends=True)
    new_lines = new_bytes.decode("utf-8").splitlines(keepends=True)
    diff_text = "".join(
        difflib.unified_diff(
            old_lines,
            new_lines,
            fromfile=f"a/{cfg_path.name}",
            tofile=f"b/{Path(args.output).name if args.output else cfg_path.name}",
            n=3,
        )
    )

    if args.diff_out:
        diff_path = Path(args.diff_out)
        diff_path.parent.mkdir(parents=True, exist_ok=True)
        diff_path.write_text(diff_text, encoding="utf-8")

    changed = boot_changed or ssdt_changed
    if not args.quiet:
        status = "changed" if changed else "unchanged (already idempotent)"
        print(f"mode={args.mode} status={status} boot_args_changed={boot_changed} ssdt_changed={ssdt_changed}")
        if args.dry_run and diff_text and not args.diff_out:
            sys.stdout.write(diff_text)

    if args.dry_run:
        return 0

    out_path = Path(args.output) if args.output else cfg_path
    if not changed and out_path.resolve() == cfg_path.resolve():
        return 0

    # 仅在字节确实变化或写入新输出路径时执行原子替换
    if not out_path.exists() or out_path.read_bytes() != new_bytes:
        atomic_write(out_path, new_bytes, preserve_mode=original_mode)
    return 0


if __name__ == "__main__":
    sys.exit(main())
