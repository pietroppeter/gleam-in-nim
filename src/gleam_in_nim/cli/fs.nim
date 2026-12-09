## port-part-of: compiler-cli/src/fs.rs
## (`ProjectIO`, the real file system, with its BEAM compiler, the free functions it calls, the walks `gleam publish` uses and `create_tar_archive`; not yet zip archives)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-cli/src/fs.rs.

## The file system of the command line: the disk. Upstream implements the
## traits of `io.rs` for `ProjectIO` by calling `std::fs`; here `ProjectIO` is
## a `FileSystem` whose methods call `std/os`.
##
## Errors: each failure becomes upstream's `Error::FileIo` with the same kind,
## action and path. The cause is the operating system's message as Rust's
## `io::Error` prints it, `<strerror> (os error <errno>)`.
##
## A command that cannot be started is upstream's `Error::ShellProgramNotFound`
## or `Error::ShellCommand`, raised as `CompileFailure`.
##
## Not ported yet: downloading dependencies.

import std/[algorithm, os, osproc, options, sets, streams, strtabs, strutils, times]
when defined(posix):
  from std/posix import ENOENT
import ../io
import ../error as crateerror
import ./beam_compiler
import ../build/package_loader/gleam_file
import ../[gz_encoder, tar_builder]
from ../tar import TarError

type ProjectIO* = ref object of FileSystem
  beamCompiler: ref Option[BeamCompilerInstance]
    ## Shared by every copy of the `ProjectIO`, as upstream's
    ## `Arc<Mutex<Option<BeamCompilerInstance>>>`.

proc newProjectIO*(): ProjectIO =
  ProjectIO(beamCompiler: (ref Option[BeamCompilerInstance])())

proc initialiseBeamCompiler*(self: ProjectIO) =
  ## Raises `CompileFailure`.
  if self.beamCompiler[].isNone:
    self.beamCompiler[] = some(newBeamCompilerInstance(self))

proc close*(self: ProjectIO) =
  ## Upstream drops the BEAM compiler with the last copy of the `ProjectIO`.
  if self.beamCompiler[].isSome:
    self.beamCompiler[].get.close()
    self.beamCompiler[] = none(BeamCompilerInstance)

proc osCause(error: ref OSError): FileIoCause =
  ## Rust's `Display` of an `io::Error` from the operating system.
  let code = int(error.errorCode)
  if code == 0: other(error.msg)
  else: other(osErrorMsg(OSErrorCode(code)) & " (os error " & $code & ")")

proc lastCause(): FileIoCause =
  let code = osLastError()
  other(osErrorMsg(code) & " (os error " & $int(code) & ")")

template fileIo(kind: FileKind, act: FileIoAction, at: string, body: untyped): untyped =
  try:
    body
  except OSError as e:
    raise fileIoError(kind, act, at, osCause(e))
  except IOError:
    raise fileIoError(kind, act, at, lastCause())

# -- The free functions -------------------------------------------------------------

proc deleteDirectory*(dir: string) =
  if dirExists(dir) or fileExists(dir):
    fileIo(fkDirectory, action(fiaDelete), dir):
      removeDir(dir, checkDir = true)

proc deleteFile*(file: string) =
  if fileExists(file) or symlinkExists(file):
    fileIo(fkFile, action(fiaDelete), file):
      if not tryRemoveFile(file): raiseOSError(osLastError())

proc writeBytes*(path: string, bytes: openArray[byte]) =
  let dirPath = path.parent
  if dirPath.isNone:
    raise fileIoError(fkDirectory, action(fiaFindParent), path, other("Could not find parent"))
  if dirPath.get.len > 0:
    fileIo(fkDirectory, action(fiaCreate), dirPath.get):
      createDir(dirPath.get)
  var f: File
  if not open(f, path, fmWrite):
    raise fileIoError(fkFile, action(fiaCreate), path, lastCause())
  defer: f.close()
  if bytes.len > 0 and f.writeBuffer(unsafeAddr bytes[0], bytes.len) != bytes.len:
    raise fileIoError(fkFile, action(fiaWriteTo), path, lastCause())

