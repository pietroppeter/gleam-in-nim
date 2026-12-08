## port-of: compiler-cli/src/build_lock.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-cli/src/build_lock.rs.

## One build at a time per build directory: before compiling, the build takes
## an exclusive lock on `build/gleam-<mode>-<target>.lock`, waiting (and
## saying so) when another `gleam` holds it.
##
## Upstream uses the crate fslock 0.2: `flock` on Unix, and the process id
## written into the file once it is locked. Only Unix is ported.
##
## Errors: upstream returns `Result`; here `CompileFailure` is raised.

import std/posix except Mode
from std/os import osLastError, osErrorMsg
import ../io
import ../build/package_loader/gleam_file
import ../[build, paths]
import ../error as crateerror
import ../error/file_io
import ../build/telemetry
import ./fs

proc flock(fd: cint, operation: cint): cint {.importc, header: "<sys/file.h>".}
var
  LOCK_EX {.importc, header: "<sys/file.h>".}: cint
  LOCK_NB {.importc, header: "<sys/file.h>".}: cint
  LOCK_UN {.importc, header: "<sys/file.h>".}: cint

type
  BuildLock* = object
    directory: string
    filename: string

  Guard* = ref object
    ## Holds the lock until `release`, upstream's drop of the `Guard`.
    fd: cint

proc newTarget*(_: typedesc[BuildLock], paths: ProjectPaths, mode: Mode,
                target: Target): BuildLock =
  let directory = paths.buildDirectory
  withFileIo(mkdir(directory))
  let target = case target
    of tgErlang: "erlang"
    of tgJavaScript: "javascript"
  BuildLock(directory: directory, filename: "gleam-" & $mode & "-" & target & ".lock")

proc newPackages*(_: typedesc[BuildLock], paths: ProjectPaths): BuildLock =
  let directory = paths.buildPackagesDirectory
  withFileIo(mkdir(directory))
  BuildLock(directory: directory, filename: "gleam.lock")

func lockPath*(self: BuildLock): string = self.directory.joinPath(self.filename)

proc ioCause(): FileIoCause =
  let code = osLastError()
  other(osErrorMsg(code) & " (os error " & $int(code) & ")")

proc writePid(fd: cint) =
  ## fslock's `*_with_pid`: the file holds the process id of its locker.
  discard ftruncate(fd, 0)
  let pid = $getpid()
  discard lseek(fd, 0, SEEK_SET)
  discard write(fd, pid.cstring, pid.len)

proc lock*(self: BuildLock, telemetry: Telemetry): Guard =
  let lockPath = self.lockPath
  # locking_directory

  withFileIo(mkdir(self.directory))

  let fd = posix.open(lockPath.cstring, O_RDWR or O_CREAT or O_CLOEXEC, 0o644)
  if fd < 0:
    raise compileFailure(crateerror.Error(kind: ekFileIo, vFileIo: FileIoError(
      kind: fkFile, path: lockPath, action: action(fiaCreate), cause: ioCause())))

  proc lockError(): ref CompileFailure =
    compileFailure(crateerror.Error(kind: ekFileIo, vFileIo: FileIoError(
      kind: fkFile, action: action(fiaLock), path: lockPath, cause: ioCause())))

  if flock(fd, LOCK_EX or LOCK_NB) != 0:
    if errno != EWOULDBLOCK:
      raise lockError()
    telemetry.waitingForBuildDirectoryLock()
    if flock(fd, LOCK_EX) != 0:
      raise lockError()
  writePid(fd)

  Guard(fd: fd)

proc release*(self: Guard) =
  if self.fd >= 0:
    discard ftruncate(self.fd, 0)
    discard flock(self.fd, LOCK_UN)
    discard posix.close(self.fd)
    self.fd = -1

proc lockAllBuild*(paths: ProjectPaths, telemetry: Telemetry): seq[Guard] =
  for mode in Mode:
    for target in Target:
      result.add BuildLock.newTarget(paths, mode, target).lock(telemetry)
