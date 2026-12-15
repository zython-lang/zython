#!/usr/bin/env bash
# Suite de arrays de `math`: cada `t*.py` es un programa que usa los arrays de
# `math` (`math.array`, `math.zeros`, `math.random`...), y su salida tiene que
# coincidir con la esperada (`.expected`, y `.expected_err` con la última línea
# de error si el programa termina con una excepción).
#
#   ./array_tests/run.sh        # toda la suite
#   ./array_tests/run.sh t03    # solo los que empiezan por "t03"
set -u
here=$(cd "$(dirname "$0")" && pwd)
zy="${ZY:-$here/../../zig-out/bin/zy}"
[ -x "$zy" ] || { echo "missing $zy (run: zig build)"; exit 1; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
pass=0
fail=0
for f in "$here"/${1:-}*.py; do
  n=$(basename "$f" .py)
  case "$n" in t*) ;; *) continue ;; esac
  cp "$f" "$work/$n.py"
  if ! (cd "$work" && "$zy" build "$n.py" >"$work/build.log" 2>&1); then
    fail=$((fail + 1))
    echo "FAIL $n (build)"
    grep -m5 "error" "$work/build.log"
    continue
  fi
  (cd "$work" && ./zy-out/program >"$work/out.txt" 2>"$work/err.txt")
  code=$?
  ok=1
  diff -q "$here/$n.expected" "$work/out.txt" >/dev/null || ok=0
  if [ -f "$here/$n.expected_err" ]; then
    [ "$code" -ne 0 ] || ok=0
    [ "$(tail -n1 "$work/err.txt")" = "$(cat "$here/$n.expected_err")" ] || ok=0
  else
    [ "$code" -eq 0 ] || ok=0
  fi
  if [ $ok -eq 1 ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    echo "FAIL $n (exit code $code)"
    diff "$here/$n.expected" "$work/out.txt" | head -20
    tail -n3 "$work/err.txt"
  fi
done
echo "arrays: $pass passed, $fail failed"
