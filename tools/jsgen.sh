#!/usr/bin/env bash
# Compare the port's JavaScript code generator (src/gleam_in_nim/javascript.nim)
# and its TypeScript declarations with upstream's, on the typed modules of
# upstream's tests. The oracle, tests/differential/javascript, links upstream's
# compiler-core: it types each module and prints the typed tree and what
# upstream generates from it; tools/jsgencheck.nim reads the tree back and
# generates with the port.
#
#   tools/jsgen.sh          the `assert_js!` and `assert_ts_def!` cases (about
#                           800) and the modules of other upstream tests (about
#                           1,250); then the snapshots of
#                           compiler-core/src/javascript, from the same cases
#   tools/jsgen.sh golden   the same, then record the small cases in
#                           tests/golden/javascript
#
# Needs cargo and nim. Builds land in build/javascript.
set -euo pipefail
cd "$(dirname "$0")/.."
out=build/javascript
mkdir -p "$out"
export GLEAM_REF="${GLEAM_REF:-reference/gleam}"

(cd tests/differential/javascript && cargo build --release --quiet 2> /dev/null)
oracle=tests/differential/javascript/target/release/javascript-driver
nim c --hints:off --verbosity:0 -d:release --panics:off -o:"$out/jsgencheck" tools/jsgencheck.nim
nim r --hints:off --verbosity:0 tools/erlcases.nim --js > "$out/cases.txt"
nim r --hints:off --verbosity:0 tools/erlcases.nim --all > "$out/more.txt"
"$oracle" "$out/cases.txt" > "$out/oracle.txt"
"$oracle" "$out/more.txt" > "$out/more_oracle.txt"

"$out/jsgencheck" read "$out/oracle.txt"
"$out/jsgencheck" gen "$out/cases.txt" "$out/oracle.txt"
"$out/jsgencheck" ts "$out/oracle.txt"
"$out/jsgencheck" gen "$out/more.txt" "$out/more_oracle.txt"
"$out/jsgencheck" ts "$out/more_oracle.txt"
"$out/jsgencheck" snap "$out/cases.txt" "$out/oracle.txt"

if [ "${1:-}" = golden ]; then
  mkdir -p tests/golden/javascript
  "$out/jsgencheck" golden "$out/cases.txt" "$out/oracle.txt" 10000 tests/golden/javascript \
    assert_js echo:echo_with_a_simple_expression_and_a_message,case_clause_guards:alternative_patterns,functions:recursion_with_discards
  "$out/jsgencheck" golden "$out/more.txt" "$out/more_oracle.txt" 6000 tests/golden/javascript \
    other_tests
fi
