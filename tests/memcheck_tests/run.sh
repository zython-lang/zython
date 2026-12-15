#!/usr/bin/env bash
# `zy run --memcheck` on each program: the output with frees disabled and the
# one with freed memory poisoned must be the same ("memcheck: ok").
#   ./tests/memcheck_tests/run.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
zy="${ZY:-$here/../../zig-out/bin/zy}"
[ -x "$zy" ] || { echo "missing $zy (run: zig build)"; exit 1; }
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
pass=0; fail=0
for f in "$here"/[0-9]*.py; do
  n=$(basename "$f" .py)
  d="$work/$n"; mkdir -p "$d"; cp "$f" "$d/main.py"; cd "$d" || exit 1
  (ulimit -v 8000000; flock -o /tmp/zython-build.lock timeout 1800 "$zy" run --memcheck main.py > out.txt 2> err.txt)
  if tail -n 1 err.txt | grep -qx "memcheck: ok"; then pass=$((pass+1)); else
    fail=$((fail+1)); echo "### FAIL $n"; head -5 err.txt
  fi
  cd "$work"
done
echo "memcheck: PASS=$pass FAIL=$fail"
[ $fail -eq 0 ]
