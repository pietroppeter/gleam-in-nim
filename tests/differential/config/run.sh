#!/usr/bin/env bash
# Differential test of reading gleam.toml and manifest.toml: the documents of cases.py, read by
# the reference compiler's own types (toml::from_str::<Manifest>), printed as serde_json writes
# the value or as toml renders the error. The answers are the expected results of
# tests/test_manifest.nim.
#
#   tests/differential/config/run.sh                       compare the committed goldens with the reference
#   tests/differential/config/run.sh golden                regenerate tests/golden/config
#   tests/differential/config/run.sh fuzz MODE SEED COUNT  new random documents, Nim against Rust
#   tests/differential/config/run.sh real MODE DIR...      every manifest.toml (MODE manifest) or
#                                                          gleam.toml (MODE config) under DIR
#
# Needs cargo, python3, nim and the pinned Gleam source (reference/fetch.sh source), which is
# copied to build/config/gleam with one change: Rust 1.97 treats `Option::map_or_default`, which
# config.rs calls, as unstable, so the copy calls `map_or(String::new(), ..)`, which does the
# same (decision 0016).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
root="../../.."
ref="${GLEAM_REF:-$root/reference/gleam}"
golden="$root/tests/golden/config"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

copy="$root/build/config/gleam"
if [ ! -f "$copy/compiler-core/src/config.rs" ]; then
  mkdir -p "$copy"
  (cd "$ref" && tar --exclude=.git --exclude=target --exclude=test --exclude=test-package-compiler -cf - .) \
    | tar -xf - -C "$copy"
fi
python3 - "$copy/compiler-core/src/config.rs" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
s = s.replace('.map_or_default(|suggestion|', '.map_or(String::new(), |suggestion|')
open(p, "w").write(s)
PY
CARGO_TARGET_DIR="$root/build/config/target" cargo build --quiet --release
rust="$root/build/config/target/release/config-driver"

nim_against_rust() { # MODE
  "$rust" "$1" < "$work/cases.txt" > "$work/expected.txt"
  nim c --hints:off --verbosity:0 -d:release -o:"$work/driver" driver.nim
  "$work/driver" "$1" "$work/cases.txt" "$work/expected.txt"
}

case "${1:-check}" in
  golden)
    mkdir -p "$golden"
    for mode in manifest config; do
      python3 cases.py "$mode" "$ref" 1 600 > "$golden/${mode}_cases.txt"
      "$rust" "$mode" < "$golden/${mode}_cases.txt" > "$golden/${mode}_expected.txt"
      echo "config: wrote $(wc -l < "$golden/${mode}_cases.txt") $mode cases to $golden"
    done
    ;;
  check)
    for mode in manifest config; do
      "$rust" "$mode" < "$golden/${mode}_cases.txt" > "$work/expected.txt"
      if cmp -s "$work/expected.txt" "$golden/${mode}_expected.txt"; then
        echo "config: $(wc -l < "$golden/${mode}_cases.txt") committed $mode cases agree with the reference"
      else
        echo "ERROR config: the committed $mode goldens differ from the reference"
        exit 1
      fi
    done
    ;;
  fuzz)
    python3 cases.py "$2" "$ref" "${3:-2}" "${4:-30000}" > "$work/cases.txt"
    nim_against_rust "$2"
    ;;
  real)
    mode="$2"; shift 2
    name=$([ "$mode" = manifest ] && echo manifest.toml || echo gleam.toml)
    find "$@" -name "$name" -type f -print0 | sort -z | xargs -0 python3 cases.py "$mode" "$ref" 3 0 > "$work/cases.txt"
    nim_against_rust "$mode"
    ;;
  *) echo "usage: run.sh [check | golden | fuzz MODE SEED COUNT | real MODE DIR...]"; exit 1 ;;
esac
