#!/usr/bin/env bash
# Builds the analysis oracle: target/release/analyse-driver.
#
# It reads the copy of the pinned checkout that the parser's oracle prepares
# (../parse/build.sh), and adds one file to it: patch/oracle.rs, upstream's test
# helper for typing a sequence of statements, made public. Nothing else changes.
#
# Needs cargo (Rust 1.99 or later) and the pinned source (bash reference/fetch.sh).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
../parse/build.sh
copy="../../../build/parse-oracle/gleam/compiler-core/src"
if ! cmp -s patch/oracle.rs "$copy/type_/oracle.rs"; then
  cp patch/oracle.rs "$copy/type_/oracle.rs"
  grep -q '^pub mod oracle;' "$copy/type_.rs" || sed -i 's/^pub mod pretty;$/pub mod oracle;\npub mod pretty;/' "$copy/type_.rs"
  grep -q '^pub mod oracle;' "$copy/type_.rs"
fi
cargo build --quiet --release
