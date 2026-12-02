#!/usr/bin/env bash
# Builds the errors oracle: target/release/errors-driver.
#
# It is built against a copy of the pinned checkout, in build/errors-oracle,
# with two things added and one test-only function opened:
#
# - patch/errors_oracle.rs becomes compiler-core/src/type_/errors_oracle.rs,
#   declared in type_.rs: upstream's type checker test helpers (compiled only
#   for upstream's own tests), callable from the driver;
# - patch/names_dump.rs is appended to type_/printer.rs: `Names::oracle_dump`,
#   which lists the names an error is printed with;
# - `parse::parse_statement_sequence` loses its `#[cfg(test)]`.
#
# Needs cargo (a nightly Rust: RUSTUP_TOOLCHAIN=nightly) and the pinned source
# (bash reference/fetch.sh, or $GLEAM_REF).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
root="../../.."
source="${GLEAM_REF:-$root/reference/gleam}"
copy="$root/build/errors-oracle/gleam"
if [ ! -d "$source/compiler-core" ]; then
  echo "ERROR no pinned source: run bash reference/fetch.sh or set GLEAM_REF" >&2
  exit 1
fi
if [ ! -f "$copy/.patched" ]; then
  rm -rf "$copy"
  mkdir -p "$(dirname "$copy")"
  cp -r "$source" "$copy"
  rm -rf "$copy/.git" "$copy/target"
  python3 - "$copy/compiler-core/src" <<'PY'
import sys
src = sys.argv[1]

def patch(path, old, new):
    text = open(path).read()
    assert text.count(old) == 1, f"{path}: expected one {old!r}"
    open(path, "w").write(text.replace(old, new))

patch(f"{src}/type_.rs", "pub mod error;\n", "pub mod error;\npub mod errors_oracle;\n")
patch(f"{src}/parse.rs",
    "#[cfg(test)]\npub fn parse_statement_sequence",
    "pub fn parse_statement_sequence")
PY
  cat patch/names_dump.rs >> "$copy/compiler-core/src/type_/printer.rs"
  touch "$copy/.patched"
fi
cp patch/errors_oracle.rs "$copy/compiler-core/src/type_/errors_oracle.rs"
cargo build --quiet --release
