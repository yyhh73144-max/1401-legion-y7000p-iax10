#!/usr/bin/env python3
"""Parse Intel ACE 1.x ($AE1 / $CPD / CSS $MN2) DSP firmware containers."""

from __future__ import annotations

import argparse
import hashlib
import json
import struct
import sys
import uuid
from pathlib import Path
from typing import Any, Dict, List


def parse_fw_container(path: Path) -> Dict[str, Any]:
    data = path.read_bytes()
    sha256 = hashlib.sha256(data).hexdigest()
    result: Dict[str, Any] = {
        "file": path.name,
        "size": len(data),
        "sha256": sha256,
        "magic": data[:4].decode("latin1", errors="replace"),
    }

    if len(data) < 16 or data[:4] != b"$AE1":
        result["error"] = "Unsupported or truncated container (expected $AE1 magic)"
        return result

    magic, ext_hdr_len, header_ver, ext_count = struct.unpack_from("<4sIII", data, 0)
    if ext_hdr_len > len(data):
        result["error"] = f"ext_hdr_len 0x{ext_hdr_len:x} exceeds file size 0x{len(data):x}"
        return result

    elements: List[Dict[str, Any]] = []
    off = 0x10
    for idx in range(ext_count):
        if off + 4 > ext_hdr_len:
            break
        sz = struct.unpack_from("<I", data, off)[0]
        if sz < 20 or off + sz > ext_hdr_len:
            elements.append({"index": idx, "offset": off, "size": sz, "truncated": True})
            break
        body = data[off : off + sz]
        elem_uuid = str(uuid.UUID(bytes_le=body[4:20]))
        entry: Dict[str, Any] = {
            "index": idx,
            "offset": f"0x{off:x}",
            "size": sz,
            "uuid": elem_uuid,
        }
        if sz >= 0x34 and sz != 0x28:
            # Module descriptor element (variable size >= 0x5c observed on MTL ACE 1.x)
            ver_flags, load_addr, mod_id, unk = struct.unpack_from("<IIII", body, 20)
            entry["module_id"] = mod_id
            entry["load_hint"] = f"0x{load_addr:x}"
            entry["ver_flags"] = f"0x{ver_flags:x}"
        elif sz == 0x28:
            tail_id = struct.unpack_from("<I", body, 28)[0]
            if tail_id:
                entry["tag_id"] = f"0x{tail_id:x}"
        elements.append(entry)
        off += sz

    result["ae1"] = {
        "ext_hdr_len": ext_hdr_len,
        "header_version": header_ver,
        "ext_count": ext_count,
        "parsed_elements": len(elements),
        "walk_end": off,
        "elements": elements,
    }

    cpd_off = ext_hdr_len if data[ext_hdr_len : ext_hdr_len + 4] == b"$CPD" else data.find(b"$CPD")
    if cpd_off >= 0 and cpd_off + 20 <= len(data):
        cmagic, nmod, hver, ever, chlen, cksum, cname = struct.unpack_from("<4sIBBBB8s", data, cpd_off)
        cpd_entries: List[Dict[str, Any]] = []
        eoff = cpd_off + chlen
        manifest_abs = None
        for i in range(nmod):
            if eoff + (i + 1) * 24 > len(data):
                break
            ename, moff, mlen, mresv = struct.unpack_from("<12sIII", data, eoff + i * 24)
            name = ename.rstrip(b"\x00").decode("latin1", errors="replace")
            flags = (moff >> 24) & 0xFF
            rel = moff & 0x00FFFFFF
            abs_off = cpd_off + rel
            cpd_entries.append({
                "name": name,
                "rel_offset": f"0x{rel:x}",
                "file_offset": f"0x{abs_off:x}",
                "flags": f"0x{flags:02x}",
                "size": mlen,
                "reserved": f"0x{mresv:x}",
            })
            if name.endswith(".man"):
                manifest_abs = (abs_off, mlen)
            elif name.endswith(".met") and abs_off + mlen <= len(data) and mlen >= 24:
                met_type, met_sz, met_off, met_len1, met_len2, met_vendor = struct.unpack_from("<6I", data, abs_off)
                result["metadata_entry"] = {
                    "name": name,
                    "offset": f"0x{abs_off:x}",
                    "size": mlen,
                    "type": met_type,
                    "payload_len": met_len1,
                    "vendor_word": f"0x{met_vendor:08x}",
                }

        result["cpd"] = {
            "offset": f"0x{cpd_off:x}",
            "num_modules": nmod,
            "header_version": hver,
            "entry_version": ever,
            "header_len": chlen,
            "checksum": f"0x{cksum:02x}",
            "name_ascii": cname[:4].decode("latin1", errors="replace"),
            "name_raw_hex": cname.hex(),
            "entries": cpd_entries,
        }

        if manifest_abs and manifest_abs[0] + 0x80 <= len(data):
            ma, mlen = manifest_abs
            css_type, css_hlen_dw, css_hver, css_flags, css_vid, css_date_bcd, css_sz_dw = struct.unpack_from("<7I", data, ma)
            css: Dict[str, Any] = {
                "offset": f"0x{ma:x}",
                "size": mlen,
                "header_type": css_type,
                "header_len_bytes": css_hlen_dw * 4,
                "header_version": f"0x{css_hver:x}",
                "flags": f"0x{css_flags:x}",
                "vendor_id": f"0x{css_vid:04x}",
                "date_bcd": f"{css_date_bcd:08x}",
                "date_iso": f"{(css_date_bcd >> 16) & 0xffff:04x}-{(css_date_bcd >> 8) & 0xff:02x}-{css_date_bcd & 0xff:02x}",
                "total_size_bytes": css_sz_dw * 4,
            }
            if ma + 0x1C + 4 <= len(data) and data[ma + 0x1C : ma + 0x20] == b"$MN2":
                mn2_off = ma + 0x1C
                ver = struct.unpack_from("<4H", data, mn2_off + 8)
                compat = struct.unpack_from("<4H", data, mn2_off + 0x14)
                css["mn2_offset"] = f"0x{mn2_off:x}"
                css["fw_version_raw"] = f"{ver[0]}.{ver[1]}.{ver[2]}.{ver[3]}"
                css["hw_compat_u16"] = list(compat)
            if ma + 0x80 + 384 + 4 + 384 <= ma + mlen and ma + 0x384 <= len(data):
                mod_off = ma + 0x80
                exp_off = mod_off + 384
                sig_off = exp_off + 4
                exp_val = struct.unpack_from("<I", data, exp_off)[0]
                css["rsa3072_block"] = {
                    "modulus_offset": f"0x{mod_off:x}",
                    "modulus_bytes": 384,
                    "modulus_sha256_prefix": hashlib.sha256(data[mod_off : mod_off + 384]).hexdigest()[:16],
                    "exponent": exp_val,
                    "signature_offset": f"0x{sig_off:x}",
                    "signature_bytes": 384,
                    "signature_sha256_prefix": hashlib.sha256(data[sig_off : sig_off + 384]).hexdigest()[:16],
                    "block_end": f"0x{sig_off + 384:x}",
                }
            result["css_manifest"] = css

    return result


