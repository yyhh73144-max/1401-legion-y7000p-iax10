#!/usr/bin/env python3
"""Parse Intel IntcOEDTopology.xml and binary IntcOEDTopology.oec files."""

from __future__ import annotations

import argparse
import hashlib
import json
import struct
import sys
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Any, Dict, List, Optional

OEC_HEADER_SIZE = 17
OEC_PATH_STRIDE = 0x674   # 1652 bytes
OEC_STREAM_STRIDE = 0xAE  # 174 bytes


def parse_xml(path: Path) -> Dict[str, Any]:
    raw = path.read_bytes()
    root = ET.fromstring(raw)
    paths: List[Dict[str, Any]] = []
    for p in root.findall("Path"):
        caps = p.find("Caps")
        nodes = []
        for n in p.findall("Node"):
            inq = n.find("InQueue")
            outq = n.find("OutQueue")
            nodes.append({
                "id": int(n.attrib["Id"]),
                "module_type": n.attrib.get("ModuleType", ""),
                "optional": n.attrib.get("Optional", "false") == "true",
                "in_queue": inq.attrib.get("entryType", "") if inq is not None else "",
                "out_queue": outq.attrib.get("entryType", "") if outq is not None else "",
                "in_modes": [m.attrib.get("Name", "") for m in n.findall("InMode")],
                "out_modes": [m.attrib.get("Name", "") for m in n.findall("OutMode")],
            })
        paths.append({
            "idx": int(p.attrib["Idx"]),
            "id": p.attrib["Id"],
            "name": p.attrib.get("Name", ""),
            "caps": dict(caps.attrib) if caps is not None else {},
            "nodes": nodes,
        })

    streams: List[Dict[str, Any]] = []
    for s in root.findall("Stream"):
        st = s.find("StreamType")
        conns = []
        for c in s.findall("Connection"):
            src = c.find("SrcPath")
            dst = c.find("DstPath")
            conns.append({
                "src": src.attrib.get("Id", "") if src is not None else "",
                "src_optional": src.attrib.get("Optional", "false") == "true" if src is not None else False,
                "dst": dst.attrib.get("Id", "") if dst is not None else "",
                "dst_optional": dst.attrib.get("Optional", "false") == "true" if dst is not None else False,
            })
        # Handle direct SrcPath/DstPath children (if no <Connection> wrapper)
        if not conns:
            srcs = s.findall("SrcPath")
            dsts = s.findall("DstPath")
            for src, dst in zip(srcs, dsts):
                conns.append({
                    "src": src.attrib.get("Id", ""),
                    "src_optional": src.attrib.get("Optional", "false") == "true",
                    "dst": dst.attrib.get("Id", ""),
                    "dst_optional": dst.attrib.get("Optional", "false") == "true",
                })
        streams.append({
            "idx": int(s.attrib["Idx"]),
            "id": s.attrib["Id"],
            "name": s.attrib.get("Name", ""),
            "handle_path": s.attrib.get("HandlePath", ""),
            "stream_type": dict(st.attrib) if st is not None else {},
            "connections": conns,
        })

    def collect_modes(tag: str) -> List[Dict[str, str]]:
        el = root.find(tag)
        if el is None:
            return []
        return [dict(m.attrib) for m in el.findall("Mode")]

    def collect_pipes(tag: str) -> List[Dict[str, str]]:
        el = root.find(tag)
        if el is None:
            return []
        return [dict(m.attrib) for m in el.findall("Pipe")]

    return {
        "file": path.name,
        "size": len(raw),
        "sha256": hashlib.sha256(raw).hexdigest(),
        "version": root.attrib.get("Version"),
        "build_version": root.attrib.get("BuildVersion"),
        "platform": root.attrib.get("PlatformName"),
        "path_count": len(paths),
        "stream_count": len(streams),
        "paths": paths,
        "streams": streams,
        "render_modes": collect_modes("RenderModes"),
        "capture_modes": collect_modes("CaptureModes"),
        "render_pipes": collect_pipes("RenderPipes"),
        "capture_pipes": collect_pipes("CapturePipes"),
    }


