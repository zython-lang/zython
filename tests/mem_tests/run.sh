#!/usr/bin/env bash
# Suite de memoria (FASE E).
#
# Cada `.zy` es a la vez un programa Zython y un programa Python. El runner
# comprueba dos cosas:
#
#   1. Paridad: la salida y el codigo de salida coinciden con Python. Esto es
#      lo que detecta una liberacion de mas (un use-after-free cambia o rompe
#      la salida).
#   2. Que se libere lo que debe y no lo que no: `# yes_free: a, b` exige que
#      esos nombres se liberen en el Zig generado, y `# no_free: c, d` que no.
#      Comprobar solo la salida no basta: un test puede pasar sin ejercitar su
#      caso si el compilador descarta la optimizacion por otro motivo.
#   3. Presupuesto de memoria: si el programa declara `# maxrss_kb: N` en una
#      linea de cabecera, su RSS maximo debe quedar por debajo. Esto es lo que
#      detecta una liberacion de menos: una fuga crece con las vueltas del
#      bucle, asi que se sale del presupuesto enseguida.
#
# El RSS se mide con el `time` de zsh (`%M`, en KB), que mide solo el hijo.
#
#   ./mem_tests/run.sh          # toda la suite
#   ./mem_tests/run.sh 02       # solo los casos que empiezan por "02"
set -u
here=$(cd "$(dirname "$0")" && pwd)
zy="${ZY:-$here/../../zig-out/bin/zy}"
[ -x "$zy" ] || { echo "missing $zy (run: zig build)"; exit 1; }
command -v zsh >/dev/null || { echo "missing zsh (used to measure the RSS)"; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work" || exit 1

pass=0; fail=0
for f in "$here"/*.zy; do
  n=$(basename "$f" .zy)
  if [ $# -ge 1 ]; then case "$n" in $1*) ;; *) continue;; esac; fi

  python3 "$f" > py.out 2> py.err; py_rc=$?
  if ! "$zy" build "$f" > build.log 2>&1; then
    echo "### FAIL $n (build)"; head -5 build.log; fail=$((fail+1)); continue
  fi
  ./zy-out/program > zy.out 2> zy.err; zy_rc=$?

  if ! cmp -s py.out zy.out || [ $py_rc -ne $zy_rc ]; then
    echo "### FAIL $n (output; rc python=$py_rc zython=$zy_rc)"
    diff py.out zy.out | head -8
    fail=$((fail+1)); continue
  fi

  # `# no_free: nombre` exige que ese nombre NO se libere, comprobandolo en el
  # Zig generado. Un test que solo mira la salida puede pasar sin ejercitar su
  # caso: paso de verdad en esta suite, con una lista que escapaba y que el
  # compilador dejaba de liberar por una razon distinta a la que el test creia
  # estar comprobando.
  # Solo el código del programa: el preludio del runtime también llama a
  # `__zy_free_value` con sus propios nombres de parámetro (`xs`...).
  sed -n '/^\/\/ ---- end prelude ----$/,$p' zy-out/main.zig > user.zig
  nf_bad=0
  while IFS= read -r nm; do
    [ -z "$nm" ] && continue
    if grep -q "__zy_free_value($nm)" user.zig; then
      echo "### FAIL $n (frees '$nm', which escapes the iteration)"
      nf_bad=1
    fi
  done <<< "$(sed -n 's/^# *no_free: *\(.*\)$/\1/p' "$f" | tr ',' '\n' | tr -d ' ')"
  if [ $nf_bad -ne 0 ]; then fail=$((fail+1)); continue; fi

  # `# yes_free: nombre` exige lo contrario: que si se libere.
  yf_bad=0
  while IFS= read -r nm; do
    [ -z "$nm" ] && continue
    if ! grep -q "__zy_free_value($nm)" user.zig; then
      echo "### FAIL $n (does not free '$nm', which does not escape)"
      yf_bad=1
    fi
  done <<< "$(sed -n 's/^# *yes_free: *\(.*\)$/\1/p' "$f" | tr ',' '\n' | tr -d ' ')"
  if [ $yf_bad -ne 0 ]; then fail=$((fail+1)); continue; fi

  budget=$(sed -n 's/^# *maxrss_kb: *\([0-9]\+\).*/\1/p' "$f" | head -1)
  if [ -n "$budget" ]; then
    rss=$(zsh -c 'TIMEFMT="%M"; time ./zy-out/program >/dev/null' 2>&1 | tail -1)
    if [ -z "$rss" ] || [ "$rss" -gt "$budget" ]; then
      echo "### FAIL $n (memory: ${rss} KB > ${budget} KB budget)"
      fail=$((fail+1)); continue
    fi
    echo "ok $n (${rss} KB / ${budget} KB)"
  else
    echo "ok $n"
  fi
  pass=$((pass+1))
done
echo "PASS=$pass FAIL=$fail"
[ $fail -eq 0 ]
