#!/bin/sh
# Builds and runs mixed/ (one Erlang dependency built by rebar3, thoas, and one
# Elixir dependency built by mix, decimal) with the reference gleam and with the
# port's build/gleamc, in the same folder one after the other (the BEAM files
# record the path of their source), and compares the output of `gleam run` and
# every file of build/dev. Writes rebar_and_mix.txt here.
#
# Needs on the PATH: Erlang/OTP 27 or later, rebar3, Elixir with Hex
# (`mix local.hex --force`); GLEAM_BIN, the reference gleam 1.19.2.
set -e
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../../.." && pwd)
work=$(mktemp -d)/mixed
cp -R "$here/mixed" "$work"
cd "$work"
# The port does not download dependencies yet (the step hex-client).
"$GLEAM_BIN" deps download > /dev/null 2>&1
files() {
  (cd build/dev && find . -type f | LC_ALL=C sort | while read -r f; do
    echo "$f $(md5sum < "$f" | cut -c1-8)"; done)
}
rm -rf build/dev
"$GLEAM_BIN" run < /dev/null 2>&1 | sed 's/in [0-9.]*s$/in TIME/' > ../reference-run.txt
files > ../reference-files.txt
rm -rf build/dev
"$root/build/gleamc" run < /dev/null 2>&1 | sed 's/in [0-9.]*s$/in TIME/' > ../port-run.txt
files > ../port-files.txt
out="$here/rebar_and_mix.txt"
{
  echo "== gleam run, reference"; cat ../reference-run.txt
  echo "== gleam run, port"; cat ../port-run.txt
  if cmp -s ../reference-run.txt ../port-run.txt; then echo "run: same"; else echo "run: DIFFERENT"; fi
  echo "== build/dev files that differ (path, md5 reference, md5 port)"
  join ../reference-files.txt ../port-files.txt | awk '$2 != $3'
  echo "files: $(wc -l < ../reference-files.txt) reference, $(wc -l < ../port-files.txt) port"
} > "$out"
cat "$out"
