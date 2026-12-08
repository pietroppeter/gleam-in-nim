#!/bin/sh
# Exports an escript of upstream's test package hello_joe and of mixed/ (with a
# rebar3 and a mix dependency) with the reference gleam and with the port's
# build/gleamc, runs each, and records the size and the output. Writes
# escripts.txt here. Needs what rebar_and_mix.sh needs.
set -e
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../../.." && pwd)
out="$here/escripts.txt"
: > "$out"
for project in "$root/tests/golden/test_commands/packages/hello_joe" "$here/mixed"; do
  name=$(basename "$project")
  for who in reference port; do
    work=$(mktemp -d)/$name
    cp -R "$project" "$work"
    cd "$work"
    "$GLEAM_BIN" deps download > /dev/null 2>&1 || true
    if [ "$who" = reference ]; then bin="$GLEAM_BIN"; else bin="$root/build/gleamc"; fi
    "$bin" export escript < /dev/null > /dev/null 2>&1
    size=$(wc -c < "$name")
    output=$(escript "./$name" 2>&1 | tr '\n' ' ' | sed 's/\x1b\[[0-9;]*m//g')
    echo "$name $who $size bytes, runs: $output" >> "$out"
  done
done
cat "$out"
