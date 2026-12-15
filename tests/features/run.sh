#!/usr/bin/env bash
# Runs the feature programs (NN_*.py) under CPython and under `zy run`, and compares each result
# with the one recorded in tests/features/baseline.json (generated from RESULTS.md the first time).
#
#   tests/features/run.sh --baseline          # every program; FAIL only for what got WORSE
#   tests/features/run.sh --baseline 02 10    # those whose name starts with 02 or 10
#   tests/features/run.sh --update [NN ...]   # run and write the results as the new baseline
#   tests/features/run.sh [NN ...]            # run and print every status, no comparison
#
# Status: OK (same stdout, stderr and exit code), DIFF (builds, output differs), CRASH (builds, exits
# differently, or the compiler panics), BUILD (zy reports a compile error). Worse = BUILD > CRASH >
# DIFF > OK. Output: `FAIL` (worse than the baseline), `FIXED` (better), `ok`/`same` (unchanged).
# Environment: ZY (path of zy), ZY_OPT (default Debug), FEATURES_VMEM_KB (default 8000000),
# FEATURES_BASELINE (another baseline file).
# Exit status: 1 if any program is FAIL, otherwise 0.
set -u
here=$(cd "$(dirname "$0")" && pwd)
export FEATURES_DIR="$here"
export ZY="${ZY:-$here/../../zig-out/bin/zy}"
[ -x "$ZY" ] || { echo "missing $ZY (run: zig build)"; exit 2; }
exec python3 - "$@" <<'PY'
import glob, json, os, re, resource, shutil, subprocess, sys, tempfile

HERE = os.environ["FEATURES_DIR"]
ZY = os.environ["ZY"]
BASE = os.environ.get("FEATURES_BASELINE", os.path.join(HERE, "baseline.json"))
RANK = {"OK": 0, "DIFF": 1, "CRASH": 2, "BUILD": 3}

compare = update = False
prefixes = []
for a in sys.argv[1:]:
    if a == "--baseline":
        compare = True
    elif a == "--update":
        update = True
    else:
        prefixes.append(a)


def load_baseline():
    if os.path.exists(BASE):
        return json.load(open(BASE))
    out = {}
    results = os.path.join(HERE, "RESULTS.md")
    if os.path.exists(results):
        for m in re.finditer(r"^\| `(\d\d_[^`]+\.py)` \|.*\| (OK|DIFF|BUILD|CRASH) \|$", open(results).read(), re.M):
            out[m.group(1)] = m.group(2)
    return out


def limits():
    kb = int(os.environ.get("FEATURES_VMEM_KB", "8000000"))
    resource.setrlimit(resource.RLIMIT_AS, (kb * 1024, kb * 1024))


def run_one(name):
    d = tempfile.mkdtemp(prefix="feat_")
    try:
        shutil.copy(os.path.join(HERE, name), os.path.join(d, "main.py"))
        pkg = os.path.join(HERE, "featpkg")
        if os.path.isdir(pkg):
            shutil.copytree(pkg, os.path.join(d, "featpkg"))
        # -I drops the script's directory from the path: the package program needs it.
        py = ["python3", "main.py"] if name.startswith("54_") else ["python3", "-I", "main.py"]
        cp = subprocess.run(["timeout", "120"] + py, cwd=d, capture_output=True, text=True, stdin=subprocess.DEVNULL)
        env = dict(os.environ, ZY_OPT=os.environ.get("ZY_OPT", "Debug"))
        zy = subprocess.run(["flock", "-o", "/tmp/zython-build.lock", "timeout", "900", ZY, "run", "main.py"], cwd=d,
                            capture_output=True, text=True, stdin=subprocess.DEVNULL, env=env, preexec_fn=limits)
    finally:
        shutil.rmtree(d, ignore_errors=True)
    lines = [l for l in zy.stderr.splitlines() if l.strip()]
    if cp.stdout == zy.stdout and cp.stderr == zy.stderr and cp.returncode == zy.returncode:
        return "OK", ""
    if "panic:" in zy.stderr[:400] or zy.returncode >= 128:
        return "CRASH", (lines[0] if lines else "")[:120]
    if zy.returncode != 0 and lines and lines[0].startswith("error:"):
        return "BUILD", lines[0][:120]
    if zy.returncode != cp.returncode:
        return "CRASH", (lines[-1] if lines else "exit code %s" % zy.returncode)[:120]
    return "DIFF", ""


names = sorted(os.path.basename(p) for p in glob.glob(os.path.join(HERE, "[0-9][0-9]_*.py")))
if prefixes:
    names = [n for n in names if any(n.startswith(p) for p in prefixes)]
base = load_baseline()
results = {}
fails = fixed = 0
for n in names:
    st, why = run_one(n)
    results[n] = st
    was = base.get(n)
    if compare and was in RANK:
        if RANK[st] > RANK[was]:
            fails += 1
            print("FAIL  %s: %s -> %s %s" % (n, was, st, why))
        elif RANK[st] < RANK[was]:
            fixed += 1
            print("FIXED %s: %s -> %s" % (n, was, st))
        else:
            print("%-5s %s (%s)" % ("ok" if st == "OK" else "same", n, st))
    else:
        print("%-5s %s %s" % (st, n, why))
    sys.stdout.flush()
if update:
    merged = dict(base)
    merged.update(results)
    with open(BASE, "w") as f:
        json.dump({k: merged[k] for k in sorted(merged)}, f, indent=1)
        f.write("\n")
    print("baseline updated: %d programs" % len(merged))
if compare:
    print("features: %d programs, %d FAIL (worse), %d FIXED" % (len(names), fails, fixed))
sys.exit(1 if fails else 0)
PY
