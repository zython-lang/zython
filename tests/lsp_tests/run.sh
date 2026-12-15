#!/usr/bin/env bash
# `zy lsp`: client.py drives the server over stdio (initialize, open, hover,
# definition, completion, an edit with an error, save, shutdown) and its
# output must match expected.txt.
set -u
here=$(cd "$(dirname "$0")" && pwd)
zy="${ZY:-$here/../../zig-out/bin/zy}"
[ -x "$zy" ] || { echo "missing $zy (run: zig build)"; exit 1; }
command -v python3 >/dev/null || { echo "lsp: skipped (no python3)"; exit 0; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp "$here/app.py" "$here/calc.py" "$here/client.py" "$work/"
cd "$work" || exit 1
timeout 300 python3 client.py "$zy" > out.txt 2>&1
if diff "$here/expected.txt" out.txt > diff.txt && ! ls -a | grep -q zylsp; then
  echo "lsp: 1 passed, 0 failed"; exit 0
fi
echo "FAIL lsp"; head -20 diff.txt; echo "lsp: 0 passed, 1 failed"; exit 1
