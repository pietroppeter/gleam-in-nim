#!/usr/bin/env bash
# Differential test of TOML: the documents of cases.py, answered by the Rust crates toml_parser
# (tokens, events, decoded values, errors: expected.txt) and toml (the table and the rendered
# errors: expected_de.txt), at the versions of the reference compiler's Cargo.lock. The answers
# are the expected results of tests/test_toml_parser.nim and tests/test_toml.nim.
#
#   tests/differential/toml/run.sh                  compare the committed goldens with the crate
#   tests/differential/toml/run.sh golden           regenerate tests/golden/toml
#   tests/differential/toml/run.sh fuzz SEED COUNT  new random documents, Nim against Rust
#   tests/differential/toml/run.sh real DIR...      every *.toml file under DIR, Nim against Rust
#   tests/differential/toml/run.sh gleam            the committed documents the crate cannot
#                                                   parse, as gleam.toml files of the reference
#                                                   gleam (GLEAM_BIN or gleam on the PATH): its
#                                                   message must be the crate's
#
# Needs cargo (which fetches the pinned crates), python3, nim and the pinned Gleam source
# (reference/fetch.sh source). CRATES is where cargo unpacks crate sources.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
root="../../.."
ref="${GLEAM_REF:-$root/reference/gleam}"
golden="$root/tests/golden/toml"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
CARGO_TARGET_DIR="$root/build/toml" cargo build --quiet --release
rust="$root/build/toml/release/toml-driver"
crates="${CRATES:-$(ls -d "${CARGO_HOME:-$HOME/.cargo}"/registry/src/index.crates.io-* | head -n 1)}"

nim_against_rust() {
  "$rust" < "$work/cases.txt" > "$work/expected.txt"
  "$rust" de < "$work/cases.txt" > "$work/expected_de.txt"
  nim c --hints:off --verbosity:0 -d:release -o:"$work/driver" driver.nim
  "$work/driver" "$work/cases.txt" "$work/expected.txt"
  "$work/driver" "$work/cases.txt" "$work/expected_de.txt" de
}

case "${1:-check}" in
  golden)
    mkdir -p "$golden"
    python3 cases.py "$crates" "$ref" 1 1000 > "$golden/cases.txt"
    "$rust" < "$golden/cases.txt" > "$golden/expected.txt"
    "$rust" de < "$golden/cases.txt" > "$golden/expected_de.txt"
    echo "toml: wrote $(wc -l < "$golden/cases.txt") cases to $golden"
    ;;
  check)
    "$rust" < "$golden/cases.txt" > "$work/expected.txt"
    "$rust" de < "$golden/cases.txt" >> "$work/expected.txt"
    cat "$golden/expected.txt" "$golden/expected_de.txt" > "$work/golden.txt"
    if cmp -s "$work/expected.txt" "$work/golden.txt"; then
      echo "toml: $(wc -l < "$golden/cases.txt") committed cases agree with the crate"
    else
      echo "ERROR toml: the committed goldens differ from the crate at $(cmp "$work/expected.txt" "$work/golden.txt" || true)"
      exit 1
    fi
    ;;
  fuzz)
    python3 cases.py "$crates" "$ref" "${2:-2}" "${3:-30000}" > "$work/cases.txt"
    nim_against_rust
    ;;
  real)
    shift
    find "$@" -name '*.toml' -type f -print0 | sort -z | xargs -0 python3 cases.py "$crates" "$ref" 3 0 > "$work/cases.txt"
    nim_against_rust
    ;;
  gleam)
    python3 gleam_errors.py "$golden/cases.txt" "$golden/expected_de.txt" "${GLEAM_BIN:-gleam}"
    ;;
  *) echo "usage: run.sh [check | golden | fuzz SEED COUNT | real DIR... | gleam]"; exit 1 ;;
esac
