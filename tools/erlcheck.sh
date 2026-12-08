#!/usr/bin/env bash
# Compare the Nim Erlang builder with the reference one (reference/erldump,
# which links the real `erlang-generation` crate at the pinned commit).
#
#   tools/erlcheck.sh fuzz COUNT SEED   COUNT random scripts of builder calls,
#                                       replayed with the source builders
#   tools/erlcheck.sh binary COUNT SEED the same with the binary builders
#   tools/erlcheck.sh floats COUNT SEED COUNT random floats, printed
#   tools/erlcheck.sh file FILE [binary] the scripts of FILE
#   tools/erlcheck.sh golden            regenerate tests/golden/erlang_builder
#                                       from the reference
#
# The binary builders are compared on what they return and on what they print
# (a string with a wrong escape, before failing on it).
#
# Needs cargo and nim (and escript for `golden`). Builds land in build/erlcheck. The formats are
# described in tools/erldump.nim.
set -euo pipefail
cd "$(dirname "$0")/.."
out=build/erlcheck
mkdir -p "$out"

(cd reference/erldump && CARGO_TARGET_DIR="../../$out/cargo" cargo build --release --quiet)
ref="$out/cargo/release/erldump"
nim c --hints:off --verbosity:0 -d:release -o:"$out/erldump" tools/erldump.nim
nim c --hints:off --verbosity:0 -d:release -o:"$out/erlfuzz" tools/erlfuzz.nim

compare() { # compare NAME FILE [MODE]: replay FILE with both builders and report
  local mode="${3:-source}"
  timeout 600 "$ref" "$mode" "$2" "$out/$1.ref" > "$out/$1.ref.printed"
  "$out/erldump" "$mode" "$2" "$out/$1.nim" > "$out/$1.nim.printed"
  if ! cmp -s "$out/$1.ref.printed" "$out/$1.nim.printed"; then
    echo "DIFFERENT: $1, in what the builders print"
    diff "$out/$1.ref.printed" "$out/$1.nim.printed" | head -20
    exit 1
  fi
  if cmp -s "$out/$1.ref" "$out/$1.nim"; then
    echo "ok: $1 ($mode), $(grep -c '^== ' "$2") scripts, $(grep -vc '^== ' "$2") calls," \
      "$(wc -l < "$out/$1.ref") lines and $(wc -c < "$out/$1.ref") bytes of output identical," \
      "$(grep -c '^! ' "$out/$1.ref" || true) of the scripts end in an internal error"
  else
    echo "DIFFERENT: $1"
    diff "$out/$1.ref" "$out/$1.nim" | head -20
    exit 1
  fi
}

mode="${1:?usage: erlcheck.sh fuzz|binary|floats|file|golden ...}"
shift
case "$mode" in
  fuzz)
    "$out/erlfuzz" "$1" "$2" > "$out/fuzz.txt"
    compare fuzz "$out/fuzz.txt"
    ;;
  binary)
    "$out/erlfuzz" --binary "$1" "$2" > "$out/binary.txt"
    compare binary "$out/binary.txt" binary
    ;;
  floats)
    "$out/erlfuzz" --floats "$1" "$2" > "$out/floats.txt"
    compare floats "$out/floats.txt"
    ;;
  file)
    compare file "$1" "${2:-source}"
    ;;
  golden)
    golden=tests/golden/erlang_builder
    mkdir -p "$golden"
    "$out/erlfuzz" 400 2026 > "$golden/fuzz.txt"
    "$ref" source "$golden/fuzz.txt" > "$golden/fuzz.expected"
    "$out/erlfuzz" --binary 100 2026 > "$golden/binary.txt"
    "$ref" binary "$golden/binary.txt" "$golden/binary.expected" > /dev/null
    # a real module: the calls that write the shapes.abstr of the BEAM post
    escript tools/abstr2calls.escript "$golden/shapes.calls.txt" "$out/shapes.expected" \
      docs/devlog/data/the_beam/generated/erlang/shapes.abstr
    wc -l "$golden"/*
    ;;
  *)
    echo "unknown mode: $mode" >&2
    exit 2
    ;;
esac
