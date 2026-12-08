## devlog: 8 Dec 2026 ZB | Folds and outlines | The editor's outline of a module and the regions it can fold, the last language server features without a server loop. Every upstream test of them answers as upstream does.
## kind: port
import std/[options, strutils, tables]
import nimib
import ../blocks
import ../../tools/lspcheck

nbInit
nb.usePost()

var byName = initTable[string, Case]()
var allCases, allIdentical, folding, symbols, noFolding = 0
for c in readCases():
  byName[c.test] = c
  inc allCases
  let (got, want, _) = run(c)
  if got == want: inc allIdentical
  if c.kind == "folding_range":
    inc folding
    if c.expected.isNone: inc noFolding
  if c.kind == "document_symbols": inc symbols

proc replay(test: string) =
  let (got, want, _) = run(byName[test])
  echo got
  echo ""
  echo if got == want: "(identical to upstream's snapshot)" else: "(DIFFERENT from upstream's snapshot)"

nbText: """
## The short version

- Two more things an editor asks a language server: the **outline** of a module (its
  functions, types, constructors, fields and constants, for the sidebar and for "go to
  symbol") and the **regions it can fold** (a function's body, a run of imports, a block
  of comments).
- Their """ & $folding & " folding range tests (" & $noFolding & """ assert that nothing
  folds) and """ & $symbols & """ document symbol tests were not in the recorded cases
  yet; the capture now records them, and all answer as upstream does.
- With them, the language server answers **""" & $allIdentical & " of " & $allCases & """**
  recorded tests as upstream does. One upstream snapshot is left, and it needs the
  server loop, the next part of this step.

## Folding

A region folds when it spans more than one line. Imports fold in runs, broken by a blank
line; comments too, from the comment marker, so a comment after code on the same line
does not pull the code into the fold:
"""

nbCode:
  replay("tests::folding_range::folds_for_comments_breaked_with_code")

nbText: """
## The outline

The outline is a tree: a custom type holds its constructors, a constructor its labelled
fields. Each symbol has two ranges: the whole definition, documentation included, and
the name, which the editor selects. Upstream's test prints the tree as Rust's `{:#?}`
prints it, so the port prints the same text, field by field:
"""

nbCode:
  echo run(byName["tests::document_symbols::doc_symbols_type_constructor_labeled_args"]).got.splitLines[0 .. 24].join("\n")
  echo "..."

nbText: """
## Notes from the port

- The capture (`tests/differential/lsp/capture.sh`) runs two more groups of upstream
  tests, `tests::folding_range` and `tests::document_symbols`; nothing else changed in
  the recorder.
- The test left, `completions_for_an_unqualified_import_without_braces`, compiles a
  valid module, then asks for completions in a version of it that does not parse, so the
  answer comes from the last good compile. That is the engine keeping state between
  compiles, which is what the server loop is about.

## What this changes for the port

- `engine.nim` gains `documentSymbol` and `foldingRange` (the whole of upstream's
  `document_symbol`, `folding_range` and their helpers).
- Next in the step `lsp-server`: the compiler in the loop and diagnostics
  (`compiler.rs`, `feedback.rs`, `files.rs`), then messages, the router and the server.

## Sources

- `document_symbol` and `folding_range` in
  [`language-server/src/engine.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/engine.rs),
  with their tests
  [`tests/folding_range.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/tests/folding_range.rs)
  and
  [`tests/document_symbols.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/tests/document_symbols.rs),
  Gleam v1.19.2.
"""

nbSave
