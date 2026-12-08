## devlog: 8 Dec 2026 K | Every place it is used | Find references and document highlight in Nim, the last of the language server's read only answers: all 334 recorded upstream tests of hover, definitions, references and highlights now answer as upstream does.
## kind: port
import std/[options, strutils, tables]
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

- **Find references** lists every place a name is used, in every module of the project.
  **Document highlight** is the same question asked of the file being edited only: the
  editor uses it to light up the other uses of the name under the cursor.
- What a name *is* decides where to look. A local variable lives in one function, so the
  function is walked again to find it. A function, a constant, a type, a constructor or a
  record label can be used from other modules, and for those the type checker already wrote
  down every use while it worked: the answer is a lookup.
- With this, the three parts of the language server planned for this step are in:
  [what is under the cursor](../under-the-cursor/), [hover and the two jumps](../what-hover-knows/),
  and references. The recorded tests of all of them answer as upstream's do:
  **""" & $all.identical & " of " & $all.total & """**.

## Two kinds of name

Upstream first turns the node under the cursor into a `Referenced`: what it refers to, in
terms that do not depend on where the cursor happens to be. A variable is its name and the
place it was bound; a function is its module and its name; a label is its owner (a record
type or a function) and the label. There are six kinds, and they split in two.

**Names that leave their module.** A function `wibble` defined in `app` and used in `mod`
under an alias (`import app.{wibble as other}`) is still `app.wibble`. While typing each
module, the type checker records every use of every module level name, by its defining module
and name, in the module's interface (`references`). Finding them is a lookup in every module
that imports the defining one, and a label, which can reach a module through a value without
an import, is looked up in all of them.
"""

nbCode:
  replay("reference::references_for_aliased_function")

nbText: """
The two modules of the test project are shown one after the other, as the Rust test prints
them; the arrow is the cursor. In `mod`, both the import (`wibble`, the name being imported)
and the use under its alias (`other`) count.

**Names that stay in their function.** A local variable is not in any interface. To find its
uses, a visitor walks the function again (`FindVariableReferences`, on the port's
`ast/visit.nim`) and collects each variable whose definition is the one under the cursor.
Alternative patterns make this interesting: in `"1" <> rest | "2" <> rest -> rest`, the two
`rest` are one variable, but the type checker says that every use points to the *first*.
Starting from the second, the visitor has to notice it is inside the same alternative
pattern and move its idea of "the definition" to the first one.
"""

nbCode:
  replay("document_highlight::higlights_for_prefix_string_suffix_variable_with_alternative_definition_triggered_from_second_pattern")

nbText: """
## How it was checked

The cases are the ones recorded for [the previous part](../what-hover-knows/): the recorder
in upstream's `TestProject` wrote down the projects of the reference and document highlight
tests too. `tools/lspcheck.nim` prints references and highlights the way the Rust tests print
them (`show_references`, `show_highlights`), module by module.
"""

nbCode:
  for kind, t in tally:
    echo kind.alignLeft(20), t.identical, " of ", t.total, " identical"

nbNote("""
`FindVariableReferences` collects into a `HashSet` upstream, and the engine returns the
references in the order the set gives them, which in Rust changes from run to run. The tests
do not notice, because they draw every range under the code. The port sorts them by span
before answering, so its answer is the same every time.
""", nkNim, "One order, always")

nbText: """
## What this changes for the port

- New: `src/gleam_in_nim/language_server/reference.nim`, a port of `reference.rs` (all of
  it: `Referenced`, the lookups, `FindVariableReferences`, and `FindTypeVariableReferences`,
  which renaming will use). `RenameTarget` is there too until `rename.rs` is ported.
- `engine.nim` gains `findReferences` and `documentHighlight`.
- The roadmap step *lsp-engine* is done: what is under the cursor, hover, go to definition,
  go to type definition, find references, document highlight. The server loop it also listed
  (messages, files changing under it, the compiler in the loop) needs the package compiler,
  which another thread is porting, so it became a step of its own, *lsp-server*, after
  *package-compiler*. This thread goes on with *lsp-completion*: completion, rename and
  signature help.

## Sources

- [`language-server/src/reference.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/reference.rs)
  and `find_references_in_scope` in
  [`language-server/src/engine.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/engine.rs),
  Gleam v1.19.2.
- The tests replayed:
  [`tests/reference.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/tests/reference.rs)
  and [`tests/document_highlight.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/tests/document_highlight.rs).
- Where the uses are recorded:
  [`compiler-core/src/reference.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/reference.rs).
"""

nbSave
