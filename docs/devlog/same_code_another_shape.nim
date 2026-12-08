## devlog: 8 Dec 2026 T | Same code, another shape | The third family of code actions rewrites an expression into an equivalent one: from use to a callback and back, from a call to a pipeline and back, inlining a variable, wrapping in a block or an anonymous function and unwrapping again. Every upstream test of these actions answers as upstream does.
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
const caseFamily = ["Convert from `use`", "Convert to `use`", "Expand function capture",
  "Interpolate string", "Convert to pipe", "Convert to function call", "Inline variable",
  "Wrap in block", "Remove block", "Wrap in anonymous function",
  "Remove anonymous function wrapper"]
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

- The third family of code actions changes how an expression is written, never what it
  does: the same code, in another shape. Most come in pairs, one way and back.
- **""" & $familyIdentical & " of " & $familyChecked & """** upstream tests of these
  actions answer as upstream does; with the [small fixes](../small-fixes-first/) and the
  [case expressions](../rewriting-a-case/), **""" & $identicalActions & " of " &
  $checkedActions & """** tests of the ported actions (of """ & $actionCases &
  """ recorded).
- Extracting (a variable, a constant, a function) is the other half of this family, and
  the next part.

## `use`, both ways

`use` is Gleam's sugar for a call whose last argument is a callback: what follows the
`use` line becomes the callback's body. Undoing the sugar puts the callback back,
indents the body, and closes it after the last line:
"""

nbCode:
  replay("convert_from_use_expression_with_parens_and_other_args")

nbText: """
And the way back, from a call with a callback as its last argument:
"""

nbCode:
  replay("turn_call_with_multiple_arguments_into_use")

nbText: """
## Pipes, both ways

A call becomes a pipeline by moving one argument in front of it; the argument under the
cursor is the one that moves, and a `_` keeps its place when it is not the first:
"""

nbCode:
  replay("convert_to_pipe_with_function_call_on_first_argument")

nbText: """
And a pipeline step becomes a call again. How the value goes back in depends on how the
type checker read the step: as the first argument, into a `_`, as a call of its own, or
after `echo`:
"""

nbCode:
  replay("convert_to_function_call_works_with_echo")

nbText: """
## In and out of functions and blocks

A function passed by name can be wrapped in an anonymous function, with argument names
taken from the types and kept clear of the names already in use:
"""

nbCode:
  replay("wrap_function_in_anonymous_function_without_shadowing")

nbText: """
And an anonymous function that only passes its arguments on is unwrapped, keeping any
comment inside it:
"""

nbCode:
  replay("unwrap_anonymous_function_with_comment_on_line")

nbText: """
A variable used once can be inlined, from its definition or from its use:
"""

nbCode:
  replay("inline_variable")

nbText: """
And a string can be split around the cursor, or around a selected name that becomes an
interpolated variable:
"""

nbCode:
  replay("interpolate_string_inside_string")

nbText: """
## Notes from the port

- Most of these actions are a visitor that remembers the innermost node under the cursor,
  then a handful of text edits. The edits are written against the source text, not
  printed from the tree, so comments and formatting survive: the reason every test
  matched as soon as the visitor picked the same node as upstream.
- Upstream's "Wrap in block" visits a `case` branch twice, and keeps the expression and
  the character after it. The port does both, since the output depends on them.
- "Remove anonymous function wrapper" compares the function's arguments with the call's,
  where a discarded argument and an argument that is not a plain variable both count as
  "nothing", and two nothings are equal. The port keeps that comparison as it is.

The ported actions of this family and their tests:
"""

nbCode:
  for title, n in titles:
    echo ($n).align(3), "  ", title

nbText: """
## What this changes for the port

- `code_action.nim` gains the eleven actions above and `VariablesNames`, the names used in
  some code that a new name must avoid.
- Next: extracting a variable, a constant and a function, the rest of this family; then
  the actions that generate code, then imports and names.

## Sources

- [`language-server/src/code_action.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/code_action.rs)
  and `code_actions` in
  [`engine.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/engine.rs),
  with their tests,
  [`tests/action.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/tests/action.rs),
  Gleam v1.19.2.
"""

nbSave
