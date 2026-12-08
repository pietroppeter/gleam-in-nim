## devlog: 8 Dec 2026 V | Giving it a name | Extracting code into a variable, a constant or a new function: the code actions that need the most care, because the new name must not clash and the new function must take and return the right variables. Every upstream test of these actions answers as upstream does.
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
const caseFamily = ["Extract variable", "Extract constant", "Extract function"]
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

- Three code actions take some code and give it a name: a variable, a module constant or
  a new function. They finish the family of actions that rewrite expressions.
- **""" & $familyIdentical & " of " & $familyChecked & """** upstream tests of these
  actions answer as upstream does; with the [small fixes](../small-fixes-first/), the
  [case expressions](../rewriting-a-case/) and the
  [rewrites](../same-code-another-shape/), **""" & $identicalActions & " of " &
  $checkedActions & """** tests of the ported actions (of """ & $actionCases &
  """ recorded).
- The hard part is not the edit but the choices around it: where the new `let` goes,
  which name is free, and what a new function must take and give back.

## A variable

The expression under the cursor becomes a `let` just before the statement holding it,
named after its type. In a `case` branch with no block, a block is added to hold it:
"""

nbCode:
  replay("extract_variable")

nbText: """
Names are tracked scope by scope: a name used in another block is free here, one used
before in this function is not:
"""

nbCode:
  replay("extract_variable_ignores_names_in_other_blocks")

nbText: """
## A constant

When the value could be a module constant (literals, lists, tuples, records, `<>` of
strings, other constants) it can move to the top of the module, above the function and
its documentation:
"""

nbCode:
  replay("extract_constant_from_return_of_list")

nbText: """
And on a `let` whose value can be constant, the whole `let` goes, its name kept:
"""

nbCode:
  replay("extract_constant_from_declaration_of_int")

nbText: """
## A function

Selected statements become a new function after the current one. Variables used inside
but defined outside become its parameters; variables defined inside but used after
become what it returns (a tuple when there are several). Types are printed as the module
names them:
"""

nbCode:
  replay("extract_function_partially_selected")

nbText: """
Steps of a pipeline become a function too; when it starts after the first value, the
new function takes that value as its first argument and the pipeline calls it as a step:
"""

nbCode:
  replay("extract_starting_steps_of_pipeline")

nbText: """
## Notes from the port

- Extract variable keeps a small state machine of *where* the visitor is (the top of a
  statement, a pipeline step, a call argument, a capture, a `case` branch). Each Rust
  closure that sets a position and restores it afterwards became a Nim template with the
  same shape, so the two read side by side.
- Extract function keeps the selected code as a mutable value that grows as the visitor
  meets more selected statements or steps. A Rust `&mut` into an enum became a Nim `ref`
  object, changed in place.
- One trap: Nim resolves `value.location` to a *field* of a variant object before a proc
  of the same name, so a helper called `location` silently read the wrong branch and
  stopped at the first run with a field defect. Renamed, it matched every test.

The ported actions of this part and their tests:
"""

nbCode:
  for title, n in titles:
    echo ($n).align(3), "  ", title

nbText: """
## What this changes for the port

- `code_action.nim` gains extract variable, constant and function, and
  `reserveModuleValueNames` for the names a module already uses.
- With this the actions that rewrite expressions are all ported. Next: the actions that
  generate code (functions, variants, types, decoders, JSON encoders, annotations,
  labels and fields), then imports and names.

## Sources

- [`language-server/src/code_action.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/code_action.rs)
  and `code_actions` in
  [`engine.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/engine.rs),
  with their tests,
  [`tests/action.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/tests/action.rs),
  Gleam v1.19.2.
"""

nbSave
