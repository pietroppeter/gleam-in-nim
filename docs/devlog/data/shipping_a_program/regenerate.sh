#!/bin/sh
# Regenerates the data of the post "Shipping a program". Needs Erlang/OTP 27 or
# later, rebar3 and Elixir with Hex on the PATH, and GLEAM_BIN (the reference
# gleam 1.19.2).
set -e
here=$(cd "$(dirname "$0")" && pwd)
cd "$here/../../../.."
nim c -d:release -o:build/gleamc tools/gleamc.nim
nim r -d:release tests/test_commands.nim | grep -E "\[OK\]|FAILED|SKIPPED" | sed 's/^ *//' \
  > "$here/test_commands.txt"
sh "$here/escripts.sh"
sh "$here/rebar_and_mix.sh"
