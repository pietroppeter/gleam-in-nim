## port-of: compiler-wasm/src/wasm_filesystem.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-wasm/src/wasm_filesystem.rs.

## The file system of the compiler in the browser: the in-memory one, where
## running a command, compiling Erlang to BEAM, copying and linking all
## succeed and do nothing.
##
## Upstream logs each call with `tracing`; the port has no tracing, so those
## lines are left out.

import std/[sets, times]
import ../io
import ../io/memory

type WasmFileSystem* = ref object of FileSystem
  imfs: InMemoryFileSystem

proc newWasmFileSystem*(): WasmFileSystem =
  ## Upstream `WasmFileSystem::default()`.
  WasmFileSystem(imfs: newInMemoryFileSystem())

proc reset*(self: WasmFileSystem) = self.imfs.reset()

# CommandExecutor

method exec*(self: WasmFileSystem, command: Command): int = 0 # Always succeed.

# BeamCompilerIO

method compileBeam*(self: WasmFileSystem, outDir, lib: string, modules: HashSet[string],
    stdio: Stdio) = discard # Always succeed.

# FileSystemWriter

method deleteDirectory*(self: WasmFileSystem, path: string) = self.imfs.deleteDirectory(path)
method copy*(self: WasmFileSystem, src, dest: string) = discard
method copyDir*(self: WasmFileSystem, src, dest: string) = discard
method mkdir*(self: WasmFileSystem, path: string) = self.imfs.mkdir(path)
method hardlink*(self: WasmFileSystem, src, dest: string) = discard
method symlinkDir*(self: WasmFileSystem, src, dest: string) = discard
method deleteFile*(self: WasmFileSystem, path: string) = self.imfs.deleteFile(path)
method write*(self: WasmFileSystem, path: string, content: string) =
  self.imfs.write(path, content)
method writeBytes*(self: WasmFileSystem, path: string, content: openArray[byte]) =
  self.imfs.writeBytes(path, content)
method exists*(self: WasmFileSystem, path: string): bool = self.imfs.exists(path)

# FileSystemReader

method read*(self: WasmFileSystem, path: string): string = self.imfs.read(path)
method isFile*(self: WasmFileSystem, path: string): bool = self.imfs.isFile(path)
method isDirectory*(self: WasmFileSystem, path: string): bool = self.imfs.isDirectory(path)
method readDir*(self: WasmFileSystem, path: string): seq[string] = self.imfs.readDir(path)
method modificationTime*(self: WasmFileSystem, path: string): Time =
  self.imfs.modificationTime(path)
method readBytes*(self: WasmFileSystem, path: string): seq[byte] = self.imfs.readBytes(path)
method canonicalise*(self: WasmFileSystem, path: string): string = self.imfs.canonicalise(path)
method isSameFile*(self: WasmFileSystem, left, right: string): bool =
  raiseAssert "internal error: entered unreachable code: is_same_file unimplemented"
