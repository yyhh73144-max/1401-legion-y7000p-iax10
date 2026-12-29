#!/usr/bin/env python3
"""Idempotent binary patcher for NullMoth 3.4.1 NVRMFB.kext eDP backlight mapping.

Patches NVRMBacklightHandler::applyFire (file offset 0xfa3..0x102c, 138 bytes)
for the CSOT MNG007DA6-2 panel (EDID 0e77:1659, eDP DPCD 0x701=0x9b, 0x702=0xa7),
which interprets DPCD 0x722 (MSB) : 0x723 (LSB) modulo 0x1000 (12-bit, 0..4095).

Accepts:
  - stock NullMoth 3.4.1 (orig)
  - WorkBuddy v1 (reversed 0..12452, wraps 3x)
  - WorkBuddy v2 (monotonic 245..16383, assumes 14-bit, still wraps 3x)
  - v3 (idempotent no-op)

Refuses any unknown bytes, wrong file size, or mismatched surrounding anchors.
"""

import argparse
import hashlib
import os
import stat
import sys
import tempfile

FILE_SIZE = 420232
PATCH_OFF = 0xFA3
PATCH_LEN = 138

# Surrounding instruction anchors (verified in NVRMFB 3.4.1 Mach-O)
ANCHOR_PRE = (0xF9D, bytes.fromhex("0f84b4000000"))          # je 0x1057
ANCHOR_POST = (0x102D, bytes.fromhex("488bb390000000"))       # movq 0x90(%rbx), %rsi
ANCHOR_TARGET = (0x1141, bytes.fromhex("f6c101751380c901"))   # testb $1,%cl; jne; orb $1,%cl

ORIG_BYTES = bytes.fromhex(
    "0fb64d9e0fb693d10000004183fc64b864000000410f42c4f6c201beffff0000bfff000000"
    "0f45fe0faff883c7324869c7295c8f0248c1e82089cf4080e70331f64080ff02741580e1fc"
    "80c902c745a021070000884da4be010000000fb64d9f89f6c744f5a022070000f6c2010f84"
    "24010000c744f5a8230700008844f5acc1e8088d5602e910010000"
)
V1_BYTES = bytes.fromhex(
    "0fb64d9fb8640000004429e069c03333000083c03289c74869c7295c8f0248c1e8200fb67d"
    "9e4080e70331f64080ff02741d0fb67d9e81e7fc00000083cf02c745a02107000040887da4"
    "be01000000c744f5a0220700008864f5a4c744f5a8230700008844f5ac8d5602e92f010000"
    "909090909090909090909090909090909090909090909090909090"
)
V2_BYTES = bytes.fromhex(
    "0fb64d9f4489e083f8647605b86400000083e80569c00a3f000083c02f89c74869c747dab1"
    "0248c1e82005f50000000fb67d9e4080e70331f64080ff02741d0fb67d9e81e7fc00000083"
    "cf02c745a02107000040887da4be01000000c744f5a0220700008864f5a4c744f5a8230700"
    "008844f5ac8d5602e9220100009090909090909090909090909090"
)
# Assembled from blob_v3.S (126 bytes code + 12 bytes NOP, jmp -> 0x1141)
V3_BYTES = bytes.fromhex(
    "0fb64d9f4489e083f8057305b80500000083f8647605b86400000083e80569c0c20f000083"
    "c02f89c74869c747dab10248c1e82083c03d0fb67d9e89fa4080e70331f64080ff02741581"
    "e2fc00000083ca02c745a0210700008855a4ffc6c744f5a0220700008864f5a4c744f5a823"
    "0700008844f5ac8d5602e920010000909090909090909090909090"
)

KNOWN_FILE_SHA256 = {
    "orig": "5fb098a25b241cd7b84f5e628a7f6054841ab532914f47b99022565d2d41558e",
    "v2": "28f3c942327e7384ffa24bf08a1ea06535fda0320d93a9215762e26d611e069c",
    "v3": "fdd5f29b67ba0316f185acd01eb9802635227396602f8e3fb9d47e1ac8939ca6",
}
V3_BLOB_SHA256 = "db27f1cdcdbdcc82ab0108379edd67d0258612e5a2561c137c26af89c14822ca"

assert all(len(b) == PATCH_LEN for b in (ORIG_BYTES, V1_BYTES, V2_BYTES, V3_BYTES))
assert hashlib.sha256(V3_BYTES).hexdigest() == V3_BLOB_SHA256

STATES = [
    ("orig", ORIG_BYTES),
    ("v1", V1_BYTES),
    ("v2", V2_BYTES),
    ("v3", V3_BYTES),
]


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def verify_structure(data: bytes):
    errors = []
    if len(data) != FILE_SIZE:
        errors.append(f"unexpected file size {len(data)} (expected {FILE_SIZE})")
    for label, (off, expected) in (
        ("pre-anchor", ANCHOR_PRE),
        ("post-anchor", ANCHOR_POST),
        ("jmp-target-anchor", ANCHOR_TARGET),
    ):
        actual = data[off : off + len(expected)]
        if actual != expected:
            errors.append(
                f"{label} mismatch at 0x{off:x}: got {actual.hex()}, expected {expected.hex()}"
            )
    return errors


def detect_state(data: bytes):
    window = data[PATCH_OFF : PATCH_OFF + PATCH_LEN]
    for name, blob in STATES:
        if window == blob:
            return name
    return "unknown"


