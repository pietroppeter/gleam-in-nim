## devlog: 8 Dec 2026 M | Renaming without breaking anything | Rename, the second part of the step that brings completion, rename and signature help: a variable, a function, a label, a module alias, a type variable, even a whole file, renamed everywhere it is used and nowhere else. All 210 of upstream's rename tests answer as upstream does.
## kind: port
import std/[json, options, strutils, tables]
import nimib
import ../blocks
import ../../tools/lspcheck

nbInit
nb.usePost()

var byName = initTable[string, Case]()
var total, identical, errors, noRenames, files = 0
for c in readCases():
  byName[c.test] = c
  if c.kind == "rename":
    inc total
    let (got, want, _) = run(c)
    if got == want: inc identical
    if want.startsWith("Error response message"): inc errors
    elif want == "(none)": inc noRenames
    elif c.data{"extra"} != nil and c.data["extra"].hasKey("renames"): inc files

proc replay(test: string) =
  let (got, want, _) = run(byName["tests::rename::" & test])
  echo got
  echo ""
  echo if got == want: "(identical to upstream's snapshot)" else: "(DIFFERENT from upstream's snapshot)"

nbText: """
## The short version

- Rename is the editor feature that changes a name in every place it is used, and only
  there. The port now does it for everything Gleam's language server can rename: local
  variables, functions, constants, types and their constructors, labels, module aliases,
  type variables, and the imports of a module whose file was renamed.
- All **""" & $identical & " of " & $total & """** of upstream's rename tests answer as
  upstream does, on the first run: """ & $(total - errors - noRenames - files) &
  """ renames, """ & $errors & """ refused with an error, """ & $noRenames &
  """ where there is nothing to rename, and """ & $files & """ file renames.
- Most of the work was already done: rename is *find references* (the
  [previous part but one](../every-place-it-is-used/)) followed by a text edit at each place
  found. What is new is the handful of cases where replacing the name is not enough.

## Rename is find references, plus care

Each snapshot below shows the code before, with the range the editor will rename
underlined, and after. The plain case first: in a module that imports `wibble` unqualified,
renaming it at the call does not touch `mod`, which other modules may use. It aliases the
import instead, so only this module sees the new name:
"""

nbCode:
  replay("rename_function_from_unqualified_reference")

nbText: """
A label is the trickiest. `replace(in:, each: "l")` uses *label shorthand*: `in:` means
`in: in`, the label and a variable that happen to share a name. Renaming the label alone
would make the shorthand point at a variable that does not exist, so the rename writes the
shorthand out in full:
"""

nbCode:
  replay("rename_function_argument_label_expands_label_shorthand")

nbText: """
A new name must be a valid one, of the right kind: a function wants `snake_case`, a type
`PascalCase`. The check is the type checker's own (`checkNameCase` in
`analyse/name.nim`), so the language server and the compiler cannot disagree about it:
"""

nbCode:
  replay("no_rename_function_with_invalid_name")

nbText: """
## Renaming a file

When a file moves, Gleam renames its module, and every import of it must follow. Here
`wibble/wobble.gleam` becomes `wibble/wibble.gleam`. The import used an alias, `as wibble`,
which after the rename says nothing the default name does not, so it goes:
"""

nbCode:
  replay("rename_file_removes_unnecessary_alias")

nbText: """
The recorder learned one more argument for this: the list of renamed files, which upstream's
test passes to the server and its snapshot only shows in the module headers.

## How the edits are checked

The port answers with a list of text edits per module, as the language server protocol
does; upstream's tests apply them to the code and show the result. `tools/lspcheck.nim`
applies them the same way as upstream's `apply_code_edit` (sorted by start, a running
offset), then prints the snapshot with upstream's `display_result`. Two smaller files came
with rename: `lib.nim`, the protocol's ranges and text edits, and `edits.nim`, which knows
where an import goes and how to add an unqualified name to one. Completion needs both too.

## What this changes for the port

- New: `src/gleam_in_nim/language_server/rename.nim` (the whole of `rename.rs`),
  `edits.nim` (the whole of `edits.rs`), and `lib.nim` (the text edits of `lib.rs`).
  `engine.nim` gains `prepareRename`, `rename` and `renameFiles`.
- `tools/lspcheck.nim` checks rename; `tests/test_lsp.nim` replays its tests with the
  others.
- Next and last part of *lsp-completion*: completion, `completer.rs`, the largest file of the
  three (150 tests are recorded).

## Sources

- [`language-server/src/rename.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/rename.rs),
  [`edits.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/edits.rs)
  and their tests,
  [`tests/rename.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/tests/rename.rs),
  Gleam v1.19.2.
"""

nbSave
