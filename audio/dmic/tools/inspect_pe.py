#!/usr/bin/env python3
"""Read-only PE32+ inspector for Windows audio driver binaries (.sys)."""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import struct
import subprocess
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple


class PEImage:
    def __init__(self, path: Path) -> None:
        self.path = path
        self.data = path.read_bytes()
        if len(self.data) < 0x40 or self.data[:2] != b"MZ":
            raise ValueError(f"{path} is not a valid PE file")
        e_lfanew = struct.unpack_from("<I", self.data, 0x3C)[0]
        if self.data[e_lfanew : e_lfanew + 4] != b"PE\x00\x00":
            raise ValueError(f"{path} missing PE signature")
        self.machine, nsec, self.timestamp = struct.unpack_from("<HHI", self.data, e_lfanew + 4)
        opt_sz = struct.unpack_from("<H", self.data, e_lfanew + 20)[0]
        opt_off = e_lfanew + 24
        self.opt_magic = struct.unpack_from("<H", self.data, opt_off)[0]
        if self.opt_magic != 0x20B:
            raise ValueError(f"Only PE32+ (0x20b) is supported, got 0x{self.opt_magic:x}")
        self.image_base = struct.unpack_from("<Q", self.data, opt_off + 24)[0]
        self.import_rva, self.import_sz = struct.unpack_from("<II", self.data, opt_off + 112 + 8)
        self.sections: List[Dict[str, Any]] = []
        sec_off = opt_off + opt_sz
        for i in range(nsec):
            s = self.data[sec_off + i * 40 : sec_off + (i + 1) * 40]
            name = s[:8].rstrip(b"\x00").decode("latin1", errors="replace")
            vsize, vaddr, rsize, raddr = struct.unpack_from("<IIII", s, 8)
            chars = struct.unpack_from("<I", s, 36)[0]
            self.sections.append({
                "name": name,
                "va": vaddr,
                "vsize": vsize,
                "ra": raddr,
                "rsize": rsize,
                "chars": chars,
            })

    def rva_to_off(self, rva: int) -> Optional[int]:
        for s in self.sections:
            if s["va"] <= rva < s["va"] + max(s["vsize"], s["rsize"]):
                off = s["ra"] + (rva - s["va"])
                return off if off < len(self.data) else None
        return None

    def cstr(self, off: int) -> str:
        end = self.data.find(b"\x00", off)
        return self.data[off : end if end >= 0 else len(self.data)].decode("latin1", errors="replace")

    def imports(self) -> Dict[str, List[str]]:
        out: Dict[str, List[str]] = {}
        if not self.import_rva:
            return out
        off = self.rva_to_off(self.import_rva)
        while off is not None and off + 20 <= len(self.data):
            ilt, _ts, _fwd, name_rva, iat = struct.unpack_from("<IIIII", self.data, off)
            if not name_rva:
                break
            name_off = self.rva_to_off(name_rva)
            if name_off is None:
                break
            dll = self.cstr(name_off)
            funcs: List[str] = []
            to = self.rva_to_off(ilt or iat)
            while to is not None and to + 8 <= len(self.data):
                ent = struct.unpack_from("<Q", self.data, to)[0]
                if not ent:
                    break
                if ent & (1 << 63):
                    funcs.append(f"ord#{ent & 0xFFFF}")
                else:
                    fo = self.rva_to_off(ent & 0xFFFFFFFF)
                    if fo is not None and fo + 2 < len(self.data):
                        funcs.append(self.cstr(fo + 2))
                to += 8
            out[dll] = funcs
            off += 20
        return out

    def filter_strings(self, pattern: str, limit: int = 80) -> List[Tuple[str, str]]:
        rx = re.compile(pattern, re.IGNORECASE)
        hits: List[Tuple[str, str]] = []
        seen = set()
        for kind, raw_list in (
            ("A", [b.decode("latin1") for b in re.findall(rb"[ -~]{5,}", self.data)]),
            ("W", [b.decode("utf-16le") for b in re.findall(rb"(?:[ -~]\x00){5,}", self.data)]),
        ):
            for s in raw_list:
                if s not in seen and rx.search(s) and len(s) < 200:
                    seen.add(s)
                    hits.append((kind, s))
                    if len(hits) >= limit:
                        return hits
        return hits

    def find_imm32(self, values: List[int]) -> Dict[str, List[str]]:
        res: Dict[str, List[str]] = {}
        for v in values:
            pat = struct.pack("<I", v & 0xFFFFFFFF)
            locs: List[str] = []
            for s in self.sections:
                if s["name"] not in (".text", "CODE", "PAGE"):
                    continue
                sec = self.data[s["ra"] : s["ra"] + s["rsize"]]
                pos = 0
                while len(locs) < 8:
                    j = sec.find(pat, pos)
                    if j < 0:
                        break
                    locs.append(f"{s['name']}:0x{s['va'] + j:x}")
                    pos = j + 1
            if locs:
                res[f"0x{v:x}"] = locs
        return res

    def disasm_rva(self, start_rva: int, end_rva: int) -> str:
        cmd = [
            "objdump", "-d",
            f"--start-address=0x{self.image_base + start_rva:x}",
            f"--stop-address=0x{self.image_base + end_rva:x}",
            str(self.path),
        ]
        return subprocess.check_output(cmd, text=True, stderr=subprocess.STDOUT)


