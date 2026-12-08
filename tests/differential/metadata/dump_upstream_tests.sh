#!/usr/bin/env bash
# Replays the upstream tests of metadata.rs (compiler-core/src/metadata/tests.rs)
# and keeps the bytes each one encodes: a copy of the reference checkout whose
# `roundtrip` also writes `encode(input)` to $1/<test name>.cache, then
# `cargo test -p gleam-core metadata::tests` there. The files are the
# fixtures of tests/test_metadata.nim (tests/data/metadata/).
#
#   bash tests/differential/metadata/dump_upstream_tests.sh tests/data/metadata
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$here/../../.."
out="$(mkdir -p "$1" && cd "$1" && pwd)"
copy="$root/build/gleam-metadata-tests"
rm -rf "$copy"
mkdir -p "$copy"
(cd "$root/reference/gleam" && tar --exclude=./target -cf - .) | (cd "$copy" && tar -xf -)
python3 - "$copy/compiler-core/src/metadata/tests.rs" <<'PY'
import sys
path = sys.argv[1]
s = open(path).read()
old = """fn roundtrip(input: &ModuleInterface) -> ModuleInterface {
    let buffer = encode(input).unwrap();"""
new = """fn roundtrip(input: &ModuleInterface) -> ModuleInterface {
    let buffer = encode(input).unwrap();
    let name = std::thread::current().name().unwrap().replace("metadata::tests::", "");
    let dir = std::env::var("METADATA_DUMP").unwrap();
    std::fs::write(format!("{dir}/{name}.cache"), &buffer).unwrap();"""
assert old in s
open(path, "w").write(s.replace(old, new))
PY
cd "$copy"
METADATA_DUMP="$out" RUSTUP_TOOLCHAIN="${RUSTUP_TOOLCHAIN:-nightly}" \
  cargo test --release --offline -p gleam-core --lib metadata::tests \
  --target-dir "$root/build/gleam-metadata-tests-target" -- --test-threads=1
ls "$out"/*.cache | wc -l
