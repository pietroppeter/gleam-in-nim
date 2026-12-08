## port-of: compiler-core/src/build/elixir_libraries.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-core/src/build/elixir_libraries.rs.

## Make Elixir's own libraries (eex, elixir, logger, mix) available to the
## build: ask the `elixir` executable where they are, keep the answer in a
## file of the build directory, and link each library there.
##
## Errors: upstream returns `Result`; here `CompileFailure` is raised, as in
## the package compiler.

import std/[options, strutils]
from std/os import extractFilename
import ../[io]
import ../error as crateerror
import ./package_loader/gleam_file

const
  ElixirExecutable = when defined(windows): "elixir.bat" else: "elixir"
  ElixirLibs = ["eex", "elixir", "logger", "mix"]

type ElixirLibraries = object
  io: FileSystem
  buildDir: string
  subprocessStdio: Stdio

func pathsCacheFilename(self: ElixirLibraries): string = "gleam_elixir_paths"

func pathsCachePath(self: ElixirLibraries): string =
  self.buildDir.joinPath(self.pathsCacheFilename)

proc cleanup(self: ElixirLibraries) =
  try:
    self.io.deleteFile(self.pathsCachePath)
  except FileIoFailure:
    raiseAssert "deleting paths cache in cleanup"

proc run(self: ElixirLibraries) =
  var updateLinks = false
  let cache = self.pathsCachePath
  if not self.io.isFile(cache):
    updateLinks = true
    let env = @[("TERM", "dumb")]
    var elixirAtoms: seq[string]
    for lib in ElixirLibs: elixirAtoms.add ":" & lib
    let args = @[
      "--eval",
      ":ok = File.write(~s(" & self.pathsCacheFilename & "), [" & elixirAtoms.join(", ") &
        "] |> Stream.map(fn(lib) -> lib |> :code.lib_dir |> Path.expand end) |> Enum.join(~s(\\n)))",
    ]
    # writing_elixir_paths_to_build
    let status = withFileIo(self.io.exec(Command(program: ElixirExecutable, args: args,
      env: env, cwd: some(self.buildDir), stdio: self.subprocessStdio)))
    if status != 0:
      raise compileFailure(crateerror.Error(kind: ekShellCommand,
        vShellCommand: ErrorShellCommand(program: "elixir",
          reason: ShellCommandFailureReason(kind: scfrUnknown))))

  let readPathfinder = withFileIo(self.io.read(cache))
  for libPath in readPathfinder.split('\n'):
    let source = libPath
    let name = source.extractFilename
    if name.len == 0 or name == "..":
      raiseAssert "Unexpanded path in " & self.pathsCacheFilename
    let dest = self.buildDir.joinPath(name)
    let ebin = dest.joinPath("ebin")
    if not updateLinks or self.io.isDirectory(ebin):
      continue
    if self.io.isDirectory(dest):
      withFileIo(self.io.deleteDirectory(dest))
    # linking_{name}_to_build
    withFileIo(self.io.symlinkDir(source, dest))

proc makeAvailable*(io: FileSystem, buildDir: string, subprocessStdio: Stdio) =
  ## Raises `CompileFailure`.
  let it = ElixirLibraries(io: io, buildDir: buildDir, subprocessStdio: subprocessStdio)
  try:
    it.run()
  except CompileFailure:
    it.cleanup()
    raise
