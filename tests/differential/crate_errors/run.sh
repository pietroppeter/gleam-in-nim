#!/usr/bin/env bash
# Records tests/golden/crate_errors/cases.jsonl: the text `gleam` prints for each `Error`
# variant src/main.rs builds. tests/test_crate_errors.nim compares the port with it.
# Needs cargo (nightly, RUSTUP_TOOLCHAIN=nightly) and the pinned checkout in reference/gleam.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
cargo build --release --quiet
mkdir -p ../../golden/crate_errors
target/release/crate-errors-driver > ../../golden/crate_errors/cases.jsonl
wc -l ../../golden/crate_errors/cases.jsonl
