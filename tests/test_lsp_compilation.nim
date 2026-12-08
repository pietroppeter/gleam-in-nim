## port-of: language-server/src/tests/compilation.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# language-server/src/tests/compilation.rs.

import std/[tables, unittest]
import gleam_in_nim/rust_enum
import gleam_in_nim/language_server/engine
import ./lsp_test_io

const newActions = @[DependencyDownloadingStarted, DownloadDependencies,
                     DependencyDownloadingFinished, LockBuild, UnlockBuild]
const compileActions = @[CompilationStarted, LockBuild, UnlockBuild, CompilationFinished]

proc checkCompiled(response: Response[Unit], ok: bool, modules: seq[string]) =
  check response.isOk == ok
  check response.warnings.len == 0
  check response.compilation.kind == cpYes
  check response.compilation.vYes == modules

suite "lsp: compilation":
  test "compile please":
    let io = newLanguageServerTestIO()
    let engine = setupEngine(io)
    checkCompiled(engine.compilePlease(), true, @[])
    check io.intoActions == newActions & compileActions

  test "compile error in src":
    let io = newLanguageServerTestIO()
    let engine = setupEngine(io)
    discard io.srcModule("app/error", "pub type Error {")
    checkCompiled(engine.compilePlease(), false, @[])
    check io.intoActions == newActions & compileActions

  test "compile error in test":
    let io = newLanguageServerTestIO()
    let engine = setupEngine(io)
    discard io.testModule("app/error", "pub type Error {")
    checkCompiled(engine.compilePlease(), false, @[])
    check io.intoActions == newActions & compileActions

  test "compile error in dev":
    let io = newLanguageServerTestIO()
    let engine = setupEngine(io)
    discard io.devModule("app/error", "pub type Error {")
    checkCompiled(engine.compilePlease(), false, @[])
    check io.intoActions == newActions & compileActions

  test "compile recompile":
    let io = newLanguageServerTestIO()
    let engine = setupEngine(io)
    let path = io.srcModule("app", "pub fn main() { 0 }")
    # The first time it compiles.
    checkCompiled(engine.compilePlease(), true, @[path])
    # The source file has been updated, so the file is compiled again.
    discard io.srcModule("app", "pub fn main() { 1 }")
    checkCompiled(engine.compilePlease(), true, @[path])
    # This time it does not compile the module again, instead using the
    # cache from the previous run.
    checkCompiled(engine.compilePlease(), true, @[])
    check io.intoActions == newActions & compileActions & compileActions & compileActions

  test "dep compile recompile":
    let io = newLanguageServerTestIO()
    let engine = setupEngine(io)
    addPathDep(engine, "mydep")
    let path = io.pathDepModule("mydep", "moddy", "pub fn main() { 0 }")
    # The first time it compiles.
    checkCompiled(engine.compilePlease(), true, @[path])
    check engine.compiler.projectCompiler.packages.len > 0
    # The source file has been updated, so the file is compiled again.
    discard io.pathDepModule("mydep", "moddy", "pub fn main() { 1 }")
    checkCompiled(engine.compilePlease(), true, @[path])
    # This time it does not compile the module again, instead using the
    # cache from the previous run.
    checkCompiled(engine.compilePlease(), true, @[])
    check io.intoActions == newActions & compileActions & compileActions & compileActions
