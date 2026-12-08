## devlog: 8 Dec 2026 ZA | Names and imports | The last family of code actions: fix the case of a name, import a module, qualify or unqualify a name, create a module that does not exist. Every code action test that upstream records now answers as upstream does.
## kind: port
import std/[json, options, strutils, tables]
import nimib
import ../blocks
import ../../tools/lspcheck

nbInit
nb.usePost()

var byName = initTable[string, Case]()
var actionCases, checkedActions, identicalActions, emptyAsserts = 0
var allCases, allIdentical = 0
var titles = initOrderedTable[string, int]()
var familyChecked, familyIdentical = 0
const familyPrefixes = [("Rename to ", "Rename to …"), ("Import `", "Import `…`"),
  ("Did you mean `", "Did you mean `…`"), ("Unqualify ", "Unqualify …"),
  ("Qualify ", "Qualify … as …"), ("Create ", "Create …")]
for c in readCases():
  byName[c.test] = c
  inc allCases
  let (got, want, _) = run(c)
  if got == want: inc allIdentical
  if c.kind != "action": continue
  inc actionCases
  if c.expected.isNone: inc emptyAsserts
  if not c.isChecked: continue
  inc checkedActions
  if got == want: inc identicalActions
  let title = parseJson(c.data["extra"]["titles"].getStr)[0].getStr
  for (prefix, shown) in familyPrefixes:
    if title.startsWith(prefix):
      inc familyChecked
      if got == want: inc familyIdentical
      titles.mgetOrPut(shown, 0) += 1
      break

proc replay(test: string) =
  let (got, want, _) = run(byName["tests::action::" & test])
  echo got
  echo ""
  echo if got == want: "(identical to upstream's snapshot)" else: "(DIFFERENT from upstream's snapshot)"

nbText: """
## The short version

- The last family of code actions is about names: a name in the wrong case, a module
  that is used but not imported, a name to write with or without its module, a module
  that does not exist yet.
- **""" & $familyIdentical & " of " & $familyChecked & """** upstream tests of these
  actions answer as upstream does. That makes **""" & $identicalActions & " of " &
  $actionCases & """** code action tests identical: every one that upstream's test suite
  records (""" & $emptyAsserts & """ of them assert that an action is *not* offered).
- With hover, definitions, references, signature help, rename and completion, the
  language server's features answer **""" & $allIdentical & " of " & $allCases & """**
  recorded tests as upstream does. The roadmap step for code actions is done; next is
  the server loop around them.

## Names in the right case

Gleam writes values in `snake_case` and types and constructors in `UpperCamelCase`, and
the type checker reports a name that breaks the rule. The action offers the name in the
right case (a discard keeps its underscore):
"""

nbCode:
  replay("rename_invalid_constructor")

nbText: """
## Modules

Using `result.is_ok()` without importing `result` is an unknown module. When a module
with that last name can be imported, the action adds the import at the top of the
module:
"""

nbCode:
  replay("test_import_module_from_function")

nbText: """
When the name is a typo of a module already imported, the action fixes the name instead:
"""

nbCode:
  replay("test_rename_module_for_imported")

nbText: """
And when no module has that name, `import wibble/wobble` can create it, as a file
operation rather than an edit, in `src`, `test` or `dev`, wherever the importing module
lives:
"""

nbCode:
  replay("create_unknown_module_under_src")

nbText: """
## With or without the module

`option.Some` can be written `Some` once `Some` is imported unqualified. "Unqualify" does
that everywhere in the module at once, in expressions, patterns, constants and type
annotations, and adds the name to the import. It is careful in two ways: the module must
really export the name, and no other import may already give the same name unqualified,
or the result would not compile:
"""

nbCode:
  replay("test_qualified_to_unqualified_import_in_case_with_argument")

nbText: """
Only `Some` is unqualified here: the action works on one name at a time. "Qualify" goes
the other way, with aliases on both sides:
"""

nbCode:
  replay("test_unqualified_to_qualified_import_with_alias")

nbText: """
The empty `import list.{}` is what upstream leaves too. The port copies such details
rather than improving them: the specification is the snapshot.

## Notes from the port

- Each of these actions walks the module twice: once to find the name under the cursor
  and its import, once to edit every place that uses it. The Rust keeps a reference to
  the import between the passes; the port keeps a copy of it, which is small.
- The fix for the case of a name needed `correct_name_case` from
  `compiler-core/src/analyse/name.rs`, so that file is now ported whole.

The ported actions of this part and their tests:
"""

nbCode:
  for title, n in titles:
    echo ($n).align(3), "  ", title

nbText: """
## What this changes for the port

- `code_action.nim` now has every code action of Gleam v1.19.2, and the roadmap step
  `lsp-code-actions` is done.
- 24 snapshots of the language server are not recorded by the test capture yet:
  folding ranges, document symbols, and one completion test written differently from
  the others. They go with the next step, `lsp-server`: the loop that receives the
  editor's messages, compiles in the background and sends diagnostics.

## Sources

- [`language-server/src/code_action.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/code_action.rs)
  and `code_actions` and `code_action_fix_names` in
  [`engine.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/engine.rs),
  with their tests,
  [`tests/action.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/tests/action.rs),
  Gleam v1.19.2.
- [`compiler-core/src/analyse/name.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/analyse/name.rs).
"""

nbSave
