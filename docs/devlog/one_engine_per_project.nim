## devlog: 8 Dec 2026 ZJ | One engine per project | An editor can have several Gleam projects open at once. The router finds the project each file belongs to and keeps one engine for each, made again when the project's configuration changes. Ported with its twelve tests.
## kind: port
import std/[options, times]
import nimib
import ../blocks
import gleam_in_nim/[io, paths]
import gleam_in_nim/io/memory
import gleam_in_nim/language_server/[engine, files, router]
import ../../tests/lsp_test_io

nbInit
nb.usePost()

nbText: """
## The short version

- A workspace in an editor can hold more than one Gleam project: an application and the
  library next to it, or the examples inside a library, each with its own `gleam.toml`.
  The language server keeps **one engine per project** (the engine of the post
  [The compiler in the loop](../the-compiler-in-the-loop/)), and the **router**
  (`router.rs`) picks the right one for each file.
- A project is found by walking up from the file to the nearest `gleam.toml`, but a module
  only counts if it sits under `src`, `test` or `dev`.
- An engine is thrown away and made again when the build directory disappears or
  `gleam.toml` really changed, because the dependencies may have changed with it.
- Upstream's 12 tests pass: 9 for finding the project, 3 for when an engine is made again.

## Which project is this file in?

The walk starts at the file and goes up one directory at a time, looking for a
`gleam.toml` next to the directory it came from:
"""

nbCode:
  let disk = newInMemoryFileSystem()
  disk.write("/app/gleam.toml", "")
  disk.write("/app/examples/wibble/gleam.toml", "")
  for path in ["/app/src/one.gleam", "/app/test/one/two/three.gleam",
               "/app/examples/wibble/src/one.gleam", "/app/other/one.gleam",
               "/app", "/elsewhere/src/one.gleam"]:
    echo path, "\n    ", findGleamProjectParent(disk, path)

nbText: """
The nested project wins for its own files: the walk stops at the first `gleam.toml`. A
module in `/app/other` belongs to no project, because Gleam only compiles `src`, `test`
and `dev`; before [Gleam issue 2121](https://github.com/gleam-lang/gleam/issues/2121)
the server would have handed it to `/app` and then found no such module. A directory (no
extension) is treated as if it were its own `src`, so `/app` is the project `/app`.

## When to start again

Making an engine downloads the dependencies, so the router keeps it as long as it can.
It makes a new one in two cases: the build directory is gone (someone ran
`rm -rf build`), or `gleam.toml` changed. For the second, the modification time comes
first, and only when it moved is the file read and its fingerprint compared, so saving the
file without changing it costs one read and no download:
"""

nbCode:
  let app = newProjectPaths("/app")
  let tio = newLanguageServerTestIO()
  let server = newRouter(tio.reporter, newFileSystemProxy(tio))
  tio.write(app.rootConfig, "name = \"wibble\"\nversion = \"1.0.0\"")
  proc compileAndCount(what: string) =
    tio.clearActions()
    discard server.projectForPath(app.root).get.engine.compilePlease()
    echo what, ": downloads dependencies? ", DownloadDependencies in tio.intoActions
  compileAndCount("first compile")
  compileAndCount("again")
  tio.write(app.rootConfig, "name = \"wibble\"\nversion = \"1.0.0\"")
  tio.io.trySetModificationTime(app.rootConfig, getTime())
  compileAndCount("saved, same content")
  tio.write(app.rootConfig, "name = \"wobble\"\nversion = \"1.0.0\"")
  tio.io.trySetModificationTime(app.rootConfig, getTime())
  compileAndCount("name changed")
  tio.deleteDirectory(app.buildDirectory)
  compileAndCount("build directory deleted")

nbText: """
The third line is not one of upstream's tests, but follows from the code: the fingerprint
of an unchanged file is the same, so the engine stays.

## What this changes for the port

- New: `language_server/router.nim` (all of `router.rs`) and `tests/test_lsp_router.nim`, with
  upstream's tests of `tests/router.rs` (3) and of `find_gleam_project_parent` (9), all
  passing.
- Next in `lsp-server`: the server itself (`server.rs`: the loop that reads messages, asks
  the router for the project, and sends answers and diagnostics back), and the request
  tests moved onto the real engine.

## Sources

- [`language-server/src/router.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/router.rs)
  and [`tests/router.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/language-server/src/tests/router.rs),
  Gleam v1.19.2.
- Gleam issue [2121](https://github.com/gleam-lang/gleam/issues/2121), named in the tests.
"""

nbSave
