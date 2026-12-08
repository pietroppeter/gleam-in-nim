#!/usr/bin/env bash
# The differential test of the Nim translation of pubgrub against the crate:
#
#   tests/differential/pubgrub/run.sh [SEED] [COUNT]
#
# Generates COUNT random package universes (generate.nim), solves each with
# the crate (src/main.rs, built over ../dependency/vendor/pubgrub, the crate
# with ordered maps of decision 0012) and with the translation (driver.nim),
# and compares the two outputs byte for byte: solutions, derivation trees,
# and the trees after `collapse_no_versions`. Needs cargo and the crate in
# cargo's cache (../dependency/vendor.sh fetches it through the reference
# checkout).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
seed="${1:-1}"
count="${2:-2000}"
root="$(cd ../../.. && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
../dependency/vendor.sh > /dev/null
cargo build --quiet --release 2> /dev/null || cargo build --release
nim c --hints:off -d:release --path:"$root/src" -o:"$work/driver" driver.nim
nim r --hints:off generate.nim "$seed" "$count" > "$work/universes.txt"
target/release/pubgrub-driver < "$work/universes.txt" > "$work/rust.txt"
"$work/driver" < "$work/universes.txt" > "$work/nim.txt"
solved=$(grep -c '^ok' "$work/rust.txt" || true)
unsolved=$(grep -c '^no solution' "$work/rust.txt" || true)
if cmp -s "$work/rust.txt" "$work/nim.txt"; then
  echo "pubgrub: $count universes (seed $seed), $solved solved, $unsolved without a solution: identical"
else
  echo "ERROR pubgrub: the outputs differ (seed $seed); first difference:"
  diff "$work/rust.txt" "$work/nim.txt" | head -20 || true
  echo "pubgrub: $count universes (seed $seed): DIFFERENT"
  exit 1
fi
