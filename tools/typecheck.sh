#!/usr/bin/env bash
# Compare the functions on types of the port (src/gleam_in_nim/typ.nim) with
# upstream's (type_.rs at the pinned commit, through the driver in
# tests/differential/types).
#
#   tools/typecheck.sh fuzz COUNT SEED   COUNT random cases of types
#   tools/typecheck.sh file FILE         the cases of FILE
#   tools/typecheck.sh golden            regenerate tests/golden/types
#                                        from the reference: 300 random cases
#                                        and the cases of chosen.txt, found by
#                                        fuzzing (one per line, the first is
#                                        the one where unify leaves a link long
#                                        because upstream holds its cell borrowed)
#
# Needs cargo, nim and the pinned source (bash reference/fetch.sh). Builds land
# in build/typecheck and tests/differential/types/target. The format of a case
# is described in tests/differential/types/src/main.rs.
set -euo pipefail
cd "$(dirname "$0")/.."
out=build/typecheck
mkdir -p "$out"

(cd tests/differential/types && cargo build --release --quiet)
ref=tests/differential/types/target/release/types-driver
nim c --hints:off --verbosity:0 -d:release -o:"$out/typedump" tools/typedump.nim

compare() { # compare FILE: answer the cases of FILE with both and report
  "$ref" < "$1" > "$out/ref.txt"
  "$out/typedump" answer "$1" "$out/nim.txt"
  if cmp -s "$out/ref.txt" "$out/nim.txt"; then
    local cases answers
    cases=$(wc -l < "$1")
    answers=$(( $(tr -cd '|' < "$out/ref.txt" | wc -c) + cases ))
    echo "ok: $cases cases, $answers answers identical"
  else
    echo "DIFFERENT"
    diff <(tr '|' '\n' < "$out/ref.txt" | nl) <(tr '|' '\n' < "$out/nim.txt" | nl) | head -20
    exit 1
  fi
}

mode="${1:?usage: typecheck.sh fuzz|file|golden ...}"
shift
case "$mode" in
  fuzz)
    "$out/typedump" gen "$1" "$2" > "$out/cases.txt"
    compare "$out/cases.txt"
    ;;
  file)
    compare "$1"
    ;;
  golden)
    mkdir -p tests/golden/types
    { "$out/typedump" gen 300 2026; cat tests/golden/types/chosen.txt; } > tests/golden/types/cases.txt
    "$ref" < tests/golden/types/cases.txt > tests/golden/types/cases.expected
    compare tests/golden/types/cases.txt
    ;;
  *)
    echo "ERROR unknown mode $mode" >&2
    exit 1
    ;;
esac
