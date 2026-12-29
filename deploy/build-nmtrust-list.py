#!/usr/bin/env python3
"""Build and verify the codeless NMTrustList.kext from post-sign GPUBundles binaries.

Follows exact NullMoth v3.4.1 install.sh convention:
  - Scans <gpubundles>/NVMTLDriver.bundle and <gpubundles>/nvmtl (excluding
    aircache/ and spvcache/, skipping symlinks) for regular Mach-O shared
    libraries and Mach-O bundles.
  - Extracts each file's x86_64 20-byte CDHash via `codesign -dvvv --arch x86_64`.
  - Publishes them as 20-byte <data> entries in NMTrustList.kext/Contents/Info.plist
    (codeless kext: zero Mach-O binaries, therefore 0 ___x86_return_thunk).
  - Programmatically verifies 1:1 set equality between NMTrustList.kext and disk.
"""

from __future__ import annotations

import argparse
import os
import plistlib
import re
import shutil
import subprocess
import sys
from pathlib import Path

DEFAULT_TEMPLATE = Path(
    "<NULLMOTH_3.4.1_SRC>/kexts/NMTrustList/Info.plist.in"
)
REQUIRED_RELATIVE_PATHS = (
    "NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver",
    "NVMTLDriver.bundle/Contents/MacOS/libnvmtl_translate.dylib",
    "NVMTLDriver.bundle/Contents/MacOS/libnvencvt.dylib",
    "nvmtl/libvulkan.1.4.362.dylib",
    "nvmtl/libvulkan_nouveau.dylib",
)
CDHASH_RE = re.compile(r"^CDHash=([0-9a-f]{40})$", re.M)


def is_macho_lib_or_bundle(path: Path) -> bool:
    proc = subprocess.run(
        ["/usr/bin/file", "-b", str(path)],
        capture_output=True,
        text=True,
        encoding="utf-8",
        check=False,
    )
    out = proc.stdout.strip()
    return "Mach-O" in out and ("shared library" in out or "bundle" in out)


def extract_cdhash_hex(path: Path) -> str:
    proc = subprocess.run(
        ["/usr/bin/codesign", "-dvvv", "--arch", "x86_64", str(path)],
        capture_output=True,
        text=True,
        encoding="utf-8",
        check=False,
    )
    combined = proc.stdout + "\n" + proc.stderr
    m = CDHASH_RE.search(combined)
    if not m:
        raise RuntimeError(f"Missing valid x86_64 CDHash for {path}: {combined.strip()}")
    return m.group(1)


def scan_gpubundles(gpubundles: Path) -> list[tuple[str, str]]:
    """Return sorted [(relative_path, cdhash_hex), ...] matching install.sh scan order."""
    roots = [gpubundles / "NVMTLDriver.bundle", gpubundles / "nvmtl"]
    for r in roots:
        if not r.is_dir():
            raise RuntimeError(f"Missing GPUBundles directory: {r}")

    candidates: list[Path] = []
    for root in roots:
        for dirpath, dirnames, filenames in os.walk(root):
            # Exclude shader caches identically to NullMoth install.sh.
            dirnames[:] = sorted(d for d in dirnames if d not in ("aircache", "spvcache"))
            for fn in sorted(filenames):
                p = Path(dirpath) / fn
                if p.is_symlink() or not p.is_file():
                    continue
                candidates.append(p)

    candidates.sort(key=lambda p: str(p))
    results: list[tuple[str, str]] = []
    for p in candidates:
        if not is_macho_lib_or_bundle(p):
            continue
        rel = str(p.relative_to(gpubundles))
        cdh = extract_cdhash_hex(p)
        results.append((rel, cdh))
    return results


def assert_expected_entries(entries: list[tuple[str, str]], expected_count: int) -> None:
    rels = {rel for rel, _ in entries}
    for req in REQUIRED_RELATIVE_PATHS:
        if req not in rels:
            raise RuntimeError(f"Required binary missing from NMTrust scan: {req}")

    if expected_count > 0 and len(entries) != expected_count:
        raise RuntimeError(
            f"Expected exactly {expected_count} hashed binaries, found {len(entries)}: "
            + ", ".join(r for r, _ in entries)
        )

    hashes = [h for _, h in entries]
    if len(set(hashes)) != len(hashes):
        raise RuntimeError("Duplicate CDHash detected across distinct GPUBundles binaries")
    if len(entries) > 256:
        raise RuntimeError(f"NMTrust capacity exceeded: {len(entries)} > 256")


