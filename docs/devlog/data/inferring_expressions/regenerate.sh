#!/usr/bin/env bash
# Regenerates the data of the post "Inferring expressions": the Nim type checker
# against the Rust one (tests/differential/analyse), source by source.
#   golden.out.txt   the statements of upstream's type checker tests (tests/golden/infer)
#   gen.out.txt      5,000 random statements
#   mutate.out.txt   5,000 pieces of real Gleam files, a little broken
# Needs cargo and the pinned source (bash reference/fetch.sh). Run from the root of the
# repository; the real files are those of the pinned source and of $CORPUS, if set.
set -eu  # a difference makes infercheck fail; it is recorded, not fatal
here=docs/devlog/data/inferring_expressions
ref="${GLEAM_REF:-reference/gleam}"
files=$(find "$ref" ${CORPUS:-} -name '*.gleam' | sort | awk 'NR % 7 == 0' | head -400)
tools/infercheck.sh compare tests/golden/infer/statements.txt 2>&1 | { grep -E '^(unported|identical|ERROR|panic)' || true; } > "$here/golden.out.txt"
tools/infercheck.sh gen 5000 7 2>&1 | { grep -E '^(unported|identical|ERROR|panic)' || true; } > "$here/gen.out.txt"
tools/infercheck.sh mutate 5000 11 $files 2>&1 | { grep -E '^(unported|identical|ERROR|panic)' || true; } > "$here/mutate.out.txt"
head -50 "$here"/*.out.txt
