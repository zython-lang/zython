#!/usr/bin/env bash
# `zy build --lib`: builds mathlib.py as a shared and a static library with
# its header, links main.c against each and compares the output with
# main.expected. Also checks that `ctypes` loads the shared library.
set -u
here=$(cd "$(dirname "$0")" && pwd)
zy="${ZY:-$here/../../zig-out/bin/zy}"
[ -x "$zy" ] || { echo "missing $zy (run: zig build)"; exit 1; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp "$here/mathlib.py" "$here/main.c" "$work/"
cd "$work" || exit 1
fail=0; pass=0
"$zy" build --lib mathlib.py >build.log 2>&1 || { echo "FAIL build"; grep -m5 error build.log; exit 1; }
for f in libmathlib.so libmathlib.a mathlib.h; do
  [ -e "zy-out/$f" ] || { echo "FAIL: zy-out/$f missing"; exit 1; }
done
zig cc main.c -Izy-out -Lzy-out -lmathlib -Wl,-rpath,"$work/zy-out" -o app_shared && ./app_shared > out1.txt \
  && diff "$here/main.expected" out1.txt >/dev/null && pass=$((pass+1)) || { echo "FAIL shared"; fail=$((fail+1)); }
zig cc main.c -Izy-out zy-out/libmathlib.a -lc -o app_static && ./app_static > out2.txt \
  && diff "$here/main.expected" out2.txt >/dev/null && pass=$((pass+1)) || { echo "FAIL static"; fail=$((fail+1)); }
if command -v python3 >/dev/null; then
  r=$(python3 -c "import ctypes; L=ctypes.CDLL('./zy-out/libmathlib.so'); L.fib.restype=ctypes.c_int64; print(L.fib(50))")
  [ "$r" = "12586269025" ] && pass=$((pass+1)) || { echo "FAIL ctypes: $r"; fail=$((fail+1)); }
fi
# `--pyext`: the same module imported by CPython.
if command -v python3 >/dev/null; then
  mkdir -p ext && cp mathlib.py ext/ && (cd ext && "$zy" build --pyext mathlib.py >build.log 2>&1) || { echo "FAIL pyext build"; fail=$((fail+1)); }
  r=$(cd ext/zy-out 2>/dev/null && python3 -c "
import mathlib
try:
    mathlib.add('x', 1)
except TypeError:
    print(mathlib.add(2, 40), mathlib.greet('py'), mathlib.fib(50))")
  [ "$r" = "42 hello, PY! 12586269025" ] && pass=$((pass+1)) || { echo "FAIL pyext: $r"; fail=$((fail+1)); }
fi
echo "lib: $pass passed, $fail failed"
exit $fail
