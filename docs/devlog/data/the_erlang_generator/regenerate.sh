#!/usr/bin/env bash
# Regenerates the data of the post "Gleam, written in Erlang": the port's Erlang
# generator against upstream's, on the typed modules of upstream's tests (needs
# cargo and the pinned source: bash reference/fetch.sh).
#   erlgen.out.txt  what tools/erlgen.sh prints
#   rust.out.txt    the lines of the three Rust files (the pages build without the pinned source)
# Run from the root of the repository.
set -euo pipefail
here=docs/devlog/data/the_erlang_generator
bash tools/erlgen.sh 2>/dev/null | grep -v '^warning' > "$here/erlgen.out.txt"
wc -l reference/gleam/compiler-core/src/erlang.rs reference/gleam/compiler-core/src/erlang/pattern.rs \
  reference/gleam/compiler-core/src/erlang/echo.rs | tail -1 > "$here/rust.out.txt"
cat "$here"/*.out.txt
