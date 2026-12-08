## port-of: compiler-core/src/io/memory.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/io/memory.rs.

## A file system held in memory, for tests: what upstream's tests of the
## build (and the package compiler's test harness) read and write.
##
## How this differs from the Rust:
##
## - Upstream's `Rc<RefCell<HashMap<..>>>` is a `ref` object: a copy of the
##   reference shares the files, as a clone of the `Rc` does.
## - Paths are keys by their components (`normalisePath`), as camino hashes
##   and compares them: `/a/` and `/a` are one directory.
## - `read_dir` lists the entries sorted by path, where upstream's come in
##   the order of a hash map (decision 0012: one order where upstream has
##   none).
import std/[algorithm, options, sets, strutils, tables, times]
from std/unicode import validateUtf8
import ../[io, reinterpret, strings]

type
  InMemoryFileNodeKind* = enum
    nkFile
    nkDirectory

  SharedBytes* = ref object
    ## Upstream's `Rc<RefCell<Vec<u8>>>`: a hard link shares it. A ref object
    ## rather than a `ref seq`, which Nim's JavaScript backend cannot deref.
    bytes*: seq[byte]

  InMemoryFileNode* = object
    case kind*: InMemoryFileNodeKind
    of nkFile: vFile*: SharedBytes
    of nkDirectory: discard

  InMemoryFile* = object
    node*: InMemoryFileNode
    modificationTime*: Time

  InMemoryFileSystem* = ref object of FileSystem
    files: Table[string, InMemoryFile]

template key(path: string): string = normalisePath(path)

const fixedTime = 663112800
  ## We use a fixed time here so that the tests are deterministic.

proc defaultFile(): InMemoryFile =
  InMemoryFile(node: InMemoryFileNode(kind: nkFile, vFile: SharedBytes()),
    modificationTime: fromUnix(fixedTime))

proc directory*(): InMemoryFile =
  InMemoryFile(node: InMemoryFileNode(kind: nkDirectory), modificationTime: fromUnix(fixedTime))

func isDirectory*(self: InMemoryFile): bool = self.node.kind == nkDirectory

proc intoContent*(self: InMemoryFile): Option[Content] =
  if self.node.kind != nkFile: return none(Content)
  let contents = self.node.vFile.bytes
  # All null bytes are usually from when a binary file is empty, and aren't
  # particularly useful as text, so we treat them as binary.
  var allNull = true
  for b in contents:
    if b != 0: allNull = false
  if allNull:
    return some(Content(kind: ckBinary, vBinary: contents))
  let text = asString(contents)
  if validateUtf8(text) == -1: some(Content(kind: ckText, vText: text))
  else: some(Content(kind: ckBinary, vBinary: contents))

proc newInMemoryFileSystem*(): InMemoryFileSystem =
  result = InMemoryFileSystem()
  # Ensure root directory always exists.
  result.files["/"] = directory()

proc reset*(self: InMemoryFileSystem) = self.files.clear

proc intoContents*(self: InMemoryFileSystem): Table[string, Content] =
  for path, file in self.files:
    let content = file.intoContent
    if content.isSome: result[path] = content.get

proc files*(self: InMemoryFileSystem): seq[string] =
  for path, file in self.files:
    if not file.isDirectory: result.add path

proc setModificationTime*(self: InMemoryFileSystem, path: string, time: Time) =
  self.files[key(path)].modificationTime = time

proc trySetModificationTime*(self: InMemoryFileSystem, path: string, time: Time) =
  if key(path) notin self.files:
    raise fileIoError(fkFile, action(fiaOpen), path, other("file not found"))
  self.files[key(path)].modificationTime = time

# -- FileSystemWriter ------------------------------------------------------------------

method deleteDirectory*(self: InMemoryFileSystem, path: string) =
  if key(path) in self.files and not self.files[key(path)].isDirectory:
    raise fileIoError(fkDirectory, action(fiaDelete), path, other("directory not found"))
  let root = "/"
  if path != root:
    # Ensure the root path always exists. Deleting other files is fine.
    self.files.del key(path)
  # Remove any files in the directory
  var doomed: seq[string]
  for file in self.files.keys:
    if file != root and file.startsWithPath(key(path)): doomed.add file
  for file in doomed: self.files.del file

method mkdir*(self: InMemoryFileSystem, path: string) =
  # Traverse ancestors from parent to root. Create each missing ancestor.
  for ancestor in path.ancestors:
    if ancestor == "":
      # Ignore the final ancestor of a relative path.
      continue
    # Ensure we don't overwrite an existing file. We can ignore existing
    # directories though.
    if key(ancestor) in self.files and not self.files[key(ancestor)].isDirectory:
      raise fileIoError(fkDirectory, action(fiaCreate), ancestor, other("directory not found"))
    self.files[key(ancestor)] = directory()

