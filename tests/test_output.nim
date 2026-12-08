## port-of: test-output/src/tests/output.rs
## port-status: draft
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2025 The Gleam contributors
#
# Upstream's output tests: `gleam run` on small projects whose `main` prints
# with `echo` or crashes, comparing what the program writes to stderr with a
# snapshot. The projects and snapshots are upstream's, copied unchanged to
# tests/golden/test_output/. Each project is copied to build/test_output/
# first, so that the build and the manifest it writes stay out of the tree.
#
# Every case runs on the BEAM and on Node, where they are installed (`erl`
# needs OTP 27 or later); a runtime that is missing is skipped and said so.
# Not in tests/all.nim, since it needs the runtimes: the Smoke workflow runs
# it with OTP 28, Node, Deno and Bun, and there (when `CI` is set) a skipped
# run is a failure.

import std/[options, os, osproc, streams, strutils, unittest]
import gleam_in_nim/[build, error, io, paths]
import gleam_in_nim/cli/[fs, run]
import ../tools/[hexfetch, snapshots]

const golden = currentSourcePath().parentDir / "golden" / "test_output"
let work = currentSourcePath().parentDir.parentDir / "build" / "test_output"

proc runAndCaptureOutput(paths: ProjectPaths, mainModule: string,
                         target: Option[Target], runtime: Option[Runtime]): string =
  fs.deleteDirectory(paths.buildDirectory)
  # The port does not download dependencies yet (the step hex-client): a
  # project that has them gets them here, from the manifest that
  # `assertOutput` put in place, before `run.setup` reads it.
  if fileExists(paths.manifest):
    hexDependencies(paths.root)
  let command = run.setup(paths, @[], target, runtime, some(mainModule), whSrc, true)
  let process = startProcess(command.program, paths.root, command.args,
                             options = {poUsePath})
  process.inputStream.close()
  # Upstream sends stdout to /dev/null; these programs write nothing there.
  let output = process.errorStream.readAll()
  discard process.waitForExit()
  process.close()
  output

proc runAndProducePrettySnapshot(target: Option[Target], runtime: Option[Runtime],
                                 projectDirectory: string): string =
  let projectRoot = getProjectRoot(projectDirectory)
  let paths = newProjectPaths(projectRoot)
  # Since the echo output's contains a path we will replace the `\` with a `/`
  # so that the snapshot doesn't fail on Windows in CI.
  let output = runAndCaptureOutput(paths, "main", target, runtime).replace("src\\", "src/")
  let mainModuleContent = fs.read(paths.srcDirectory / "main.gleam")
  "--- main.gleam ----------------------\n" & mainModuleContent &
    "\n\n--- gleam run output ----------------\n" & output & "\n"

proc snapshotName(target: Option[Target], runtime: Option[Runtime], suffix: string): string =
  let prefix =
    if target.isSome:
      (case target.get
       of tgErlang: "erlang"
       of tgJavaScript: "javascript") & "-"
    else: ""
  prefix & suffix

proc trimmed(text: string): string =
  ## insta compares snapshots without trailing whitespace at the end.
  text.strip(leading = false)

proc available(program: string): bool = findExe(program).len > 0

proc erlangIsRecentEnough(): bool =
  ## Gleam 1.19's escript uses `maybe`, from OTP 27.
  if not available("erl"): return false
  let (output, code) = execCmdEx("erl -noshell -eval " &
    "'io:format(\"~s\", [erlang:system_info(otp_release)]), halt().'")
  code == 0 and output.strip.parseInt >= 27

let erlangReady = erlangIsRecentEnough()
let nodeReady = available("node")
let denoReady = available("deno")
let bunReady = available("bun")
var skipped: seq[string]

