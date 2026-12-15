#!/usr/bin/env bash
# `zy dap`: client.py launches prog.py under the adapter: a breakpoint,
# the stack, the parameters, a step, continue to the end.
# output must match expected.txt.
set -u
here=$(cd "$(dirname "$0")" && pwd)
zy="${ZY:-$here/../../zig-out/bin/zy}"
[ -x "$zy" ] || { echo "missing $zy (run: zig build)"; exit 1; }
command -v python3 >/dev/null || { echo "dap: skipped (no python3)"; exit 0; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp "$here/prog.py" "$here/client.py" "$work/"
cd "$work" || exit 1
timeout 300 python3 client.py "$zy" > out.txt 2>&1
if diff "$here/expected.txt" out.txt > diff.txt; then
  echo "dap: 1 passed, 0 failed"; exit 0
fi
echo "FAIL dap"; head -20 diff.txt; echo "dap: 0 passed, 1 failed"; exit 1
