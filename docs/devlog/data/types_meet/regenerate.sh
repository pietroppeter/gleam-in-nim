#!/usr/bin/env bash
# Regenerates the data of the post "When two types meet": the port against
# upstream on random cases (needs cargo and the pinned source: bash reference/fetch.sh).
#   typecheck.out.txt  unify and the functions on types, on random pairs of types
#   refs.out.txt       the reference tracker, on random scripts of calls
#   edit.out.txt       edit_distance, on random pairs of names
# Run from the root of the repository.
set -euo pipefail
here=docs/devlog/data/types_meet
tools/typecheck.sh fuzz 300000 1202 2>/dev/null | grep -v '^warning' > "$here/typecheck.out.txt"
tools/typecheck.sh refs 200000 1202 2>/dev/null | grep -v '^warning' > "$here/refs.out.txt"
tools/typecheck.sh edit 200000 1202 2>/dev/null | grep -v '^warning' > "$here/edit.out.txt"
cat "$here"/*.out.txt