def atomic_write(path: str, payload: bytes, ref_mode: int, uid: int, gid: int):
    target_dir = os.path.dirname(os.path.abspath(path))
    fd, tmp_path = tempfile.mkstemp(prefix=".nvrmfb_v3_", dir=target_dir)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(payload)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp_path, ref_mode)
        if os.geteuid() == 0:
            os.chown(tmp_path, uid, gid)
        os.replace(tmp_path, path)
    except Exception:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)
        raise


def main():
    ap = argparse.ArgumentParser(
        description="Patch NullMoth 3.4.1 NVRMFB eDP backlight write plan to 12-bit (61..4095)."
    )
    ap.add_argument(
        "--input",
        default="/Library/Extensions/NVRMFB.kext/Contents/MacOS/NVRMFB",
        help="Path to NVRMFB Mach-O binary (default: live /Library/Extensions/...)",
    )
    ap.add_argument(
        "--output",
        help="Optional output path (default: replace --input atomically)",
    )
    ap.add_argument(
        "--blob",
        help="Optional compiled blob_v3.bin to cross-check against built-in V3_BYTES",
    )
    ap.add_argument(
        "--expect-state",
        choices=["orig", "v1", "v2", "v3"],
        help="Refuse unless input matches this exact patch state",
    )
    ap.add_argument(
        "--check",
        action="store_true",
        help="Inspect only: exit 0 if already v3, 1 if orig/v1/v2, 2 if unknown/invalid",
    )
    ap.add_argument(
        "--dry-run",
        action="store_true",
        help="Verify and compute patched output SHA-256 without modifying any file",
    )
    args = ap.parse_args()

    if args.blob:
        ext_blob = open(args.blob, "rb").read()
        if ext_blob != V3_BYTES:
            print(
                f"ERROR: external blob {args.blob} differs from built-in V3_BYTES "
                f"(ext sha256={sha256_bytes(ext_blob)}, expected {V3_BLOB_SHA256})",
                file=sys.stderr,
            )
            return 2

    if not os.path.isfile(args.input):
        print(f"ERROR: input not found: {args.input}", file=sys.stderr)
        return 2

    st = os.stat(args.input)
    data = open(args.input, "rb").read()
    cur_sha = sha256_bytes(data)

    struct_errs = verify_structure(data)
    state = detect_state(data)

    print(f"file:   {args.input}")
    print(f"size:   {len(data)} bytes")
    print(f"sha256: {cur_sha}")
    print(f"state:  {state}")

    if struct_errs:
        for e in struct_errs:
            print(f"ERROR: {e}", file=sys.stderr)
        return 2

    if state == "unknown":
        cur = data[PATCH_OFF : PATCH_OFF + PATCH_LEN]
        print(
            f"ERROR: unknown bytes at 0x{PATCH_OFF:x}: {cur[:24].hex()}...",
            file=sys.stderr,
        )
        return 2

    if state in KNOWN_FILE_SHA256 and cur_sha != KNOWN_FILE_SHA256[state]:
        print(
            f"ERROR: full-file SHA-256 mismatch for state '{state}' "
            f"(got {cur_sha}, expected {KNOWN_FILE_SHA256[state]})",
            file=sys.stderr,
        )
        return 2

    if args.expect_state and state != args.expect_state:
        print(
            f"ERROR: expected state '{args.expect_state}', found '{state}'",
            file=sys.stderr,
        )
        return 2

    if args.check:
        if state == "v3":
            print("result: OK (already patched to v3 12-bit 61..4095)")
            return 0
        print(f"result: NEEDS PATCH ({state} -> v3)")
        return 1

    if state == "v3":
        if args.output and os.path.abspath(args.output) != os.path.abspath(args.input):
            if args.dry_run:
                print(f"dry-run: would copy identical v3 binary to {args.output}")
                return 0
            atomic_write(args.output, data, stat.S_IMODE(st.st_mode), st.st_uid, st.st_gid)
            print(f"copied: already v3 -> {args.output} (sha256={cur_sha})")
        else:
            print("noop: already patched to v3 (idempotent)")
        return 0

    patched = data[:PATCH_OFF] + V3_BYTES + data[PATCH_OFF + PATCH_LEN :]
    new_sha = sha256_bytes(patched)
    if new_sha != KNOWN_FILE_SHA256["v3"]:
        print(
            f"ERROR: patched full-file SHA-256 mismatch (got {new_sha}, "
            f"expected {KNOWN_FILE_SHA256['v3']}). Refusing to write.",
            file=sys.stderr,
        )
        return 2

    diff_bytes = sum(1 for a, b in zip(data, patched) if a != b)
    dest = args.output or args.input
    print(f"patch:  {state} -> v3 (offset 0x{PATCH_OFF:x}..0x{PATCH_OFF + PATCH_LEN - 1:x}, {diff_bytes} bytes changed)")
    print(f"target: {dest}")
    print(f"newsha: {new_sha}")

    if args.dry_run:
        print("dry-run: verified, no files written")
        return 0

    atomic_write(dest, patched, stat.S_IMODE(st.st_mode), st.st_uid, st.st_gid)
    verify_sha = sha256_bytes(open(dest, "rb").read())
    if verify_sha != KNOWN_FILE_SHA256["v3"]:
        print(f"ERROR: post-write verification failed: {verify_sha}", file=sys.stderr)
        return 2
    print("result: OK (written and SHA-256 verified)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
