#!/usr/bin/env bash
# Quick check after a batch of compiler changes: build the compiler, then the
# language parity suites (fase_a, perf, module, mem) and the stdlib bug
# repros. Takes minutes, not the hour of `zig build test-all`, which stays
# for the end of a section (or changes to web, wasm, GPU, C-API, playground).
#
#   tools/quick_check.sh            all of it
#   tools/quick_check.sh perf       only suites whose name starts with "perf"
#
# Everything runs under the build lock and a memory cap, like the full suite.
#
# The programs are built in Debug (ZY_OPT): about ten times faster to compile
# than ReleaseFast, and Zig's safety checks catch bad generated code. The
# memory suite measures RSS and keeps ReleaseFast. QUICK_OPT=ReleaseFast
# checks everything as it ships.
set -u
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root" || exit 1
lock=/tmp/zython-build.lock
only=${1:-}
status=0
opt=${QUICK_OPT:-Debug}
t0=$SECONDS
lap() { echo "   ($((SECONDS - t0)) s)"; t0=$SECONDS; }

# The compiler itself is built in Debug as well: a few seconds after a
# change, against minutes for ReleaseFast (QUICK_COMPILER=ReleaseFast to
# check the one that ships).
cmode=${QUICK_COMPILER:-Debug}
echo "== compiler build ($cmode)"
flock -o "$lock" zig build -Doptimize="$cmode" -p "zig-out/$cmode" 2>&1 | grep -A3 error | head -20
[ "${PIPESTATUS[0]}" -eq 0 ] || { echo "build failed"; exit 1; }
export ZY="$root/zig-out/$cmode/bin/zy"
export ZYTHON_STDLIB="$root/stdlib"
lap

for s in fase_a_tests perf_tests module_tests mem_tests lowlevel_tests; do
  case "$s" in "$only"*) ;; *) [ -n "$only" ] && continue;; esac
  echo "== $s"
  mode=$opt
  [ "$s" = mem_tests ] && mode=ReleaseFast
  ZY_OPT=$mode flock -o "$lock" systemd-run --user --scope -q -p MemoryMax=4500M -p MemorySwapMax=0 \
    timeout 3600 "./tests/$s/run.sh" 2>&1 | grep -E "^### FAIL|PASS=" -A4 | head -60
  [ "${PIPESTATUS[0]}" -eq 0 ] || status=1
  lap
done

if [ -z "$only" ] || [ "$only" = fmt ]; then
  echo "== fmt_tests"
  ./tests/fmt_tests/run.sh || status=1
fi

if [ -z "$only" ] || [ "$only" = bugs ]; then
  if [ -x .work/runbugs.sh ]; then
    echo "== stdlib bug repros"
    out=$(ZY_OPT=$opt .work/runbugs.sh "$ZY")
    echo "OK: $(echo "$out" | grep -c '^OK')"
    echo "$out" | grep "^FAIL" || true
    lap
  fi
fi

# Language features against their recorded state: a test fails only when it
# gets worse than tests/features/baseline.json, and one that gets better is
# reported as FIXED (record it with `tests/features/run.sh --update NN`).
if [ -z "$only" ] || [ "$only" = features ]; then
  echo "== features"
  ZY_OPT=$opt ./tests/features/run.sh --baseline 2>&1 | grep -E "FAIL|FIXED|^[A-Z]+=|total" || true
  [ "${PIPESTATUS[0]}" -eq 0 ] || status=1
  lap
fi

# Real use of each standard library module (tools/stdlib_swap_usage/) against
# CPython, with tests/stdlib_usage/baseline.json: a module fails only when it
# gets worse (a silent difference that comes back shows up here).
if [ -z "$only" ] || [ "$only" = stdlib_usage ]; then
  echo "== stdlib_usage"
  ZY_OPT=$opt ./tests/stdlib_usage/run.sh --baseline 2>&1 | grep -E "FAIL|FIXED|^[A-Z]+=|total|programs" || true
  [ "${PIPESTATUS[0]}" -eq 0 ] || status=1
  lap
fi
exit $status
