## port-part-of: compiler-core/src/codegen.rs
## port-part-of: compiler-core/src/analyse/tests.rs
## port-part-of-note: the unit test of the `.app` file, and of module name validation
## port-status: conformant
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), the files above.

import std/[os, strutils, tables]
import gleam_in_nim/[analyse, codegen, config, io]
import gleam_in_nim/io/memory
import gleam_in_nim/build/module
import gleam_in_nim/typ/error as typerror
import ../tools/snapshots

# compiler-core/src/codegen.rs

block appFileIncludesCachedModules:
  # A warm rebuild recompiles nothing, so every module comes from the `ebin`
  # scan rather than being freshly compiled; they must still be listed in the .app
  # (https://github.com/gleam-lang/gleam/issues/5834).
  let fs = newInMemoryFileSystem()
  var config = defaultPackageConfig()
  config.name = "my_app"
  let codegenConfig = ErlangAppCodegenConfiguration(includeDevDeps: false,
                                                    packageNameOverrides: initTable[string, string]())
  # Module names here are already in Erlang atom form (`@`, not `/`), matching
  # what a real `ebin` scan of `.beam` filenames would yield.
  newErlangApp("/ebin", codegenConfig).render(fs, config, @["my_app@one", "my_app@two"])
  let app = fs.read("/ebin/my_app.app")
  let snap = loadSnap(currentSourcePath().parentDir / "golden" / "units",
    "compiler-core/src/snapshots/gleam_core__codegen__tests__app_file_includes_cached_modules.snap")
  doAssert app.strip == snap.section("").strip, app

# compiler-core/src/analyse/tests.rs

proc isOk(name: string): bool =
  try:
    validateModuleName(name)
    true
  except TypeFailure:
    false

block moduleNameValidation:
  doAssert isOk("dream")
  doAssert not isOk("gleam")
  doAssert isOk("gleam/ok")
  doAssert isOk("ok/gleam")
  doAssert not isOk("type")
  doAssert not isOk("pub")
  doAssert not isOk("ok/type")
  doAssert not isOk("ok/pub")

echo "codegen and analyse: 2 tests passed"
