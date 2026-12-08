#!/usr/bin/env bash
# Regenerates the data of the post "Pipes and use": the Nim type checker against the
# Rust one (tests/differential/analyse), source by source.
#   golden.out.txt   the statements of upstream's type checker tests (tests/golden/infer)
#   cases.out.txt    the pipes and `use` written for this post (cases.txt)
#   gen.out.txt      5,000 random statements
#   mutate.out.txt   5,000 pieces of real Gleam files, a little broken
#   sugar.json       how many of the typed sources have a pipe, and how many a `use`
# Needs cargo and the pinned source (bash reference/fetch.sh). Run from the root of the
# repository; the real files are those of the pinned source and of $CORPUS, if set.
set -euo pipefail
here=docs/devlog/data/pipes_and_use
ref="${GLEAM_REF:-reference/gleam}"
files=$(find "$ref/" ${CORPUS:-} -name '*.gleam' | sort | awk 'NR % 7 == 0' | head -400)
keep() { grep -E '^(unported|identical|ERROR|panic)' || true; }
pipes=0
uses=0
sugar() { # sugar FILE: count the typed sources of FILE (ok or error) with a pipe or a `use`
  read -r p u < <(awk '
    FNR == NR { if ($0 ~ /^== /) n = substr($0, 4); else if (n != "") { status[n] = $0; n = "" } next }
    { if (status[FNR] == "ok" || status[FNR] == "error") {
        if (index($0, "|>")) p++
        if ($0 ~ /(^|\\x0A|[ {;])use /) u++ } }
    END { print p + 0, u + 0 }' build/infercheck/compare.nim "$1")
  pipes=$((pipes + p))
  uses=$((uses + u))
}
tools/infercheck.sh compare tests/golden/infer/statements.txt 2>&1 | keep > "$here/golden.out.txt"
sugar tests/golden/infer/statements.txt
tools/infercheck.sh compare "$here/cases.txt" 2>&1 | keep > "$here/cases.out.txt"
sugar "$here/cases.txt"
tools/infercheck.sh gen 5000 7 2>&1 | keep > "$here/gen.out.txt"
sugar build/infercheck/gen.txt
tools/infercheck.sh mutate 5000 11 $files 2>&1 | keep > "$here/mutate.out.txt"
sugar build/infercheck/mutate.txt
echo "{\"pipes\": $pipes, \"uses\": $uses}" > "$here/sugar.json"
head -50 "$here"/*.out.txt
