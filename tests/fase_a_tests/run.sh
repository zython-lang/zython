#!/usr/bin/env bash
# Suite de paridad de la FASE A (sintaxis del parser).
#
# Cada `NN_nombre.zy` es a la vez un programa Zython y un programa Python: el
# runner reemplaza `def main():` por `if True:` para ejecutarlo con Python y
# compara su salida con la del binario generado por `zy run`.
#
#   ./fase_a_tests/run.sh          # toda la suite
#   ./fase_a_tests/run.sh 05       # solo los casos que empiezan por "05"
set -u
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
zy="${ZY:-$root/zig-out/bin/zy}"
[ -x "$zy" ] || { echo "missing $zy (run: zig build)"; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work" || exit 1

pass=0
fail=0
failed=()
for f in "$here"/*.zy; do
  n=$(basename "$f" .zy)
  if [ $# -ge 1 ]; then case "$n" in $1*) ;; *) continue;; esac; fi
  py=$(python3 -c "
src = open('$f').read().replace('def main():', 'if True:', 1)
exec(compile(src, '$n', 'exec'))" 2>&1)
  zy_out=$("$zy" run "$f" 2>&1 | grep -v '^generated:\|^built:')
  if [ "$py" == "$zy_out" ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    failed+=("$n")
    echo "### FAIL $n"
    echo "--- python: $py"
    echo "--- zython: $(echo "$zy_out" | head -6)"
  fi
done
echo "PASS=$pass FAIL=$fail"
[ $fail -eq 0 ] || { echo "failed: ${failed[*]}"; exit 1; }
