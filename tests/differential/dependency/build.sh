#!/usr/bin/env bash
# Builds the two Rust drivers of the differential test of dependency resolution:
#
#   target/release/dependency-driver            upstream with pubgrub's maps in order (vendor.sh)
#   target-asis/release/dependency-driver       upstream as it is
#
# Gleam at the pin wants a newer Rust than some sandboxes have: one function it
# calls is still marked unstable there, so the build lets that one through.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
export RUSTC_BOOTSTRAP=1
export RUSTFLAGS="-Zcrate-attr=feature(result_option_map_or_default) --cap-lints warn"
./vendor.sh > /dev/null
cargo build --quiet --release 2> /dev/null || cargo build --release
# The same driver without the [patch] section: upstream as it is.
mkdir -p asis/src
sed '/^# pubgrub with ordered maps/,$d' Cargo.toml | sed 's|\.\./\.\./\.\./reference|../../../../reference|' > asis/Cargo.toml
cp src/main.rs asis/src/main.rs
cp ../../../reference/gleam/Cargo.lock asis/Cargo.lock
(cd asis && CARGO_TARGET_DIR=../target-asis cargo build --quiet --release 2> /dev/null || CARGO_TARGET_DIR=../target-asis cargo build --release)
echo "built: target/release/dependency-driver (ordered), target-asis/release/dependency-driver (as upstream)"
