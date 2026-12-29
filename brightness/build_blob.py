#!/usr/bin/env python3
"""Extract and finalize the 138-byte v3 x86_64 patch blob from clang Mach-O objects."""

import hashlib
import struct
import sys

PATCH_OFF = 0xFA3
PATCH_LEN = 138
JMP_TARGET = 0x1141


def extract_text(obj_path: str) -> bytes:
    data = open(obj_path, "rb").read()
    magic, _, _, _, ncmds, _, _, _ = struct.unpack_from("<IIIIIIII", data, 0)
    if magic != 0xFEEDFACF:
        raise SystemExit(f"{obj_path}: expected MH_MAGIC_64, got 0x{magic:x}")
    off = 32
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, off)
        if cmd == 0x19:  # LC_SEGMENT_64
            nsects = struct.unpack_from("<I", data, off + 64)[0]
            soff = off + 72
            for _ in range(nsects):
                sectname = data[soff : soff + 16].rstrip(b"\x00")
                segname = data[soff + 16 : soff + 32].rstrip(b"\x00")
                _, size, fileoff = struct.unpack_from("<QQI", data, soff + 32)
                if segname == b"__TEXT" and sectname == b"__text":
                    return data[fileoff : fileoff + size]
                soff += 80
        off += cmdsize
    raise SystemExit(f"{obj_path}: __TEXT,__text section not found")


def main() -> int:
    if len(sys.argv) != 4:
        raise SystemExit(f"Usage: {sys.argv[0]} <blob_v3.o> <blob_v3_ret.o> <out.bin>")
    jmp_obj, ret_obj, out_bin = sys.argv[1:]
    raw = bytearray(extract_text(jmp_obj))
    ret = extract_text(ret_obj)

    if len(raw) > PATCH_LEN:
        raise SystemExit(f"blob too large: {len(raw)} > {PATCH_LEN}")
    if bytes(raw[-5:]) != b"\xe9\x00\x00\x00\x00":
        raise SystemExit(f"expected trailing jmp rel32 placeholder, got {raw[-5:].hex()}")
    if ret[-1:] != b"\xc3":
        raise SystemExit(f"expected trailing ret in test variant, got {ret[-1:].hex()}")
    if bytes(raw[:-5]) != ret[:-1]:
        raise SystemExit("jmp and TEST_RET variants differ before final instruction")

    rel32 = JMP_TARGET - (PATCH_OFF + len(raw))
    struct.pack_into("<i", raw, len(raw) - 4, rel32)
    blob = bytes(raw) + b"\x90" * (PATCH_LEN - len(raw))
    assert len(blob) == PATCH_LEN

    with open(out_bin, "wb") as f:
        f.write(blob)

    print(
        f"{out_bin}: {len(raw)} code bytes + {PATCH_LEN - len(raw)} NOPs, "
        f"jmp 0x{PATCH_OFF + len(raw) - 5:x} -> 0x{JMP_TARGET:x} (rel32=0x{rel32:x}), "
        f"sha256={hashlib.sha256(blob).hexdigest()}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
