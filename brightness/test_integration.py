#!/usr/bin/env python3
"""Offline integration test for blob_v3.bin and patch_nvrmfb.py (never touches system files)."""

import hashlib
import importlib.util
import os
import struct
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
PATCHER = os.path.join(HERE, "patch_nvrmfb.py")
BLOB_PATH = os.path.join(HERE, "blob_v3.bin")
ORIG_REF = os.environ.get("NVRMFB_ORIG", "")
LIVE_REF = "/Library/Extensions/NVRMFB.kext/Contents/MacOS/NVRMFB"


def load_patcher():
    spec = importlib.util.spec_from_file_location("patch_nvrmfb", PATCHER)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def main() -> int:
    m = load_patcher()
    blob = open(BLOB_PATH, "rb").read()
    assert len(blob) == m.PATCH_LEN, f"bad blob len {len(blob)}"
    assert blob == m.V3_BYTES, "blob_v3.bin does not match patch_nvrmfb.V3_BYTES"
    assert hashlib.sha256(blob).hexdigest() == m.V3_BLOB_SHA256

    # Verify exact jmp rel32 target = 0x1141
    jmp_pos = 121
    assert blob[jmp_pos] == 0xE9
    rel32 = struct.unpack_from("<i", blob, jmp_pos + 1)[0]
    target = m.PATCH_OFF + jmp_pos + 5 + rel32
    assert target == 0x1141, f"bad jump target 0x{target:x}"
    print(f"OK: blob_v3.bin matches V3_BYTES (sha256={m.V3_BLOB_SHA256}), jmp -> 0x{target:x}")

    if not (os.path.isfile(ORIG_REF) and os.path.isfile(LIVE_REF)):
        print("SKIP: reference NVRMFB binaries absent")
        return 0

    with tempfile.TemporaryDirectory() as td:
        o_v3 = os.path.join(td, "from_orig")
        l_v3 = os.path.join(td, "from_live")
        s_v1 = os.path.join(td, "synth_v1")
        v1_v3 = os.path.join(td, "from_v1")
        bad = os.path.join(td, "bad")

        orig_data = open(ORIG_REF, "rb").read()
        with open(s_v1, "wb") as f:
            f.write(orig_data[: m.PATCH_OFF] + m.V1_BYTES + orig_data[m.PATCH_OFF + m.PATCH_LEN :])
        with open(bad, "wb") as f:
            f.write(orig_data[: m.PATCH_OFF] + (b"\x00" * m.PATCH_LEN) + orig_data[m.PATCH_OFF + m.PATCH_LEN :])

        def run(*args):
            return subprocess.run(
                [sys.executable, PATCHER, *args],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )

        assert run("--check", "--input", ORIG_REF).returncode == 1
        assert run("--check", "--input", LIVE_REF).returncode == 1
        assert run("--check", "--input", s_v1).returncode == 1
        assert run("--dry-run", "--blob", BLOB_PATH, "--input", LIVE_REF).returncode == 0
        assert run("--expect-state", "v2", "--dry-run", "--input", LIVE_REF).returncode == 0
        assert run("--expect-state", "orig", "--dry-run", "--input", LIVE_REF).returncode == 2

        assert run("--input", ORIG_REF, "--output", o_v3).returncode == 0
        assert run("--input", LIVE_REF, "--output", l_v3).returncode == 0
        assert run("--input", s_v1, "--output", v1_v3).returncode == 0

        b0 = open(o_v3, "rb").read()
        b1 = open(l_v3, "rb").read()
        b2 = open(v1_v3, "rb").read()
        assert b0 == b1 == b2, "orig/v1/v2 did not produce byte-identical v3 output"
        assert hashlib.sha256(b0).hexdigest() == m.KNOWN_FILE_SHA256["v3"]

        # Verify only 0xfa3..0x102c changed relative to orig
        diffs = [i for i in range(len(orig_data)) if orig_data[i] != b0[i]]
        assert all(m.PATCH_OFF <= i < m.PATCH_OFF + m.PATCH_LEN for i in diffs)

        # Idempotent check & re-run
        assert run("--check", "--input", o_v3).returncode == 0
        assert run("--input", o_v3).returncode == 0
        assert open(o_v3, "rb").read() == b0

        # Unknown / corrupted refused
        assert run("--check", "--input", bad).returncode == 2
        assert run("--dry-run", "--input", bad).returncode == 2

        print(
            f"OK: orig/v1/v2 -> identical v3 ({len(diffs)} bytes changed vs orig, "
            f"sha256={m.KNOWN_FILE_SHA256['v3']}), idempotent, unknown refused"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
