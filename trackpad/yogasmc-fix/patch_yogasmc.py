#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""YogaSMC 1.5.3 (REL-153-2022-10-22) IdeaVPC::updateVPC 定点实验性二进制补丁工具。

仅针对 SHA-256 与 LC_UUID 完全匹配的 YogaSMC 1.5.3 Mach-O x86_64 二进制生效：
- 修复 case 5 (VPCCMD_R_TOUCHPAD 0x1b) read_ec_data 失败后穿透误改 0x15d 的漏洞；
- 状态变化时同步调用 YogaBaseService::dispatchMessage(0xe3ff8064, &TouchPadEnabledHW)；
- 跳过 0x4b15 的 time=1（避免重新启用触控板时引入 QuietTimeAfterTyping 延迟）；
- 保留 0x4a4b..0x4a4f 原 callq _IOLog 及其 0x4a4c 外部重定位项，避免破坏 Mach-O 重定位表。
"""

from __future__ import annotations

import argparse
import hashlib
import shutil
import subprocess
import sys
from pathlib import Path

EXPECTED_SHA256 = "073736c22b66e9bfee30ab159e53227a004ec507a043042c4c3e03baaf642e6e"
EXPECTED_UUID = "904736D1-17D6-3F51-B745-23FB3191C805"

# __TEXT,__text 中 addr == fileoff (0x1098)
PATCH_HEAD_OFF = 0x4A12
PATCH_HEAD_ORIG = bytes.fromhex(
    "84c0753a"
    "498b07498b9fa80000004885db488d0dc7200100480f44d9"
    "4c89ff31f6ff90880300008b4dd4488d3d4b2901004889de4889c231c0"
)
PATCH_HEAD_NEW = bytes.fromhex(
    "84c0"                  # testb  %al, %al
    "744d"                  # je     0x4a63 (EC 读失败: 跳过，不改状态)
    "448b75d0"              # movl   -0x30(%rbp), %r14d
    "4585f6"                # testl  %r14d, %r14d
    "0f95c0"                # setne  %al
    "4138875d010000"        # cmpb   %al, 0x15d(%r15)
    "743a"                  # je     0x4a63 (重复状态: 跳过)
    "4188875d010000"        # movb   %al, 0x15d(%r15)
    "4c89ff"                # movq   %r15, %rdi
    "be6480ffe3"            # movl   $0xe3ff8064, %esi
    "498d975d010000"        # leaq   0x15d(%r15), %rdx
    "e870980000"            # callq  0xe2b4 (YogaBaseService::dispatchMessage)
    "e9d4000000"            # jmp    0x4b1d (保留 sendNotification，跳过 time=1)
    "6690"                  # nop
)

UNTOUCHED_RELOC_OFF = 0x4A4B
UNTOUCHED_RELOC_BYTES = bytes.fromhex("e800000000")  # reloc @ 0x4a4c (_IOLog)

DEAD_TAIL_OFF = 0x4A50
DEAD_TAIL_ORIG = bytes.fromhex("448b75d04585f60f95c04138875d010000756c")
DEAD_TAIL_NEW = b"\x90" * len(DEAD_TAIL_ORIG)

assert len(PATCH_HEAD_ORIG) == 57
assert len(PATCH_HEAD_NEW) == 57
assert len(DEAD_TAIL_ORIG) == 19
assert len(DEAD_TAIL_NEW) == 19


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def read_macho_uuid(binary: Path) -> str:
    out = subprocess.check_output(["otool", "-l", str(binary)], text=True, encoding="utf-8")
    lines = out.splitlines()
    for i, line in enumerate(lines):
        if "LC_UUID" in line:
            for j in range(i + 1, min(i + 5, len(lines))):
                stripped = lines[j].strip()
                if stripped.startswith("uuid "):
                    return stripped.split()[1].upper()
    return ""


def verify_original_bytes(data: bytes) -> None:
    if data[PATCH_HEAD_OFF : PATCH_HEAD_OFF + len(PATCH_HEAD_ORIG)] != PATCH_HEAD_ORIG:
        raise ValueError("0x4a12..0x4a4a 原始字节不匹配")
    if data[UNTOUCHED_RELOC_OFF : UNTOUCHED_RELOC_OFF + len(UNTOUCHED_RELOC_BYTES)] != UNTOUCHED_RELOC_BYTES:
        raise ValueError("0x4a4b..0x4a4f 重定位指令字节不匹配")
    if data[DEAD_TAIL_OFF : DEAD_TAIL_OFF + len(DEAD_TAIL_ORIG)] != DEAD_TAIL_ORIG:
        raise ValueError("0x4a50..0x4a62 原始字节不匹配")


def verify_patched_bytes(data: bytes) -> None:
    if data[PATCH_HEAD_OFF : PATCH_HEAD_OFF + len(PATCH_HEAD_NEW)] != PATCH_HEAD_NEW:
        raise ValueError("0x4a12..0x4a4a 补丁字节不匹配")
    if data[UNTOUCHED_RELOC_OFF : UNTOUCHED_RELOC_OFF + len(UNTOUCHED_RELOC_BYTES)] != UNTOUCHED_RELOC_BYTES:
        raise ValueError("0x4a4b..0x4a4f 保留重定位指令被意外改动")
    if data[DEAD_TAIL_OFF : DEAD_TAIL_OFF + len(DEAD_TAIL_NEW)] != DEAD_TAIL_NEW:
        raise ValueError("0x4a50..0x4a62 填充字节不匹配")


def resolve_binary(bundle_or_bin: Path) -> Path:
    if bundle_or_bin.suffix == ".kext" and bundle_or_bin.is_dir():
        return bundle_or_bin / "Contents" / "MacOS" / "YogaSMC"
    return bundle_or_bin


def main() -> int:
    parser = argparse.ArgumentParser(description="YogaSMC 1.5.3 Fn+F10 定点二进制补丁工具")
    parser.add_argument("--input", required=True, type=Path, help="源 YogaSMC.kext 或 Mach-O 文件（只读）")
    parser.add_argument("--output", type=Path, help="输出 YogaSMC.kext 路径（不得与 input 相同）")
    parser.add_argument("--dry-run", action="store_true", help="仅校验并打印计划，不写入文件")
    parser.add_argument("--verify", action="store_true", help="校验目标文件是否已正确打补丁")
    parser.add_argument("--no-codesign", action="store_true", help="跳过输出 bundle 的 adhoc 重签")
    args = parser.parse_args()

    src_path = args.input.resolve()
    src_bin = resolve_binary(src_path)
    if not src_bin.is_file():
        print(f"错误: 找不到二进制 {src_bin}", file=sys.stderr)
        return 1

    if args.verify:
        data = src_bin.read_bytes()
        uuid = read_macho_uuid(src_bin)
        if uuid != EXPECTED_UUID:
            print(f"错误: UUID 不匹配 ({uuid} != {EXPECTED_UUID})", file=sys.stderr)
            return 1
        verify_patched_bytes(data)
        print(f"OK: {src_bin} 已包含预期补丁 (UUID={uuid}, SHA-256={sha256_file(src_bin)})")
        return 0

    src_sha = sha256_file(src_bin)
    if src_sha != EXPECTED_SHA256:
        print(f"错误: SHA-256 不匹配 ({src_sha} != {EXPECTED_SHA256})", file=sys.stderr)
        return 1

    src_uuid = read_macho_uuid(src_bin)
    if src_uuid != EXPECTED_UUID:
        print(f"错误: UUID 不匹配 ({src_uuid} != {EXPECTED_UUID})", file=sys.stderr)
        return 1

    orig_data = src_bin.read_bytes()
    verify_original_bytes(orig_data)

    patched = bytearray(orig_data)
    patched[PATCH_HEAD_OFF : PATCH_HEAD_OFF + len(PATCH_HEAD_NEW)] = PATCH_HEAD_NEW
    patched[DEAD_TAIL_OFF : DEAD_TAIL_OFF + len(DEAD_TAIL_NEW)] = DEAD_TAIL_NEW
    verify_patched_bytes(bytes(patched))

    if args.dry_run:
        print(f"DRY-RUN OK: {src_bin}")
        print(f"  UUID: {src_uuid}")
        print(f"  SHA-256: {src_sha}")
        print(f"  Patch 0x{PATCH_HEAD_OFF:x}..0x{PATCH_HEAD_OFF + len(PATCH_HEAD_NEW):x} ({len(PATCH_HEAD_NEW)} bytes)")
        print(f"  Keep  0x{UNTOUCHED_RELOC_OFF:x}..0x{UNTOUCHED_RELOC_OFF + len(UNTOUCHED_RELOC_BYTES):x} (reloc @ 0x4a4c)")
        print(f"  NOP   0x{DEAD_TAIL_OFF:x}..0x{DEAD_TAIL_OFF + len(DEAD_TAIL_NEW):x} ({len(DEAD_TAIL_NEW)} bytes)")
        return 0

    if not args.output:
        print("错误: 非 --dry-run / --verify 模式必须指定 --output", file=sys.stderr)
        return 1

    out_path = args.output.resolve()
    if out_path == src_path or (src_path.is_dir() and src_path in out_path.parents):
        print("错误: 拒绝原地修改或写入源目录", file=sys.stderr)
        return 1
    if "diagnostics" in out_path.parts:
        print("错误: 拒绝写入 diagnostics/ 只读目录", file=sys.stderr)
        return 1
    if not src_path.is_dir() or src_path.suffix != ".kext":
        print("错误: 写入模式要求 --input 为完整 YogaSMC.kext 目录", file=sys.stderr)
        return 1

    if out_path.exists():
        print(f"错误: 输出路径已存在，请先移除或更换路径: {out_path}", file=sys.stderr)
        return 1

    out_path.parent.mkdir(parents=True, exist_ok=True)
    shutil.copytree(src_path, out_path, symlinks=True)
    out_bin = resolve_binary(out_path)
    out_bin.write_bytes(patched)
    verify_patched_bytes(out_bin.read_bytes())

    if not args.no_codesign:
        subprocess.check_call(["codesign", "-f", "-s", "-", str(out_path)])
        subprocess.check_call(["codesign", "--verify", "--deep", "--strict", str(out_path)])

    print(f"OK: 已生成补丁 kext: {out_path}")
    print(f"  新 SHA-256: {sha256_file(out_bin)}")
    print("  提示: 仅在实机确认 Fn+F10 触发 VPC bit 5 + 0x1b 时再测试；长期仍建议源码重编。")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
