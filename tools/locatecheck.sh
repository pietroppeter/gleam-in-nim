#!/usr/bin/env bash
# The check of `findNode` (src/gleam_in_nim/located.nim) against upstream's
# `find_node`: what each answers at every byte of a module, through the
# analysis oracle's `locate` section (tests/differential/analyse/src/locate.rs)
# and tools/locatedump.nim.
#
#   tools/locatecheck.sh golden          regenerate tests/golden/locate: the code of
#                                        upstream's language server tests
#                                        (tools/locatecases.nim lsp), and what the
#                                        reference answers on it and on the modules
#                                        of tests/golden/infer
#   tools/locatecheck.sh compare FILE    the oracle and the port on FILE (one escaped
#                                        module per line), compared module by module
#   tools/locatecheck.sh mutate SEED     the same on the golden modules, a little broken
#
# Needs cargo (Rust 1.99 or later), nim, and the pinned source (bash reference/fetch.sh).
set -euo pipefail
cd "$(dirname "$0")/.."
out=build/locatecheck
mkdir -p "$out"

tests/differential/analyse/build.sh
ref=tests/differential/analyse/target/release/analyse-driver
nim c --hints:off --verbosity:0 -d:release -o:"$out/locatedump" tools/locatedump.nim
nim c --hints:off --verbosity:0 -d:release -o:"$out/locatecases" tools/locatecases.nim

compare() { # compare FILE: one line per module that differs, and a summary
  "$ref" --only:locate "$1" > "$out/compare.reference"
  "$out/locatedump" "$1" > "$out/compare.nim"
  awk -v nim="$out/compare.nim" '
    function load(file, blocks,   line, n) {
      while ((getline line < file) > 0) {
        if (line ~ /^== /) { n = substr(line, 4) + 0; blocks[n] = "" }
        else blocks[n] = blocks[n] line "\n"
      }
      return n
    }
    BEGIN {
      total = load(ARGV[1], reference); load(nim, port); ARGV[1] = ""
      for (i = 1; i <= total; i++) {
        if (reference[i] == port[i]) same++
        else { different++; print "ERROR module " i " differs" }
        if (reference[i] ~ /^(ok|partial)\n/) typed++
      }
      printf "identical %d, different %d of %d modules (%d typed)\n", same, different, total, typed
      exit different > 0
    }' "$out/compare.reference"
}

case "${1:?usage: locatecheck.sh golden | compare FILE | mutate SEED}" in
  golden)
    golden=tests/golden/locate
    mkdir -p "$golden"
    "$out/locatecases" lsp > "$golden/lsp.txt"
    "$ref" --only:locate "$golden/lsp.txt" > "$golden/lsp.expected"
    "$ref" --only:locate tests/golden/infer/modules.txt > "$golden/modules.expected"
    echo "ok: $(wc -l < "$golden/lsp.txt") language server modules, $(grep -c '^-- locate' "$golden/lsp.expected") typed; $(grep -c '^-- locate' "$golden/modules.expected") typed type checker modules"
    ;;
  compare) compare "${2:?FILE}" ;;
  mutate)
    "$out/locatecases" mutate "${2:?SEED}" tests/golden/infer/modules.txt tests/golden/locate/lsp.txt > "$out/mutated.txt"
    compare "$out/mutated.txt"
    ;;
  *) echo "unknown mode: $1" >&2; exit 2 ;;
esac
