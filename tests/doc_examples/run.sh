#!/usr/bin/env bash
# Documentation examples: every ```python block of README.md and docs/*.md is built with `zy`, and
# run when it is a whole program that is safe to run. A block of pure Python (every import and every
# `math.` name exists in CPython) is also run with `python3 -I`, and its stdout and exit status must
# match the compiled program's. A block that uses Zython's own modules (math arrays, lumo, web,
# zython.lowlevel...) only has to build and, where it can run, exit with status 0. A program that opens
# a window, uses the GPU or the network, or needs another target, is only built.
#
#   tests/doc_examples/run.sh              # every block
#   tests/doc_examples/run.sh docs/math    # only the blocks of files whose path starts with that
#
# A block is identified as <file>#<n> (n counts the python blocks of that file from 1). What the
# classification cannot tell by itself is in modes.json, keyed by that id: {"mode": "run" | "build" |
# "fragment", "args": [extra zy build arguments], "prelude": "text put before the block", "pure": false when CPython cannot run it,
# "approx": [numbers the program must print, to 1e-9, when CPython cannot give them]}.
# "fragment" is a piece that is not a program (it is not checked). The mode of a block that is not
# listed comes from its imports.
# Output: one `FAIL <id>: <reason>` line per failing block and a final "N passed, M failed" line.
# Environment: ZY (default: zig-out/bin/zy of this repository), ZY_OPT (default ReleaseFast),
# ZYTHON_STDLIB (default: stdlib/ of this repository), DOC_EXAMPLES_VMEM_KB (address-space limit,
# default 8000000). The suite does not lock: run it under `flock -o /tmp/zython-build.lock`, or through
# tools/extended_check.sh, whose zy shim locks every build. Exit status: 1 if a block fails.
set -u
here=$(cd "$(dirname "$0")" && pwd)
export DOCEX_ROOT=$(cd "$here/../.." && pwd)
export DOCEX_HERE="$here"
export ZY="${ZY:-$DOCEX_ROOT/zig-out/bin/zy}"
export ZYTHON_STDLIB="${ZYTHON_STDLIB:-$DOCEX_ROOT/stdlib}"
export ZY_OPT="${ZY_OPT:-ReleaseFast}"
[ -x "$ZY" ] || { echo "missing $ZY (run: zig build)"; exit 2; }
exec python3 - "$@" <<'PY'
import glob, json, math, os, re, resource, shutil, subprocess, sys, tempfile

ROOT = os.environ["DOCEX_ROOT"]
HERE = os.environ["DOCEX_HERE"]
ZY = os.environ["ZY"]
MODES = json.load(open(os.path.join(HERE, "modes.json")))
# Modules that open windows, use a GPU, the network or another target: these examples are only built.
BUILD_ONLY = {"lumo", "web", "webgl", "webaudio", "gpu", "socket", "requests", "urllib", "http", "bare"}
CPY_MATH = set(dir(math))
wanted = sys.argv[1:]


def limits():
    kb = int(os.environ.get("DOC_EXAMPLES_VMEM_KB", "8000000"))
    resource.setrlimit(resource.RLIMIT_AS, (kb * 1024, kb * 1024))


def blocks():
    files = ["README.md"] + sorted(os.path.relpath(f, ROOT) for f in glob.glob(os.path.join(ROOT, "docs", "*.md")))
    for f in files:
        if wanted and not any(f.startswith(w) for w in wanted):
            continue
        s = open(os.path.join(ROOT, f)).read()
        for n, m in enumerate(re.finditer(r"^```python[^\n]*\n(.*?)^```", s, re.M | re.S), 1):
            yield "%s#%d" % (f, n), s[:m.start()].count("\n") + 2, m.group(1)


def imports(src):
    return set(re.findall(r"^\s*(?:import|from)\s+([A-Za-z_][\w]*)", src, re.M))


def cpython_has(mod):
    return subprocess.run(["python3", "-I", "-c", "import " + mod], capture_output=True).returncode == 0


def classify(src):
    mods = imports(src)
    pure = all(cpython_has(m) for m in mods)
    if "math" in mods and any(a not in CPY_MATH for a in re.findall(r"\bmath\.(\w+)", src)):
        pure = False
    if mods & BUILD_ONLY or re.search(r"@gpu\.kernel", src):
        return "build", pure
    return "run", pure


def run_zy(args, cwd, timeout):
    return subprocess.run(["timeout", str(timeout), ZY] + args, cwd=cwd, capture_output=True,
                          text=True, stdin=subprocess.DEVNULL, preexec_fn=limits)


def first_error(text):
    for l in text.splitlines():
        if "error" in l.lower():
            return l.strip()[:160]
    return (text.strip().splitlines() or ["no output"])[-1][:160]


passed = failed = 0
for bid, line, src in blocks():
    cfg = MODES.get(bid, {})
    mode, pure = classify(cfg.get("prelude", "") + src)
    mode = cfg.get("mode", mode)
    pure = cfg.get("pure", pure)
    if mode == "fragment":
        continue
    d = tempfile.mkdtemp(prefix="docex_")
    try:
        prog = "ex.py"
        open(os.path.join(d, prog), "w").write(cfg.get("prelude", "") + src)
        b = run_zy(["build"] + cfg.get("args", []) + [prog], d, 1800)
        if b.returncode != 0 or "built:" not in b.stdout:
            failed += 1
            print("FAIL %s: build (line %d) %s" % (bid, line, first_error(b.stdout + b.stderr)))
            continue
        if mode == "build":
            passed += 1
            continue
        z = subprocess.run(["timeout", "60", "./zy-out/program"], cwd=d, capture_output=True, text=True,
                           stdin=subprocess.DEVNULL, preexec_fn=limits)
        if pure:
            c = subprocess.run(["timeout", "60", "python3", "-I", prog], cwd=d, capture_output=True, text=True,
                               stdin=subprocess.DEVNULL)
            ok = (z.stdout, z.returncode) == (c.stdout, c.returncode)
            why = "output differs from CPython (exit %d, CPython %d)" % (z.returncode, c.returncode)
        else:
            ok = z.returncode == 0
            why = "exit %d: %s" % (z.returncode, first_error(z.stderr))
        if ok and "approx" in cfg:
            got = [float(t) for t in z.stdout.split()]
            ok = len(got) == len(cfg["approx"]) and all(abs(g - w) <= 1e-9 * max(1.0, abs(w)) for g, w in zip(got, cfg["approx"]))
            why = "stdout %r, expected about %r" % (z.stdout.strip()[:60], cfg["approx"])
        if ok:
            passed += 1
        else:
            failed += 1
            print("FAIL %s: run (line %d) %s" % (bid, line, why))
    finally:
        shutil.rmtree(d, ignore_errors=True)
print("doc_examples: %d passed, %d failed" % (passed, failed))
sys.exit(1 if failed else 0)
PY
