## devlog: 8 Dec 2026 X | Filling in the blanks | Code actions that write what the type checker already knows: type annotations, missing labels and fields, type parameters, the type behind a `_`. Every upstream test of these actions answers as upstream does.
## kind: port
import std/[json, options, strutils, tables]
import nimib
import ../blocks
import ../../tools/lspcheck

nbInit
nb.usePost()

var byName = initTable[string, Case]()
var actionCases, checkedActions, identicalActions, emptyAsserts = 0
var titles = initOrderedTable[string, int]()
var familyChecked, familyIdentical = 0
const caseFamily = ["Add type annotation", "Add type annotations",
  "Annotate all top level definitions", "Fill labels", "Fill unused fields",
  "Remove redundant record update", "Add omitted labels", "Add missing type parameter",
  "Replace `_` with type"]
for c in readCases():
  byName[c.test] = c
  if c.kind != "action": continue
  inc actionCases
  if c.expected.isNone: inc emptyAsserts
  if not c.isChecked: continue
  inc checkedActions
  let (got, want, _) = run(c)
  if got == want: inc identicalActions
  let title = parseJson(c.data["extra"]["titles"].getStr)[0].getStr
  var family = false
  for name in caseFamily:
    if title == name: family = true
  if not family: continue
  inc familyChecked
  if got == want: inc familyIdentical
  titles.mgetOrPut(title, 0) += 1

proc replay(test: string) =
  let (got, want, _) = run(byName["tests::action::" & test])
  echo got
  echo ""
  echo if got == want: "(identical to upstream's snapshot)" else: "(DIFFERENT from upstream's snapshot)"

nbText: """
## The short version

- After type checking, the compiler knows the type of every value, the label of every
  argument and the fields of every record. This group of code actions writes some of
  that knowledge into the code, where a person can read it.
- **""" & $familyIdentical & " of " & $familyChecked & """** upstream tests of these
  actions answer as upstream does; with the earlier parts
  ([small fixes](../small-fixes-first/), [case expressions](../rewriting-a-case/),
  [rewrites](../same-code-another-shape/), [extractions](../giving-it-a-name/)),
  **""" & $identicalActions & " of " & $checkedActions & """** tests of the ported actions
  (of """ & $actionCases & """ recorded).

## Types

Gleam does not need type annotations, but people like them on functions. Over a function
head the action annotates every argument and the return type, with the names the module
uses for types and the type variables already written:
"""

nbCode:
  replay("annotate_function")

nbText: """
And over a whole module, every top level definition at once:
"""

nbCode:
  replay("annotate_all_top_level_definitions_with_constant_and_generic_functions")

nbText: """
A `_` in an annotation asks the compiler to infer that part; the action writes what it
inferred:
"""

nbCode:
  replay("replace_underscore_in_function_argument")

nbText: """
## Labels and fields

A call missing some labelled arguments gets them with a `todo` each; a variable in scope
with the same name and the right type is passed with the shorthand instead:
"""

nbCode:
  replay("fill_in_labelled_args_with_some_arguments_already_supplied")

nbText: """
Arguments passed by position can get their labels written out:
"""

nbCode:
  replay("add_omitted_labels_in_function_call")

nbText: """
And a pattern that ignores fields with `..` can list them, positional ones with names
from their types:
"""

nbCode:
  replay("fill_unused_fields_with_all_positional_fields")

nbText: """
## Notes from the port

- The type printer is shared with hover, so annotations name types exactly as hover
  does: the module's aliases, qualified names, and type variables taken from what the
  function already says (`collect_type_variables` walks the function's own annotations
  first). The Rust visitor that does that holds a `&mut Printer`; here it holds a
  pointer to the caller's printer for the duration of one walk.
- "Fill labels" works on calls, constant records and patterns, and on `use` it leaves
  out the last label, which the callback fills.
- "Add missing type parameter" sorts the new parameters by name, as upstream does, so
  the answer does not depend on the order of a hash set.

The ported actions of this part and their tests:
"""

nbCode:
  for title, n in titles:
    echo ($n).align(3), "  ", title

nbText: """
## What this changes for the port

- `code_action.nim` gains the nine actions above and the scope variable collector that
  "Fill labels" uses.
- Next: the actions that generate whole definitions (a function, a variant, a type, a
  dynamic decoder, a JSON encoder), then imports and names.

## Sources

- [`language-server/src/code_action.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/code_action.rs)
  and `code_actions` in
  [`engine.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/engine.rs),
  with their tests,
  [`tests/action.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/tests/action.rs),
  Gleam v1.19.2.
"""

nbSave
