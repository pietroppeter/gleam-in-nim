#!/usr/bin/env bash
# Regenerates the data of the post "Gleam, written in JavaScript": the port's
# JavaScript generator and TypeScript declarations against upstream's, on the
# typed modules of upstream's tests (needs cargo and the pinned source:
# bash reference/fetch.sh).
#   jsgen.out.txt  what tools/jsgen.sh prints
#   rust.out.txt   the lines of the Rust files ported (the pages build without the pinned source)
# Run from the root of the repository.
set -euo pipefail
here=docs/devlog/data/the_javascript_generator
bash tools/jsgen.sh 2>/dev/null | grep -v '^warning\|Warning' > "$here/jsgen.out.txt"
src=reference/gleam/compiler-core/src
wc -l $src/javascript.rs $src/javascript/expression.rs $src/javascript/decision.rs \
  $src/javascript/typescript.rs $src/javascript/import.rs | tail -1 > "$here/rust.out.txt"
cat "$here"/*.out.txt