method writeBytes*(self: InMemoryFileSystem, path: string, content: openArray[byte]) =
  # Ensure directories exist
  let parent = path.parent
  if parent.isSome:
    self.mkdir(parent.get)
  var file = defaultFile()
  file.node.vFile.bytes = @content
  self.files[key(path)] = file

method write*(self: InMemoryFileSystem, path: string, content: string) =
  self.writeBytes(path, content.toOpenArrayByte(0, content.high))

method readBytes*(self: InMemoryFileSystem, path: string): seq[byte]

method reader*(self: InMemoryFileSystem, path: string): seq[byte] =
  raiseAssert "Memory reader unimplemented"

method copy*(self: InMemoryFileSystem, src, dest: string) =
  self.writeBytes(dest, self.readBytes(src))

method copyDir*(self: InMemoryFileSystem, src, dest: string) =
  raiseAssert "unimplemented"

method hardlink*(self: InMemoryFileSystem, src, dest: string) =
  if key(src) notin self.files:
    raise fileIoError(fkFile, action(fiaReadMetadata), src, other("file not found"))
  self.files[key(dest)] = self.files[key(src)]

method symlinkDir*(self: InMemoryFileSystem, src, dest: string) =
  raiseAssert "unimplemented"

method deleteFile*(self: InMemoryFileSystem, path: string) =
  if key(path) in self.files and self.files[key(path)].isDirectory:
    raise fileIoError(fkFile, action(fiaDelete), path, other("directory not found"))
  self.files.del key(path)

method exists*(self: InMemoryFileSystem, path: string): bool =
  key(path) in self.files

# -- FileSystemReader ------------------------------------------------------------------

method canonicalise*(self: InMemoryFileSystem, path: string): string = path

method readBytes*(self: InMemoryFileSystem, path: string): seq[byte] =
  if key(path) notin self.files or self.files[key(path)].isDirectory:
    raise fileIoError(fkFile, action(fiaOpen), path, other("file not found"))
  self.files[key(path)].node.vFile.bytes

method read*(self: InMemoryFileSystem, path: string): string =
  let text = asString(self.readBytes(path))
  let bad = validateUtf8(text)
  if bad != -1:
    # Upstream prints Rust's `FromUtf8Error`.
    raise fileIoError(fkFile, action(fiaRead), path,
      other("invalid path, invalid utf-8 sequence of 1 bytes from index " & $bad))
  text

method isFile*(self: InMemoryFileSystem, path: string): bool =
  key(path) in self.files and not self.files[key(path)].isDirectory

method isDirectory*(self: InMemoryFileSystem, path: string): bool =
  key(path) in self.files and self.files[key(path)].isDirectory

method readDir*(self: InMemoryFileSystem, path: string): seq[string] =
  for filePath in self.files.keys:
    let parent = filePath.parent
    if parent.isSome and parent.get == key(path): result.add filePath
  result.sort

method modificationTime*(self: InMemoryFileSystem, path: string): Time =
  if key(path) notin self.files:
    raise fileIoError(fkFile, action(fiaReadMetadata), path, other("file not found"))
  self.files[key(path)].modificationTime

method isSameFile*(self: InMemoryFileSystem, left, right: string): bool =
  raiseAssert "is_same_file unimplemented"

# -- CommandExecutor and BeamCompilerIO ----------------------------------------------------

method exec*(self: InMemoryFileSystem, command: Command): int =
  0 # Always succeed.

method compileBeam*(self: InMemoryFileSystem, outDir, lib: string, modules: HashSet[string],
    stdio: Stdio) =
  ## Always succeed, pretending to have compiled every given module. We write
  ## out an (empty) `.beam` file per module, mirroring the real compiler, since
  ## callers may look for these in `ebin` afterwards.
  let ebin = outDir.joinPath("ebin")
  for path in modules:
    let name =
      if path.extension == some("ex"):
        # Real Elixir names the module after its `defmodule`, which we don't
        # parse, so we follow the path convention instead: `app/login/user.ex`
        # is `Elixir.App.Login.User`.
        var segments: seq[string]
        for component in path.withExtension("").split('/'):
          if component.len > 0: segments.add toUpperCamelCase(component)
        "Elixir." & segments.join(".")
      else:
        path.fileStem.get("")
    self.writeBytes(ebin.joinPath(name & ".beam"), [])
