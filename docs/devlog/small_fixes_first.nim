## devlog: 8 Dec 2026 P | Small fixes first | Code actions, the largest file of Gleam's language server, start with the small fixes: unused imports and variables, stray echos, comments and integers in another form. Every upstream test of the ported actions answers as upstream does.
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
for c in readCases():
  byName[c.test] = c
  if c.kind != "action": continue
  inc actionCases
  if c.expected.isNone: inc emptyAsserts
  if not c.isChecked: continue
  inc checkedActions
  let (got, want, _) = run(c)
  if got == want: inc identicalActions
  var title = parseJson(c.data["extra"]["titles"].getStr)[0].getStr
  if title.startsWith("Convert to `") and title != "Convert to `use`": title = "Convert to `<another base>`"
  if title.startsWith("Use `"): title = "Use `<the right operator>`"
  if title.startsWith("Replace with `"): title = "Replace with `<the value kept>`"
  titles.mgetOrPut(title, 0) += 1

proc replay(test: string) =
  let (got, want, _) = run(byName["tests::action::" & test])
  echo got
  echo ""
  echo if got == want: "(identical to upstream's snapshot)" else: "(DIFFERENT from upstream's snapshot)"

nbText: """
## The short version

- A **code action** is a fix or a refactor the editor offers for the code under the cursor:
  the light bulb. Gleam's language server has about sixty of them, in one Rust file of
  13,396 lines, the largest of the language server.
- The recorder now captures upstream's code action tests too: **""" & $actionCases &
  """** of them, """ & $emptyAsserts & """ asserting that an action is *not* offered.
- This first part ports the small fixes: **""" & $identicalActions & " of " &
  $checkedActions & """** tests of these actions answer as upstream does. The next parts
  go family by family, and the roadmap step *lsp-code-actions* keeps the running count.

## The shape of an action

Every action is the same machine: walk the typed tree (or the module's warnings), see if
the cursor is over something it can fix, and if so return a title and the text edits that
fix it. The editor shows the titles; picking one applies the edits. Many actions start
from a warning the type checker already found. An unused import is a warning, and the
action deletes every unused import of the module at once, minding the comma before or
after an unqualified name:
"""

nbCode:
  replay("test_remove_unused_simple")

nbText: """
An unused variable is a warning too. Discarding it means a `_` in front, and in an
alternative pattern every alternative must agree, so the action finds the other
occurrences with the same references machinery as rename:
"""

nbCode:
  replay("discard_unused_variable_triggered_at_alternative_pattern_list")

nbText: """
Other actions read the tree. `echo` is for debugging, and one action removes all of them
from the module, in pipelines too, along with their messages:
"""

nbCode:
  replay("remove_echo_in_pipeline_step_with_message")

nbText: """
An integer can be shown in the other three bases, and a decimal one gets its thousands
separated:
"""

nbCode:
  replay("convert_to_int_has_nicely_separated_digits")

nbText: """
And a comment just above a function becomes its documentation (or the other way round);
at the top of the file it becomes the module's documentation instead:
"""

nbCode:
  replay("convert_to_doc_comment_on_function")

nbText: """
## How the tests are replayed

Each test asks for the actions over a range of the code and keeps those with a given
title; the recorder writes down both. `tools/lspcheck.nim` applies the edits of the last
action with that title and prints the snapshot as upstream's `assert_code_action!` does.
A test of an action not ported yet is skipped (its empty-list asserts would pass for the
wrong reason). One detail of insta, the snapshot library, showed up here: it names a
snapshot after its test *without* a leading `test_`, so the join now tries both names.

The ported actions and their tests:
"""

nbCode:
  for title, n in titles:
    echo ($n).align(3), "  ", title

nbText: """
## What this changes for the port

- New: `src/gleam_in_nim/language_server/code_action.nim`, with the shared parts of
  `code_action.rs` (the action builder, the helpers) and these actions; `codeActions` in
  `engine.nim` runs them in upstream's order and sorts them as upstream does.
- The recorder captures `tests::action`; `tools/lspcheck.nim` checks the ported actions.
- Next: the families that rewrite expressions (`case`, `use`, pipes, extracting and
  inlining), then the ones that generate code.

## Sources

- [`language-server/src/code_action.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/code_action.rs)
  and `code_actions` in
  [`engine.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/engine.rs),
  with their tests,
  [`tests/action.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/tests/action.rs),
  Gleam v1.19.2.
"""

nbSave