proc write*(path, text: string) =
  writeBytes(path, text.toOpenArrayByte(0, text.high))

proc mkdir*(path: string) =
  if dirExists(path) or fileExists(path): return
  fileIo(fkDirectory, action(fiaCreate), path):
    createDir(path)

proc readDir*(path: string): seq[string] =
  ## The entries of a directory, as paths under `path`, in the order the
  ## operating system gives them (upstream does not sort either).
  if not dirExists(path):
    raise fileIoError(fkDirectory, action(fiaRead), path,
      other(osErrorMsg(OSErrorCode(2)) & " (os error 2)"))
  fileIo(fkDirectory, action(fiaRead), path):
    for kind, entry in walkDir(path, relative = true):
      result.add io.joinPath(path, entry)

proc read*(path: string): string =
  fileIo(fkFile, action(fiaRead), path):
    result = readFile(path)
  # `read_to_string` refuses bytes that are not UTF-8; the port reads them.

proc readBytes*(path: string): seq[byte] =
  let text = read(path)
  result = newSeq[byte](text.len)
  if text.len > 0: copyMem(addr result[0], unsafeAddr text[0], text.len)

proc reader*(path: string): seq[byte] =
  ## Upstream opens the file (an `Open` error) and wraps it in a reader whose
  ## errors are `Read` ones; here the file is read whole.
  var file: File
  fileIo(fkFile, action(fiaOpen), path):
    if not open(file, path, fmRead): raiseOSError(osLastError())
  defer: file.close
  var text: string
  fileIo(fkFile, action(fiaRead), path):
    text = file.readAll
  result = newSeq[byte](text.len)
  if text.len > 0: copyMem(addr result[0], addr text[0], text.len)

proc canonicalise*(path: string): string =
  fileIo(fkFile, action(fiaCanonicalise), path):
    if not (fileExists(path) or dirExists(path)): raiseOSError(OSErrorCode(2))
    result = expandFilename(path)

proc copy*(path, to: string) =
  fileIo(fkFile, FileIoAction(kind: fiaCopy, vCopy: some(to)), path):
    copyFile(path, to)

proc copyDir*(path, to: string) =
  ## `fs_extra::dir::copy` with `content_only`: the contents of `path` into
  ## `to`.
  try:
    os.copyDir(path, to)
  except OSError as e:
    raise fileIoError(fkDirectory, FileIoAction(kind: fiaCopy, vCopy: some(to)), path,
                      other(e.msg))

proc symlinkDir*(src, dest: string) =
  let src = canonicalise(src)
  fileIo(fkFile, FileIoAction(kind: fiaLink, vLink: dest), src):
    createSymlink(src, dest)

proc hardlink*(src, dest: string) =
  fileIo(fkFile, FileIoAction(kind: fiaLink, vLink: dest), src):
    createHardlink(src, dest)

proc modificationTime*(path: string): Time =
  fileIo(fkFile, action(fiaReadMetadata), path):
    if not (fileExists(path) or dirExists(path)): raiseOSError(OSErrorCode(2))
    result = getLastModificationTime(path)

proc isSameFile*(left, right: string): bool =
  fileIo(fkFile, action(fiaReadMetadata), left):
    result = sameFile(left, right)

# -- ProjectIO ----------------------------------------------------------------------

method readDir*(self: ProjectIO, path: string): seq[string] = readDir(path)
method read*(self: ProjectIO, path: string): string = read(path)
method readBytes*(self: ProjectIO, path: string): seq[byte] = readBytes(path)
method reader*(self: ProjectIO, path: string): seq[byte] = reader(path)
method isFile*(self: ProjectIO, path: string): bool = fileExists(path)
method isDirectory*(self: ProjectIO, path: string): bool = dirExists(path)
method modificationTime*(self: ProjectIO, path: string): Time = modificationTime(path)
method canonicalise*(self: ProjectIO, path: string): string = canonicalise(path)
method isSameFile*(self: ProjectIO, left, right: string): bool = isSameFile(left, right)

