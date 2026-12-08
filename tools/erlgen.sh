#!/usr/bin/env bash
# Compare the port's Erlang code generator (src/gleam_in_nim/erlang.nim) with
# upstream's, on the typed modules of upstream's tests. The oracle,
# tests/differential/erlang, links upstream's compiler-core: it types each
# module and prints the typed tree and what upstream generates from it;
# tools/erlgencheck.nim reads the tree back and generates with the port.
#
#   tools/erlgen.sh          the 469 `assert_erl!` cases (and one more test of
#                            erlang/tests.rs) and the modules of other upstream
#                            tests (about 1,200); then the snapshots of
#                            compiler-core/src/erlang, from the same cases
#   tools/erlgen.sh golden   the same, then record the small cases in
#                            tests/golden/erlang
#
# Needs cargo and nim. Builds land in build/erlang.
set -euo pipefail
cd "$(dirname "$0")/.."
out=build/erlang
mkdir -p "$out"
export GLEAM_REF="${GLEAM_REF:-reference/gleam}"

(cd tests/differential/erlang && cargo build --release --quiet 2> /dev/null)
oracle=tests/differential/erlang/target/release/erlang-driver
nim c --hints:off --verbosity:0 -d:release -o:"$out/erlgencheck" tools/erlgencheck.nim
nim r --hints:off --verbosity:0 tools/erlcases.nim > "$out/cases.txt"
nim r --hints:off --verbosity:0 tools/erlcases.nim --all > "$out/more.txt"
"$oracle" "$out/cases.txt" > "$out/oracle.txt"
"$oracle" "$out/more.txt" > "$out/more_oracle.txt"

"$out/erlgencheck" read "$out/oracle.txt"
"$out/erlgencheck" gen "$out/cases.txt" "$out/oracle.txt"
"$out/erlgencheck" gen "$out/more.txt" "$out/more_oracle.txt"
"$out/erlgencheck" snap "$out/cases.txt" "$out/oracle.txt"

if [ "${1:-}" = golden ]; then
  "$out/erlgencheck" golden "$out/cases.txt" "$out/oracle.txt" 13000 tests/golden/erlang \
    assert_erl echo:echo_with_a_simple_expression_and_a_message
  "$out/erlgencheck" golden "$out/more.txt" "$out/more_oracle.txt" 8000 tests/golden/erlang \
    other_tests
  # The snapshots of upstream's unit tests that tests/test_erlang.nim replays.
  mkdir -p tests/golden/erlang/snapshots
  for name in records__basic records__reserve_words records__type_vars records__module_types \
      records__long_definition_formatting "echo__echo generated code"; do
    cp "$GLEAM_REF/compiler-core/src/erlang/tests/snapshots/gleam_core__erlang__tests__$name.snap" \
      "tests/golden/erlang/snapshots/$name.snap"
  done
fi
