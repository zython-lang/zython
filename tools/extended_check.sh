#!/usr/bin/env bash
# Extended check: the test suites that quick_check and the nightly run do not cover
# (array, plot, fusion, lsp, dap, lib, capi, bindgen, gpu_emu, subprocess, web,
# wasm_hilos, ztest, playground, memcheck, doc_examples; windows only with EXTENDED_WINDOWS=1 and wine).
# A regression in them goes unseen otherwise.
#
#   tools/extended_check.sh --baseline          # all suites; FAIL only when a test that passed stops passing
#   tools/extended_check.sh --baseline array    # only suites whose name starts with "array"
#   tools/extended_check.sh --update [suite]    # run and write the result as the new baseline
#   tools/extended_check.sh [suite]             # run and print each suite's result, no comparison
#
# For every suite the script runs tests/<suite>_tests/run.sh and records the tests
# that fail (the "FAIL <name>" lines the suites print) and how many passed. The
# baseline is tests/extended_baseline.json: per suite, {"pass": N, "fail": [names],
# "env": [names]}. A failure whose output mentions a missing tool of the machine
# (wine, a browser's JSPI, Firefox, a display) is recorded as "env" and never counts.
# Exit status: 1 if some test that is not in the baseline's "fail" or "env" lists
# fails now (or a suite produced no result at all), otherwise 0.
#
# Environment (as quick_check): ZY (default: zig-out/Debug/bin/zy), ZY_OPT (default
# ReleaseFast, unlike quick_check: these suites check programs as they ship, and
# some, like capi, do not build in Debug), ZYTHON_STDLIB (default: stdlib/ of this repository).
# EXTENDED_SHOW=1 prints each suite's own output. EXTENDED_SUITE_TIMEOUT (seconds per suite, default 3000), EXTENDED_VMEM_KB
# (address-space limit per suite, default 8000000), EXTENDED_BASELINE (another file).
#
# Every `zy build`, `check`, `emit` and `bindgen` of the suites takes
# /tmp/zython-build.lock, or the file named by EXTENDED_LOCK (a shim stands in for zy; `run`, `lsp`, `dap` and `test`
# are not locked, so a program that starts zy itself cannot deadlock). The suites
# assume zig-out/bin/zy inside the repository, so they run in a scratch tree of
# symbolic links whose zig-out/bin/zy is that shim.
# tests/p0_tests has no runner and is not part of this check.
set -u
root=$(cd "$(dirname "$0")/.." && pwd)
export EXT_ROOT="$root"
export ZY="${ZY:-$root/zig-out/Debug/bin/zy}"
export ZYTHON_STDLIB="${ZYTHON_STDLIB:-$root/stdlib}"
export ZY_OPT="${ZY_OPT:-ReleaseFast}"
[ -x "$ZY" ] || { echo "missing $ZY (run: zig build -Doptimize=Debug -p zig-out/Debug)"; exit 2; }
exec python3 - "$@" <<'PY'
import json, os, re, resource, subprocess, sys, tempfile, shutil

ROOT = os.environ["EXT_ROOT"]
REAL_ZY = os.environ["ZY"]
LOCK = os.environ.get("EXTENDED_LOCK", "/tmp/zython-build.lock")
BASE = os.environ.get("EXTENDED_BASELINE", os.path.join(ROOT, "tests", "extended_baseline.json"))
TIMEOUT = int(os.environ.get("EXTENDED_SUITE_TIMEOUT", "3000"))
VMEM_KB = int(os.environ.get("EXTENDED_VMEM_KB", "8000000"))
SUITES = ["array", "plot", "fusion", "lsp", "dap", "lib", "capi", "bindgen", "gpu_emu",
          "subprocess", "web", "wasm_hilos", "ztest", "playground", "memcheck", "doc_examples"]
if os.environ.get("EXTENDED_WINDOWS") == "1" and shutil.which("wine"):
    SUITES.append("windows")

ENV_RE = re.compile(r"wine|JSPI|Suspending|firefox|geckodriver|cannot open display|no display|"
                    r"command not found|Cannot find module|libcuda|skipped|ECONNREFUSED", re.I)
FAIL_RE = re.compile(r"^(?:### )?FAIL:?\s*(.*)$")
PASS_RE = [re.compile(r"(\d+) passed"), re.compile(r"PASS=(\d+)")]

compare = update = False
wanted = []
for a in sys.argv[1:]:
    if a == "--baseline":
        compare = True
    elif a == "--update":
        update = True
    else:
        wanted.append(a)
suites = [s for s in SUITES if not wanted or any(s.startswith(w) for w in wanted)]


def suite_dir(s):
    for name in (s + "_tests", s):
        d = os.path.join(ROOT, "tests", name)
        if os.path.isfile(os.path.join(d, "run.sh")):
            return name
    return None


