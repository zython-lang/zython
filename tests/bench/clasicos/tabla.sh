#!/usr/bin/env bash
# La tabla de la página de benchmarks (zython-site-dist/benchmarks/):
# CPython, Codon, Mojo, Zig y Zython en los seis programas, el mejor de N
# ejecuciones (N=7 por omisión) del proceso entero, en segundos.
#   ./tests/bench/clasicos/tabla.sh [N] [--sin-python]
# Las versiones Mojo y Zig (otros/) son el mismo algoritmo con tipos. Cada
# salida se compara con la de CPython (con --sin-python, con la guardada de
# una vuelta anterior): si no coincide, el tiempo va marcado con `!`. Codon y
# Mojo son opcionales; "—" es que no está o que no compiló el programa.
# Cada ejecución va con un límite de memoria (cgroup de 3 GB con
# systemd-run; si no hay, `ulimit -v`, que Mojo no tolera).
set -u
here=$(cd "$(dirname "$0")" && pwd)
root="$here/../../.."
# El `zy` del árbol (./build.sh) o, si no, el instalado.
zy="$root/zig-out/bin/zy"
[ -x "$zy" ] || zy="$(command -v zy || true)"
[ -n "$zy" ] || { echo "tabla.sh: zy not found (run ./build.sh or install Zython)" >&2; exit 1; }
# La columna Zig usa el compilador que gestiona zy (~/.zython/zig).
zig="${ZY_ZIG:-$HOME/.zython/zig/zig}"
[ -x "$zig" ] || zig="$(command -v zig || true)"
codon="${CODON:-$(command -v codon || echo "$root/.herramientas/codon-deploy-linux-x86_64/bin/codon")}"
mojo="${MOJO:-$(command -v mojo || echo "$HOME/.local/bin/mojo")}"
out="$here/.build/tabla"
mkdir -p "$out"
N=7
con_python=1
for a in "$@"; do
  case "$a" in --sin-python) con_python=0;; [0-9]*) N=$a;; esac
done
progs="nbody spectral_norm fannkuch binary_trees sieve sum_squares"

if systemd-run --user --scope -q -p MemoryMax=3G -p MemorySwapMax=0 true 2>/dev/null; then
  limite() { systemd-run --user --scope -q -p MemoryMax=3G -p MemorySwapMax=0 timeout 600 "$@"; }
else
  limite() { (ulimit -v 3000000; timeout 600 "$@"); }
fi

mejor() {  # mejor de N, en segundos; "FALLA" si alguna ejecución falla
  local b=999999999
  for _ in $(seq "$N"); do
    local s e t
    s=$(date +%s%N); limite "$@" > /dev/null 2>&1 || { echo FALLA; return; }; e=$(date +%s%N)
    t=$(( (e - s) / 1000000 ))
    [ "$t" -lt "$b" ] && b=$t
  done
  printf "%d.%03d" $((b / 1000)) $((b % 1000))
}

# Compila las cinco versiones de un programa; deja los ejecutables en $out.
construir() {
  local n=$1 f="$here/$1.py"
  ( cd "$out" && "$zy" build "$f" > "$n.zy.log" 2>&1 && cp zy-out/program "$n.zython" ) || rm -f "$out/$n.zython"
  if [ -x "$codon" ]; then "$codon" build -release -o "$out/$n.codon" "$f" > "$out/$n.codon.log" 2>&1 || rm -f "$out/$n.codon"; fi
  if [ -x "$mojo" ]; then "$mojo" build -O3 "$here/otros/$n.mojo" -o "$out/$n.mojo" > "$out/$n.mojo.log" 2>&1 || rm -f "$out/$n.mojo"; fi
  if [ -n "$zig" ]; then "$zig" build-exe -OReleaseFast -lc --cache-dir "$out/zig-cache" -femit-bin="$out/$n.zig" "$here/otros/$n.zig" > "$out/$n.zig.log" 2>&1 || rm -f "$out/$n.zig"; fi
}

printf "%-16s %9s %9s %9s %9s %9s\n" programa cpython codon mojo zig zython
for n in $progs; do
  construir "$n"
  tp="—"
  if [ $con_python -eq 1 ]; then
    limite python3 "$here/$n.py" > "$out/$n.py.out" 2>&1
    tp=$(mejor python3 "$here/$n.py")
  fi
  fila=("$tp")
  for l in codon mojo zig zython; do
    x="$out/$n.$l"
    if [ ! -x "$x" ]; then fila+=("—"); continue; fi
    limite "$x" > "$out/$n.$l.out" 2>&1
    t=$(mejor "$x")
    # Una salida distinta de la de CPython se mide igual, marcada con `!`.
    cmp -s "$out/$n.py.out" "$out/$n.$l.out" || t="$t!"
    fila+=("$t")
  done
  printf "%-16s %9s %9s %9s %9s %9s\n" "$n" "${fila[@]}"
done