def parse_oec(path: Path) -> Dict[str, Any]:
    data = path.read_bytes()
    if len(data) < OEC_HEADER_SIZE:
        raise ValueError(f"OEC file too small: {len(data)} bytes")
    ver, reserved, max_paths, max_nodes, max_streams, u5, u6, u7, pad = struct.unpack_from("<BBBBBBBBB", data, 0)
    num_streams, num_paths = struct.unpack_from("<II", data, 9)
    expected_size = OEC_HEADER_SIZE + max_paths * OEC_PATH_STRIDE + max_streams * OEC_STREAM_STRIDE

    paths: List[Dict[str, Any]] = []
    streams: List[Dict[str, Any]] = []
    if expected_size == len(data):
        for i in range(max_paths):
            off = OEC_HEADER_SIZE + i * OEC_PATH_STRIDE
            rec = data[off : off + OEC_PATH_STRIDE]
            name = rec[:64].rstrip(b"\x00").decode("ascii", errors="replace")
            if name or any(rec[64:]):
                paths.append({
                    "slot": i,
                    "offset": f"0x{off:x}",
                    "name": name,
                    "flags_hex": rec[64:72].hex(),
                })
        sb = OEC_HEADER_SIZE + max_paths * OEC_PATH_STRIDE
        for i in range(max_streams):
            off = sb + i * OEC_STREAM_STRIDE
            rec = data[off : off + OEC_STREAM_STRIDE]
            name = rec[:64].rstrip(b"\x00").decode("ascii", errors="replace")
            if name or any(rec[64:]):
                streams.append({
                    "slot": i,
                    "offset": f"0x{off:x}",
                    "name": name,
                    "meta_hex": rec[64:84].hex(),
                })

    return {
        "file": path.name,
        "size": len(data),
        "sha256": hashlib.sha256(data).hexdigest(),
        "header": {
            "version": ver,
            "reserved": reserved,
            "max_paths": max_paths,
            "max_nodes_per_path": max_nodes,
            "max_streams": max_streams,
            "header_dims_u8": [u5, u6, u7],
            "pad": pad,
            "num_streams": num_streams,
            "num_paths": num_paths,
        },
        "expected_size": expected_size,
        "size_matches_layout": expected_size == len(data),
        "populated_path_slots": len(paths),
        "populated_stream_slots": len(streams),
        "paths": paths,
        "streams": streams,
    }


def cross_check(xml_data: Optional[Dict[str, Any]], oec_data: Optional[Dict[str, Any]]) -> Dict[str, Any]:
    if not xml_data or not oec_data:
        return {}
    xml_path_names = {p["idx"]: p["name"] for p in xml_data["paths"] if p["name"]}
    oec_path_names = {p["slot"]: p["name"] for p in oec_data["paths"] if p["name"]}
    mismatches = []
    for idx, xname in sorted(xml_path_names.items()):
        oname = oec_path_names.get(idx)
        if oname != xname:
            mismatches.append({"slot": idx, "xml": xname, "oec": oname})
    return {
        "xml_path_count": xml_data["path_count"],
        "oec_declared_paths": oec_data["header"]["num_paths"],
        "xml_stream_count": xml_data["stream_count"],
        "oec_declared_streams": oec_data["header"]["num_streams"],
        "path_name_mismatches": mismatches,
        "dmic_streams_xml": [s["id"] for s in xml_data["streams"] if s["stream_type"].get("Link") == "eLinkPDM"],
    }


def main() -> int:
    ap = argparse.ArgumentParser(description="Parse Intel IntcOEDTopology.xml and .oec files.")
    ap.add_argument("--xml", type=Path, help="Path to IntcOEDTopology.xml")
    ap.add_argument("--oec", type=Path, help="Path to IntcOEDTopology.oec")
    ap.add_argument("--json", action="store_true", help="Emit JSON output")
    args = ap.parse_args()
    if not args.xml and not args.oec:
        ap.error("Provide at least one of --xml or --oec")

    out: Dict[str, Any] = {}
    xml_data = parse_xml(args.xml) if args.xml else None
    oec_data = parse_oec(args.oec) if args.oec else None
    if xml_data:
        out["xml"] = xml_data
    if oec_data:
        out["oec"] = oec_data
    if xml_data and oec_data:
        out["cross_check"] = cross_check(xml_data, oec_data)

    if args.json:
        print(json.dumps(out, indent=2))
        return 0

    if xml_data:
        print(f"=== XML: {xml_data['file']} ({xml_data['size']}B) v{xml_data['version']} build={xml_data['build_version']} platform={xml_data['platform']} ===")
        print(f"  Paths: {xml_data['path_count']}, Streams: {xml_data['stream_count']}")
        print("  PDM/DMIC paths & streams:")
        for p in xml_data["paths"]:
            if "dmic" in p["name"].lower() or "dmic" in p["id"].lower():
                nodes = " -> ".join(n["module_type"] for n in p["nodes"])
                print(f"    Path[{p['idx']}] {p['id']} ({p['name']}): {nodes}")
        for s in xml_data["streams"]:
            if s["stream_type"].get("Link") == "eLinkPDM":
                print(f"    Stream[{s['idx']}] {s['id']} handle={s['handle_path']} pipe={s['stream_type'].get('Pipe')}")
    if oec_data:
        h = oec_data["header"]
        print(f"=== OEC: {oec_data['file']} ({oec_data['size']}B) layout_ok={oec_data['size_matches_layout']} ===")
        print(f"  Header: ver={h['version']} max_paths={h['max_paths']} max_nodes={h['max_nodes_per_path']} max_streams={h['max_streams']} num_paths={h['num_paths']} num_streams={h['num_streams']}")
        print(f"  Populated slots: paths={oec_data['populated_path_slots']}, streams={oec_data['populated_stream_slots']}")
    if "cross_check" in out:
        cc = out["cross_check"]
        print(f"=== Cross-check: path_name_mismatches={len(cc['path_name_mismatches'])}, dmic_streams={cc['dmic_streams_xml']} ===")
    return 0


if __name__ == "__main__":
    sys.exit(main())
