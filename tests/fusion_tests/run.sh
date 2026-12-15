#!/usr/bin/env bash
# Fusión (docs/INVESTIGACION_BYPASS.md, sección 9): cada subdirectorio tNN/
# tiene dos o más programas Python que hablan por sockets locales. Se
# compilan juntos en un ejecutable (`zy build a.py b.py`) y la salida,
# ordenada (los compartimentos imprimen a la vez), tiene que ser la misma que
# ejecutándolos con CPython como procesos separados. Además se comprueba que
# el ejecutable fusionado no abre ningún puerto del sistema. Se compara la
# salida estándar (las trazas de error van aparte).
set -u
here=$(cd "$(dirname "$0")" && pwd)
zy="${ZY:-$here/../../zig-out/bin/zy}"
pass=0; fail=0
for d in "$here"/t*/; do
  n=$(basename "$d")
  w=$(mktemp -d)
  cp "$d"/*.py "$w/"
  cd "$w" || exit 1
  progs=$(cat "$d/orden" 2>/dev/null || ls *.py | tr '\n' ' ')
  # CPython: el primero en segundo plano (el que escucha), el resto después.
  set -- $progs
  first=$1; shift
  : > py.out
  python3 "$first" >> py.out 2>/dev/null & pid=$!
  sleep 0.5
  # Los demás a la vez, como corren los compartimentos.
  for p in "$@"; do python3 "$p" >> py.out 2>/dev/null & done
  wait
  if ! "$zy" build $progs > b.log 2>&1; then
    echo "### FAIL $n (build)"; grep -m5 error b.log; fail=$((fail+1)); cd "$here"; rm -rf "$w"; continue
  fi
  ./zy-out/program > zy.out 2>/dev/null &
  zpid=$!
  sleep 0.3
  ports=$(ss -ltnp 2>/dev/null | grep -c "pid=$zpid," || true)
  wait $zpid
  if [ "$ports" != "0" ]; then echo "### FAIL $n (opened $ports ports)"; fail=$((fail+1));
  elif diff <(sort py.out) <(sort zy.out) > d.txt; then pass=$((pass+1));
  else echo "### FAIL $n (output)"; head -10 d.txt; fail=$((fail+1)); fi
  # Lo mismo en WebAssembly (WASI con Node): los compartimentos son pilas
  # suspendibles (JSPI) y no hay sockets en absoluto.
  if command -v node > /dev/null; then
    if ! "$zy" build --target wasi $progs > bw.log 2>&1; then
      echo "### FAIL $n (build wasi)"; grep -m5 error bw.log; fail=$((fail+1))
    else
      timeout 60 node --no-warnings zy-out/run_wasi.mjs zy-out/program.wasm > zw.out 2>/dev/null
      if diff <(sort py.out) <(sort zw.out) > dw.txt; then pass=$((pass+1));
      else echo "### FAIL $n (wasi output)"; head -10 dw.txt; fail=$((fail+1)); fi
    fi
  fi
  # En paralelo (`--parallel`): un hilo, un montón y un GIL por compartimento.
  if ! "$zy" build --parallel $progs > bp.log 2>&1; then
    echo "### FAIL $n (parallel build)"; grep -m5 error bp.log; fail=$((fail+1))
  else
    timeout 60 ./zy-out/program > zp.out 2>/dev/null
    if diff <(sort py.out) <(sort zp.out) > dp.txt; then pass=$((pass+1));
    else echo "### FAIL $n (parallel output)"; head -10 dp.txt; fail=$((fail+1)); fi
  fi
  # Windows x64 (con Wine, si está): fibras con la convención de Win64.
  if command -v wine > /dev/null; then
    if ! "$zy" build --target windows $progs > bx.log 2>&1; then
      echo "### FAIL $n (build windows)"; grep -m5 error bx.log; fail=$((fail+1))
    else
      WINEDEBUG=-all timeout 120 wine zy-out/program.exe 2>/dev/null | tr -d '\r' > zx.out
      if diff <(sort py.out) <(sort zx.out) > dx.txt; then pass=$((pass+1));
      else echo "### FAIL $n (windows output)"; head -10 dx.txt; fail=$((fail+1)); fi
    fi
  fi
  # Y en el navegador (Firefox headless), con zython.js.
  if command -v firefox > /dev/null; then
    if ! "$zy" build --target web $progs > bb.log 2>&1; then
      echo "### FAIL $n (build web)"; grep -m5 error bb.log; fail=$((fail+1))
    else
      python3 "$here/../web_tests/browser.py" zy-out/web 30 > web.log 2>&1
      sed -n 's/^out: //p' web.log > zb.out
      # Las trazas de Python salen por stderr (console.error → "err:"), como
      # en nativo; un fallo de la página es no terminar.
      if grep -q '^err: timeout' web.log; then echo "### FAIL $n (web)"; grep -m5 '^err:' web.log; fail=$((fail+1));
      elif diff <(sort py.out) <(sort zb.out) > db.txt; then pass=$((pass+1));
      else echo "### FAIL $n (web output)"; head -10 db.txt; fail=$((fail+1)); fi
    fi
  fi
  cd "$here"; rm -rf "$w"
done
echo "fusion: $pass passed, $fail failed"
[ $fail -eq 0 ]
