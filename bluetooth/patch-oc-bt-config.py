#!/usr/bin/env python3
"""Minimal, idempotent OpenCore config.plist patcher for Legion Y7000P 2025 Bluetooth."""

from __future__ import annotations

import argparse
import copy
import difflib
import plistlib
import re
import subprocess
import sys
import tempfile
from pathlib import Path

OCBOOT_PREFIX = "/Volumes/OCBOOT"
APPLE_NVRAM_GUID = "7C436110-AB2A-4BBB-A880-FE41995C9F82"
BT_BOOT_ARG = "bt-transport-override=0"
BTRPA_BUNDLE = "BtRpaFix.kext"
BTRPA_MIN_KERNEL = "25.0.0"
BTRPA_MAX_KERNEL = "25.99.99"
BTRPA_COMMENT_NEW = (
    "BtRpaFix 0.2.0: MT7925 BLE RPA Filter Accept List and PHY wait bypass (Tahoe)"
)
BTRPA_COMMENT_ORIG = "BtRpaFix 0.1.0"


def is_ocboot_path(path: Path) -> bool:
    try:
        resolved = str(path.resolve())
    except OSError:
        resolved = str(path)
    return resolved == OCBOOT_PREFIX or resolved.startswith(OCBOOT_PREFIX + "/")


def update_boot_args_value(raw_args: str, mode: str) -> str:
    tokens = raw_args.split()
    if mode == "apply":
        # Replace any existing bt-transport-override=* cleanly while preserving all other boot-args.
        filtered = [t for t in tokens if not t.startswith("bt-transport-override=")]
        filtered.append(BT_BOOT_ARG)
        return " ".join(filtered)
    if mode == "revert":
        filtered = [t for t in tokens if t != BT_BOOT_ARG]
        return " ".join(filtered)
    raise ValueError(f"Unsupported mode: {mode}")


def patch_nvram_boot_args(text: str, mode: str) -> str:
    # Restrict replacement strictly to NVRAM -> Add -> 7C436110-... -> boot-args.
    nvram_add_pat = re.compile(
        r"(<key>NVRAM</key>\s*<dict>.*?<key>Add</key>\s*<dict>.*?"
        r"<key>" + re.escape(APPLE_NVRAM_GUID) + r"</key>\s*<dict>.*?"
        r"<key>boot-args</key>\s*<string>)([^<]*)(</string>)",
        re.DOTALL,
    )
    matches = list(nvram_add_pat.finditer(text))
    if len(matches) != 1:
        raise RuntimeError(
            f"Expected exactly 1 NVRAM Add boot-args block, found {len(matches)}"
        )
    m = matches[0]
    new_val = update_boot_args_value(m.group(2), mode)
    return text[: m.start(2)] + new_val + text[m.end(2) :]


def replace_dict_string_key(block: str, key: str, new_value: str) -> str:
    pat = re.compile(
        r"(<key>" + re.escape(key) + r"</key>\s*<string>)([^<]*)(</string>)",
        re.DOTALL,
    )
    matches = list(pat.finditer(block))
    if len(matches) != 1:
        raise RuntimeError(
            f"Expected exactly 1 <key>{key}</key> inside {BTRPA_BUNDLE} dict, found {len(matches)}"
        )
    m = matches[0]
    return block[: m.start(2)] + new_value + block[m.end(2) :]


def patch_btrpafix_entry(text: str, mode: str) -> str:
    dict_pat = re.compile(
        r"<dict>(?:(?!<dict>|</dict>).)*?"
        r"<key>BundlePath</key>\s*<string>" + re.escape(BTRPA_BUNDLE) + r"</string>"
        r"(?:(?!<dict>|</dict>).)*?</dict>",
        re.DOTALL,
    )
    matches = list(dict_pat.finditer(text))
    if len(matches) != 1:
        raise RuntimeError(
            f"Expected exactly 1 Kernel->Add entry for {BTRPA_BUNDLE}, found {len(matches)}"
        )
    m = matches[0]
    block = m.group(0)
    if mode == "apply":
        block = replace_dict_string_key(block, "Comment", BTRPA_COMMENT_NEW)
        block = replace_dict_string_key(block, "MinKernel", BTRPA_MIN_KERNEL)
        block = replace_dict_string_key(block, "MaxKernel", BTRPA_MAX_KERNEL)
    elif mode == "revert":
        block = replace_dict_string_key(block, "Comment", BTRPA_COMMENT_ORIG)
        block = replace_dict_string_key(block, "MinKernel", "")
        block = replace_dict_string_key(block, "MaxKernel", "")
    else:
        raise ValueError(f"Unsupported mode: {mode}")
    return text[: m.start()] + block + text[m.end() :]


