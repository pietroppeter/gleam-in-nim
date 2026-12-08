## port-of: compiler-cli/src/beam_compiler.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-cli/src/beam_compiler.rs.

## Turn Erlang into BEAM bytecode. The build starts one `escript` running
## `templates/gleam@@compile.erl` and keeps it for the whole build; for each
## package it writes one line, an Erlang term `{Lib, Out, Modules}.`, and reads
## lines back until the escript answers `gleam-compile-result-ok` or
## `gleam-compile-result-error`. Anything else the escript prints (the Erlang
## compiler's warnings) is passed on to stdout.
##
## The process is spawned with `posix_spawnp`: stdin and stdout are pipes and
## stderr is inherited, as Rust's `std::process::Command` does it. Only POSIX
## systems are supported so far.
##
## Errors: upstream returns `Result`; here `CompileFailure` is raised.

import std/[options, os, posix, sets, strutils, tempfiles]
import ../[io, paths]
import ../error as crateerror
import ../build/package_loader/gleam_file

const EscriptSource = staticRead("../templates/gleam@@compile.erl")

type BeamCompilerInstance* = ref object
  pid: Pid
  stdin: File
  stdout: File
  source: string ## upstream `_source`, the temporary file of the escript
  exited: bool
  status: cint

proc shellCommandFailure(reason: ShellCommandFailureReason): ref CompileFailure =
  compileFailure(crateerror.Error(kind: ekShellCommand,
    vShellCommand: ErrorShellCommand(program: "escript", reason: reason)))

proc escapePath*(path: string): string =
  path.replace("\\", "\\\\").replace("\"", "\\\"")

proc tryWait(self: BeamCompilerInstance): tuple[exited: bool, status: cint] =
  ## `Child::try_wait`: whether the process has exited, and its status.
  if self.exited: return (true, self.status)
  var status: cint
  if waitpid(self.pid, status, WNOHANG) == self.pid:
    self.exited = true
    self.status = status
  (self.exited, self.status)

proc compile*(self: BeamCompilerInstance, output, lib: string, modules: HashSet[string],
              stdio: Stdio) =
  let exitStatus = self.tryWait()
  if exitStatus.exited:
    raiseAssert "BEAM compiler instance exited: " & $exitStatus.status

  var paths: seq[string]
  for module in modules:
    paths.add escapePath(io.joinPath(io.joinPath(output, ArtefactDirectoryName), module))
  let args = "{\"" & escapePath(lib) & "\", \"" & escapePath(io.joinPath(output, "ebin")) &
    "\", [\"" & paths.join("\", \"") & "\"]}"

  # call_beam_compiler
  try:
    self.stdin.write(args & ".\n")
    self.stdin.flushFile()
  except IOError:
    raise shellCommandFailure(ShellCommandFailureReason(kind: scfrIoError,
      vIoError: stdIoErrorKindText(errno)))

  var buf: string
  while self.stdout.readLine(buf) and not self.tryWait().exited:
    case buf.strip()
    of "gleam-compile-result-ok":
      return
    of "gleam-compile-result-error":
      raise shellCommandFailure(ShellCommandFailureReason(kind: scfrUnknown))
    else:
      case stdio
      of sdInherit:
        stdout.write buf & "\n"
      of sdNull: discard

  raise shellCommandFailure(ShellCommandFailureReason(kind: scfrUnknown))

func extractDistroId*(osRelease: string): string =
  ## compiler-cli/src/fs.rs `extract_distro_id`: the value of the first line
  ## that starts with `ID=`, up to a next `=`, without quotes.
  for line in osRelease.splitLines:
    if line.startsWith("ID="):
      let parts = line.split('=')
      return (if parts.len > 1: parts[1] else: "").replace("\"", "")
  ""

proc getOs*(): OS =
  ## compiler-cli/src/fs.rs `get_os`.
  let os = when defined(macosx): "macos" elif defined(windows): "windows"
           elif defined(linux): "linux" else: "other"
  var distro = "other"
  when defined(linux):
    if fileExists("/etc/os-release"):
      try:
        distro = extractDistroId(readFile("/etc/os-release"))
      except IOError:
        distro = "other"
  parseOs(os, distro)

proc newBeamCompilerInstance*(io: FileSystem): BeamCompilerInstance =
  var escriptPath: string
  try:
    let (file, path) = createTempFile("", "")
    file.close()
    escriptPath = path
  except OSError as e:
    raise compileFailure(crateerror.Error(kind: ekCouldNotCreateTempFile,
      vCouldNotCreateTempFile: e.msg))

  withFileIo(io.write(escriptPath, EscriptSource))

  # spawn_beam_compiler
  var toChild, fromChild: array[2, cint]
  if pipe(toChild) != 0 or pipe(fromChild) != 0:
    raise shellCommandFailure(ShellCommandFailureReason(kind: scfrIoError,
      vIoError: stdIoErrorKindText(errno)))
  var actions: Tposix_spawn_file_actions
  discard posix_spawn_file_actions_init(actions)
  discard posix_spawn_file_actions_adddup2(actions, toChild[0], 0)
  discard posix_spawn_file_actions_adddup2(actions, fromChild[1], 1)
  for fd in [toChild[0], toChild[1], fromChild[0], fromChild[1]]:
    discard posix_spawn_file_actions_addclose(actions, fd)
  var attr: Tposix_spawnattr
  discard posix_spawnattr_init(attr)
  let argv = allocCStringArray(["escript", escriptPath])
  var envList: seq[string]
  for key, value in envPairs(): envList.add key & "=" & value
  let envp = allocCStringArray(envList)
  var pid: Pid
  let r = posix_spawnp(pid, "escript", actions, attr, argv, envp)
  deallocCStringArray(argv)
  deallocCStringArray(envp)
  discard posix_spawn_file_actions_destroy(actions)
  discard posix_spawnattr_destroy(attr)
  discard close(toChild[0])
  discard close(fromChild[1])
  if r != 0:
    discard close(toChild[1])
    discard close(fromChild[0])
    if r == ENOENT:
      raise compileFailure(crateerror.Error(kind: ekShellProgramNotFound,
        vShellProgramNotFound: ErrorShellProgramNotFound(program: "escript", os: getOs())))
    raise shellCommandFailure(ShellCommandFailureReason(kind: scfrIoError,
      vIoError: stdIoErrorKindText(r)))

  var stdinFile, stdoutFile: File
  discard stdinFile.open(toChild[1], fmWrite)
  discard stdoutFile.open(fromChild[0], fmRead)
  BeamCompilerInstance(pid: pid, stdin: stdinFile, stdout: stdoutFile, source: escriptPath)

proc close*(self: BeamCompilerInstance) =
  ## upstream `Drop`: close stdin, so the escript ends, and wait for it.
  if self.stdin != nil:
    self.stdin.close()
    self.stdin = nil
  if not self.exited:
    var status: cint
    discard waitpid(self.pid, status, 0)
    self.exited = true
  if self.stdout != nil:
    self.stdout.close()
    self.stdout = nil
  discard tryRemoveFile(self.source)
