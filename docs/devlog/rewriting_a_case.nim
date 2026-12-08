## devlog: 8 Dec 2026 S | Rewriting a case | The second family of code actions works on case expressions: turning a let assert into a case, adding the missing patterns, collapsing, merging and pruning branches, and pattern matching on a value. Every upstream test of these actions answers as upstream does.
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
const caseFamily = ["Convert to case", "Add missing patterns", "Collapse nested case",
  "Merge case branches", "Remove unreachable clauses", "Remove redundant tuples",
  "Pattern match on"]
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
  for prefix in caseFamily:
    if title.startsWith(prefix): family = true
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

- The second family of code actions is the one about `case`, Gleam's one way of making a
  choice. It makes a `case` out of something else, fixes one the type checker complained
  about, or reshapes one.
- **""" & $familyIdentical & " of " & $familyChecked & """** upstream tests of these
  actions answer as upstream does; with the small fixes of the
  [first part](../small-fixes-first/), **""" & $identicalActions & " of " & $checkedActions &
  """** tests of the ported actions (of """ & $actionCases & """ recorded).
- Two of them start from a type *error*, not a warning: the engine now keeps the errors of
  each module, as upstream's does, for the actions that fix them.

## Making a case

A `let assert` crashes when the pattern does not match. Turning it into a `case` makes
the other branch visible, with a `panic` where the crash was:
"""

nbCode:
  replay("test_convert_let_assert_to_case_no_variables")

nbText: """
When a `case` misses some values, the type checker says which patterns are missing (that
is the [exhaustiveness](../exhaustiveness/) check, ported earlier). The fix adds exactly
those, each with a `todo` body:
"""

nbCode:
  replay("add_missing_patterns_bool")

nbText: """
The largest action of the family, about a thousand lines of Rust, pattern matches on a
value: put the cursor on a variable, an argument or a call, and it writes the `case` (or
the `let`, when there is a single constructor) with every constructor of the type and a
fresh name for every field. Names come from types, so a `List(Pokemon)` becomes
`pokemons`, and a name already taken gets a number:
"""

nbCode:
  replay("pattern_match_on_list_variable")

nbText: """
## Reshaping a case

A `case` nested in a branch, on a variable that branch just bound, collapses into the
outer one: the inner patterns move into the outer pattern, and guards are joined with
`&&`:
"""

nbCode:
  replay("collapse_nested_case")

nbText: """
Consecutive branches with the same body merge into one with alternatives, as long as they
bind the same variables with the same types. A `todo` body merges with anything, and the
other body is kept:
"""

nbCode:
  replay("merge_case_branch_with_todo_keeps_the_non_todo_body")

nbText: """
Branches the type checker found unreachable go, down to a single alternative of a branch:
"""

nbCode:
  replay("remove_unreachable_clauses_removes_alternative_patterns")

nbText: """
And a `case` on a literal tuple, `case #(a, b)`, loses the tuple in the subject and in
every pattern; a catch-all `_` becomes one `_` per element:
"""

nbCode:
  replay("test_remove_redundant_tuple_with_catch_all_pattern")

nbText: """
## Notes from the port

- "Merge case branches" asks whether two bodies are *syntactically* equal: same code,
  whatever the spaces and comments. The typed tree already had that comparison (ported
  with the type checker, for a warning), so the action took a dozen lines.
- "Remove redundant tuples" looks for the `(` and the trailing `,` of a tuple in the
  source text, skipping those inside a comment; the module's comment positions, kept by
  the parser for the formatter, answer that.
- Every action of this family was identical on its first run against the tests, which says
  more about the typed tree than about this part: by now the port's tree carries the same
  locations, types and names as upstream's.

The ported actions of this family and their tests:
"""

nbCode:
  for title, n in titles:
    echo ($n).align(3), "  ", title

nbText: """
## What this changes for the port

- `code_action.nim` gains the actions above, the `NameGenerator` that the code generating
  actions share, and the helpers for case clauses; `engine.nim` keeps the type errors of
  each module and runs the new actions in upstream's order.
- Next: the actions that rewrite expressions (`use`, pipes, extracting and inlining
  variables and functions), then the ones that generate code (functions, variants,
  decoders, encoders, annotations), then imports and names.

## Sources

- [`language-server/src/code_action.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/code_action.rs)
  and `code_actions` in
  [`engine.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/engine.rs),
  with their tests,
  [`tests/action.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/tests/action.rs),
  Gleam v1.19.2.
"""

nbSave
