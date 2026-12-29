#!/usr/bin/env python3
"""Controlled paired alternating A/B benchmark runner for GPU Metal/NVK audit.

Runs N paired rounds in AB / BA alternating order to cancel thermal and P-state drift,
verifies identical pixel hashes across every run, and writes JSON + Markdown tables.
"""
import argparse
import json
import os
import re
import statistics
import subprocess
import sys
from pathlib import Path

BASE_DIR = Path(__file__).resolve().parent

LINE_PATTERNS = [
    re.compile(r"wall=(?P<wall>[0-9.]+)\s+ms/frame\s+cpu=(?P<cpu>[0-9.]+)\s+ms/frame.*?(?:hash=(?P<hash>0x[0-9a-fA-F]+)|px=(?P<px>0x[0-9a-fA-F]+))"),
    re.compile(r"mode=\d+.*?wall=(?P<wall>[0-9.]+)\s+ms/frame\s+cpu=(?P<cpu>[0-9.]+)\s+ms/frame.*?hash=(?P<hash>0x[0-9a-fA-F]+)"),
]

def run_one(cmd, extra_env):
    env = os.environ.copy()
    env["NVMTL_PROCESS_ENV"] = "1"
    for k, v in extra_env.items():
        if v is None:
            env.pop(k, None)
        else:
            env[k] = str(v)
    p = subprocess.run(cmd, env=env, capture_output=True, text=True, check=True)
    out = p.stdout
    for pat in LINE_PATTERNS:
        m = pat.search(out)
        if m:
            h = m.groupdict().get("hash") or m.groupdict().get("px")
            return float(m.group("wall")), float(m.group("cpu")), h, out.strip()
    raise RuntimeError(f"Could not parse benchmark output:\nSTDOUT:\n{out}\nSTDERR:\n{p.stderr}")

