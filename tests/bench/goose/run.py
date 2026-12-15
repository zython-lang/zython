#!/usr/bin/env python3
"""Zython against Codon and CPython on goose's sixteen benchmarks.

The programs are Python ports of the idiomatic C++ rows of goose's suite
(github.com/aardappel/goose, bench/cpp, Apache-2.0): same xorshift64 input,
same printed checksums as the C++ (checked when they were ported). Measured
as goose measures (bench/summary.md): the whole process, best of 3 runs after
2 warm-ups, wall time and peak memory (maxrss), and the geometric mean of the
ratios.

    tests/bench/goose/run.py [--size small|medium|large] [--only a,b]
                             [--no-python] [--no-codon] [--reps 3] [--warm 2]

Each program's output must be CPython's (with --no-python, Zython's is the
reference for Codon). Codon's int is 64 bits, so a program that relies on
Python's integers (the masked u64 arithmetic of the input generator) may
print something else there: that row is marked and left out of its mean.
"""
import argparse
import math
import os
import shutil
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", "..", ".."))

# goose's sizes (bench/run_bench.py): small fits in cache, large does not.
SIZES = {
    "sum": (1000000, 16000000, 128000000),
    "push": (1000000, 16000000, 64000000),
    "strlist": (200000, 2000000, 8000000),
    "records": (500000, 4000000, 16000000),
    "tree": (16, 20, 24),
    "interp": (16, 20, 24),
    "graph": (100000, 500000, 2000000),
    "words": (500000, 4000000, 16000000),
    "particles": (100000, 1000000, 4000000),
    "sexp": (20000, 100000, 300000),
    "lru": (2000000, 8000000, 32000000),
    "scene": (12, 14, 16),
    "calc": (100000, 400000, 1600000),
    "bintrees": (15, 17, 19),
    "respond": (100000, 400000, 1600000),
    "blur": (1024, 2048, 8192),
}


def run_once(cmd):
    """Wall seconds, peak resident MB and stdout of one run of `cmd`."""
    t0 = time.perf_counter()
    p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    out = p.stdout.read()
    _, status, ru = os.wait4(p.pid, 0)
    dt = time.perf_counter() - t0
    if os.waitstatus_to_exitcode(status) != 0:
        return None, None, out
    return dt, ru.ru_maxrss / 1024.0, out


def measure(cmd, reps, warm):
    for _ in range(warm):
        run_once(cmd)
    best_t, best_m, out = None, None, b""
    for _ in range(reps):
        t, m, o = run_once(cmd)
        if t is None:
            return None, None, o
        out = o
        best_t = t if best_t is None else min(best_t, t)
        best_m = m if best_m is None else min(best_m, m)
    return best_t, best_m, out


def build_zython(zy, src, work):
    env = dict(os.environ, ZY_OPT="ReleaseFast")
    r = subprocess.run([zy, "build", src], cwd=work, env=env, capture_output=True)
    exe = os.path.join(work, "zy-out", "program")
    if r.returncode != 0 or not os.path.exists(exe):
        return None, r.stderr.decode(errors="replace")[-400:]
    dst = os.path.join(work, os.path.basename(src)[:-3] + ".zy")
    shutil.copy(exe, dst)
    return dst, ""


def build_codon(codon, src, work):
    dst = os.path.join(work, os.path.basename(src)[:-3] + ".codon")
    r = subprocess.run([codon, "build", "-release", "-o", dst, src], capture_output=True)
    if r.returncode != 0:
        return None, r.stderr.decode(errors="replace")[-400:]
    return dst, ""


def gmean(xs):
    xs = [x for x in xs if x and x > 0]
    return math.exp(sum(math.log(x) for x in xs) / len(xs)) if xs else float("nan")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--size", default="small", choices=["small", "medium", "large"])
    ap.add_argument("--only", default="")
    ap.add_argument("--no-python", action="store_true")
    ap.add_argument("--no-codon", action="store_true")
    ap.add_argument("--reps", type=int, default=3)
    ap.add_argument("--warm", type=int, default=2)
    ap.add_argument("--zy", default=os.path.join(ROOT, "zig-out", "bin", "zy"))
    args = ap.parse_args()
    si = ["small", "medium", "large"].index(args.size)
    codon = None if args.no_codon else (os.environ.get("CODON") or shutil.which("codon"))
    work = os.path.join(HERE, ".build")
    os.makedirs(work, exist_ok=True)
    names = [n for n in SIZES if not args.only or n in args.only.split(",")]

    print(f"size: {args.size}   best of {args.reps} after {args.warm} warm-ups   (s, MB)")
    hdr = f"{'bench':10} {'N':>9} {'zython':>8} {'MB':>6}"
    if codon:
        hdr += f" {'codon':>8} {'MB':>6} {'z/c':>6}"
    if not args.no_python:
        hdr += f" {'python':>8} {'MB':>6} {'py/z':>6}"
    print(hdr + "  output")
    zc_t, zc_m, pz_t, pz_m = [], [], [], []
    for name in names:
        src = os.path.join(HERE, name + ".py")
        n = str(SIZES[name][si])
        zexe, err = build_zython(args.zy, src, work)
        if zexe is None:
            print(f"{name:10} {n:>9} zython build failed: {err.strip().splitlines()[-1:]}")
            continue
        zt, zm, zout = measure([zexe, n], args.reps, args.warm)
        ref = None
        line = f"{name:10} {n:>9} {zt or 0:8.3f} {zm or 0:6.0f}"
        status = []
        if not args.no_python:
            pt, pm, pout = measure([sys.executable, src, n], 1, 0)
            ref = pout
            if zout != pout:
                status.append("ZYTHON!=PY")
        if ref is None:
            ref = zout
        if codon:
            cexe, err = build_codon(codon, src, work)
            if cexe is None:
                line += f" {'build!':>8} {'':6} {'':6}"
                status.append("codon build failed")
            else:
                ct, cm, cout = measure([cexe, n], args.reps, args.warm)
                same = cout == ref
                line += f" {ct or 0:8.3f} {cm or 0:6.0f} {(zt / ct) if (zt and ct) else 0:6.2f}"
                if same and zt and ct:
                    zc_t.append(zt / ct)
                    zc_m.append(zm / cm)
                else:
                    status.append("codon output differs")
        if not args.no_python:
            line += f" {pt or 0:8.3f} {pm or 0:6.0f} {(pt / zt) if (zt and pt) else 0:6.2f}"
            if zt and pt and zout == pout:
                pz_t.append(pt / zt)
                pz_m.append(pm / zm)
        print(line + "  " + (", ".join(status) or "="), flush=True)
    if zc_t:
        print(f"\nzython/codon: time {gmean(zc_t):.2f}x  memory {gmean(zc_m):.2f}x   (geometric means, <1 is better)")
    if pz_t:
        print(f"python/zython: time {gmean(pz_t):.2f}x  memory {gmean(pz_m):.2f}x   (geometric means, >1 is Zython ahead)")


main()
