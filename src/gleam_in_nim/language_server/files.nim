## port-of: language-server/src/files.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), language-server/src/files.rs.

## The file system the language server compiles with: the real one, with the
## editor's unsaved buffers on top. A read looks in the buffers first; every
## write goes to the real file system. The language server never runs a
## command.
##
## How this differs from the Rust: upstream is generic over the inner `IO`;
## here the inner file system is any `FileSystem` (io.nim's one object with a
## method per trait function), and `FileSystemProxy` is one more.

import std/[sets, times]
import ../io
import ../io/memory

type FileSystemProxy* = ref object of FileSystem
  io: FileSystem
  editCache: InMemoryFileSystem ## The editor's unsaved buffers.

proc newFileSystemProxy*(io: FileSystem): FileSystemProxy =
  FileSystemProxy(io: io, editCache: newInMemoryFileSystem())

func inner*(self: FileSystemProxy): FileSystem = self.io

proc writeMemCache*(self: FileSystemProxy, path, content: string) =
  ## Upstream writes, then sets the time, then returns the write's result.
  var failure: ref FileIoFailure
  try: self.editCache.write(path, content)
  except FileIoFailure as e: failure = e
  self.editCache.trySetModificationTime(path, getTime())
  if failure != nil: raise failure

proc deleteMemCache*(self: FileSystemProxy, path: string) =
  if self.editCache.isDirectory(path): self.editCache.deleteDirectory(path)
  else: self.editCache.deleteFile(path)

# FileSystemWriter: the real file system.
method mkdir*(self: FileSystemProxy, path: string) = self.io.mkdir(path)
method write*(self: FileSystemProxy, path: string, content: string) = self.io.write(path, content)
method writeBytes*(self: FileSystemProxy, path: string, content: openArray[byte]) =
  self.io.writeBytes(path, content)
method deleteDirectory*(self: FileSystemProxy, path: string) = self.io.deleteDirectory(path)
method copy*(self: FileSystemProxy, src, dest: string) = self.io.copy(src, dest)
method copyDir*(self: FileSystemProxy, src, dest: string) = self.io.copyDir(src, dest)
method hardlink*(self: FileSystemProxy, src, dest: string) = self.io.hardlink(src, dest)
method symlinkDir*(self: FileSystemProxy, src, dest: string) = self.io.symlinkDir(src, dest)
method deleteFile*(self: FileSystemProxy, path: string) = self.io.deleteFile(path)
method exists*(self: FileSystemProxy, path: string): bool = self.io.exists(path)

# FileSystemReader: the buffers first.
method readDir*(self: FileSystemProxy, path: string): seq[string] = self.io.readDir(path)

method read*(self: FileSystemProxy, path: string): string =
  try: self.editCache.read(path)
  except FileIoFailure: self.io.read(path)

method readBytes*(self: FileSystemProxy, path: string): seq[byte] =
  try: self.editCache.readBytes(path)
  except FileIoFailure: self.io.readBytes(path)

method isFile*(self: FileSystemProxy, path: string): bool =
  self.editCache.isFile(path) or self.io.isFile(path)

method isDirectory*(self: FileSystemProxy, path: string): bool =
  self.editCache.isDirectory(path) or self.io.isDirectory(path)

method modificationTime*(self: FileSystemProxy, path: string): Time =
  try: self.editCache.modificationTime(path)
  except FileIoFailure: self.io.modificationTime(path)

method canonicalise*(self: FileSystemProxy, path: string): string = self.io.canonicalise(path)

method isSameFile*(self: FileSystemProxy, left, right: string): bool =
  raiseAssert "is_same_file unimplemented"

# CommandExecutor and BeamCompilerIO: never.
method exec*(self: FileSystemProxy, command: Command): int =
  raiseAssert "The language server is not permitted to create subprocesses"

method compileBeam*(self: FileSystemProxy, outDir, lib: string, modules: HashSet[string],
                    stdio: Stdio) =
  raiseAssert "The language server is not permitted to create subprocesses"
