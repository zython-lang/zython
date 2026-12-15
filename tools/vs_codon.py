#!/usr/bin/env python3
"""Speed of Zython against Codon (and CPython) on Codon's own benchmarks.

Each benchmark is the plain-Python version from Codon's `bench/codon/`
folder, compiled unchanged by both compilers (`codon build -release` and
`zy build`). Each binary runs `--runs` times; the table shows the best wall
time, CPython's time for reference, and Zython's speed relative to Codon.

Usage:
    tools/vs_codon.py [--codon PATH] [--zy PATH] [--bench DIR] [--runs N]
                      [--no-cpython] [NAME ...]

Builds take the build lock (flock /tmp/zython-build.lock), so they never
overlap a suite run.
"""
import argparse
import os
import shutil
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LOCK = "/tmp/zython-build.lock"

# name -> arguments (as in Codon's bench/run.sh)
BENCHES = {
    "binary_trees": ["20"],
    "chaos": ["/dev/null"],
    "fannkuch": ["11"],
    "float": [],
    "go": [],
    "mandelbrot": [],
    "nbody": ["10000000"],
    "set_partition": ["15"],
    "spectral_norm": [],
    "primes": ["100000"],
    "sum": [],
}


def sh(cmd, cwd, timeout=1800):
    p = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, errors="replace", timeout=timeout)
    return p.returncode, p.stdout + p.stderr


def best_time(cmd, cwd, runs, timeout=600):
    best = None
    out = ""
    for _ in range(runs):
        t0 = time.perf_counter()
        try:
            p = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, errors="replace", timeout=timeout)
        except subprocess.TimeoutExpired:
            return None, "<timeout>"
        dt = time.perf_counter() - t0
        if p.returncode != 0:
            return None, (p.stdout + p.stderr)[-300:]
        out = p.stdout
        best = dt if best is None else min(best, dt)
    return best, out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--codon", default=os.path.join(ROOT, ".research/codon-bin/codon-deploy-linux-x86_64/bin/codon"))
    ap.add_argument("--zy", default=os.path.join(ROOT, "zig-out/bin/zy"))
    ap.add_argument("--bench", default=os.path.join(ROOT, ".research/codon/codon-develop/bench/codon"))
    ap.add_argument("--work", default=os.path.join(ROOT, ".work/vs_codon"))
    ap.add_argument("--runs", type=int, default=3)
    ap.add_argument("--no-cpython", action="store_true")
    ap.add_argument("names", nargs="*")
    a = ap.parse_args()
    names = a.names or list(BENCHES)
    os.makedirs(a.work, exist_ok=True)
    rows = []
    for name in names:
        args = BENCHES.get(name, [])
        src = os.path.join(a.bench, name + ".py")
        if not os.path.exists(src):
            print(f"{name}: no .py version, skipped")
            continue
        d = os.path.join(a.work, name)
        os.makedirs(d, exist_ok=True)
        shutil.copy(src, os.path.join(d, name + ".py"))
        rc, out = sh(["flock", "-o", LOCK, a.codon, "build", "-release", name + ".py", "-o", "codon.exe"], d)
        codon_ok = rc == 0
        rc, zout = sh(["flock", "-o", LOCK, a.zy, "build", name + ".py"], d)
        zy_exe = os.path.join(d, "zy-out", "program")
        zy_ok = rc == 0 and os.path.exists(zy_exe)
        ct, cout = best_time(["./codon.exe"] + args, d, a.runs) if codon_ok else (None, out[-300:])
        zt, zrun = best_time([zy_exe] + args, d, a.runs) if zy_ok else (None, zout[-300:])
        pt = None
        if not a.no_cpython:
            pt, pout = best_time([sys.executable, name + ".py"] + args, d, 1, timeout=900)
        same = ct is not None and zt is not None and cout.strip() == zrun.strip()
        rows.append((name, pt, ct, zt, same))
        def f(x):
            return f"{x:8.3f}s" if x is not None else "    fail "
        ratio = f"{ct / zt:6.2f}x" if ct and zt else "   -   "
        print(f"{name:15s} cpython {f(pt)}  codon {f(ct)}  zy {f(zt)}  zy vs codon {ratio}  {'same output' if same else 'OUTPUT DIFFERS' if ct and zt else ''}", flush=True)
        if zt is None:
            print("   zy:", zrun.strip().splitlines()[-1] if zrun.strip() else "")
        if ct is None:
            print("   codon:", cout.strip().splitlines()[-1] if cout.strip() else "")
    both = [(c, z) for _, _, c, z, _ in rows if c and z]
    if both:
        import math
        geo = math.exp(sum(math.log(c / z) for c, z in both) / len(both))
        print(f"\ngeometric mean, Codon time / Zython time: {geo:.2f}x over {len(both)} benchmarks (>1: Zython faster)")


if __name__ == "__main__":
    main()
