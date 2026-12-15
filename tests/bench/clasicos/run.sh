#!/usr/bin/env bash
# Zython contra Codon (y Python como referencia de salida) en los clásicos.
#   ./bench/clasicos/run.sh [prefijo] [--sin-python]
# Mide el tiempo del proceso entero, el mejor de 7 ejecuciones (con 3 el ruido
# de la máquina tapaba diferencias del 5%).
set -u
here=$(cd "$(dirname "$0")" && pwd)
root="$here/../../.."
zy="$root/zig-out/bin/zy"
codon="${CODON:-$(command -v codon || echo "$root/.herramientas/codon-deploy-linux-x86_64/bin/codon")}"
out="$here/.build"
mkdir -p "$out"
filtro="${1:-}"
con_python=1
for a in "$@"; do [ "$a" = "--sin-python" ] && con_python=0; done
[ "$filtro" = "--sin-python" ] && filtro=""

mejor() {  # mejor de 3, en segundos
  local b=999999
  for _ in 1 2 3 4 5 6 7; do
    local s e t
    s=$(date +%s%N); "$@" > /dev/null; e=$(date +%s%N)
    t=$(( (e - s) / 1000000 ))
    [ "$t" -lt "$b" ] && b=$t
  done
  printf "%d.%03d" $((b / 1000)) $((b % 1000))
}

printf "%-16s %10s %10s %8s  %s\n" programa zython codon z/c salida
for f in "$here"/*.py; do
  n=$(basename "$f" .py)
  case "$n" in $filtro*) ;; *) continue;; esac
  ( cd "$out" && "$zy" build "$f" > "$n.zy.log" 2>&1 && cp zy-out/program "$n.zy" ) || { echo "$n: FALLA zython build"; continue; }
  "$codon" build -release -o "$out/$n.codon" "$f" > "$out/$n.codon.log" 2>&1 || { echo "$n: FALLA codon build"; continue; }
  "$out/$n.zy" > "$out/$n.zy.out"
  "$out/$n.codon" > "$out/$n.codon.out"
  ok="="
  if [ $con_python -eq 1 ]; then
    python3 "$f" > "$out/$n.py.out"
    cmp -s "$out/$n.py.out" "$out/$n.zy.out" || ok="ZYTHON!=PY"
    cmp -s "$out/$n.py.out" "$out/$n.codon.out" || ok="$ok codon!=py"
  fi
  tz=$(mejor "$out/$n.zy")
  tc=$(mejor "$out/$n.codon")
  r=$(echo "scale=2; $tz / $tc" | bc)
  printf "%-16s %10s %10s %8s  %s\n" "$n" "$tz" "$tc" "$r" "$ok"
done
