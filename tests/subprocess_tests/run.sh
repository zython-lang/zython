#!/usr/bin/env bash
# subprocess (codegen/rt_subprocess.zig): cada tNN/ tiene un programa
# principal (su nombre en `principal`) que lanza procesos; los `.py` que
# lanza con `sys.executable` van dentro del ejecutable (compartimentos).
# La salida tiene que ser la de CPython. Con un archivo `windows` en el
# directorio, también compilado para Windows y ejecutado con Wine.
set -u
here=$(cd "$(dirname "$0")" && pwd)
zy="${ZY:-$here/../../zig-out/bin/zy}"
pass=0; fail=0
for d in "$here"/t*/; do
  n=$(basename "$d"); w=$(mktemp -d); cp "$d"/*.py "$w/"; cd "$w" || exit 1
  p=$(cat "$d/principal")
  python3 "$p" > py.out 2>&1
  if ! "$zy" build "$p" > b.log 2>&1; then echo "### FAIL $n (build)"; grep -m5 error b.log; fail=$((fail+1))
  else
    timeout 60 ./zy-out/program > zy.out 2>&1
    if diff py.out zy.out > d.txt; then pass=$((pass+1)); else echo "### FAIL $n"; head -10 d.txt; fail=$((fail+1)); fi
  fi
  # Windows (con Wine, si está), en los que no llaman a órdenes de Unix:
  # hijos como procesos nuevos del mismo ejecutable, `Process` como hilos.
  if [ -f "$d/windows" ] && command -v wine > /dev/null; then
    if ! "$zy" build --target windows "$p" > bw.log 2>&1; then echo "### FAIL $n (build windows)"; grep -m5 error bw.log; fail=$((fail+1))
    else
      WINEDEBUG=-all timeout 120 wine zy-out/program.exe 2>&1 | tr -d '\r' > zw.out
      if diff py.out zw.out > dw.txt; then pass=$((pass+1)); else echo "### FAIL $n (windows)"; head -10 dw.txt; fail=$((fail+1)); fi
    fi
  fi
  cd "$here"; rm -rf "$w"
done
echo "subprocess: $pass passed, $fail failed"
[ $fail -eq 0 ]