def run_ab(name, cmd, env_a, env_b, rounds=5):
    a_wall, a_cpu, b_wall, b_cpu = [], [], [], []
    hashes_a, hashes_b = set(), set()
    for r in range(rounds):
        order = ("A", "B") if (r % 2 == 0) else ("B", "A")
        for tag in order:
            w, c, h, _ = run_one(cmd, env_a if tag == "A" else env_b)
            if tag == "A":
                a_wall.append(w); a_cpu.append(c); hashes_a.add(h)
            else:
                b_wall.append(w); b_cpu.append(c); hashes_b.add(h)
    ma_w, mb_w = statistics.median(a_wall), statistics.median(b_wall)
    ma_c, mb_c = statistics.median(a_cpu), statistics.median(b_cpu)
    dw = (mb_w - ma_w) / ma_w * 100.0 if ma_w else 0.0
    dc = (mb_c - ma_c) / ma_c * 100.0 if ma_c else 0.0
    hash_match = (len(hashes_a) == 1 and hashes_a == hashes_b)
    res = {
        "name": name,
        "rounds": rounds,
        "a_wall_med": round(ma_w, 4),
        "b_wall_med": round(mb_w, 4),
        "wall_delta_pct": round(dw, 2),
        "a_wall_all": [round(x, 3) for x in a_wall],
        "b_wall_all": [round(x, 3) for x in b_wall],
        "a_cpu_med": round(ma_c, 4),
        "b_cpu_med": round(mb_c, 4),
        "cpu_delta_pct": round(dc, 2),
        "hashes_a": sorted(hashes_a),
        "hashes_b": sorted(hashes_b),
        "hash_exact_match": hash_match,
    }
    mark = "OK" if hash_match else "HASH_DIFF!"
    print(f"{name:52s} | wall: {ma_w:7.3f} -> {mb_w:7.3f} ms ({dw:+6.2f}%) | cpu: {ma_c:6.3f} -> {mb_c:6.3f} ms ({dc:+6.2f}%) | {mark}", flush=True)
    return res

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--suite", choices=["layer1", "driver", "ablation"], default="layer1")
    ap.add_argument("--rounds", type=int, default=5)
    ap.add_argument("--out", default=str(BASE_DIR / "ab_layer1.json"))
    ap.add_argument("--drv-a", default=str(BASE_DIR / "work-stock/NVMTLDriver"))
    ap.add_argument("--drv-b", default=str(BASE_DIR / "work-patched/NVMTLDriver"))
    args = ap.parse_args()

    rb_live = [str(BASE_DIR / "rb_live_bench"), "35", "5"]
    rb_m0   = [str(BASE_DIR / "bench_rb_metal"), "30", "5", "0"]
    rb_m1   = [str(BASE_DIR / "bench_rb_metal"), "25", "5", "1"]
    rb_m2   = [str(BASE_DIR / "bench_rb_metal"), "12", "3", "2"]
    ci_blur = [str(BASE_DIR / "bench_ci_blur"), "25", "5"]
    iosurf  = [str(BASE_DIR / "bench_iosurface_wrap"), "60", "10"]

    results = []
    if args.suite == "layer1":
        tests = [
            # 1. IOSurface import cache
            ("SURF_IMPORT_CACHE=1 [iosurf]", iosurf, {}, {"NVMTL_SURF_IMPORT_CACHE": "1"}),
            ("SURF_IMPORT_CACHE+HOST_PAGES [iosurf]", iosurf, {}, {"NVMTL_SURF_IMPORT_CACHE": "1", "NVMTL_HOST_PAGES_SHARE": "1"}),
            ("SURF_IMPORT_CACHE+PLANE_SEED [iosurf]", iosurf, {}, {"NVMTL_SURF_IMPORT_CACHE": "1", "NVMTL_PLANE_SEED": "1"}),
            # 2. NO_ORDER_BARRIER
            ("NO_ORDER_BARRIER=1 [rb_live]", rb_live, {}, {"NVMTL_NO_ORDER_BARRIER": "1"}),
            ("NO_ORDER_BARRIER=1 [metal m0 comb]", rb_m0, {}, {"NVMTL_NO_ORDER_BARRIER": "1"}),
            ("NO_ORDER_BARRIER=1 [metal m1 cpu]", rb_m1, {}, {"NVMTL_NO_ORDER_BARRIER": "1"}),
            ("NO_ORDER_BARRIER=1 [metal m2 gpu]", rb_m2, {}, {"NVMTL_NO_ORDER_BARRIER": "1"}),
            ("NO_ORDER_BARRIER=1 [ci_blur]", ci_blur, {}, {"NVMTL_NO_ORDER_BARRIER": "1"}),
            # 3. IMAGE_LAYOUT_GENERAL
            ("IMAGE_LAYOUT_GENERAL=1 [rb_live]", rb_live, {}, {"NVMTL_IMAGE_LAYOUT_GENERAL": "1"}),
            ("IMAGE_LAYOUT_GENERAL=1 [metal m0]", rb_m0, {}, {"NVMTL_IMAGE_LAYOUT_GENERAL": "1"}),
            ("IMAGE_LAYOUT_GENERAL=1 [ci_blur]", ci_blur, {}, {"NVMTL_IMAGE_LAYOUT_GENERAL": "1"}),
            # 4. NO_ORDER_BARRIER + IMAGE_LAYOUT_GENERAL
            ("NO_ORDER+LAYOUT_GEN [rb_live]", rb_live, {}, {"NVMTL_NO_ORDER_BARRIER": "1", "NVMTL_IMAGE_LAYOUT_GENERAL": "1"}),
            ("NO_ORDER+LAYOUT_GEN [metal m0]", rb_m0, {}, {"NVMTL_NO_ORDER_BARRIER": "1", "NVMTL_IMAGE_LAYOUT_GENERAL": "1"}),
            ("NO_ORDER+LAYOUT_GEN [ci_blur]", ci_blur, {}, {"NVMTL_NO_ORDER_BARRIER": "1", "NVMTL_IMAGE_LAYOUT_GENERAL": "1"}),
            # 5. PRIVATE_POOL + IMAGE_POOL
            ("PRIVATE+IMAGE_POOL=1 [rb_live]", rb_live, {}, {"NVMTL_PRIVATE_POOL": "1", "NVMTL_IMAGE_POOL": "1"}),
            ("PRIVATE+IMAGE_POOL=1 [ci_blur]", ci_blur, {}, {"NVMTL_PRIVATE_POOL": "1", "NVMTL_IMAGE_POOL": "1"}),
            # 6. DESC_BATCH=8
            ("DESC_BATCH=8 [rb_live]", rb_live, {}, {"NVMTL_DESC_BATCH": "8"}),
            ("DESC_BATCH=8 [metal m1 cpu]", rb_m1, {}, {"NVMTL_DESC_BATCH": "8"}),
            ("DESC_BATCH=8 [ci_blur]", ci_blur, {}, {"NVMTL_DESC_BATCH": "8"}),
            # 7. GDQ_RES=1
            ("GDQ_RES=1 [rb_live]", rb_live, {}, {"NVMTL_GDQ_RES": "1"}),
            ("GDQ_RES=1 [ci_blur]", ci_blur, {}, {"NVMTL_GDQ_RES": "1"}),
            # 8. NVRM_EVENT_WAIT=0 vs live 1
            ("EVENT_WAIT 1->0 [rb_live]", rb_live, {"NVRM_EVENT_WAIT": "1"}, {"NVRM_EVENT_WAIT": "0"}),
            ("EVENT_WAIT 1->0 [ci_blur]", ci_blur, {"NVRM_EVENT_WAIT": "1"}, {"NVRM_EVENT_WAIT": "0"}),
            ("EVENT_WAIT 1->0 [metal m0]", rb_m0, {"NVRM_EVENT_WAIT": "1"}, {"NVRM_EVENT_WAIT": "0"}),
            # 9. ASYNC_TEX_UPLOAD=1
            ("ASYNC_TEX_UPLOAD=1 [rb_live]", rb_live, {}, {"NVMTL_ASYNC_TEX_UPLOAD": "1"}),
            ("ASYNC_TEX_UPLOAD=1 [ci_blur]", ci_blur, {}, {"NVMTL_ASYNC_TEX_UPLOAD": "1"}),
            # 10. NVK_CMDMEM_RECYCLE=1
            ("NVK_CMDMEM_RECYCLE=1 [rb_live]", rb_live, {}, {"NVK_CMDMEM_RECYCLE": "1"}),
            ("NVK_CMDMEM_RECYCLE=1 [metal m1]", rb_m1, {}, {"NVK_CMDMEM_RECYCLE": "1"}),
        ]
        for name, cmd, ea, eb in tests:
            results.append(run_ab(name, cmd, ea, eb, rounds=args.rounds))
    elif args.suite == "driver":
        env_a = {"RB_DRIVER": args.drv_a, "BENCH_DRIVER": args.drv_a}
        env_b = {"RB_DRIVER": args.drv_b, "BENCH_DRIVER": args.drv_b}
        tests = [
            ("DRIVER A/B [rb_live 3200x2000]", rb_live, env_a, env_b),
            ("DRIVER A/B [metal m0 combined]", rb_m0, env_a, env_b),
            ("DRIVER A/B [metal m1 640-draw CPU]", rb_m1, env_a, env_b),
            ("DRIVER A/B [metal m2 8-pass GPU]", rb_m2, env_a, env_b),
            ("DRIVER A/B [iosurf_wrap default]", iosurf, env_a, env_b),
            ("DRIVER A/B [iosurf_wrap +IC]", iosurf, {**env_a, "NVMTL_SURF_IMPORT_CACHE": "1"}, {**env_b, "NVMTL_SURF_IMPORT_CACHE": "1"}),
            ("DRIVER A/B [rb_live +NO_ORDER+LGEN]", rb_live,
             {**env_a, "NVMTL_NO_ORDER_BARRIER": "1", "NVMTL_IMAGE_LAYOUT_GENERAL": "1"},
             {**env_b, "NVMTL_NO_ORDER_BARRIER": "1", "NVMTL_IMAGE_LAYOUT_GENERAL": "1"}),
        ]
        for name, cmd, ea, eb in tests:
            results.append(run_ab(name, cmd, ea, eb, rounds=args.rounds))
    else:
        # Component ablation: isolate P1-P6 (NO_IMGREUSE=1) vs P7 (image park) vs P5 (set recycle)
        env_s = {"RB_DRIVER": args.drv_a, "BENCH_DRIVER": args.drv_a}
        env_p = {"RB_DRIVER": args.drv_b, "BENCH_DRIVER": args.drv_b}
        tests = [
            ("ABLATE stock vs P1-P6 (no imgpark) [rb_live]", rb_live, env_s, {**env_p, "NVMTL_NO_IMGREUSE": "1"}),
            ("ABLATE P1-P6 vs P1-P7 (+imgpark)   [rb_live]", rb_live, {**env_p, "NVMTL_NO_IMGREUSE": "1"}, env_p),
            ("ABLATE stock vs P1-P6 (no imgpark) [metal m1]", rb_m1, env_s, {**env_p, "NVMTL_NO_IMGREUSE": "1"}),
            ("ABLATE no-set-rec vs +set-rec      [metal m1]", rb_m1, {**env_p, "NVMTL_NO_SET_RECYCLE": "1"}, env_p),
            ("ABLATE no-set-rec vs +set-rec      [rb_live]", rb_live, {**env_p, "NVMTL_NO_SET_RECYCLE": "1"}, env_p),
        ]
        for name, cmd, ea, eb in tests:
            results.append(run_ab(name, cmd, ea, eb, rounds=args.rounds))

    Path(args.out).write_text(json.dumps(results, indent=2), encoding="utf-8")
    print(f"\nSaved {len(results)} paired A/B results to {args.out}")

if __name__ == "__main__":
    main()
