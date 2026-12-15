#!/usr/bin/env bash
# Paridad del compilador del playground (zyplay.wasm): cada t*.py es Python
# válido y se corre en Python y en zyplay.wasm (con Node), comparando salida
# y código de salida. Cada e*.py usa algo fuera del subconjunto y tiene que
# dar un error claro que apunte a instalar Zython (no dar otro resultado).
set -u
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
command -v node >/dev/null || { echo "playground: no node (skipped)"; exit 0; }

site="${ZYTHON_SITE_DIR:-}"
if [ -z "$site" ]; then
  for cand in "$root/zython-site-dist" "$root/../WebSite/zython-site-dist" "$root/../../WebSite/zython-site-dist"; do
    if [ -d "$cand/assets/js" ]; then site=$(cd "$cand" && pwd); break; fi
  done
fi
if [ -z "$site" ] || [ ! -f "$site/assets/js/zyplay-core.mjs" ]; then
  echo "playground: website directory not present (set ZYTHON_SITE_DIR to run; skipped)"
  exit 0
fi
export ZYTHON_SITE_DIR="$site"

# zyplay.wasm al día (la caché de Zig lo hace casi gratis si no cambió nada).
(cd "$root" && zig build playground --prefix "$site") || { echo "### FAIL playground (zig build playground)"; exit 1; }
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
pass=0; fail=0
for f in "$here"/t*.py; do
  n=$(basename "$f" .py)
  python3 "$f" > "$work/py.out" 2>/dev/null; py_rc=$?
  timeout 120 node "$here/correr.mjs" "$f" > "$work/zy.out" 2> "$work/zy.err"; zy_rc=$?
  if cmp -s "$work/py.out" "$work/zy.out" && [ $py_rc -eq $zy_rc ]; then pass=$((pass+1))
  else fail=$((fail+1)); echo "### FAIL $n (rc python=$py_rc playground=$zy_rc)"; diff "$work/py.out" "$work/zy.out" | head -6; head -5 "$work/zy.err"; fi
done
for f in "$here"/e*.py; do
  [ -f "$f" ] || continue
  n=$(basename "$f" .py)
  timeout 60 node "$here/correr.mjs" "$f" > /dev/null 2> "$work/zy.err"; rc=$?
  if [ $rc -ne 0 ] && grep -q "install Zython" "$work/zy.err"; then pass=$((pass+1))
  else fail=$((fail+1)); echo "### FAIL $n (should have said it is not supported)"; head -5 "$work/zy.err"; fi
done
# Y en un navegador de verdad (Firefox headless), también por el Worker.
if command -v firefox >/dev/null; then
  if timeout 400 python3 "$here/navegador.py" "$here"/t*.py > "$work/nav.log" 2>&1; then pass=$((pass+1))
  else fail=$((fail+1)); grep -v "^ok" "$work/nav.log" | head -10; fi
fi
echo "playground: $pass passed, $fail failed"
[ $fail -eq 0 ]
