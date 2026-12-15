#!/usr/bin/env python3
"""Parity with CPython's own test suite (`Lib/test`), compiled unchanged.

For each `test_*.py` module (or `test_*/` package) it runs the module with
CPython and with `zy run`, parses unittest's summary ("Ran N tests",
"FAILED (failures=a, errors=b, skipped=c)") and records, per module, whether
zy compiled it and how many tests passed. The result is a TSV plus a summary
table: the parity metric for "every real Python program works".

Usage:
    tools/cpython_parity.py [--lib DIR] [--zy PATH] [--out DIR] [--jobs-lock FILE]
                            [--timeout SECONDS] [--exact] [PATTERN ...]

PATTERN filters module names (substring match, or whole names with --exact). `--lib` is the `Lib`
directory of a CPython 3.14 checkout (default: .research/cpython-3.14.7/Lib).
Every zy run takes the build lock (flock) and a memory cap, so it never
overlaps a full suite run.
"""
import argparse
import os
import re
import resource
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

RAN = re.compile(r"^Ran (\d+) tests? in", re.M)
COUNTS = re.compile(r"(failures|errors|skipped|expected failures|unexpected successes)=(\d+)")


def summary(text):
    """(ran, failed, skipped) from unittest output, or None if it never finished."""
    m = RAN.findall(text)
    if not m:
        return None
    ran = sum(int(x) for x in m)
    failed = skipped = 0
    for line in text.splitlines():
        if line.startswith("FAILED") or line.startswith("OK"):
            for k, v in COUNTS.findall(line):
                if k in ("failures", "errors", "unexpected successes"):
                    failed += int(v)
                elif k == "skipped":
                    skipped += int(v)
    return ran, failed, skipped


def limit_memory():
    cap = 4_000_000_000
    resource.setrlimit(resource.RLIMIT_AS, (cap, cap))


def run(cmd, cwd, timeout, lock=None):
    if lock:
        cmd = ["flock", "-o", lock] + cmd
    t0 = time.time()
    try:
        p = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, errors="replace",
                           timeout=timeout, preexec_fn=limit_memory)
        out, rc = p.stdout + p.stderr, p.returncode
    except subprocess.TimeoutExpired as e:
        out = ((e.stdout or b"").decode(errors="replace") if isinstance(e.stdout, bytes) else (e.stdout or "")) + "\n<timeout>"
        rc = -9
    return out, rc, time.time() - t0


def modules(lib, patterns, exact=False):
    tdir = os.path.join(lib, "test")
    names = []
    for n in sorted(os.listdir(tdir)):
        if n.startswith("test_") and n.endswith(".py"):
            names.append(n[:-3])
        elif n.startswith("test_") and os.path.isdir(os.path.join(tdir, n)) and \
                os.path.exists(os.path.join(tdir, n, "__init__.py")):
            names.append(n)
    if patterns:
        names = [n for n in names if any((p == n) if exact else (p in n) for p in patterns)]
    return names


def first_error(text):
    for line in text.splitlines():
        if line.startswith("error:") or "Error" in line or line.startswith("note:"):
            return line.strip()[:160]
    return text.strip().splitlines()[-1][:160] if text.strip() else ""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--lib", default=os.path.join(ROOT, ".research/cpython-3.14.7/Lib"))
    ap.add_argument("--zy", default=os.path.join(ROOT, "zig-out/bin/zy"))
    ap.add_argument("--out", default=os.path.join(ROOT, ".work/parity"))
    ap.add_argument("--jobs-lock", default="/tmp/zython-build.lock")
    ap.add_argument("--timeout", type=int, default=900)
    ap.add_argument("--exact", action="store_true", help="PATTERNs are whole module names (test_re, not test_regrtest)")
    ap.add_argument("patterns", nargs="*")
    a = ap.parse_args()
    os.makedirs(os.path.join(a.out, "logs"), exist_ok=True)
    tsv = os.path.join(a.out, "results.tsv")
    rows = []
    for name in modules(a.lib, a.patterns, a.exact):
        py_out, _, py_t = run([sys.executable, "-m", "unittest", "test." + name], a.lib, a.timeout)
        # zy resolves imports from the directory of the program, so the program runs from a scratch
        # directory where `test` (CPython's test package, with test.support) is importable, as it is
        # for CPython when Lib/ is on the path. A single-file module is run as the program itself;
        # a test package through a small program that hands it to unittest.
        work = tempfile.mkdtemp(prefix="parity_")
        try:
            os.symlink(os.path.join(a.lib, "test"), os.path.join(work, "test"))
            src = os.path.join(a.lib, "test", name + ".py")
            if os.path.exists(src):
                shutil.copy(src, os.path.join(work, name + ".py"))
                main = name + ".py"
            else:
                main = "zy_parity_main.py"
                with open(os.path.join(work, main), "w") as f:
                    f.write("import unittest\nfrom test import %s as m\nunittest.main(module=m)\n" % name)
            zy_out, zy_rc, zy_t = run([a.zy, "run", main], work, a.timeout, a.jobs_lock)
        finally:
            shutil.rmtree(work, ignore_errors=True)
        with open(os.path.join(a.out, "logs", name + ".log"), "w") as f:
            f.write(zy_out)
        py_s = summary(py_out)
        zy_s = summary(zy_out)
        compiled = "error: " not in zy_out.split("\n", 1)[0] and not zy_out.startswith("error:") and zy_rc != -9
        if zy_s:
            status = "ok" if zy_s[1] == 0 else "partial"
        elif zy_rc == -9:
            status = "timeout"
        elif not compiled or "zig build failed" in zy_out or zy_out.startswith("error:"):
            status = "compile"
        else:
            status = "crash"
        py_pass = max(0, py_s[0] - py_s[1] - py_s[2]) if py_s else 0  # subtests can make skipped exceed ran
        zy_pass = max(0, zy_s[0] - zy_s[1] - zy_s[2]) if zy_s else 0
        rows.append((name, status, py_pass, zy_pass, round(zy_t, 1), "" if status == "ok" else first_error(zy_out)))
        print(f"{name:40s} {status:8s} {zy_pass:5d}/{py_pass:<5d} {rows[-1][5]}", flush=True)
        with open(tsv, "w") as f:
            f.write("module\tstatus\tcpython_pass\tzy_pass\tzy_seconds\tfirst_error\n")
            for r in rows:
                f.write("\t".join(str(x) for x in r) + "\n")
    tot_py = sum(r[2] for r in rows)
    tot_zy = sum(min(r[3], r[2]) for r in rows)
    by = {}
    for r in rows:
        by[r[1]] = by.get(r[1], 0) + 1
    print()
    print(f"modules: {len(rows)}  " + "  ".join(f"{k}={v}" for k, v in sorted(by.items())))
    if tot_py:
        print(f"tests passing: {tot_zy}/{tot_py} ({100.0 * tot_zy / tot_py:.1f}%)")
    print(f"results: {tsv}")


if __name__ == "__main__":
    main()
