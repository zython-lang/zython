#!/bin/sh
# Suite web: cada NN_*.py se compila con --target web y corre en Firefox
# headless (browser.py). Se compara la salida ordenada (los eventos, timers y
# respuestas de red llegan en orden variable; sin console.log, que lleva tiempos)
# con NN_*.expected.
here=$(cd "$(dirname "$0")" && pwd)
pass=0
fail=0
for f in "$here"/[0-9][0-9]_*.py; do
  n=$(basename "$f" .py)
  got=$("$here/run1.sh" "$n.py" 2>&1 | grep -v "^log:" | sort)
  if [ "$got" = "$(sort "$here/$n.expected")" ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    echo "FAIL $n"
    echo "$got" | diff "$here/$n.expected" - | head -20
  fi
done
echo "web: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
