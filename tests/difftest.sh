#!/bin/bash
# Differential test: run every tests/cases/*.lua under the real `lua` and compare with the expected .out
# (chunk names are normalised: real lua says "name.lua:3:", MKLua says "name:3:").  Usage: tests/difftest.sh [case]
cd "$(dirname "$0")/cases" || exit 1
S=$(mktemp -d)
for f in ${1:-*}.lua; do
  n=${f%.lua}; d=$(mktemp -d)
  for x in $n.f.*; do [ -e "$x" ] && cp "$x" "$d/${x#$n.f.}"; done
  cp "$f" "$d/"; inp=/dev/null; [ -f $n.in ] && inp=$PWD/$n.in
  (cd "$d"; lua "$f" < "$inp" 2>&1 | sed "s/^lua: //; s/$n\.lua:/$n:/g; /^stack traceback/,\$d; /^\t\[C\]/d") > "$S/$n.real"
  echo "== $n"; diff -a <(sed 's/^ERROR: //' $n.out) "$S/$n.real" | cut -c1-200 | head -${2:-20}
done
