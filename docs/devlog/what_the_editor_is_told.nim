## devlog: 8 Dec 2026 ZC | What the editor is told | Before a server loop can send diagnostics, it must know which ones are out of date. Two small pieces of the language server, ported with upstream's eleven tests: the book keeper of diagnostics and the file system that sees unsaved edits.
## kind: port
import std/tables
import nimib
import ../blocks
import gleam_in_nim/[diagnostic, src_span, warning]
from gleam_in_nim/typ/error as typerror import nil
import gleam_in_nim/io/memory
import gleam_in_nim/language_server/[feedback, files]

nbInit
nb.usePost()

nbText: """
## The short version

- An editor shows the errors and warnings of each file (*diagnostics*). The language
  server sends them after each compile, but Gleam compiles incrementally: a file that was
  not compiled again keeps the diagnostics it had. So something must remember which files
  have diagnostics, and clear them only when they are out of date. Upstream calls it the
  `FeedbackBookKeeper` (`feedback.rs`), and the port has it now, with its 11 tests.
- The compiler inside the language server reads the editor's **unsaved** text, not the
  file on disk: `FileSystemProxy` (`files.rs`) puts the open buffers in front of the real
  file system.
- Both are pieces of the step `lsp-server`. The rest of it waits for the project compiler,
  which the language server runs in its loop and another thread is porting now.

## Keeping diagnostics up to date

Three rules make the book keeper:

1. When a file compiles again, its old warnings go: the server sends an empty list for it,
   which clears what the editor shows.
2. A compile that succeeds clears every error, also in files it did not compile again,
   because their cached version was fine (a file fixed back to the state of the cache is
   not recompiled: Gleam issue 2093).
3. A new error clears the old errors first (issue 2122).

Here is rule 1 at work, with one warning in `src/a.gleam` and then a clean compile of it:
"""

nbCode:
  proc unusedWarning(path: string): warning.Warning =
    let boxed = new typerror.Warning
    boxed[] = typerror.Warning(kind: typerror.waNoFieldsRecordUpdate,
      vNoFieldsRecordUpdate: typerror.WarningNoFieldsRecordUpdate(location: initSrcSpan(1, 2)))
    warning.Warning(kind: wkType, vType: WarningType(path: path, src: "src", warning: boxed))

  var bookKeeper: FeedbackBookKeeper
  var sent = bookKeeper.response(compiled(@["src/a.gleam"]), @[unusedWarning("src/a.gleam")])
  for path, diagnostics in sent.diagnostics:
    echo path, ": ", diagnostics.len, " diagnostic, \"", diagnostics[0].title, "\""
  sent = bookKeeper.response(compiled(@["src/a.gleam", "src/b.gleam"]), @[])
  for path, diagnostics in sent.diagnostics:
    echo path, ": ", diagnostics.len, " diagnostics (cleared)"

nbText: """
`src/b.gleam` had nothing to clear, so nothing is sent for it.

One more kind of diagnostic is quieter. A module that imports a broken module is
*skipped*, not checked. Telling the programmer about every skipped module would bury the
one error that matters, so the book keeper shows "Imported module with errors" only on
the files open in the editor, and only while they are open. That needed
`skipped_files_diagnostics` from `error.rs`, ported in the same pull request.

## The editor's buffers first

"""

nbCode:
  let disk = newInMemoryFileSystem()
  disk.write("/project/src/app.gleam", "pub fn main() { 1 }")
  let proxy = newFileSystemProxy(disk)
  proxy.writeMemCache("/project/src/app.gleam", "pub fn main() { 2 }")
  echo "the compiler reads: ", proxy.read("/project/src/app.gleam")
  echo "the disk still has: ", disk.read("/project/src/app.gleam")
  proxy.deleteMemCache("/project/src/app.gleam")
  echo "after the buffer is closed: ", proxy.read("/project/src/app.gleam")

nbText: """
Writes go to the real file system (the build directory is real), and running a command
raises: upstream says "The language server is not permitted to create subprocesses", and
so does the port.

## What this changes for the port

- New: `language_server/feedback.nim` (all of `feedback.rs`, its tests in
  `tests/test_feedback.nim`, 11 of 11) and `language_server/files.nim` (all of
  `files.rs`). `error.nim` gains the `Gzip` error, which a test uses, and
  `skipped_files_diagnostics`.
- `Compilation`, upstream in `engine.rs`, lives in `feedback.nim` so that the engine can
  import it later.
- Next in `lsp-server`: `compiler.rs` (the project compiler in the loop) once the project
  compiler lands, then messages, the router and the server, and the one completion test
  that needs the last good compile.

## Sources

- [`language-server/src/feedback.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/feedback.rs)
  and [`files.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/files.rs),
  `skipped_files_diagnostics` in
  [`compiler-core/src/error.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/error.rs),
  Gleam v1.19.2.
- Gleam issues [2093](https://github.com/gleam-lang/gleam/issues/2093) and
  [2122](https://github.com/gleam-lang/gleam/issues/2122), named in the tests.
"""

nbSave
