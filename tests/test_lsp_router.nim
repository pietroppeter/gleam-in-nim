## port-of: language-server/src/tests/router.rs
## port-status: draft
## (and the tests of `find_gleam_project_parent`, `mod find_gleam_project_parent_tests`
## in language-server/src/router.rs)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2025 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# language-server/src/tests/router.rs and language-server/src/router.rs.

import std/[options, times, unittest]
import gleam_in_nim/[io, paths]
import gleam_in_nim/io/memory
import gleam_in_nim/language_server/[engine, files, router]
import ./lsp_test_io

proc compile(router: Router, paths: ProjectPaths): bool =
  ## Whether the compile succeeded.
  router.projectForPath(paths.root).get.engine.compilePlease().isOk

proc setUpMinimalRouter(paths: ProjectPaths): (LanguageServerTestIO, Router) =
  let io = newLanguageServerTestIO()
  let router = newRouter(io.reporter, newFileSystemProxy(io))
  io.write(paths.rootConfig, "name = \"wibble\"\n    version = \"1.0.0\"")
  (io, router)

suite "lsp: router":
  test "recompile after no changes does not redownload dependencies":
    let paths = newProjectPaths("/app")
    let (io, router) = setUpMinimalRouter(paths)
    check compile(router, paths) # Pre-condition: Initial compile should succeed
    check DownloadDependencies in io.intoActions
    io.clearActions()
    check compile(router, paths)
    check DownloadDependencies notin io.intoActions

  test "deleting build dir redownloads dependencies":
    let paths = newProjectPaths("/app")
    let (io, router) = setUpMinimalRouter(paths)
    discard compile(router, paths)
    io.clearActions()
    io.deleteDirectory(paths.buildDirectory)
    check compile(router, paths)
    check DownloadDependencies in io.intoActions

  test "changing config redownloads dependencies":
    let paths = newProjectPaths("/app")
    let (io, router) = setUpMinimalRouter(paths)
    discard compile(router, paths)
    io.clearActions()
    io.write(paths.rootConfig, "name = \"wobble\"\n    version = \"1.0.0\"")
    io.io.trySetModificationTime(paths.rootConfig, getTime())
    check compile(router, paths)
    check DownloadDependencies in io.intoActions

suite "lsp: find_gleam_project_parent":
  test "root":
    let io = newInMemoryFileSystem()
    check findGleamProjectParent(io, "/") == none(string)

  test "outside a project":
    let io = newInMemoryFileSystem()
    check findGleamProjectParent(io, "/app/src/one.gleam") == none(string)

  test "gleam toml itself":
    let io = newInMemoryFileSystem()
    io.write("/app/gleam.toml", "")
    check findGleamProjectParent(io, "/app/gleam.toml") == some("/app")

  test "directory with gleam toml":
    let io = newInMemoryFileSystem()
    io.write("/app/gleam.toml", "")
    check findGleamProjectParent(io, "/app") == some("/app")

  test "test module":
    let io = newInMemoryFileSystem()
    io.write("/app/gleam.toml", "")
    check findGleamProjectParent(io, "/app/test/one/two/three.gleam") == some("/app")

  test "src module":
    let io = newInMemoryFileSystem()
    io.write("/app/gleam.toml", "")
    check findGleamProjectParent(io, "/app/src/one/two/three.gleam") == some("/app")

  test "dev module":
    let io = newInMemoryFileSystem()
    io.write("/app/gleam.toml", "")
    check findGleamProjectParent(io, "/app/dev/one/two/three.gleam") == some("/app")

  # https://github.com/gleam-lang/gleam/issues/2121
  test "module in project but not src or test or dev":
    let io = newInMemoryFileSystem()
    io.write("/app/gleam.toml", "")
    check findGleamProjectParent(io, "/app/other/one/two/three.gleam") == none(string)

  test "nested projects":
    let io = newInMemoryFileSystem()
    io.write("/app/gleam.toml", "")
    io.write("/app/examples/wibble/gleam.toml", "")
    check findGleamProjectParent(io, "/app/src/one.gleam") == some("/app")
    check findGleamProjectParent(io, "/app/examples/wibble/src/one.gleam") ==
      some("/app/examples/wibble")
