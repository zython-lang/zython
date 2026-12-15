#!/usr/bin/env bash
# Regression suite for the standard library: runs every usage program of tools/stdlib_swap_usage/<m>.py
# under CPython and under `zy run`, and compares each result with the one recorded in
# tests/stdlib_usage/baseline.json. It catches a module that silently starts giving other output.
#
#   tests/stdlib_usage/run.sh --baseline            # every program; FAIL only for what got WORSE
#   tests/stdlib_usage/run.sh --baseline abc re     # only those modules
#   tests/stdlib_usage/run.sh --update [m ...]      # run and write the results as the new baseline
#   tests/stdlib_usage/run.sh [m ...]               # run and print every status, no comparison
#
# Each program is copied to a temporary directory as use_<m>.py (zy puts the script's directory first
# on the path, so a program called binascii.py would import itself) and run with `python3 -I` and `zy run`.
# Status: SAME (same stdout, stderr and exit code), DIFF (builds, output differs), CRASH (builds, exits
# differently, or the compiler panics), BUILD (zy reports a compile error). Worse = BUILD > CRASH >
# DIFF > SAME. Output: `FAIL` (worse than the baseline), `FIXED` (better), `ok`/`same` (unchanged).
# Environment: ZY (path of zy), ZY_OPT (default Debug), ZYTHON_STDLIB (default: this repository's
# stdlib/), STDLIB_USAGE_VMEM_KB (address-space limit, default 2500000), STDLIB_USAGE_BASELINE (another
# baseline file). Each run takes /tmp/zython-build.lock, as tests/features/run.sh does.
# Exit status: 1 if any program is FAIL, otherwise 0.
set -u
here=$(cd "$(dirname "$0")" && pwd)
export USAGE_HERE="$here"
export USAGE_PROGRAMS="$here/../../tools/stdlib_swap_usage"
export ZY="${ZY:-$here/../../zig-out/bin/zy}"
export ZYTHON_STDLIB="${ZYTHON_STDLIB:-$here/../../stdlib}"
[ -x "$ZY" ] || { echo "missing $ZY (run: zig build)"; exit 2; }
exec python3 - "$@" <<'PY'
import glob, json, os, resource, shutil, subprocess, sys, tempfile

HERE = os.environ["USAGE_HERE"]
PROGRAMS = os.environ["USAGE_PROGRAMS"]
ZY = os.environ["ZY"]
BASE = os.environ.get("STDLIB_USAGE_BASELINE", os.path.join(HERE, "baseline.json"))
RANK = {"SAME": 0, "DIFF": 1, "CRASH": 2, "BUILD": 3}

compare = update = False
wanted = []
for a in sys.argv[1:]:
    if a == "--baseline":
        compare = True
    elif a == "--update":
        update = True
    else:
        wanted.append(a)


def limits():
    kb = int(os.environ.get("STDLIB_USAGE_VMEM_KB", "2500000"))
    resource.setrlimit(resource.RLIMIT_AS, (kb * 1024, kb * 1024))


def run_one(module):
    d = tempfile.mkdtemp(prefix="usage_")
    try:
        prog = "use_%s.py" % module
        shutil.copy(os.path.join(PROGRAMS, module + ".py"), os.path.join(d, prog))
        cp = subprocess.run(["timeout", "120", "python3", "-I", prog], cwd=d, capture_output=True, text=True,
                            stdin=subprocess.DEVNULL)
        env = dict(os.environ, ZY_OPT=os.environ.get("ZY_OPT", "Debug"))
        zy = subprocess.run(["flock", "-o", "/tmp/zython-build.lock", "timeout", "300", ZY, "run", prog], cwd=d,
                            capture_output=True, text=True, stdin=subprocess.DEVNULL, env=env, preexec_fn=limits)
    finally:
        shutil.rmtree(d, ignore_errors=True)
    lines = [l for l in zy.stderr.splitlines() if l.strip()]
    if cp.stdout == zy.stdout and cp.stderr == zy.stderr and cp.returncode == zy.returncode:
        return "SAME", ""
    if "panic:" in zy.stderr[:400] or zy.returncode >= 128 or zy.returncode == 124:
        return "CRASH", (lines[0] if lines else "")[:120]
    first = lines[0] if lines else ""
    if zy.returncode != 0 and (first.startswith("error:") or "main.zig" in first):
        return "BUILD", first[:120]
    if zy.returncode != cp.returncode:
        return "CRASH", (lines[-1] if lines else "exit code %s" % zy.returncode)[:120]
    return "DIFF", ""


modules = sorted(os.path.basename(p)[:-3] for p in glob.glob(os.path.join(PROGRAMS, "*.py")))
if wanted:
    modules = [m for m in modules if m in wanted]
base = json.load(open(BASE)) if os.path.exists(BASE) else {}
results = {}
fails = fixed = 0
for m in modules:
    st, why = run_one(m)
    results[m] = st
    was = base.get(m)
    if compare and was in RANK:
        if RANK[st] > RANK[was]:
            fails += 1
            print("FAIL  %s: %s -> %s %s" % (m, was, st, why))
        elif RANK[st] < RANK[was]:
            fixed += 1
            print("FIXED %s: %s -> %s" % (m, was, st))
        else:
            print("%-5s %s (%s)" % ("ok" if st == "SAME" else "same", m, st))
    else:
        print("%-5s %s %s" % (st, m, why))
    sys.stdout.flush()
if update:
    merged = dict(base)
    merged.update(results)
    with open(BASE, "w") as f:
        json.dump({k: merged[k] for k in sorted(merged)}, f, indent=1)
        f.write("\n")
    print("baseline updated: %d programs" % len(merged))
if compare:
    print("stdlib usage: %d programs, %d FAIL (worse), %d FIXED" % (len(modules), fails, fixed))
sys.exit(1 if fails else 0)
PY
