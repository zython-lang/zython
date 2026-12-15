#!/usr/bin/env bash
# Hilos reales en WebAssembly (codegen/rt_wasm_hilos.zig): cada `tNN_*.py`
# usa `threading`; compilado con `--target wasi` y ejecutado en Node, cada
# hilo es un Worker con la misma memoria. La salida tiene que ser la de
# CPython. Necesita `node`.
set -u
here=$(cd "$(dirname "$0")" && pwd)
zy="${ZY:-$here/../../zig-out/bin/zy}"
command -v node > /dev/null || { echo "wasm-threads: no node (skipped)"; exit 0; }
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
cd "$w" || exit 1
pass=0; fail=0
for f in "$here"/t*.py; do
  n=$(basename "$f" .py)
  cp "$f" p.py
  python3 p.py > py.out 2>&1
  if ! "$zy" build --target wasi p.py > b.log 2>&1; then echo "### FAIL $n (build)"; grep -m5 error b.log; fail=$((fail+1)); continue; fi
  if [ ! -f zy-out/program.threads.wasm ]; then echo "### FAIL $n (no threaded build)"; fail=$((fail+1)); continue; fi
  timeout 60 node --no-warnings zy-out/run_wasi.mjs zy-out/program.wasm > zy.out 2>&1
  if diff py.out zy.out > d.txt; then pass=$((pass+1)); else echo "### FAIL $n"; head -10 d.txt; fail=$((fail+1)); fi
done
echo "wasm-hilos: $pass passed, $fail failed"
[ $fail -eq 0 ]