def build_kext(gpubundles: Path, template_plist: Path, output_kext: Path, expected_count: int) -> list[tuple[str, str]]:
    if not template_plist.is_file():
        raise RuntimeError(f"NMTrustList template not found: {template_plist}")

    entries = scan_gpubundles(gpubundles)
    assert_expected_entries(entries, expected_count)

    plist_data = plistlib.loads(template_plist.read_bytes())
    personality = plist_data["IOKitPersonalities"]["NMTrustList"]
    personality["NMTrustCDHashes"] = [bytes.fromhex(h) for _, h in entries]

    contents_dir = output_kext / "Contents"
    if output_kext.exists():
        shutil.rmtree(output_kext)
    contents_dir.mkdir(parents=True, exist_ok=True)

    info_path = contents_dir / "Info.plist"
    info_path.write_bytes(plistlib.dumps(plist_data, fmt=plistlib.FMT_XML, sort_keys=True))

    proc = subprocess.run(
        ["/usr/bin/plutil", "-lint", str(info_path)],
        capture_output=True,
        text=True,
        encoding="utf-8",
        check=False,
    )
    if proc.returncode != 0:
        raise RuntimeError(f"plutil -lint failed on {info_path}: {proc.stdout} {proc.stderr}")

    # Confirm codeless kext invariant (no Contents/MacOS binary -> 0 ___x86_return_thunk).
    if (contents_dir / "MacOS").exists():
        raise RuntimeError("Unexpected Contents/MacOS inside codeless NMTrustList.kext")

    return entries


def verify_kext(kext_path: Path, gpubundles: Path, expected_count: int) -> list[tuple[str, str]]:
    info_path = kext_path / "Contents" / "Info.plist"
    if not info_path.is_file():
        raise RuntimeError(f"Missing Info.plist: {info_path}")
    if (kext_path / "Contents" / "MacOS").exists():
        raise RuntimeError(f"Unexpected Mach-O executable directory in codeless {kext_path}")

    proc = subprocess.run(
        ["/usr/bin/plutil", "-lint", str(info_path)],
        capture_output=True,
        text=True,
        encoding="utf-8",
        check=False,
    )
    if proc.returncode != 0:
        raise RuntimeError(f"plutil -lint failed on {info_path}: {proc.stdout} {proc.stderr}")

    pl = plistlib.loads(info_path.read_bytes())
    if pl.get("CFBundleIdentifier") != "com.nullmoth.NMTrustList":
        raise RuntimeError(f"Unexpected CFBundleIdentifier: {pl.get('CFBundleIdentifier')!r}")
    stored_raw = pl["IOKitPersonalities"]["NMTrustList"]["NMTrustCDHashes"]
    if not isinstance(stored_raw, list) or any(not isinstance(b, bytes) or len(b) != 20 for b in stored_raw):
        raise RuntimeError("Invalid NMTrustCDHashes format (expected list of 20-byte data entries)")
    stored_hex = [b.hex() for b in stored_raw]

    entries = scan_gpubundles(gpubundles)
    assert_expected_entries(entries, expected_count)
    disk_hex = [h for _, h in entries]

    if set(stored_hex) != set(disk_hex) or len(stored_hex) != len(disk_hex):
        missing = sorted(set(disk_hex) - set(stored_hex))
        extra = sorted(set(stored_hex) - set(disk_hex))
        raise RuntimeError(
            f"NMTrustList CDHash mismatch: missing_from_kext={missing} stale_in_kext={extra}"
        )
    return entries


def parse_args() -> argparse.Namespace:
    ap = argparse.ArgumentParser(description="Build or verify codeless NMTrustList.kext")
    ap.add_argument("--gpubundles", type=Path, default=Path("/Library/GPUBundles"))
    ap.add_argument("--template", type=Path, default=DEFAULT_TEMPLATE)
    ap.add_argument("--output-kext", type=Path, default=None, help="Build NMTrustList.kext at this path")
    ap.add_argument("--verify-kext", type=Path, default=None, help="Verify an existing NMTrustList.kext")
    ap.add_argument("--expected-count", type=int, default=16, help="Exact expected CDHash count (default: 16)")
    return ap.parse_args()


def main() -> int:
    args = parse_args()
    if bool(args.output_kext) == bool(args.verify_kext):
        print("ERROR: specify exactly one of --output-kext or --verify-kext", file=sys.stderr)
        return 2

    if args.output_kext is not None:
        entries = build_kext(args.gpubundles, args.template, args.output_kext, args.expected_count)
        verify_kext(args.output_kext, args.gpubundles, args.expected_count)
        print(f"OK: built & verified codeless {args.output_kext} ({len(entries)} CDHashes):")
        for idx, (rel, cdh) in enumerate(entries):
            print(f"  [{idx:2d}] {cdh}  {rel}")
        return 0

    assert args.verify_kext is not None
    entries = verify_kext(args.verify_kext, args.gpubundles, args.expected_count)
    print(f"OK: verified {args.verify_kext} matches all {len(entries)} on-disk GPUBundles binaries 1:1")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