proc assertOutput(snapshotName: string, target: Option[Target], runtime: Option[Runtime],
                  projectName: string) =
  let ready = case target.get
    of tgErlang: erlangReady
    of tgJavaScript:
      case runtime.get
      of rtNodeJs: nodeReady
      of rtDeno: denoReady
      of rtBun: bunReady
  if not ready:
    skipped.add projectName & " on " &
      (if target.get == tgErlang: "erlang" else: $runtime.get)
    return
  let source = golden / "cases" / projectName
  let path = work / projectName
  removeDir(path)
  createDir(work)
  os.copyDir(source, path)
  # A project with dependencies: upstream's test resolves and downloads them
  # (from Hex, the newest that fit). The port does not download yet, so the
  # manifest the reference wrote for it, kept in manifests/, pins them and
  # tools/hexfetch.nim fetches them.
  let manifest = golden / "manifests" / projectName & ".toml"
  if fileExists(manifest):
    copyFile(manifest, path / "manifest.toml")
  let output = runAndProducePrettySnapshot(target, runtime, canonicalise(path))
  let snap = loadSnap(golden / "snapshots", "test_output__tests__output__" & snapshotName & ".snap")
  check snap.sections.len == 1
  let expected = snap.sections[0].text
  if output.trimmed != expected.trimmed:
    echo "ERROR ", projectName, " (", snapshotName, ")"
    echo "--- expected\n", expected, "\n--- got\n", output
  check output.trimmed == expected.trimmed

proc assertOutputAll(projectName: string) =
  ## `assert_output!(project_name)`: every target and runtime, one snapshot.
  let name = snapshotName(none(Target), none(Runtime), projectName)
  assertOutput(name, some(tgErlang), none(Runtime), projectName)
  assertOutput(name, some(tgJavaScript), some(rtBun), projectName)
  assertOutput(name, some(tgJavaScript), some(rtDeno), projectName)
  assertOutput(name, some(tgJavaScript), some(rtNodeJs), projectName)

proc assertOutput(target: Target, projectName: string) =
  ## `assert_output!(target, project_name)`.
  let name = snapshotName(some(target), none(Runtime), projectName)
  case target
  of tgJavaScript:
    assertOutput(name, some(target), some(rtBun), projectName)
    assertOutput(name, some(target), some(rtDeno), projectName)
    assertOutput(name, some(target), some(rtNodeJs), projectName)
  of tgErlang:
    assertOutput(name, some(target), none(Runtime), projectName)

suite "test-output (gleam run)":
  test "echo_bitarray":
    assertOutput(tgJavaScript, "echo_bitarray")
    assertOutput(tgErlang, "echo_bitarray")
  test "echo_bool": assertOutputAll("echo_bool")
  test "echo_charlist": assertOutputAll("echo_charlist")
  test "echo_custom_type":
    assertOutput(tgErlang, "echo_custom_type")
    assertOutput(tgJavaScript, "echo_custom_type")
  test "echo_dict": assertOutputAll("echo_dict")
  test "echo_float":
    assertOutput(tgErlang, "echo_float")
    assertOutput(tgJavaScript, "echo_float")
  test "echo_nan_infinity": assertOutput(tgJavaScript, "echo_nan_infinity")
  test "echo_function": assertOutputAll("echo_function")
  test "echo_importing_module_named_inspect": assertOutputAll("echo_importing_module_named_inspect")
  test "echo_int": assertOutputAll("echo_int")
  test "echo_list": assertOutputAll("echo_list")
  test "echo_nil": assertOutputAll("echo_nil")
  test "echo_string": assertOutputAll("echo_string")
  test "echo_tuple": assertOutputAll("echo_tuple")
  test "echo_non_record_atom_tag": assertOutput(tgErlang, "echo_non_record_atom_tag")
  test "echo_circular_reference": assertOutput(tgJavaScript, "echo_circular_reference")
  test "echo_singleton": assertOutputAll("echo_singleton")
  test "echo_with_message": assertOutputAll("echo_with_message")
  test "linked_process_exit": assertOutput(tgErlang, "linked_process_exit")
  test "stack_trace": assertOutput(tgErlang, "panic_stack_trace")

  test "invalid_module_names":
    for modName in ["", "/mod/name", "/mod/name/", "mod/name/", "/mod/", "mod/",
                    "common-invalid-character"]:
      check not isGleamModule(modName)

  test "valid_module_names":
    for modName in ["valid", "valid/name", "valid/mod/name"]:
      check isGleamModule(modName)

if skipped.len > 0:
  echo "skipped (runtime not installed): ", skipped.len, " runs: ", skipped.join(", ")
  if existsEnv("CI"):
    echo "ERROR runs were skipped on CI"
    quit 1
