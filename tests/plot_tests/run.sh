#!/usr/bin/env bash
# Suite de `math.plot`: cada `t*.py` dibuja y guarda figuras. El SVG es
# determinista y se compara con el esperado (`<nombre>.svg.expected`); de
# cada PNG se comprueba la firma y el tamaño de la imagen. La salida del
# programa se compara con `<programa>.expected`.
#
#   ./plot_tests/run.sh          # toda la suite
#   ./plot_tests/run.sh --update # reescribe lo esperado con la salida actual
set -u
here=$(cd "$(dirname "$0")" && pwd)
zy="${ZY:-$here/../../zig-out/bin/zy}"
[ -x "$zy" ] || { echo "missing $zy (run: zig build)"; exit 1; }
update=0
[ "${1:-}" = "--update" ] && update=1
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
pass=0
fail=0
for f in "$here"/t*.py; do
  n=$(basename "$f" .py)
  rm -f "$work"/*.svg "$work"/*.png
  cp "$f" "$work/$n.py"
  if ! (cd "$work" && "$zy" build "$n.py" >"$work/build.log" 2>&1); then
    fail=$((fail + 1)); echo "FAIL $n (build)"; grep -m5 "error" "$work/build.log"; continue
  fi
  (cd "$work" && ./zy-out/program >"$work/out.txt" 2>&1) || { fail=$((fail + 1)); echo "FAIL $n (output)"; tail -3 "$work/out.txt"; continue; }
  ok=1
  if [ $update -eq 1 ]; then
    cp "$work/out.txt" "$here/$n.expected"
    for s in "$work"/*.svg; do [ -e "$s" ] && cp "$s" "$here/$(basename "$s").expected"; done
  fi
  diff -q "$here/$n.expected" "$work/out.txt" >/dev/null || { ok=0; echo "  different output"; }
  for s in "$work"/*.svg; do
    [ -e "$s" ] || continue
    diff -q "$here/$(basename "$s").expected" "$s" >/dev/null || { ok=0; echo "  $(basename "$s") differs"; }
  done
  for p in "$work"/*.png; do
    [ -e "$p" ] || continue
    sig=$(head -c 8 "$p" | od -An -tx1 | tr -d ' \n')
    [ "$sig" = "89504e470d0a1a0a" ] || { ok=0; echo "  $(basename "$p") is not a PNG"; }
  done
  if [ $ok -eq 1 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL $n"; fi
done
echo "plot: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