method deleteDirectory*(self: ProjectIO, path: string) = deleteDirectory(path)
method copy*(self: ProjectIO, src, dest: string) = copy(src, dest)
method copyDir*(self: ProjectIO, src, dest: string) = copyDir(src, dest)
method mkdir*(self: ProjectIO, path: string) = mkdir(path)
method hardlink*(self: ProjectIO, src, dest: string) = hardlink(src, dest)
method symlinkDir*(self: ProjectIO, src, dest: string) = symlinkDir(src, dest)
method deleteFile*(self: ProjectIO, path: string) = deleteFile(path)
method write*(self: ProjectIO, path: string, content: string) = write(path, content)
method writeBytes*(self: ProjectIO, path: string, content: openArray[byte]) =
  writeBytes(path, content)
method exists*(self: ProjectIO, path: string): bool =
  fileExists(path) or dirExists(path)

method exec*(self: ProjectIO, command: Command): int =
  ## Raises `CompileFailure` when the program cannot be started.
  var env = newStringTable()
  for key, value in envPairs(): env[key] = value
  for (key, value) in command.env: env[key] = value
  let options =
    if command.stdio == sdInherit: {poParentStreams, poUsePath}
    else: {poUsePath}
  try:
    let process = startProcess(command.program, command.cwd.get("./"), command.args, env, options)
    defer: process.close()
    if command.stdio == sdNull:
      discard process.outputStream.readAll()
    result = process.waitForExit()
  except OSError as e:
    when defined(posix):
      if e.errorCode == ENOENT:
        raise compileFailure(crateerror.Error(kind: ekShellProgramNotFound,
          vShellProgramNotFound: ErrorShellProgramNotFound(program: command.program,
            os: getOs())))
    raise compileFailure(crateerror.Error(kind: ekShellCommand,
      vShellCommand: ErrorShellCommand(program: command.program,
        reason: ShellCommandFailureReason(kind: scfrIoError,
          vIoError: stdIoErrorKindText(e.errorCode)))))

method compileBeam*(self: ProjectIO, outDir, lib: string, modules: HashSet[string],
                    stdio: Stdio) =
  ## Raises `CompileFailure`.
  if self.beamCompiler[].isNone:
    self.beamCompiler[] = some(newBeamCompilerInstance(self))
  self.beamCompiler[].get.compile(outDir, lib, modules, stdio)

proc getProjectRoot*(originalPath: string): string =
  ## The nearest folder, from `originalPath` up, that holds a `gleam.toml`.
  ## Raises `CompileFailure` (`UnableToFindProjectRoot`) when there is none.
  var path = originalPath
  while true:
    if fileExists(path / "gleam.toml"): return path
    let parent = path.parentDir
    if parent.len == 0 or parent == path:
      raise compileFailure(crateerror.Error(kind: ekUnableToFindProjectRoot,
        vUnableToFindProjectRoot: originalPath))
    path = parent

proc moduleCachesPaths*(path: string): seq[string] =
  ## The `.cache` files of a directory.
  for entry in readDir(path):
    if entry.extension == some("cache"): result.add entry

proc isGleamBuildDir(path: string): bool =
  ## `is_gleam_build_dir`: a `build` directory beside a `gleam.toml`.
  dirExists(path) and path.lastPathPart == "build" and
    fileExists(os.joinPath(path.parentDir, "gleam.toml"))

proc walkFilesInFsOrder(dir: string, skipBuildDirs: bool): seq[string] =
  ## The files under `dir` as `ignore::WalkBuilder::new(dir).follow_links(true)
  ## .standard_filters(false)` walks them: depth first, each directory in the
  ## order the file system lists it (`readdir`), links followed, and with
  ## `skipBuildDirs` not into a project's `build` directory. The order is the
  ## file system's, as upstream's: an archive lists its files in it.
  proc walk(path: string, into: var seq[string]) =
    for kind, entry in walkDir(path, relative = true, checkDir = false):
      let full = if path.endsWith('/'): path & entry else: path & "/" & entry
      if dirExists(full):
        if not (skipBuildDirs and isGleamBuildDir(full)): walk(full, into)
      elif fileExists(full):
        into.add full
  if dirExists(dir): walk(dir, result)