def scratch_tree():
    """A tree of links to the repository whose zig-out/bin/zy is the locking shim."""
    r = tempfile.mkdtemp(prefix="extcheck_")
    for e in os.listdir(ROOT):
        if e in ("zig-out", "tests", ".git", ".zig-cache", "zig-cache"):
            continue
        os.symlink(os.path.join(ROOT, e), os.path.join(r, e))
    os.makedirs(os.path.join(r, "tests"))
    for e in os.listdir(os.path.join(ROOT, "tests")):
        os.symlink(os.path.join(ROOT, "tests", e), os.path.join(r, "tests", e))
    bindir = os.path.join(r, "zig-out", "bin")
    os.makedirs(bindir)
    shim = os.path.join(bindir, "zy")
    with open(shim, "w") as f:
        f.write('#!/bin/sh\ncase "$1" in\n  build|check|emit|bindgen) exec flock -o "%s" "%s" "$@";;\n'
                '  *) exec "%s" "$@";;\nesac\n' % (LOCK, REAL_ZY, REAL_ZY))
    os.chmod(shim, 0o755)
    return r


NO_RLIMIT_AS = {"web_tests", "playground_tests", "fusion_tests", "wasm_hilos_tests"}
HAS_SYSTEMD_RUN = (shutil.which("systemd-run") is not None and
                   subprocess.run(["systemd-run", "--user", "--scope", "-q", "true"],
                                  stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0)


def limits():
    if VMEM_KB > 0:
        resource.setrlimit(resource.RLIMIT_AS, (VMEM_KB * 1024, VMEM_KB * 1024))


def run_suite(tree, name):
    script = os.path.join(tree, "tests", name, "run.sh")
    env = dict(os.environ, ZY=os.path.join(tree, "zig-out", "bin", "zy"))
    cmd = ["bash", script]
    preexec = limits
    if name in NO_RLIMIT_AS:
        preexec = None
        if HAS_SYSTEMD_RUN:
            cmd = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=2G", "--"] + cmd
    suite_timeout = max(TIMEOUT, 5400) if name == "fusion_tests" and "EXTENDED_SUITE_TIMEOUT" not in os.environ else TIMEOUT
    try:
        p = subprocess.run(cmd, cwd=os.path.join(tree, "tests", name), capture_output=True, text=True,
                           stdin=subprocess.DEVNULL, env=env, timeout=suite_timeout, preexec_fn=preexec)
        out, rc = p.stdout + p.stderr, p.returncode
    except subprocess.TimeoutExpired as e:
        out, rc = ((e.stdout or b"").decode(errors="replace") if isinstance(e.stdout, bytes) else (e.stdout or "")) + "\nFAIL timeout", 124
    lines = out.splitlines()
    fails, envs = [], []
    for i, l in enumerate(lines):
        m = FAIL_RE.match(l)
        if not m:
            continue
        key = re.split(r"[:]", m.group(1))[0].strip() or "suite"
        detail = " ".join(lines[i:i + 8])
        (envs if ENV_RE.search(detail) else fails).append(key)
    passed = None
    for l in lines:
        for rx in PASS_RE:
            m = rx.search(l)
            if m:
                passed = int(m.group(1))
    if passed is None and not fails and not envs:
        if rc == 0:
            passed = 0
        else:
            fails.append("no result (exit %d)" % rc)
    if os.environ.get("EXTENDED_SHOW") == "1":
        print(out)
    return {"pass": passed or 0, "fail": sorted(set(fails)), "env": sorted(set(envs))}


base = json.load(open(BASE)) if os.path.exists(BASE) else {}
tree = scratch_tree()
results = {}
bad = 0
try:
    for s in suites:
        name = suite_dir(s)
        if name is None:
            print("%-11s no runner (skipped)" % s)
            continue
        r = run_suite(tree, name)
        results[s] = r
        line = "%-11s pass=%d fail=%d env=%d" % (s, r["pass"], len(r["fail"]), len(r["env"]))
        if compare:
            known = set(base.get(s, {}).get("fail", [])) | set(base.get(s, {}).get("env", []))
            new = [f for f in r["fail"] if f not in known]
            fixed = [f for f in base.get(s, {}).get("fail", []) if f not in r["fail"] and f not in r["env"]]
            if new:
                bad += 1
                print("FAIL  " + line + "  new failures: " + ", ".join(new))
            else:
                print("ok    " + line + ("  fixed: " + ", ".join(fixed) if fixed else ""))
        else:
            print(line + ("  failing: " + ", ".join(r["fail"]) if r["fail"] else "")
                  + ("  env: " + ", ".join(r["env"]) if r["env"] else ""))
        sys.stdout.flush()
finally:
    shutil.rmtree(tree, ignore_errors=True)
if update:
    merged = dict(base)
    merged.update(results)
    with open(BASE, "w") as f:
        json.dump({k: merged[k] for k in sorted(merged)}, f, indent=1)
        f.write("\n")
    print("baseline updated: %d suites" % len(merged))
if compare:
    print("extended check: %d suites, %d with new failures" % (len(suites), bad))
sys.exit(1 if bad else 0)
PY
