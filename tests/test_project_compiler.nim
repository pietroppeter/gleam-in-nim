## port-of: test-project-compiler/src/lib.rs
## port-status: draft
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2024 The Gleam contributors
#
# The project compiler's tests (Gleam v1.19.2), translated: `prepare` of
# test-project-compiler/src/lib.rs, and the tests its build.rs generates, one
# per case of tests/data/project_compiler/cases/ and mode (dev, prod, lsp).
# The cases and support packages are upstream's, copied unchanged; the
# snapshots are in tests/golden/project_compiler/.
#
# As upstream, the in-memory file system holds the case's files under paths
# relative to the case, while the project root is the case's absolute path:
# the compiler finds no `src` there, so what the tests check is the build
# directory around the root package: the fingerprint, the preludes, the
# entry point and the `.app` file.
import std/[algorithm, os, strutils, unittest]
import ../src/gleam_in_nim/[build, error, paths, warning]
import ../src/gleam_in_nim/analyse/inferred
import ../src/gleam_in_nim/build/[module, project_compiler, telemetry]
import ../src/gleam_in_nim/io/memory
import ../src/gleam_in_nim/config
import ../tools/snapshots
import ./package_compiler_harness

const
  cases = currentSourcePath().parentDir / "data" / "project_compiler" / "cases"
  golden = currentSourcePath().parentDir / "golden" / "project_compiler"

proc prepare(path: string, mode: Mode): string =
  let root = expandFilename(path)
  let filesystem = toInMemoryFilesystem(root)
  let initialFiles = filesystem.files

  let toml = readFile(root / "gleam.toml")
  let parsed = parsePackageConfig(toml)
  doAssert parsed.isOk
  let config = parsed.value
  let warnings = newVectorWarningEmitterIO()

  let options = Options(
    mode: mode,
    compile: cpAll,
    codegen: cgAll,
    warningsAsErrors: false,
    rootTargetSupport: tsEnforced,
    noPrintProgress: true,
    erlangOutput: eoBinary)

  let compiler = newProjectCompiler(config, options, @[], nullTelemetry(), warnings,
                                    newProjectPaths(root), filesystem)

  let built = compiler.compile()
  doAssert built.isOk, built.error.prettyString

  for path in initialFiles:
    if filesystem.isFile(path):
      filesystem.deleteFile(path)
  asOverviewText(filesystem.intoContents, warnings.take)

proc snapshot(name: string): string =
  ## Insta compares without the trailing newlines.
  parseSnap(readFile(golden / "test_project_compiler__generated_tests__" & name & ".snap"))
    .section("").strip(leading = false)

proc caseNames(): seq[string] =
  for kind, path in walkDir(cases):
    if kind == pcDir: result.add path.extractFilename
  result.sort()

suite "project compiler":
  for name in caseNames():
    for mode in [mdDev, mdProd, mdLsp]:
      let testName = name & "_" & $mode
      test testName:
        check prepare(cases / name, mode).strip(leading = false) == snapshot(testName)