def verify_semantic_invariants(orig_plist: dict, new_plist: dict, mode: str) -> None:
    expected = copy.deepcopy(orig_plist)
    nvram_add = expected["NVRAM"]["Add"][APPLE_NVRAM_GUID]
    nvram_add["boot-args"] = update_boot_args_value(nvram_add["boot-args"], mode)

    btrpa_entries = [
        e for e in expected["Kernel"]["Add"] if e.get("BundlePath") == BTRPA_BUNDLE
    ]
    if len(btrpa_entries) != 1:
        raise RuntimeError(f"Unexpected {BTRPA_BUNDLE} count in plist: {len(btrpa_entries)}")
    entry = btrpa_entries[0]
    if mode == "apply":
        entry["Comment"] = BTRPA_COMMENT_NEW
        entry["MinKernel"] = BTRPA_MIN_KERNEL
        entry["MaxKernel"] = BTRPA_MAX_KERNEL
    else:
        entry["Comment"] = BTRPA_COMMENT_ORIG
        entry["MinKernel"] = ""
        entry["MaxKernel"] = ""

    if new_plist != expected:
        raise RuntimeError(
            "Semantic invariant check failed: patched plist differs outside allowed BT fields"
        )


def run_plutil_lint(xml_text: str) -> None:
    with tempfile.NamedTemporaryFile(
        mode="w", suffix=".plist", encoding="utf-8", delete=True
    ) as tmp:
        tmp.write(xml_text)
        tmp.flush()
        proc = subprocess.run(
            ["/usr/bin/plutil", "-lint", tmp.name],
            capture_output=True,
            text=True,
            encoding="utf-8",
            check=False,
        )
        if proc.returncode != 0:
            raise RuntimeError(f"plutil -lint failed: {proc.stdout} {proc.stderr}".strip())


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Apply or revert minimal OpenCore Bluetooth fixes in config.plist."
    )
    parser.add_argument(
        "--input",
        required=True,
        type=Path,
        help="Path to source OpenCore config.plist.",
    )
    parser.add_argument(
        "--output",
        type=Path,
        default=None,
        help="Destination path for patched plist (ignored in --dry-run).",
    )
    parser.add_argument(
        "--in-place",
        action="store_true",
        help="Overwrite --input in place (requires --allow-ocboot if inside /Volumes/OCBOOT).",
    )
    parser.add_argument(
        "--mode",
        choices=("apply", "revert"),
        default="apply",
        help="Operation mode: apply (default) or revert.",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Print unified diff and validate without writing any file.",
    )
    parser.add_argument(
        "--allow-ocboot",
        action="store_true",
        help="Explicit safety acknowledgement required to write inside /Volumes/OCBOOT.",
    )
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    if not args.input.is_file():
        print(f"ERROR: input file not found: {args.input}", file=sys.stderr)
        return 2

    if args.in_place and args.output is not None:
        print("ERROR: specify either --output or --in-place, not both.", file=sys.stderr)
        return 2

    target = args.input if args.in_place else args.output
    if not args.dry_run and target is None:
        # Default to safe dry-run if neither --output nor --in-place was provided.
        args.dry_run = True

    if not args.dry_run and target is not None and is_ocboot_path(target) and not args.allow_ocboot:
        print(
            f"ERROR: refusing to write to {target} without --allow-ocboot.",
            file=sys.stderr,
        )
        return 3

    orig_text = args.input.read_text(encoding="utf-8")
    orig_plist = plistlib.loads(orig_text.encode("utf-8"))

    patched_text = patch_btrpafix_entry(orig_text, args.mode)
    patched_text = patch_nvram_boot_args(patched_text, args.mode)

    new_plist = plistlib.loads(patched_text.encode("utf-8"))
    verify_semantic_invariants(orig_plist, new_plist, args.mode)
    run_plutil_lint(patched_text)

    diff = "".join(
        difflib.unified_diff(
            orig_text.splitlines(keepends=True),
            patched_text.splitlines(keepends=True),
            fromfile=f"a/{args.input.name}",
            tofile=f"b/{args.input.name}",
            n=3,
        )
    )

    if args.dry_run:
        sys.stdout.write(diff if diff else "# No changes required (already in target state).\n")
        return 0

    assert target is not None
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(patched_text, encoding="utf-8")
    run_plutil_lint(target.read_text(encoding="utf-8"))
    sys.stdout.write(diff if diff else "# No changes required (already in target state).\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
