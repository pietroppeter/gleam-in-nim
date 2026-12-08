#!/usr/bin/env bash
# Records the projects of upstream's language server tests, with their
# snapshots, in tests/golden/lsp/cases.jsonl.
#
# It runs the tests themselves (hover, definition, reference,
# document_highlight, signature help, completion, rename, code actions, folding
# ranges, document symbols) in the copy of the pinned checkout that the parser's
# oracle prepares (../parse/build.sh), after patch_tests.py adds a recorder to
# their `TestProject`. Then tools/lspcheck.nim joins each case with its .snap.
#
# Needs cargo (Rust 1.99 or later), python3 and the pinned source
# (bash reference/fetch.sh).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
root="$(cd ../../.. && pwd)"
../parse/build.sh
copy="$root/build/parse-oracle/gleam"
# Start from upstream's files, then add the recorder.
for f in tests.rs tests/completion.rs tests/rename.rs tests/action.rs; do
  cp "$root/reference/gleam/language-server/src/$f" "$copy/language-server/src/$f"
done
python3 patch_tests.py "$copy/language-server/src/tests.rs"
out="$root/build/lsp-cases.jsonl"
rm -f "$out"
# One thread: the recorder appends to one file.
(cd "$copy" && LSP_CASES="$out" cargo test --quiet -p gleam-language-server -- \
  --test-threads=1 tests::hover tests::definition tests::reference tests::document_highlight \
  tests::signature_help tests::completion tests::rename tests::action \
  tests::folding_range tests::document_symbols)
cd "$root" && nim r --hints:off tools/lspcheck.nim join "$out"
