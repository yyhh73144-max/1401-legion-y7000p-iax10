#!/usr/bin/env python3
"""
为 NullMoth 3.4.1 的 NMXAudio.kext 打 5 字节补丁，启用 NVIDIA (0x00ad) HDMI/DP 输出的内置 SSE 软件音量（-64 dB .. 0 dB + 静音）。

仅校验并修补指定版本的 NMXAudio 二进制，默认 dry-run；应用补丁后执行 ad-hoc 重签并校验签名，不自动重建 AuxKC 或重启。
"""

from __future__ import annotations

import argparse
import hashlib
import shutil
import subprocess
import sys
from pathlib import Path

EXPECTED_ORIG_SHA256 = "61776769f30201caf6aca8d034f912a4b0230277a537808d7987eea8dc29c0d5"
PATCH_OFFSET = 0x199CC
EXPECTED_ORIG_BYTES = bytes.fromhex("e8bf2e0000")  # call <check>; 跳过后走内置 SSE 软件音量路径
PATCH_BYTES = bytes.fromhex("31c0909090")          # xor eax, eax; nop; nop; nop


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Patch NullMoth 3.4.1 NMXAudio.kext to enable SSE software volume on NVIDIA HDMI/DP outputs."
    )
    parser.add_argument(
        "--input",
        type=Path,
        default=Path("/Library/Extensions/NMXAudio.kext"),
        help="原版 NMXAudio.kext 路径（默认 /Library/Extensions/NMXAudio.kext）",
    )
    parser.add_argument(
        "--output",
        type=Path,
        required=True,
        help="输出修补后 NMXAudio.kext 的目标路径（不会原地修改 --input）",
    )
    parser.add_argument(
        "--apply",
        action="store_true",
        help="实际写入输出并重签；未传入时仅执行校验（dry-run）",
    )
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    src_kext = args.input.resolve()
    dst_kext = args.output.resolve()

    if src_kext == dst_kext:
        print("ABORT: --output 不能与 --input 相同，请输出到独立临时/暂存目录。", file=sys.stderr)
        return 2

    src_bin = src_kext / "Contents" / "MacOS" / "NMXAudio"
    if not src_bin.is_file():
        print(f"ABORT: 未找到二进制 {src_bin}", file=sys.stderr)
        return 2

    orig_sha = sha256_file(src_bin)
    raw = bytearray(src_bin.read_bytes())

    if len(raw) < PATCH_OFFSET + len(EXPECTED_ORIG_BYTES):
        print(f"ABORT: 二进制长度异常 ({len(raw)} bytes)", file=sys.stderr)
        return 3

    current_slice = bytes(raw[PATCH_OFFSET : PATCH_OFFSET + len(EXPECTED_ORIG_BYTES)])
    if current_slice == PATCH_BYTES:
        print(f"INFO: 输入文件在 0x{PATCH_OFFSET:x} 已包含目标补丁字节 ({PATCH_BYTES.hex()})，无需重复修补。")
        return 0

    if orig_sha != EXPECTED_ORIG_SHA256:
        print(
            f"ABORT: 输入 SHA-256 不匹配 NullMoth 3.4.1 原版 NMXAudio。\n"
            f"  实际: {orig_sha}\n"
            f"  期望: {EXPECTED_ORIG_SHA256}",
            file=sys.stderr,
        )
        return 4

    if current_slice != EXPECTED_ORIG_BYTES:
        print(
            f"ABORT: 偏移 0x{PATCH_OFFSET:x} 字节不匹配。\n"
            f"  实际: {current_slice.hex()}\n"
            f"  期望: {EXPECTED_ORIG_BYTES.hex()}",
            file=sys.stderr,
        )
        return 4

    print(
        f"Preflight OK: {src_bin}\n"
        f"  SHA-256 : {orig_sha}\n"
        f"  Patch   : 0x{PATCH_OFFSET:x} {EXPECTED_ORIG_BYTES.hex()} -> {PATCH_BYTES.hex()}"
    )

    if not args.apply:
        print("Dry-run 完成。追加 --apply 即可生成并重签修补版 kext。")
        return 0

    if dst_kext.exists():
        shutil.rmtree(dst_kext)
    dst_kext.parent.mkdir(parents=True, exist_ok=True)
    shutil.copytree(src_kext, dst_kext, symlinks=True)

    dst_bin = dst_kext / "Contents" / "MacOS" / "NMXAudio"
    raw[PATCH_OFFSET : PATCH_OFFSET + len(PATCH_BYTES)] = PATCH_BYTES
    dst_bin.write_bytes(raw)

    subprocess.run(["codesign", "--force", "--sign", "-", "--deep", str(dst_kext)], check=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(dst_kext)], check=True)

    new_sha = sha256_file(dst_bin)
    print(
        f"Patched & signed OK: {dst_kext}\n"
        f"  New SHA-256: {new_sha}\n"
        "下一步: 备份原 kext 后安装到 /Library/Extensions/NMXAudio.kext 并重建 AuxiliaryKernelExtensions.kc。"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
