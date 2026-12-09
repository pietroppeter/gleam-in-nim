## port-of: compiler-cli/src/shell.rs
## port-status: verified
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
#
# Ported to Nim from the Gleam compiler, v1.19.2:
#   compiler-cli/src/shell.rs
# https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-cli/src/shell.rs
#
# `gleam shell`: build the project for Erlang, then start `erl` with every
# package's `ebin` on the code path. Ctrl+C belongs to the Erlang shell, so
# the compiler ignores it while `erl` runs (`ctrlc::set_handler(|| {})`:
# `setControlCHook` with a hook that does nothing). `erl` shares the
# terminal: standard input, output and error are the compiler's.

import std/[options, osproc]
import ../[build, error, io, paths]
import ../analyse/inferred
import ../build/project_compiler
import ./[build as clibuild, cli, fs]

proc command*(paths: ProjectPaths) =
  # Build project
  discard clibuild.main(paths, Options(
    rootTargetSupport: tsEnforced,
    warningsAsErrors: false,
    codegen: cgAll,
    compile: cpAll,
    mode: mdDev,
    target: some(tgErlang),
    noPrintProgress: false,
    erlangOutput: eoBinary), downloadDependencies(paths, newReporter()))

  # Don't exit on ctrl+c as it is used by child Erlang shell
  setControlCHook(proc () {.noconv.} = discard)

  # Prepare the Erlang shell command: print character lists as lists, and
  # the locations of the .beam files.
  var args = @["-stdlib", "shell_strings", "false"]
  let packages = paths.buildDirectoryForTarget(mdDev, tgErlang)
  for entry in fs.readDir(packages):
    args.add "-pa"
    args.add io.joinPath(entry, "ebin")

  printRunning("Erlang shell")

  # Run the shell
  try:
    let process = startProcess("erl", args = args, options = {poUsePath, poParentStreams})
    discard process.waitForExit()
    process.close()
  except OSError as e:
    raise compileFailure(Error(kind: ekShellCommand, vShellCommand: ErrorShellCommand(
      program: "erl", reason: ShellCommandFailureReason(kind: scfrIoError,
        vIoError: stdIoErrorKindText(e.errorCode)))))
