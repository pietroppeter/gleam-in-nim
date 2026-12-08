#!/usr/bin/env bash
# Traces the serde shapes of the types of a `ModuleInterface` from gleam-core
# (the reference checkout in reference/gleam) into
# src/gleam_in_nim/metadata/serde_shapes.json. Run it when the pin moves;
# tools/metadatacheck.nim says when the file is out of date.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$here/../.."/..
python3 "$here/patch_reflection.py" "$root/build/serde-reflection-patched" "$HOME/.cargo"
cd "$here"
RUSTUP_TOOLCHAIN="${RUSTUP_TOOLCHAIN:-nightly}" cargo build --release --offline \
  --target-dir "$root/build/metadata"
"$root/build/metadata/release/metadata-driver" schema > "$root/src/gleam_in_nim/metadata/serde_shapes.json"
