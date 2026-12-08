## port-part-of: compiler-core/src/io.rs
## (`validate_safe_relative_path`, `Content`, `DirWalker`, the file system traits and
## `files_with_extension`, `is_native_file_extension`; not the readers, tar and HTTP)
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The Gleam contributors
#
# Ported to Nim from the Gleam compiler, v1.19.2:
#   compiler-core/src/io.rs
# https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/io.rs
#
# A `Utf8Path` is a string. Its `components()` on Unix are the parts between
# `/`, and `..` is the only part that is `ParentDir`.

## Input and output: the file system the build reads and writes, as traits
## that a real disk and an in-memory one (`io/memory.nim`) both implement.
##
## How this differs from the Rust:
##
## - The traits `FileSystemReader`, `FileSystemWriter`, `CommandExecutor` and
##   `BeamCompilerIO` are one `ref object of RootObj`, `FileSystem`, with a
##   `method` per trait function (porting guide: a trait used with several
##   types). A method that a file system does not implement raises.
## - A failing call raises `FileIoFailure`, carrying upstream's
##   `Error::FileIo` (porting guide: exceptions inside, values outside).
## - `SystemTime` is `std/times.Time`. A `Utf8Path` is a string; the few
##   `camino` functions the build uses are here (`parent`, `ancestors`,
##   `extension`, `fileStem`, `joinPath`, `startsWithPath`).
import std/[options, strutils, sets, times, deques]
import ./error/file_io
import ./reinterpret
export file_io

type
  FileIoFailure* = object of CatchableError
    ## Raised by the file systems: upstream's `Err(Error::FileIo { .. })`.
    error*: FileIoError

proc fileIoError*(kind: FileKind, action: FileIoAction, path: string,
    cause: FileIoCause): ref FileIoFailure =
  let error = FileIoError(kind: kind, action: action, path: path, cause: cause)
  (ref FileIoFailure)(msg: fileIoText(error), error: error)

# -- Paths, as camino has them --------------------------------------------------

func parent*(path: string): Option[string] =
  ## `Utf8Path::parent`: the path without its last component; none for the
  ## root and for the empty path; "" for a relative path of one component.
  var p = path
  while p.len > 1 and p.endsWith('/'): p.setLen(p.len - 1)
  if p.len == 0 or p == "/": return none(string)
  let slash = p.rfind('/')
  if slash < 0: some("")
  elif slash == 0: some("/")
  else:
    var q = p[0 ..< slash]
    while q.len > 1 and q.endsWith('/'): q.setLen(q.len - 1)
    some(q)

func ancestors*(path: string): seq[string] =
  ## `Utf8Path::ancestors`: the path, then each parent in turn.
  var current = some(path)
  while current.isSome:
    result.add current.get
    current = current.get.parent

func fileName*(path: string): Option[string] =
  let p = path.strip(leading = false, chars = {'/'})
  if p.len == 0 or p.endsWith(".."): return none(string)
  let slash = p.rfind('/')
  let name = p[slash + 1 .. ^1]
  if name == ".": none(string) else: some(name)

func extension*(path: string): Option[string] =
  ## `Utf8Path::extension`: after the last `.` of the file name, unless the
  ## name starts with it.
  let name = path.fileName
  if name.isNone: return none(string)
  let dot = name.get.rfind('.')
  if dot <= 0: none(string) else: some(name.get[dot + 1 .. ^1])

func fileStem*(path: string): Option[string] =
  let name = path.fileName
  if name.isNone: return none(string)
  let dot = name.get.rfind('.')
  if dot <= 0: name else: some(name.get[0 ..< dot])

func joinPath*(base, part: string): string =
  ## `Utf8Path::join`: an absolute part replaces the base.
  if part.startsWith('/') or base.len == 0: part
  elif base.endsWith('/'): base & part
  else: base & "/" & part