proc gleamFilesInFsOrder*(dir: string): seq[string] =
  ## `gleam_files` in the order of the file system (see `gleamFiles`).
  for path in walkFilesInFsOrder(dir, skipBuildDirs = true):
    if isGleamPath(path, dir): result.add path

proc nativeFiles*(dir: string): seq[string] =
  ## `native_files`: every `.mjs`, `.erl` and other native file under `dir`,
  ## ignored or not, in the order of the file system.
  for path in walkFilesInFsOrder(dir, skipBuildDirs = true):
    let ext = path.splitFile.ext
    if ext.len > 1 and isNativeFileExtension(ext[1 .. ^1]): result.add path

proc privDirectoryFiles*(dir: string): seq[string] =
  ## `priv_directory_files`: every file under `dir`, ignored or not.
  walkFilesInFsOrder(dir, skipBuildDirs = false)

proc erlangFiles*(dir: string): seq[string] =
  ## `erlang_files`: every `.erl` and `.hrl` file under `dir`.
  for path in walkFilesInFsOrder(dir, skipBuildDirs = false):
    let ext = path.splitFile.ext
    if ext == ".erl" or ext == ".hrl": result.add path

proc createTarArchive*(outputs: seq[OutputFile]): seq[byte] =
  ## `create_tar_archive`: a gzipped tar of the files, each with mode 0600
  ## and its path as given (a path the header cannot hold is an error, there
  ## is no long name entry). Raises `CompileFailure`.
  var encoder = newGzEncoder()
  var builder = newBuilder(proc (data: openArray[byte]) = encoder.write(data))
  for file in outputs:
    var header = newGnuHeader()
    let content = file.content.asBytes
    try:
      header.setPath(file.path)
      header.setMode(0o600)
      header.setSize(uint64(content.len))
      header.setCksum()
      builder.append(header, content)
    except TarError as e:
      raise compileFailure(crateerror.Error(kind: ekAddTar,
        vAddTar: ErrorAddTar(path: file.path, err: e.msg)))
  builder.finish()
  encoder.finish()

proc getGitRepositoryRoot*(path: string): Option[string] =
  ## `get_git_repository_root`: the nearest folder, from `path` up, holding a
  ## `.git` directory.
  var path = path
  while true:
    if dirExists(path / ".git"): return some(path)
    let parent = path.parentDir
    if parent.len == 0 or parent == path: return none(string)
    path = parent

proc gleamFiles*(dir: string): seq[string] =
  ## `gleam_files`: every Gleam module under `dir`, ignored or not, following
  ## links, except those of a project's `build` directory and those whose path
  ## is not a module name. Upstream walks in the order of the file system;
  ## the port sorts each directory, so the order is the same on every
  ## machine (what is printed from it is sorted again).
  proc walk(path: string, into: var seq[string]) =
    var entries: seq[string]
    for kind, entry in walkDir(path, relative = true):
      # As `Utf8Path::join`: `.` joined with `src` is `./src`.
      entries.add(if path.endsWith('/'): path & entry else: path & "/" & entry)
    entries.sort()
    for entry in entries:
      if dirExists(entry):
        if not isGleamBuildDir(entry): walk(entry, into)
      elif fileExists(entry):
        into.add entry
  var all: seq[string]
  if dirExists(dir): walk(dir, all)
  for path in all:
    if isGleamPath(path, dir): result.add path

proc makeExecutable*(path: string) =
  ## `make_executable`: mode 0755.
  fileIo(fkFile, action(fiaUpdatePermissions), path):
    setFilePermissions(path, {fpUserRead, fpUserWrite, fpUserExec, fpGroupRead, fpGroupExec,
                              fpOthersRead, fpOthersExec})
