#!/bin/sh
# Compila un programa de tests/web_tests con --target web y lo ejecuta en
# Firefox headless: tests/web_tests/run1.sh 01_dom.py
here=$(cd "$(dirname "$0")" && pwd)
zy="${ZY:-$here/../../zig-out/bin/zy}"
work="$here/.work/${1%.py}"
mkdir -p "$work"
cp "$here/$1" "$work/"
cd "$work" || exit 1
"$zy" build "$1" --target web >/dev/null || exit 1
python3 "$here/browser.py" zy-out/web "${2:-35}"
