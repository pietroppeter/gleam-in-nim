## devlog: 8 Dec 2026 ZH | The compiler in the loop | The language server keeps one project compiler alive and runs it again whenever you pause. Now that the port has a project compiler, the language server has it too, with upstream's six compilation tests.
## kind: port
import std/[sequtils, tables]
import nimib
import ../blocks
import gleam_in_nim/rust_enum
import gleam_in_nim/language_server/engine
import ../../tests/lsp_test_io

nbInit
nb.usePost()

nbText: """
## The short version

- A language server answers questions about code that is changing under it, so it
  compiles **again and again**: every time you pause typing, and before every question.
  Upstream wraps its project compiler for this in `LspProjectCompiler` (`compiler.rs`),
  which the port has now (`language_server/compiler.nim`), on top of the project
  compiler that landed today in the post [gleam build, by the port](../building-a-project/).
- The engine owns that compiler. `compile_please` runs it and answers with the error, the
  warnings, and **which modules were compiled**: the list the
  [book keeper of diagnostics](../what-the-editor-is-told/) needs to clear old ones.
- Upstream's six compilation tests pass. They check the answers and also the exact
  order of the side effects: downloading dependencies, locking and unlocking the build
  directory, and the progress reports around each compile.

## Compiling again, and not too much

Three things make the language server's compile different from `gleam build`:

1. It **keeps the typed modules**. The build caches on disk hold each module's interface
   but not its typed tree, and the engine needs the tree to answer hover or go to
   definition. So the first thing the language server does is delete the caches of the
   root package, which makes it compile every root module once and keep them in memory.
2. It **reuses everything else**. Dependencies come from their caches when nothing changed;
   for those modules the compiler only records where their source is and its line
   numbers, so that go to definition can still jump into them.
3. It **only reports what you can fix**. Warnings from dependencies are thrown away;
   only the root package's warnings reach the editor.

Here it is on a project in memory: one module, compiled, changed, then compiled twice.
"""

nbCode:
  let io = newLanguageServerTestIO()
  let server = setupEngine(io)
  let path = io.srcModule("app", "pub fn main() { 0 }")
  proc show(response: Response[Unit]) =
    echo "ok: ", response.isOk, ", warnings: ", response.warnings.len,
      ", compiled: ", response.compilation.vYes
  show server.compilePlease()
  discard io.srcModule("app", "pub fn main() { 1 }")
  show server.compilePlease()
  show server.compilePlease()
  echo server.compiler.modules.len, " typed module kept: ", toSeq(server.compiler.modules.keys)

nbText: """
The third compile finds nothing to do: the module did not change since the second, so
the cache answers and the list is empty. That empty list matters: it tells the book keeper
that no diagnostics are out of date.

## What happened, in order

The tests record every side effect in a list, so the order is checked too. One engine
and one compile:
"""

nbCode:
  let otherIo = newLanguageServerTestIO()
  let other = setupEngine(otherIo)
  discard other.compilePlease()
  for action in otherIo.intoActions: echo action

nbText: """
Making the engine downloads the dependencies (between two progress reports, so the
editor can show a spinner), then locks the build directory to delete the root package's
caches. Each compile takes the lock again, so that two editors open on the same project
do not compile into the same directory at once.

## How the port differs

- Upstream releases the lock when the guard object goes out of scope (Rust's `Drop`).
  Nim has destructors too, but a `try`/`finally` with an explicit `release` says the same
  thing where a reader can see it, and the tests check that every `LockBuild` has its
  `UnlockBuild`.
- Upstream's engine is generic over its IO, which must also make lockers and download
  dependencies. The port has one more object, `LanguageServerIO`, a file system with
  those two methods; the test IO in `tests/lsp_test_io.nim` is one.
"""

nbNote("""The request tests (hover, rename, code actions and the rest, 1,720 cases) still
build their projects with the stand-in compile of `tools/lspcheck.nim`. Moving them onto
this engine is the next part, together with the router and the server.""", nkNim,
  "Not yet")

nbText: """
## What this changes for the port

- New: `language_server/compiler.nim` (all of `compiler.rs`), `LanguageServerEngine` with
  `new`, `compile_please` and `respond` in `engine.nim`, the traits `Locker`, `MakeLocker` and
  `DownloadDependencies` in `lib.nim`.
- New: `tests/lsp_test_io.nim` (the test IO of `tests.rs`, `setup_engine`, `add_path_dep`) and
  `tests/test_lsp_compilation.nim`: upstream's 6 compilation tests, all passing.
- Next in `lsp-server`: the router (one engine per project in the workspace), the server
  loop, the request tests moved onto the real compiler, and the one completion test that
  needs the last good compile.

## Sources

- [`language-server/src/compiler.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/compiler.rs),
  [`engine.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/engine.rs),
  [`tests.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/tests.rs) and
  [`tests/compilation.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/tests/compilation.rs),
  Gleam v1.19.2.
"""

nbSave