func withExtension*(path, extension: string): string =
  ## `Utf8Path::with_extension`.
  let name = path.fileName
  if name.isNone: return path
  let stem = path.fileStem.get
  let dir = path[0 ..< path.len - name.get.len]
  if extension.len == 0: dir & stem else: dir & stem & "." & extension

func components*(path: string): seq[string] =
  ## `Utf8Path::components`, as strings: the root first when there is one.
  if path.startsWith('/'): result.add "/"
  for part in path.split('/'):
    if part.len > 0 and part != ".": result.add part

func normalisePath*(path: string): string =
  ## The path by its components: camino compares and hashes paths so, so
  ## `/a/` and `/a` are the same path.
  let parts = path.components
  if parts.len == 0: return ""
  if parts[0] == "/":
    "/" & parts[1 .. ^1].join("/")
  else:
    parts.join("/")

func startsWithPath*(path, base: string): bool =
  ## `Utf8Path::starts_with`: compares whole components.
  let a = path.components
  let b = base.components
  if b.len > a.len: return false
  for i in 0 ..< b.len:
    if a[i] != b[i]: return false
  true

func stripPrefix*(path, base: string): Option[string] =
  ## `Utf8Path::strip_prefix`: the path relative to `base`, none when `base`
  ## is not a prefix of it (by whole components).
  if not path.startsWithPath(base): return none(string)
  let a = path.components
  some(a[base.components.len .. ^1].join("/"))

func validateSafeRelativePath*(path: string): Option[string] =
  ## The error, if `path` is not a relative path that stays inside the
  ## package. Upstream `Result<(), &'static str>`.
  # Absolute paths are not permitted.
  # On Windows paths starting with \\ are drive-relative, so absolute as
  # far as we are concerned.
  if path.startsWith('/'):
    return some("paths must be relative")
  for component in path.split('/'):
    if component == "..":
      return some("paths must not contain .. segments")
  none(string)

func makeRelative*(sourcePath, targetPath: string): string =
  ## Upstream `make_relative`, for the paths the build has: the target
  ## relative to the source when both are absolute.
  doAssert sourcePath.startsWith('/')
  if not targetPath.startsWith('/'): return targetPath
  let a = targetPath.components
  let b = sourcePath.components
  var common = 0
  while common < a.len and common < b.len and a[common] == b[common]: inc common
  var parts: seq[string]
  for _ in common ..< b.len: parts.add ".."
  for i in common ..< a.len: parts.add a[i]
  parts.join("/")

# -- Contents ---------------------------------------------------------------------

type
  ContentKind* = enum
    ckBinary
    ckText

  Content* = object
    case kind*: ContentKind
    of ckBinary: vBinary*: seq[byte]
    of ckText: vText*: string

func asBytes*(self: Content): seq[byte] =
  case self.kind
  of ckBinary: self.vBinary
  of ckText: asBytes(self.vText)

func text*(self: Content): Option[string] =
  case self.kind
  of ckBinary: none(string)
  of ckText: some(self.vText)

func `==`*(a, b: Content): bool =
  a.kind == b.kind and (case a.kind
    of ckBinary: a.vBinary == b.vBinary
    of ckText: a.vText == b.vText)

type
  OutputFile* = object
    content*: Content
    path*: string

  Stdio* = enum
    sdInherit
    sdNull

  Command* = object
    program*: string
    args*: seq[string]
    env*: seq[(string, string)]
    cwd*: Option[string]
    stdio*: Stdio

# -- The traits -------------------------------------------------------------------

type FileSystem* = ref object of RootObj
  ## Upstream's `FileSystemReader + FileSystemWriter + CommandExecutor +
  ## BeamCompilerIO`, as one object with methods.

proc unimplemented(name: string) {.noreturn.} =
  raiseAssert name & " is not implemented by this file system"