def main() -> int:
    ap = argparse.ArgumentParser(description="Read-only PE32+ inspector for Windows drivers.")
    ap.add_argument("path", type=Path, help="Path to PE32+ .sys file")
    ap.add_argument("--strings", help="Regex filter for ASCII/UTF-16 strings")
    ap.add_argument("--imm32", help="Comma-separated hex u32 values to locate in code sections")
    ap.add_argument("--disasm", help="RVA range to disassemble, e.g. 0x112b10:0x112c80")
    ap.add_argument("--json", action="store_true", help="Emit JSON output (non-disasm)")
    args = ap.parse_args()

    pe = PEImage(args.path)
    if args.disasm:
        s_str, e_str = args.disasm.split(":", 1)
        print(pe.disasm_rva(int(s_str, 16), int(e_str, 16)))
        return 0

    info: Dict[str, Any] = {
        "file": args.path.name,
        "size": len(pe.data),
        "sha256": hashlib.sha256(pe.data).hexdigest(),
        "machine": f"0x{pe.machine:x}",
        "timestamp": f"0x{pe.timestamp:x}",
        "image_base": f"0x{pe.image_base:x}",
        "sections": [
            {"name": s["name"], "va": f"0x{s['va']:x}", "vsize": f"0x{s['vsize']:x}", "ra": f"0x{s['ra']:x}", "rsize": f"0x{s['rsize']:x}"}
            for s in pe.sections
        ],
        "import_dlls": {k: len(v) for k, v in pe.imports().items()},
    }
    if args.strings:
        info["strings"] = [{"enc": k, "text": t} for k, t in pe.filter_strings(args.strings)]
    if args.imm32:
        vals = [int(x.strip(), 16) for x in args.imm32.split(",") if x.strip()]
        info["imm32_hits"] = pe.find_imm32(vals)

    if args.json:
        print(json.dumps(info, indent=2))
    else:
        print(f"=== {info['file']} ({info['size']}B) machine={info['machine']} ts={info['timestamp']} base={info['image_base']} ===")
        print(f"  SHA-256: {info['sha256']}")
        for s in info["sections"]:
            print(f"  {s['name']:8s} va={s['va']:>8s} vs={s['vsize']:>8s} ra={s['ra']:>8s} rs={s['rsize']:>8s}")
        print(f"  Imports: {info['import_dlls']}")
        if "strings" in info:
            print(f"  Strings ({len(info['strings'])}):")
            for item in info["strings"]:
                print(f"    [{item['enc']}] {item['text']}")
        if "imm32_hits" in info:
            print("  Imm32 hits:")
            for k, v in info["imm32_hits"].items():
                print(f"    {k}: {v}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
