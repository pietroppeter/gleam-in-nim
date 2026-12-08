#!/usr/bin/env bash
# The differential test of Gleam's side of the resolver (dependency.rs and
# derivation_tree.rs) against upstream:
#
#   tests/differential/dependency/run.sh [SEED] [COUNT]
#
# Generates COUNT random package universes (generate.nim), resolves each with
# upstream's `resolve_versions` (src/main.rs, over pubgrub with ordered maps,
# decision 0012) and with the port (driver.nim), and compares the two outputs
# byte for byte: the versions picked, or the whole error message `gleam`
# prints. Builds the Rust driver with build.sh when it is missing.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
seed="${1:-1}"
count="${2:-2000}"
root="$(cd ../../.. && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
[[ -x target/release/dependency-driver ]] || ./build.sh > /dev/null
nim c --hints:off -d:release --path:"$root/src" -o:"$work/driver" driver.nim
nim r --hints:off -d:release generate.nim "$seed" "$count" > "$work/universes.txt"
target/release/dependency-driver < "$work/universes.txt" > "$work/rust.txt"
"$work/driver" < "$work/universes.txt" > "$work/nim.txt"
solved=$(grep -c '^ok' "$work/rust.txt" || true)
failed=$(grep -c '^error' "$work/rust.txt" || true)
if cmp -s "$work/rust.txt" "$work/nim.txt"; then
  echo "dependency: $count universes (seed $seed), $solved solved, $failed errors: identical"
else
  echo "ERROR dependency: the outputs differ (seed $seed); first difference:"
  diff "$work/rust.txt" "$work/nim.txt" | head -20 || true
  echo "dependency: $count universes (seed $seed): DIFFERENT"
  exit 1
fi
