## devlog: 8 Dec 2026 O | What to type next | Completion, the last part of the step that brings completion, rename and signature help: the values, types, labels, fields, keywords and modules that fit where the cursor is, best first. All 150 of upstream's completion tests answer as upstream does, and with them every one of the 720 recorded language server tests.
## kind: port
import std/[options, strutils, tables]
import nimib
import ../blocks
import ../../tools/lspcheck

nbInit
nb.usePost()

var byName = initTable[string, Case]()
var counts = initOrderedTable[string, (int, int)]()
var total, identical = 0
for c in readCases():
  byName[c.test] = c
  let (got, want, _) = run(c)
  var entry = counts.getOrDefault(c.kind)
  inc entry[0]
  if got == want: inc entry[1]
  counts[c.kind] = entry
  inc total
  if got == want: inc identical

proc replay(test: string) =
  let (got, want, _) = run(byName["tests::completion::" & test])
  echo got
  echo ""
  echo if got == want: "(identical to upstream's snapshot)" else: "(DIFFERENT from upstream's snapshot)"

nbText: """
## The short version

- Completion is the list an editor pops up while you type: what could go where the cursor
  is. Gleam's language server works out whether a value, a type, a label, a field or a
  module fits there, and sorts the list so the likeliest answers come first.
- The port of `completer.rs` answers all **""" & $counts["completion"][1] & " of " &
  $counts["completion"][0] & """** of upstream's completion tests as upstream does.
- That ends the roadmap step *lsp-completion*, and with it every language server test the
  recorder captured: **""" & $identical & " of " & $total & """** identical. What is left
  of the language server is the loop around the engine (step *lsp-server*), which waits for
  the package compiler.

## What fits here

The engine starts, as hover and rename do, from the node under the cursor. Inside a
function body any value can go, so the answer is every value in scope: the function's
arguments and local variables defined *before* the cursor, the module's own definitions,
the prelude's `True`, `Ok` and friends, and what imported modules expose. After a dot on
a record, it is the record's fields. In an annotation, types. Inside a call, the labels not
used yet are offered too. Inside a string or a comment, nothing.

The interesting part is the order. Every item gets a sort text: a priority, then the label.
Keywords first (`0`), then labels (`1`), fields (`2`), what the module defines (`3`), what
imported modules define (`4`), the prelude (`5`), and last what could be imported (`6`).
When the type expected at the cursor is known, items of that type get a `0` in front and
jump the queue. Here the expected type is `Int` and every field of the variant is an
`Int`, so each is sorted as `02`. The pattern `Wibble(..) as w` told the type checker which
variant `w` is, so only that variant's fields are offered:
"""

nbCode:
  replay("completions_for_record_access_known_variant")

nbText: """
In a call, the labels not yet given come with priority `1`, ahead of every value:
"""

nbFold "Completion inside a call":
  nbCode:
    replay("completions_for_function_labels")

nbText: """
## Completing what is not imported yet

Values of modules the code does not import yet are offered too, qualified (`dep.wobble`),
with a second edit that adds the import at the top of the file. Whether one or two newlines
follow it depends on what is already there; that logic lives in `edits.nim`, ported with
rename:
"""

nbCode:
  replay("importable_module_function")

nbText: """
Not everything importable is offered. Private and deprecated values never are; internal
ones only from the package being edited; and of other packages, only modules of direct
dependencies (dev dependencies too, from `test/` and `dev/`), not of their dependencies.
Each rule has its upstream test, and each answers the same here.

## Typing in the middle of a word

The text edit of an item replaces what is around the cursor. Upstream is careful about
how much: if the completion extends the word the cursor is in (`jso|Json` becoming
`json.Json`) it replaces the whole word, otherwise only what comes before the cursor, so
code after the cursor is never eaten:
"""

nbCode:
  replay("autocomplete_doesnt_delete_the_piece_of_code_that_comes_after")

nbText: """
## How the tests were replayed

Most completion tests compile the code after a small prefix and a function to type in
(`completion_with_prefix`), which the recorder notes so the check can show the code as
the snapshot does; a few apply one completion and show the result. Two print the items
with Rust's `Debug`, which `tools/lspcheck.nim` writes out field by field, and seven
assert that the list is empty. Every recorded test, by feature:
"""

nbCode:
  for kind, entry in counts:
    echo kind.alignLeft(20), entry[1], " of ", entry[0], " identical"

nbText: """
## What this changes for the port

- New: `src/gleam_in_nim/language_server/completer.nim`, a port of the whole of
  `completer.rs`, and `completion` in `engine.nim`. `LspModule` keeps the module's
  comments (to stay quiet inside them), and the stand-in project the root package's name
  and dependencies, which the package compiler will provide.
- The roadmap step *lsp-completion* is done. Next for the language server: *lsp-server*,
  after the package compiler.

## Sources

- [`language-server/src/completer.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/completer.rs)
  and `completion` in
  [`engine.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/engine.rs),
  with their tests,
  [`tests/completion.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/tests/completion.rs),
  Gleam v1.19.2.
"""

nbSave
