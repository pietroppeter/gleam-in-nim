#!/usr/bin/env bash
# The type checker's oracle (tests/differential/analyse) and its golden files.
#
#   tools/infercheck.sh golden          regenerate tests/golden/infer from the reference:
#                                       the sources of upstream's type checker tests
#                                       (tools/infercases.nim), and what the real type
#                                       checker makes of them
#   tools/infercheck.sh run MODE FILE   the oracle on FILE (one escaped source per line),
#                                       MODE `statements` or `modules`, normalised by
#                                       tools/debugsort.nim, on stdout
#   tools/infercheck.sh compare FILE    the oracle and the Nim type checker (tools/inferdump.nim)
#                                       on the statements of FILE, compared source by source
#   tools/infercheck.sh gen COUNT SEED  the same on COUNT random statements (tools/parsefuzz.nim)
#   tools/infercheck.sh mutate COUNT SEED FILE...
#                                       the same on COUNT pieces of real files, a little broken
#
# Statements are typed as upstream's `assert_infer!` does, with the whole typed tree printed.
# Modules print their values, types, errors and warnings; the typed tree of a module is long
# (17 MB for upstream's cases) and is left to `run`.
#
# Needs cargo (Rust 1.99 or later), nim, and the pinned source (bash reference/fetch.sh).
set -euo pipefail
cd "$(dirname "$0")/.."
out=build/infercheck
mkdir -p "$out"

tests/differential/analyse/build.sh
ref=tests/differential/analyse/target/release/analyse-driver
nim c --hints:off --verbosity:0 -d:release -o:"$out/debugsort" tools/debugsort.nim

oracle() { # oracle MODE FILE [OPTIONS]: the normalised output of the reference
  local mode="$1" file="$2"
  shift 2
  case "$mode" in
    statements) "$ref" --statements "$@" "$file" ;;
    modules) "$ref" "$@" "$file" ;;
    *) echo "unknown mode: $mode" >&2; exit 2 ;;
  esac | "$out/debugsort"
}

mode="${1:?usage: infercheck.sh golden|run ...}"
shift
case "$mode" in
  golden)
    golden=tests/golden/infer
    mkdir -p "$golden"
    nim r --hints:off --verbosity:0 tools/infercases.nim statements > "$golden/statements.txt"
    nim r --hints:off --verbosity:0 tools/infercases.nim modules > "$golden/modules.txt"
    oracle statements "$golden/statements.txt" > "$golden/statements.expected"
    oracle modules "$golden/modules.txt" --only:values,types,errors,warnings > "$golden/modules.expected"
    for name in statements modules; do
      echo "ok: $name, $(wc -l < "$golden/$name.txt") sources: $(grep -cx 'ok' "$golden/$name.expected" || true) ok, $(grep -cx 'partial' "$golden/$name.expected" || true) partial, $(grep -cx 'error' "$golden/$name.expected" || true) error"
    done
    ;;
  run)
    oracle "$1" "$2"
    ;;
  compare | gen | mutate)
    nim c --hints:off --verbosity:0 -d:release -o:"$out/inferdump" tools/inferdump.nim
    nim c --hints:off --verbosity:0 -d:release -o:"$out/infercompare" tools/infercompare.nim
    case "$mode" in
      compare) file="$1" ;;
      *)
        nim c --hints:off --verbosity:0 -d:release -o:"$out/parsefuzz" tools/parsefuzz.nim
        file="$out/$mode.txt"
        "$out/parsefuzz" "$mode" statements "$@" > "$file"
        ;;
    esac
    oracle statements "$file" > "$out/compare.reference"
    "$out/inferdump" statements "$file" | "$out/debugsort" > "$out/compare.nim"
    "$out/infercompare" "$out/compare.reference" "$out/compare.nim"
    ;;
  *)
    echo "unknown mode: $mode" >&2
    exit 2
    ;;
esac
