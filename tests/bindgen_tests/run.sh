#!/usr/bin/env bash
# `zy bindgen`: genera las declaraciones de geo.h, compila geo.c, compila
# main.py contra ellas y compara la salida con main.expected. Comprueba además
# que lo que no tiene equivalente (la función variádica, el struct devuelto
# por valor) queda anotado en el archivo generado.
set -u
here=$(cd "$(dirname "$0")" && pwd)
zy="${ZY:-$here/../../zig-out/bin/zy}"
[ -x "$zy" ] || { echo "missing $zy (run: zig build)"; exit 1; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp "$here/geo.h" "$here/geo.c" "$here/main.py" "$work/"
cd "$work" || exit 1
fail=0

"$zy" bindgen geo.h -o geo.py >bindgen.log 2>&1 || { echo "FAIL bindgen"; cat bindgen.log; exit 1; }
grep -q "^#   geo_log (variadic)" geo.py || { echo "FAIL: geo_log is not annotated as variadic"; fail=1; }
grep -q "^#   geo_vec_make (returns GeoVec3)" geo.py || { echo "FAIL: geo_vec_make is not annotated"; fail=1; }

zig cc -c -O2 geo.c -o geo.o || { echo "FAIL: geo.c does not compile"; exit 1; }
printf 'link:\n  geo.o\n' > build.zy
if ! "$zy" build main.py >build.log 2>&1; then
  echo "FAIL main (build)"; grep -m5 error build.log; exit 1
fi
./zy-out/program >out.txt 2>err.txt || { echo "FAIL main (exit code)"; cat err.txt; fail=1; }
diff "$here/main.expected" out.txt >diff.txt || { echo "FAIL main (different output)"; head -20 diff.txt; fail=1; }

if [ $fail -eq 0 ]; then echo "bindgen: 1 passed, 0 failed"; else echo "bindgen: 0 passed, 1 failed"; fi
exit $fail
