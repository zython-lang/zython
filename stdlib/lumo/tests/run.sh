#!/usr/bin/env bash
# lumo parity: each `t_*.py` is a valid Python program that uses the library,
# and its output under `zy` must be the same as under `python3`.
#   stdlib/lumo/tests/run.sh [prefix]
set -u
here=$(cd "$(dirname "$0")" && pwd)
stdlib=$(cd "$here/../.." && pwd)
zy="$stdlib/../zig-out/bin/zy"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
pass=0; fail=0
for f in "$here"/t_*.py; do
  n=$(basename "$f" .py)
  if [ $# -ge 1 ]; then case "$n" in $1*) ;; *) continue;; esac; fi
  PYTHONPATH="$stdlib" python3 "$f" > "$work/py.out" 2> "$work/py.err"; py_rc=$?
  ( cd "$work" && "$zy" run "$f" > zy.raw 2> zy.err ); zy_rc=$?
  # `zy run` prints only the program's output.
  cp "$work/zy.raw" "$work/zy.out"
  if cmp -s "$work/py.out" "$work/zy.out" && [ $py_rc -eq $zy_rc ]; then
    pass=$((pass+1))
  else
    fail=$((fail+1)); echo "### FAIL $n (rc python=$py_rc zython=$zy_rc)"
    diff "$work/py.out" "$work/zy.out" | head -8
    head -3 "$work/zy.err"
  fi
done
echo "PASS=$pass FAIL=$fail"
[ $fail -eq 0 ]
