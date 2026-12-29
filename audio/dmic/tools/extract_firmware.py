#!/usr/bin/env python3
"""Extract and verify Intel SST/OED firmware & topology from a read-only Windows mount.

Never commits or embeds proprietary binaries; verifies all copied files against
SHA-256 digests recorded in dmic/firmware-manifest.json.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import sys
import tempfile
from pathlib import Path
from typing import Any, Dict, List, Tuple

REPO_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_SOURCE = Path("/Volumes/Win11Pro X64")
DEFAULT_DEST = REPO_ROOT / "local-firmware"
DEFAULT_MANIFEST = REPO_ROOT / "dmic" / "firmware-manifest.json"
DRIVERSTORE_REL = Path("Windows/System32/DriverStore/FileRepository")


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while True:
            chunk = f.read(1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def verify_entry(base_dir: Path, rel_path: str, entry: Dict[str, Any]) -> Tuple[bool, str]:
    target = base_dir / rel_path
    if not target.is_file():
        return False, f"MISSING: {target}"
    size = target.stat().st_size
    if size != entry["size"]:
        return False, f"SIZE_MISMATCH: {target} (got {size}, expected {entry['size']})"
    digest = sha256_file(target)
    if digest.lower() != entry["sha256"].lower():
        return False, f"SHA256_MISMATCH: {target} (got {digest}, expected {entry['sha256']})"
    return True, f"OK: {rel_path} ({size}B, sha256={digest[:16]}...)"


def atomic_copy(src: Path, dst: Path) -> None:
    dst.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=".tmp-", dir=str(dst.parent))
    try:
        with os.fdopen(fd, "wb") as out_f, src.open("rb") as in_f:
            while True:
                chunk = in_f.read(1024 * 1024)
                if not chunk:
                    break
                out_f.write(chunk)
            out_f.flush()
            os.fsync(out_f.fileno())
        os.chmod(tmp_name, 0o644)
        os.replace(tmp_name, dst)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def select_entries(manifest: Dict[str, Any], include_optional: bool) -> List[Dict[str, Any]]:
    entries = manifest.get("files", [])
    return [e for e in entries if include_optional or e.get("required", False)]


def main() -> int:
    ap = argparse.ArgumentParser(description="Extract/verify Intel SST/OED firmware using firmware-manifest.json.")
    ap.add_argument("--source", type=Path, default=DEFAULT_SOURCE, help="Read-only Windows mount root")
    ap.add_argument("--dest", type=Path, default=DEFAULT_DEST, help="Destination directory (default: local-firmware/)")
    ap.add_argument("--manifest", type=Path, default=DEFAULT_MANIFEST, help="Path to firmware-manifest.json")
    ap.add_argument("--check", action="store_true", help="Verify extracted files in --dest match manifest (read-only)")
    ap.add_argument("--verify-only", action="store_true", help="Verify source DriverStore files under --source match manifest without writing")
    ap.add_argument("--include-optional", action="store_true", help="Also include optional reference firmware files")
    ap.add_argument("--quiet", action="store_true", help="Only print errors and final summary")
    args = ap.parse_args()

    if args.check and args.verify_only:
        ap.error("Use either --check or --verify-only, not both")

    if not args.manifest.is_file():
        print(f"ERROR: manifest not found: {args.manifest}", file=sys.stderr)
        return 2

    manifest: Dict[str, Any] = json.loads(args.manifest.read_text(encoding="utf-8"))
    entries = select_entries(manifest, args.include_optional)
    if not entries:
        print("ERROR: no matching entries in manifest", file=sys.stderr)
        return 2

    if args.check:
        failures = 0
        for e in entries:
            ok, msg = verify_entry(args.dest, e["dest_relpath"], e)
            if not ok or not args.quiet:
                print(msg)
            if not ok:
                failures += 1
        print(f"CHECK {'PASS' if failures == 0 else 'FAIL'}: {len(entries) - failures}/{len(entries)} files verified in {args.dest}")
        return 0 if failures == 0 else 1

    src_repo = args.source / DRIVERSTORE_REL
    if not src_repo.is_dir():
        print(f"ERROR: Windows DriverStore not found: {src_repo}", file=sys.stderr)
        return 2

    if args.verify_only:
        failures = 0
        for e in entries:
            ok, msg = verify_entry(src_repo, e["driverstore_relpath"], e)
            if not ok or not args.quiet:
                print(msg)
            if not ok:
                failures += 1
        print(f"VERIFY-ONLY {'PASS' if failures == 0 else 'FAIL'}: {len(entries) - failures}/{len(entries)} source files verified under {src_repo}")
        return 0 if failures == 0 else 1

    # Extract mode: verify source before copying, copy atomically, then verify destination
    copied = 0
    for e in entries:
        ok, msg = verify_entry(src_repo, e["driverstore_relpath"], e)
        if not ok:
            print(f"ERROR (source): {msg}", file=sys.stderr)
            return 1
        src_path = src_repo / e["driverstore_relpath"]
        dst_path = args.dest / e["dest_relpath"]
        # Skip overwrite if destination already matches manifest
        dst_ok, _ = verify_entry(args.dest, e["dest_relpath"], e)
        if dst_ok:
            if not args.quiet:
                print(f"UP-TO-DATE: {e['dest_relpath']}")
            continue
        atomic_copy(src_path, dst_path)
        dst_ok, dst_msg = verify_entry(args.dest, e["dest_relpath"], e)
        if not dst_ok:
            print(f"ERROR (post-copy): {dst_msg}", file=sys.stderr)
            return 1
        copied += 1
        if not args.quiet:
            print(f"EXTRACTED: {e['dest_relpath']} ({e['size']}B, sha256={e['sha256'][:16]}...)")

    print(f"EXTRACT PASS: {len(entries)} verified ({copied} newly copied) -> {args.dest}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
