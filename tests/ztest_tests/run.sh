#!/usr/bin/env bash
# `zy test`: discovers test_calc.py (test functions, two of them failing) and
# pkg/stack_test.py (unittest), and must report 2 passed, 2 failed, exit 1.
set -u
here=$(cd "$(dirname "$0")" && pwd)
zy="${ZY:-$here/../../zig-out/bin/zy}"
[ -x "$zy" ] || { echo "missing $zy (run: zig build)"; exit 1; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp -r "$here/proj/." "$work/"
cd "$work" || exit 1
"$zy" test > out.txt 2>&1
code=$?
fail=0
[ $code -eq 1 ] || { echo "FAIL: exit status $code (expected 1)"; fail=1; }
grep -q "^PASS test_calc.py::test_add$" out.txt || { echo "FAIL: test_add not reported"; fail=1; }
grep -q "^FAIL test_calc.py::test_fail: AssertionError: bad sum$" out.txt || { echo "FAIL: test_fail not reported"; fail=1; }
grep -q "^2 passed, 2 failed (2 files)$" out.txt || { echo "FAIL: summary"; cat out.txt; fail=1; }
ls -a | grep -q zytest_ && { echo "FAIL: runner file left behind"; fail=1; }
if [ $fail -eq 0 ]; then echo "ztest: 1 passed, 0 failed"; else echo "ztest: 0 passed, 1 failed"; fi
exit $fail