def diff_files(p1: Path, p2: Path) -> Dict[str, Any]:
    b1, b2 = p1.read_bytes(), p2.read_bytes()
    n = min(len(b1), len(b2))
    diffs = [i for i in range(n) if b1[i] != b2[i]]
    ranges = []
    if diffs:
        start = prev = diffs[0]
        for idx in diffs[1:]:
            if idx <= prev + 64:
                prev = idx
            else:
                ranges.append({"start": f"0x{start:x}", "end": f"0x{prev:x}", "span": prev - start + 1})
                start = prev = idx
        ranges.append({"start": f"0x{start:x}", "end": f"0x{prev:x}", "span": prev - start + 1})
    return {
        "file_a": p1.name,
        "size_a": len(b1),
        "file_b": p2.name,
        "size_b": len(b2),
        "differing_bytes_in_overlap": len(diffs),
        "size_delta": len(b2) - len(b1),
        "ranges": ranges,
    }


def main() -> int:
    ap = argparse.ArgumentParser(description="Inspect Intel ACE $AE1/$CPD/$MN2 firmware containers.")
    ap.add_argument("files", nargs="+", type=Path, help="Firmware or DSP library .bin file(s)")
    ap.add_argument("--json", action="store_true", help="Emit JSON output")
    ap.add_argument("--diff", action="store_true", help="Compare exactly two firmware files byte-by-byte")
    args = ap.parse_args()

    if args.diff:
        if len(args.files) != 2:
            ap.error("--diff requires exactly 2 files")
        d = diff_files(args.files[0], args.files[1])
        if args.json:
            print(json.dumps(d, indent=2))
        else:
            print(f"Diff {d['file_a']} ({d['size_a']}B) vs {d['file_b']} ({d['size_b']}B):")
            print(f"  Differing bytes in overlap: {d['differing_bytes_in_overlap']}, size delta: {d['size_delta']}")
            for r in d["ranges"]:
                print(f"  Range {r['start']}..{r['end']} ({r['span']} bytes)")
        return 0

    parsed = [parse_fw_container(p) for p in args.files]
    if args.json:
        print(json.dumps(parsed[0] if len(parsed) == 1 else parsed, indent=2))
        return 0

    for item in parsed:
        print(f"=== {item['file']} ({item['size']} bytes) ===")
        print(f"  SHA-256: {item['sha256']}")
        if "error" in item:
            print(f"  ERROR: {item['error']}")
            continue
        ae1 = item["ae1"]
        print(f"  $AE1: ext_hdr_len=0x{ae1['ext_hdr_len']:x} ({ae1['ext_hdr_len']}B), ver={ae1['header_version']}, elements={ae1['parsed_elements']}/{ae1['ext_count']}")
        if "cpd" in item:
            cpd = item["cpd"]
            print(f"  $CPD @{cpd['offset']}: name={cpd['name_ascii']!r} nmod={cpd['num_modules']} hver={cpd['header_version']} ever={cpd['entry_version']} hdr_len={cpd['header_len']} cksum={cpd['checksum']}")
            for e in cpd["entries"]:
                print(f"    - {e['name']:12s} file={e['file_offset']} rel={e['rel_offset']} size={e['size']} flags={e['flags']}")
        if "css_manifest" in item:
            css = item["css_manifest"]
            print(f"  CSS @{css['offset']}: vendor={css['vendor_id']} date={css['date_iso']} (BCD {css['date_bcd']}) fw_ver={css.get('fw_version_raw', '?')}")
            if "rsa3072_block" in css:
                rb = css["rsa3072_block"]
                print(f"  RSA-3072: mod@{rb['modulus_offset']} (sha256:{rb['modulus_sha256_prefix']}...) exp={rb['exponent']} sig@{rb['signature_offset']} (end {rb['block_end']})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
