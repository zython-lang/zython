#!/usr/bin/env bash
# Paridad de rendimiento/semántica: cada .zy es un programa Python válido.
# Compara stdout y código de salida de `zy` contra Python.
#   ./perf_tests/run.sh [prefijo]
set -u
here=$(cd "$(dirname "$0")" && pwd)
zy="${ZY:-$here/../../zig-out/bin/zy}"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
cd "$work" || exit 1
pass=0; fail=0
for f in "$here"/*.zy; do
  n=$(basename "$f" .zy)
  if [ $# -ge 1 ]; then case "$n" in $1*) ;; *) continue;; esac; fi
  PYTHONPATH="$here/../pyref" python3 "$f" > py.out 2> py.err; py_rc=$?
  "$zy" build "$f" > build.log 2>&1 || { echo "### FAIL $n (build)"; head -5 build.log; fail=$((fail+1)); continue; }
  ./zy-out/program > zy.out 2> zy.err; zy_rc=$?
  if cmp -s py.out zy.out && [ $py_rc -eq $zy_rc ]; then
    pass=$((pass+1))
  else
    fail=$((fail+1)); echo "### FAIL $n (rc python=$py_rc zython=$zy_rc)"; diff py.out zy.out | head -8
  fi
done
echo "PASS=$pass FAIL=$fail"
[ $fail -eq 0 ]
