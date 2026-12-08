The projects of upstream's language server tests (Gleam v1.19.2) for hover, go to definition,
go to type definition, find references and document highlight, one JSON object per line. Made
by `tests/differential/lsp/capture.sh`; do not edit.

Each line is one test: its name (`test`), the cursor (`line`, `character`, zero based, in
`src/app.gleam`), the code of `app` (`src`), the other modules of the project by where the test
put them (`modules` for the root package, `dep` for a path dependency, `hex`, `dev_hex`,
`indirect_hex`, `packages` for Hex packages, `test_modules`, `dev`), and `expected`: the
body of the test's snapshot, or null for a test that asserts its answer in Rust.

`tools/lspcheck.nim check` (and `tests/test_lsp.nim`) compiles each project with the port and
compares its answer with `expected`.
