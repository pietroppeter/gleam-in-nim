#!/bin/sh
# Regenerates the data of the post "Running the program": upstream's output
# tests, replayed by the port (needs OTP 27+ and Node on the PATH; Deno and
# Bun runs are skipped when they are missing), and `gleam run` on one of its
# projects, by the port and by the reference ($GLEAM_BIN), twice each: once
# for a module that does not exist, once for one that panics.
set -e
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../../.." && pwd)
cd "$root"
nim r -d:release --hints:off tests/test_output.nim 2>/dev/null | grep -E '^\s*\[(OK|FAILED)\]|^skipped' > "$here/test_output.txt"
nim c -d:release --hints:off -o:build/gleamc tools/gleamc.nim
gleam=${GLEAM_BIN:-reference/bin/gleam}
for who in port reference; do
  for module in "" "--module main"; do
    rm -rf build/running && mkdir -p build/running
    cp -r tests/golden/test_output/cases/panic_stack_trace build/running/
    name="$who$(echo "$module" | sed 's/--module /-/')"
    (cd build/running/panic_stack_trace
     if [ $who = port ]; then program=../../gleamc; else program="$root/$gleam"; case $gleam in /*) program=$gleam;; esac; fi
     $program run --target erlang $module > "$here/$name.txt" 2>&1 || echo "exit $?" >> "$here/$name.txt")
  done
done
