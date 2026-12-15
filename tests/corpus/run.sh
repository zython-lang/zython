#!/usr/bin/env bash
# Real programs (§8 of the plan): each one's output with zy against CPython's.
#   ./tests/corpus/run.sh          # all
#   ./tests/corpus/run.sh 03       # those whose name starts with 03
set -u
here=$(cd "$(dirname "$0")" && pwd)
zy="${ZY:-$here/../../zig-out/bin/zy}"
[ -x "$zy" ] || { echo "missing $zy (run: zig build)"; exit 1; }
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
pass=0; fail=0
for f in "$here"/[0-9]*.py; do
  n=$(basename "$f" .py)
  if [ $# -ge 1 ]; then case "$n" in $1*) ;; *) continue;; esac; fi
  d="$work/$n"; mkdir -p "$d"; cp "$f" "$d/p.py"; cd "$d" || exit 1
  (ulimit -v 3000000; timeout 120 python3 p.py > py.out 2>&1); py_rc=$?
  if ! "$zy" build p.py > build.log 2>&1; then
    fail=$((fail+1)); echo "### FAIL $n (build)"; grep -m3 -A2 "error" build.log; cd "$work"; continue
  fi
  (ulimit -v 3000000; timeout 120 ./zy-out/program > zy.out 2>&1); zy_rc=$?
  if [ $py_rc -ne $zy_rc ] || ! cmp -s py.out zy.out; then
    fail=$((fail+1)); echo "### FAIL $n (rc python=$py_rc zython=$zy_rc)"; diff py.out zy.out | head -10
  else pass=$((pass+1)); fi
  cd "$work"
done
echo "corpus: PASS=$pass FAIL=$fail"
[ $fail -eq 0 ]
