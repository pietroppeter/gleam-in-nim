## devlog: 8 Dec 2026 J | What hover knows | Hover, go to definition and go to type definition in Nim, checked by replaying upstream's own language server tests: the Rust tests were run once with a recorder, and the port answers all 197 of them as upstream does.
## kind: port
import std/[json, options, strutils, tables]
import nimib
import ../blocks
import ../../tools/lspcheck

nbInit
nb.usePost()

type Tally = object
  total, identical: int

var tally = initOrderedTable[string, Tally]()
var byName = initTable[string, Case]()
for c in readCases():
  byName[c.test] = c
  if c.kind notin checkedKinds: continue
  let (got, want, _) = run(c)
  tally.mgetOrPut(c.kind, Tally()).total += 1
  if got == want: tally[c.kind].identical += 1

var all = Tally()
for t in tally.values:
  all.total += t.total
  all.identical += t.identical

proc replay(test: string) =
  ## The port's answer to one of upstream's tests, printed as its snapshot is.
  let (got, want, _) = run(byName["tests::" & test])
  echo got
  echo ""
  echo if got == want: "(identical to upstream's snapshot)" else: "(DIFFERENT from upstream's snapshot)"

nbText: """
## The short version

- [The previous post](../under-the-cursor/) found the node under the cursor. This one
  puts it to work: **hover** (what type is this, what do the docs say), **go to definition**
  and **go to type definition**, the three questions a language server answers most.
- Each is short once the node is found: print a type with the names the module uses, add
  the documentation, add a link to HexDocs when the thing comes from a Hex package, turn a
  span of bytes into lines and columns.
- The check replays upstream's own tests. They build a small project in memory (the module
  being edited, a few dependencies), put the cursor somewhere and compare the answer with a
  snapshot. Rather than retyping those projects in Nim, the Rust tests were run once with a
  recorder that writes each project down; the port compiles the same project and answers.
  **""" & $all.identical & " of " & $all.total & """** answers are identical to upstream's.

## A hover, replayed

Here is one of upstream's tests, `hover_contextual_type_expression`, answered by the port on
this page. The project has a Hex package with a module `wibble/wobble`; the cursor is on a
constructor that module defines:
"""

nbCode:
  replay("hover::hover_contextual_type_expression")

nbText: """
The underline is the span the hover covers, the arrow is the cursor. Three things in the
answer come from three different places:

- The type is printed as `wobble.Wibble`, not `wibble/wobble.Wibble`: the type printer
  (`Printer`, with the module's `Names`) prints a type the way the module being edited
  would write it. Here it was imported as `wobble`, so `wobble.` it is. With an unqualified
  import, or an alias, the same type prints differently.
- There is no documentation, because the constructor has none. When there is, it comes from
  the `///` comments the parser kept, or for a module from its `////` comments.
- The link to HexDocs is there because the module comes from a package of the manifest with
  a Hex source. The package name, with `_` turned into `-`, becomes the subdomain.

## Jumping, replayed

Go to type definition is the more interesting of the two jumps, because one value can have
several types in it. In `goto_type_definition_can_jump_to_multiple_types`, the cursor is on
`let a = Box(Wibble)`, whose type is `Box(Wibble)`: two types, two places to go, in two
modules of a path dependency.
"""

nbCode:
  replay("definition::goto_type_definition_can_jump_to_multiple_types")

nbText: """
## How the tests were replayed

Upstream's language server tests are Rust functions, and the interesting part of each is in
Rust code, not in the snapshot: which modules the project has, in which package, and where
the cursor goes (`find_position_of("my_fn").under_char('y').nth_occurrence(2)`). Parsing
those functions would be a fragile job. Running them is not.

- `tests/differential/lsp/patch_tests.py` adds one function to `TestProject` in a *copy* of
  the pinned checkout: `record_case`, called where every test builds its project and places
  its cursor. It writes the test's name, the cursor and every module, by where the test put
  it, as a line of JSON. Nothing else changes, so all the tests still pass.
- `tests/differential/lsp/capture.sh` runs the tests for hover, definition, references and
  document highlight with the recorder on, and `tools/lspcheck.nim join` adds each test's
  snapshot to its line: `tests/golden/lsp/cases.jsonl`, 334 tests.
- `tools/lspcheck.nim check` (and `tests/test_lsp.nim`) compiles each project with the port
  and prints the answer the way the Rust test prints it (`show_hover`, with its `↑` and `▔`).
"""

nbCode:
  for kind, t in tally:
    echo kind.alignLeft(16), t.identical, " of ", t.total, " identical"

nbNote("""
Upstream's tests run the real language server engine, with the real project compiler, over a
file system in memory. The port has no package compiler yet (another thread is porting it), so
`lspcheck` has a stand-in: it parses every module of the project, types them in import order
(the Hex packages, then the path dependency, then `app` with its `test` and `dev` modules),
and keeps what the engine reads, in an `LspProject`. One thing the package compiler does after
typing had to be copied in: the module's `////` comments become its documentation
(`attach_doc_and_module_comments` in `build.rs`). Without it, five hovers of a module
lost their text. When the package compiler lands, the stand-in goes.
""", nkNim, "A stand-in for the project compiler")

nbNote("""
Two tests of go to definition have no snapshot: they compile the project twice and assert the
location in Rust. Their expected answer (`build/packages/hex/src/example_module.gleam`, line 0,
characters 0 to 14, and the same in `dep/src/`) is copied by hand into `lspcheck.nim`, with
a comment saying where it comes from. One hover test asserts that there is no hover, inside a
function body; the port agrees.
""", nkInfo, "Three tests without a snapshot")

nbText: """
## What this changes for the port

- New: `src/gleam_in_nim/language_server/engine.nim`, the first file of the language server:
  `hover` with each of its `hover_for_*` functions, `gotoDefinition`, `gotoTypeDefinition`,
  and `srcSpanToLspRange`. Upstream's `engine.rs` has much more (completion, code actions,
  rename, signature help); those are later steps.
- New: the recorder and capture script in `tests/differential/lsp/`, the cases in
  `tests/golden/lsp/`, `tools/lspcheck.nim` and `tests/test_lsp.nim`. The cases of find
  references and document highlight are already recorded, for the next part.
- For the package compiler: it must attach the module comments to a module's interface after
  typing, or hover on a module loses its documentation. The test above will notice.
- The roadmap step *lsp-engine* goes on with part 3: find references and document highlight.

## Sources

- [`language-server/src/engine.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/engine.rs)
  (`hover`, `goto_definition`, `goto_type_definition` and the `hover_for_*` functions) and
  [`language-server/src/tests.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/tests.rs)
  (`TestProject`), Gleam v1.19.2.
- The tests replayed:
  [`tests/hover.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/tests/hover.rs)
  and [`tests/definition.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/tests/definition.rs),
  with their [snapshots](https://github.com/gleam-lang/gleam/tree/v1.19.2/language-server/src/tests/snapshots).
- [`compiler-core/src/build.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/build.rs)
  (`attach_doc_and_module_comments`).
"""

nbSave
