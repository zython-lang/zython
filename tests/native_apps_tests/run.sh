#!/usr/bin/env bash
# Focused unit/smoke tests for §2b & §2c infrastructure modules:
# curses, zython.window, zython.gfx2d, zython.font, zython.ui,
# zython.textbuf, zython.audio, zython.codecs, zython.gameloop,
# SPSC queue, and colored compiler diagnostics.
set -u
here=$(cd "$(dirname "$0")" && pwd)
zy="${ZY:-$here/../../zig-out/bin/zy}"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
cd "$work" || exit 1
pass=0; fail=0
for f in "$here"/t*.py; do
  n=$(basename "$f" .py)
  if [ $# -ge 1 ]; then case "$n" in $1*) ;; *) continue;; esac; fi
  if ! "$zy" build "$f" > build.log 2>&1; then
    echo "### FAIL $n (build)"
    head -15 build.log
    fail=$((fail+1))
    continue
  fi
  if ! (export TERM=xterm-256color; ulimit -v 4500000; timeout 60 ./zy-out/program > zy.out 2>&1); then
    echo "### FAIL $n (run)"
    head -15 zy.out
    fail=$((fail+1))
    continue
  fi
  if cmp -s "$here/$n.expected" zy.out; then
    pass=$((pass+1))
  else
    echo "### FAIL $n (output)"
    diff "$here/$n.expected" zy.out | head -20
    fail=$((fail+1))
  fi
done
echo "native_apps: PASS=$pass FAIL=$fail"
[ $fail -eq 0 ]
