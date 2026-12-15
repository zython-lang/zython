#!/usr/bin/env bash
# Paridad de módulos (FASE B). Cada subdirectorio `t*/` es un programa Zython
# con varios módulos; el runner copia los `.zy` a `.py` en un directorio
# temporal para ejecutarlo con Python y compara la salida con la de `zy`.
# Un directorio con `expect_error.txt` debe fallar al compilar con ese mensaje.
set -u
here=$(cd "$(dirname "$0")" && pwd)
zy="${ZY:-$here/../../zig-out/bin/zy}"
pass=0; fail=0
for d in "$here"/t*/; do
  n=$(basename "$d")
  if [ $# -ge 1 ]; then case "$n" in $1*) ;; *) continue;; esac; fi
  if [ -f "$d/expect_error.txt" ]; then
    out=$(cd "$d" && "$zy" build main.zy 2>&1)
    if echo "$out" | grep -qF "$(cat "$d/expect_error.txt")"; then
      pass=$((pass+1))
    else
      fail=$((fail+1)); echo "### FAIL $n (expected error)"; echo "$out" | head -3
    fi
    continue
  fi
  work=$(mktemp -d)
  (cd "$d" && find . -name '*.zy' -print0 | while IFS= read -r -d '' f; do
     mkdir -p "$work/$(dirname "$f")"; cp "$f" "$work/${f%.zy}.py"; done)
  py=$(cd "$work" && python3 main.py 2>&1); py_rc=$?
  build=$(cd "$d" && "$zy" build main.zy 2>&1)
  if [ $? -ne 0 ]; then
    fail=$((fail+1)); echo "### FAIL $n (build)"; echo "$build" | head -3; rm -rf "$work"; continue
  fi
  zy_out=$(cd "$d" && ./zy-out/program 2>&1); zy_rc=$?
  rm -rf "$work"
  if [ "$py" == "$zy_out" ] && [ $py_rc -eq $zy_rc ]; then
    pass=$((pass+1))
  else
    fail=$((fail+1)); echo "### FAIL $n"; diff <(echo "$py") <(echo "$zy_out") | head -8
  fi
done
echo "PASS=$pass FAIL=$fail"
[ $fail -eq 0 ]