# FileSystemReader
method readDir*(self: FileSystem, path: string): seq[string] {.base.} = unimplemented("read_dir")
method read*(self: FileSystem, path: string): string {.base.} = unimplemented("read")
method readBytes*(self: FileSystem, path: string): seq[byte] {.base.} = unimplemented("read_bytes")
method reader*(self: FileSystem, path: string): seq[byte] {.base.} =
  ## Upstream gives a reader over the file; here its bytes (the tar reader
  ## of the Hex client reads from memory). Opening fails as upstream's.
  unimplemented("reader")
method isFile*(self: FileSystem, path: string): bool {.base.} = unimplemented("is_file")
method isSameFile*(self: FileSystem, left, right: string): bool {.base.} =
  unimplemented("is_same_file")
method isDirectory*(self: FileSystem, path: string): bool {.base.} = unimplemented("is_directory")
method modificationTime*(self: FileSystem, path: string): Time {.base.} =
  unimplemented("modification_time")
method canonicalise*(self: FileSystem, path: string): string {.base.} = unimplemented("canonicalise")

# FileSystemWriter
method mkdir*(self: FileSystem, path: string) {.base.} = unimplemented("mkdir")
method write*(self: FileSystem, path: string, content: string) {.base.} = unimplemented("write")
method writeBytes*(self: FileSystem, path: string, content: openArray[byte]) {.base.} =
  unimplemented("write_bytes")
method deleteDirectory*(self: FileSystem, path: string) {.base.} = unimplemented("delete_directory")
method copy*(self: FileSystem, src, dest: string) {.base.} = unimplemented("copy")
method copyDir*(self: FileSystem, src, dest: string) {.base.} = unimplemented("copy_dir")
method hardlink*(self: FileSystem, src, dest: string) {.base.} = unimplemented("hardlink")
method symlinkDir*(self: FileSystem, src, dest: string) {.base.} = unimplemented("symlink_dir")
method deleteFile*(self: FileSystem, path: string) {.base.} = unimplemented("delete_file")
method exists*(self: FileSystem, path: string): bool {.base.} = unimplemented("exists")

# CommandExecutor
method exec*(self: FileSystem, command: Command): int {.base.} = unimplemented("exec")

# BeamCompilerIO
method compileBeam*(self: FileSystem, outDir, lib: string, modules: HashSet[string],
    stdio: Stdio) {.base.} = unimplemented("compile_beam")

# -- Walking a directory --------------------------------------------------------------

type DirWalker* = object
  walkQueue: Deque[string]
  dirsWalked: HashSet[string]

func newDirWalker*(dir: string): DirWalker =
  DirWalker(walkQueue: [dir].toDeque)

proc nextFile*(self: var DirWalker, io: FileSystem): Option[string] =
  ## The next file under the directory, breadth first; none at the end.
  while self.walkQueue.len > 0:
    let nextPath = self.walkQueue.popFirst
    let realPath = io.canonicalise(nextPath)
    if io.isFile(realPath):
      return some(nextPath)
    if not io.isDirectory(realPath):
      continue
    if self.dirsWalked.containsOrIncl(realPath):
      continue
    for entry in io.readDir(nextPath):
      self.walkQueue.addLast entry
  none(string)

iterator intoFileIter*(walker: DirWalker, io: FileSystem): string =
  ## Upstream yields `Result`s and its callers drop the errors
  ## (`filter_map(Result::ok)`): here the errors are skipped.
  var walker = walker
  while true:
    var next: Option[string]
    try:
      next = walker.nextFile(io)
    except FileIoFailure:
      continue
    if next.isNone: break
    yield next.get

iterator filesWithExtension*(io: FileSystem, dir, extension: string): string =
  for path in newDirWalker(dir).intoFileIter(io):
    if path.extension == some(extension):
      yield path

func isNativeFileExtension*(extension: string): bool =
  extension in ["erl", "hrl", "ex", "js", "mjs", "cjs", "jsx", "ts", "mts", "cts", "tsx"]
