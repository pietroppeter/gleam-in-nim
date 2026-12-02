#!/usr/bin/env bash
# Regenerates the data of the post "Gleam, written in Erlang": the port's Erlang
# generator against upstream's, on the typed modules of upstream's tests (needs
# cargo and the pinned source: bash reference/fetch.sh).
#   erlgen.out.txt  what tools/erlgen.sh prints
# Run from the root of the repository.
set -euo pipefail
here=docs/devlog/data/the_erlang_generator
bash tools/erlgen.sh 2>/dev/null | grep -v '^warning' > "$here/erlgen.out.txt"
cat "$here/erlgen.out.txt"
