## devlog: 8 Dec 2026 ZK | The tests meet the real compiler | Every recorded language server test used to compile its project with a stand-in. Now the engine compiles it with the project compiler, as upstream's tests do. On the first run fifteen tests disagreed, and they found a bug in the port.
## kind: port
import std/[options, strutils]
import nimib
import ../blocks
import ../../tools/lspcheck

nbInit
nb.usePost()

nbText: """
## The short version

- Since [Under the cursor](../under-the-cursor/), the language server's answers (hover,
  completion, rename, code actions and the rest) were checked on 1,720 tests recorded from
  upstream. Each test's project was compiled by a **stand-in**: a loop in
  `tools/lspcheck.nim` that type checked the modules one after the other, because the
  package compiler did not exist yet.
- It exists now ([gleam build, by the port](../building-a-project/)), and the engine has its
  compiler ([The compiler in the loop](../the-compiler-in-the-loop/)). So the stand-in is
  gone. Each test now builds its project the way upstream's tests do
  (`TestProject::build_engine`, ported in `tests/lsp_test_io.nim`), the engine compiles it,
  and the answer comes from what the engine holds.
- On the first run 15 tests differed, all of them *go to definition* into a dependency.
  The stand-in had been hiding a bug. One line fixed it, and all 1,720 pass again.
- The one completion test the recorder could not see now passes too: it compiles once,
  then asks for completions in a buffer that no longer compiles.

## What the stand-in hid

The stand-in put every module it compiled into one table: the project's own modules and
those of its dependencies. The real compiler keeps only the **root package's** modules with
their typed trees. For a dependency it keeps a *source*: where the file is and its line
numbers, which is all that *go to definition* needs to point at it.

The port's `definitionLocationToLspLocation` looked the target module up in the table of
modules. With the stand-in it always found it there. With the real compiler a module of
`dep` or of a Hex package was not in that table, so the answer was "nowhere". Upstream asks
`compiler.get_source(name)`, and now the port does the same:
"""

nbCode:
  var differing = 0
  var total = 0
  for c in readCases():
    if not c.isChecked: continue
    inc total
    if c.test.contains("goto_definition") or c.test.contains("goto_type_definition"):
      let (got, want, _) = run(c)
      if got != want: inc differing
  echo "go to definition tests that differ now: ", differing
  echo "recorded tests the port answers: ", total

nbText: """
The 15 were all the tests that jump into another package: an imported constant, a type in a
path dependency, a function of a Hex package, and the tests that jump to every type in a
tuple or a function type. Jumps inside the root package worked all along, because those
modules are in both tables.

## The test that needed the last good compile

Upstream's test `completions_for_an_unqualified_import_without_braces` (from
[Gleam issue 6167](https://github.com/gleam-lang/gleam/issues/6167)) does something the
other tests do not: it compiles `import dep`, then changes the buffer to `import dep.` and
asks what can come after the dot. The new buffer does not compile, so the engine must answer
from the typed tree of the last compile that worked, with the new text. The recorder only
saw a test's first project, so this one was ported by hand into `tests/test_lsp.nim`, with
upstream's snapshot. It passes: the four names of `dep`, each offered as `{name}`.

## What this changes for the port

- `tools/lspcheck.nim` no longer compiles anything itself. It builds each recorded project
  with `TestProject` (`tests/lsp_test_io.nim`, ported from upstream's `tests.rs`) and asks the
  engine. 1,720 of 1,720 recorded tests are identical to upstream, plus the completion test
  above.
- `LanguageServerEngine.project` gives the answers what they read, from the compiler: the
  root package's modules, the source of every module, the interfaces and the type errors of
  the last compile. `LspProject.sources` is now a field filled from the compiler instead of
  being computed from the modules.
- Left in `lsp-server`: the server itself (`server.rs`), the loop that reads messages and
  sends back answers and diagnostics.

## Sources

- [`language-server/src/engine.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/engine.rs)
  (`definition_location_to_lsp_location`) and
  [`language-server/src/tests.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/tests.rs)
  (`TestProject`), Gleam v1.19.2.
- [`tests/completion.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/tests/completion.rs),
  the test `completions_for_an_unqualified_import_without_braces`.
"""

nbSave
