#!/bin/sh
# The proof of milestone M6, "A real build tool": with the port alone (no reference binary on
# the PATH), make a fresh project, add a Hex dependency, build it, test it and run it.
# JavaScript always (needs Node); Erlang too when `erl` is on the PATH (OTP 27 or later, for
# the string sigils Gleam 1.19.2 writes).
#
#   sh tools/m6check.sh [GLEAMC]     (default build/gleamc, built with -d:ssl)
set -e
cd "$(dirname "$0")/.."
gleamc=$(realpath "${1:-build/gleamc}")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
"$gleamc" new m6_check > /dev/null
cd m6_check
"$gleamc" add gleam_json
targets="javascript"
command -v erl > /dev/null && targets="$targets erlang"
for t in $targets; do
  "$gleamc" build --target $t
  "$gleamc" test --target $t
  out=$("$gleamc" run --target $t | tail -1)
  [ "$out" = "Hello from m6_check!" ] || { echo "ERROR $t: run printed: $out"; exit 1; }
  echo "m6check: $t: new, add, build, test and run work"
done
