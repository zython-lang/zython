#!/usr/bin/env bash
# `zy fmt`: in.py formats to want.py, a second pass changes nothing, and
# `--check` fails before and passes after.
set -u
here=$(cd "$(dirname "$0")" && pwd)
zy="${ZY:-$here/../../zig-out/bin/zy}"
[ -x "$zy" ] || { echo "missing $zy (run: zig build)"; exit 1; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp "$here/in.py" "$work/prog.py"
cd "$work" || exit 1
fail=0
"$zy" fmt --check prog.py > /dev/null && { echo "FAIL: --check passed on an unformatted file"; fail=1; }
"$zy" fmt prog.py > /dev/null || { echo "FAIL: zy fmt exit status"; fail=1; }
diff "$here/want.py" prog.py || { echo "FAIL: output differs"; fail=1; }
"$zy" fmt --check prog.py > /dev/null || { echo "FAIL: not idempotent"; fail=1; }
"$zy" fmt - < "$here/in.py" | diff -q - prog.py > /dev/null || { echo "FAIL: stdin output differs"; fail=1; }
if [ $fail -eq 0 ]; then echo "fmt: 1 passed, 0 failed"; else echo "fmt: 0 passed, 1 failed"; fi
exit $fail
