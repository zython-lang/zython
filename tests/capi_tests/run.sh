#!/usr/bin/env bash
# C-API de CPython (codegen/rt_capi.zig): cada tNN/ tiene una o más
# extensiones en C (`*.c`) y un `principal.py` que las importa. Las
# extensiones se compilan con `zig cc` contra las cabeceras de CPython (como
# las compilaría setuptools) y la salida del programa con Zython tiene que ser
# la de CPython. Necesita python3 con sus cabeceras (si no, se omite).
# Un `dynload.txt` nombra módulos reales de lib-dynload de CPython que se
# copian tal cual (solo con CPython 3.14: la API completa depende de la
# disposición de los objetos de esa versión).
set -u
here=$(cd "$(dirname "$0")" && pwd)
zy="${ZY:-$here/../../zig-out/bin/zy}"
inc=$(python3 -c "import sysconfig; print(sysconfig.get_paths()['include'])" 2>/dev/null)
suf=$(python3 -c "import sysconfig; print(sysconfig.get_config_var('EXT_SUFFIX'))" 2>/dev/null)
if [ -z "$inc" ] || [ ! -f "$inc/Python.h" ]; then echo "capi: no CPython headers (skipped)"; exit 0; fi
dyn=$(python3 -c "import sysconfig; print(sysconfig.get_config_var('DESTSHARED'))" 2>/dev/null)
ver=$(python3 -c "import sys; print('%d.%d' % sys.version_info[:2])" 2>/dev/null)
pass=0; fail=0
for d in "$here"/t*/; do
  n=$(basename "$d"); w=$(mktemp -d); cp "$d"/* "$w/"; cd "$w" || exit 1
  ok=1
  if [ -f dynload.txt ]; then
    if [ "$ver" != "3.14" ]; then cd "$here"; rm -rf "$w"; echo "capi: $n requires CPython 3.14 (skipped)"; continue; fi
    while read -r m; do cp "$dyn/$m$suf" . 2>/dev/null || { echo "### FAIL $n (missing $m$suf)"; ok=0; }; done < dynload.txt
  fi
  for c in $(ls *.c 2>/dev/null); do
    m=$(basename "$c" .c)
    zig cc -shared -fPIC -O2 -I"$inc" "$c" -o "$m$suf" > cc.log 2>&1 || { echo "### FAIL $n (cc $c)"; head -5 cc.log; ok=0; }
  done
  if [ $ok -eq 1 ]; then
    python3 principal.py > py.out 2>&1
    if ! "$zy" build principal.py > b.log 2>&1; then echo "### FAIL $n (build)"; grep -m5 error b.log; fail=$((fail+1))
    else
      timeout 60 ./zy-out/program > zy.out 2>&1
      if diff py.out zy.out > d.txt; then pass=$((pass+1)); else echo "### FAIL $n"; head -10 d.txt; fail=$((fail+1)); fi
    fi
  else fail=$((fail+1)); fi
  cd "$here"; rm -rf "$w"
done
echo "capi: $pass passed, $fail failed"
[ $fail -eq 0 ]
