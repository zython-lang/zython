#!/usr/bin/env bash
# La suite de paridad (perf_tests) compilada para Windows (`--target windows`)
# y ejecutada con Wine, comparada con CPython. Opcional: necesita `wine`, así
# que no forma parte de `zig build test-all`.
#
# Diferencias esperadas (no son de Zython): 18_stdlib2 llama a `true`/`false`
# de Unix; 50_socket usa `os.fork`, que en Windows no existe (Zython lo dice al
# compilar); 67_math y 74_math_errores dependen de la libm de la plataforma
# (bajo Wine, la suya: su `exp(1.0)` da 1 ulp de más; en Windows, Zython y
# CPython llaman a la misma de la UCRT).
set -u
here=$(cd "$(dirname "$0")" && pwd)
zy="${ZY:-$here/../../zig-out/bin/zy}"
command -v wine >/dev/null || { echo "missing wine"; exit 1; }
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
cd "$w" || exit 1
pass=0; fail=0
for f in "$here"/../perf_tests/*.zy; do
  n=$(basename "$f" .zy)
  if [ $# -ge 1 ]; then case "$n" in $1*) ;; *) continue;; esac; fi
  python3 "$f" > py.out 2>/dev/null; prc=$?
  if ! "$zy" build --target windows "$f" > b.log 2>&1; then
    echo "### FAIL $n (build)"; grep -m3 error b.log; fail=$((fail+1)); continue
  fi
  WINEDEBUG=-all timeout 120 wine zy-out/program.exe > w.out 2>/dev/null; wrc=$?
  tr -d '\r' < w.out > w2.out
  if cmp -s py.out w2.out && [ $prc -eq $wrc ]; then pass=$((pass+1)); else
    fail=$((fail+1)); echo "### FAIL $n (rc python=$prc windows=$wrc)"; diff py.out w2.out | head -4
  fi
done
echo "windows: PASS=$pass FAIL=$fail"
[ $fail -eq 0 ]
