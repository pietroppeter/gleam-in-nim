## port-of: test-commands/src/tests.rs
## port-status: draft
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The Gleam contributors
#
# Upstream's command tests: `gleam export` (an escript that must run, the
# preludes, the package interface and information), `compile-package` with
# and without BEAM files, and `docs build` refusing a page outside the
# package. The packages and snapshots are upstream's, copied unchanged to
# tests/golden/test_commands/; the packages are copied to
# build/test_commands/ first, so the builds stay out of the tree.
#
# Not in tests/all.nim: the escripts and the BEAM files need Erlang (OTP 27 or
# later), so the Smoke workflow runs it. Without Erlang the tests that need it
# are skipped and say so; with `CI` set, a skip fails.

import std/[options, os, osproc, strutils, tables, unittest]
import gleam_in_nim/[build, error, io, javascript]
import gleam_in_nim/clap
import gleam_in_nim/cli/[compile_package, fs, lib]
import ../tools/[hexfetch, snapshots]

const golden = currentSourcePath().parentDir / "golden" / "test_commands"
let work = currentSourcePath().parentDir.parentDir / "build" / "test_commands"

removeDir(work)
createDir(work)
os.copyDir(golden / "packages", work / "packages")
# `copyDir` follows the link; upstream's fixture is the link itself.
removeFile(work / "packages" / "docs_invalid_symlink" / "invalid_symlink")
createSymlink("../secrets.txt", work / "packages" / "docs_invalid_symlink" / "invalid_symlink")
setCurrentDir(work)

proc erlangIsRecentEnough(): bool =
  ## Gleam 1.19's escripts use `maybe`, from OTP 27.
  if findExe("erl").len == 0: return false
  let (output, code) = execCmdEx("erl -noshell -eval " &
    "'io:format(\"~s\", [erlang:system_info(otp_release)]), halt().'")
  code == 0 and output.strip.parseInt >= 27

let erlangReady = erlangIsRecentEnough()

template withErlang(body: untyped) =
  if not erlangReady:
    checkpoint "skipped: no Erlang/OTP 27 or later"
    if existsEnv("CI"): fail()
    skip()
  else:
    body

proc package(name: string): string = getCurrentDir() / "packages" / name

proc snapshot(name: string): string =
  parseSnap(readFile(golden / ("test_commands__tests__" & name & ".snap"))).sections[0].text

proc runCommand(argv: seq[string], directory: string) =
  ## `Command::X.run(directory)`: the command line, read as `gleam` would.
  lib.run(gleamCommand().parse(argv), directory)

proc prettyError(body: proc ()): string =
  try:
    body()
  except CompileFailure as failure:
    return failure.error.prettyString
  except FileIoFailure as failure:
    return Error(kind: ekFileIo, vFileIo: failure.error).prettyString
  raiseAssert "expected an error"

proc escriptCompile(package: string): string =
  ## The path of the escript; raises the error of the export.
  let workingDirectory = "./packages/" & package
  let escriptPath = workingDirectory / package
  fs.deleteFile(escriptPath)
  fs.deleteFile(escriptPath.changeFileExt("cmd"))
  # Fetched ahead (tools/hexfetch.nim), as upstream's test does with `gleam deps download`.
  if fileExists(workingDirectory / "manifest.toml"):
    hexDependencies(workingDirectory)
  runCommand(@["export", "escript"], absolutePath(workingDirectory))
  escriptPath

proc assertEscriptCompile(name: string): string =
  result = escriptCompile(name)
  check fileExists(result)

proc tempPath(name: string): string = getTempDir() / ("gleam-in-nim-test-commands-" & name)

suite "test-commands":
  test "escript_success":
    withErlang:
      let escript = assertEscriptCompile("hello_joe")
      check execCmd("escript " & quoteShell(escript)) == 0
      check not fileExists(escript.changeFileExt("cmd"))

  test "escript_success_with_dependency":
    withErlang:
      let escript = assertEscriptCompile("with_dependency")
      check execCmd("escript " & quoteShell(escript)) == 0

  test "escript_without_main_function":
    withErlang:
      let error = prettyError(proc () = discard escriptCompile("without_main_function"))
      check error.strip(leading = false) == snapshot("escript_without_main_function")

  test "escript_with_wrong_arity_main_function":
    withErlang:
      let error = prettyError(proc () = discard escriptCompile("with_wrong_arity_main_function"))
      check error.strip(leading = false) == snapshot("escript_with_wrong_arity_main_function")

  test "javascript_prelude":
    let path = tempPath("prelude.mjs")
    runCommand(@["export", "javascript-prelude", "--out", path], package("hello_joe"))
    check readFile(path) == PRELUDE

  test "typescript_prelude":
    let path = tempPath("prelude.d.mts")
    runCommand(@["export", "typescript-prelude", "--out", path], package("hello_joe"))
    check readFile(path) == PRELUDE_TS_DEF

  test "package_information":
    let path = tempPath("information.json")
    runCommand(@["export", "package-information", "--out", path], package("hello_joe"))
    check readFile(path) == snapshot("package_information")

  test "package_interface":
    let path = tempPath("interface.json")
    runCommand(@["export", "package-interface", "--out", path], package("hello_joe"))
    check readFile(path) == snapshot("package_interface")

  proc compileTheFixture(output: string, skipBeam, noDev: bool) =
    let packageDirectory = package("compile_package")
    compile_package.command(compile_package.CompilePackage(
      target: tgErlang, packageDirectory: packageDirectory, outputDirectory: output,
      librariesDirectory: packageDirectory, skipBeamCompilation: skipBeam, noDev: noDev,
      otpAppNames: initTable[string, string]()))

  test "compile_package_no_beam":
    let output = tempPath("no-beam")
    removeDir(output)
    compileTheFixture(output, skipBeam = true, noDev = false)
    check fileExists(output / "_gleam_artefacts" / "compile_package.erl")
    check not fileExists(output / "_gleam_artefacts" / "compile_package.abstr")
    check not dirExists(output / "ebin")

  test "compile_package_beam":
    withErlang:
      let output = tempPath("beam")
      removeDir(output)
      compileTheFixture(output, skipBeam = false, noDev = false)
      let ebin = output / "ebin"
      check fileExists(ebin / "compile_package.beam")
      check fileExists(ebin / "compile_package_dev.beam")
      check fileExists(ebin / "compile_package_test.beam")
      check not fileExists(output / "_gleam_artefacts" / "compile_package.erl")
      let app = readFile(ebin / "compile_package.app")
      check "regular_dependency" in app
      check "dev_dependency" in app
      check app.strip(leading = false) == snapshot("compile_package_beam")

  test "compile_package_beam_no_dev":
    withErlang:
      let output = tempPath("beam-no-dev")
      removeDir(output)
      compileTheFixture(output, skipBeam = false, noDev = true)
      let ebin = output / "ebin"
      check fileExists(ebin / "compile_package.beam")
      check not fileExists(ebin / "compile_package_dev.beam")
      check not fileExists(ebin / "compile_package_test.beam")
      check not fileExists(output / "_gleam_artefacts" / "compile_package.erl")
      let app = readFile(ebin / "compile_package.app")
      check "regular_dependency" in app
      check "dev_dependency" notin app
      check app.strip(leading = false) == snapshot("compile_package_beam_no_dev")

  test "docs_build_with_invalid_symlink":
    let error = prettyError(proc () =
      runCommand(@["docs", "build"], package("docs_invalid_symlink")))
    check "This documentation page source path falls outside the package directory, so\n" &
      "it could not be read." in error
    check "All documentation pages files must be inside the package itself." in error
