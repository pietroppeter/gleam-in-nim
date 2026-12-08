## port-of: compiler-cli/src/lsp.rs
## port-status: draft
## (with `DownloadDependencies` and `MakeLocker` of `ProjectIO` from compiler-cli/src/fs.rs)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2022 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-cli/src/lsp.rs.

## `gleam lsp`: the language server over standard input and output, on the
## file system of the computer.
##
## How this differs from the Rust: downloading dependencies waits for the step
## hex-client (compiler-cli/src/dependencies.rs). Until then the server reads
## `manifest.toml` as it is, and for a project without dependencies and
## without a manifest writes the empty manifest upstream writes; any other
## project fails with an error that says so (docs/divergences.md).

import std/[os, sets, tables, terminal, times]
import ../[build, config, error, io, lsp_server, manifest, paths]
import ../build/telemetry
import ../build/package_loader/gleam_file
import ../error/file_io
import ../language_server/[lib, server]
import ./[build_lock, fs]

type
  LspLocker* = ref object of Locker
    lock: BuildLock

  LspGuard = ref object of LockGuard
    guard: Guard

  LspProjectIO* = ref object of LanguageServerIO
    ## `ProjectIO` as the language server uses it.
    io*: ProjectIO

proc newLspLocker*(paths: ProjectPaths, target: Target): LspLocker =
  LspLocker(lock: BuildLock.newTarget(paths, mdLsp, target))

method lockForBuild*(self: LspLocker): LockGuard =
  LspGuard(guard: self.lock.lock(NullTelemetry()))

method release*(self: LspGuard) = self.guard.release()

proc newLspProjectIO*(): LspProjectIO = LspProjectIO(io: newProjectIO())

method readDir*(self: LspProjectIO, path: string): seq[string] = self.io.readDir(path)
method read*(self: LspProjectIO, path: string): string = self.io.read(path)
method readBytes*(self: LspProjectIO, path: string): seq[byte] = self.io.readBytes(path)
method isFile*(self: LspProjectIO, path: string): bool = self.io.isFile(path)
method isDirectory*(self: LspProjectIO, path: string): bool = self.io.isDirectory(path)
method modificationTime*(self: LspProjectIO, path: string): Time = self.io.modificationTime(path)
method canonicalise*(self: LspProjectIO, path: string): string = self.io.canonicalise(path)
method isSameFile*(self: LspProjectIO, left, right: string): bool = self.io.isSameFile(left, right)
method mkdir*(self: LspProjectIO, path: string) = self.io.mkdir(path)
method deleteDirectory*(self: LspProjectIO, path: string) = self.io.deleteDirectory(path)
method copy*(self: LspProjectIO, src, dest: string) = self.io.copy(src, dest)
method copyDir*(self: LspProjectIO, src, dest: string) = self.io.copyDir(src, dest)
method hardlink*(self: LspProjectIO, src, dest: string) = self.io.hardlink(src, dest)
method symlinkDir*(self: LspProjectIO, src, dest: string) = self.io.symlinkDir(src, dest)
method deleteFile*(self: LspProjectIO, path: string) = self.io.deleteFile(path)
method write*(self: LspProjectIO, path: string, content: string) = self.io.write(path, content)
method writeBytes*(self: LspProjectIO, path: string, content: openArray[byte]) =
  self.io.writeBytes(path, content)
method exists*(self: LspProjectIO, path: string): bool = self.io.exists(path)
method exec*(self: LspProjectIO, command: Command): int = self.io.exec(command)
method compileBeam*(self: LspProjectIO, outDir, lib: string, modules: HashSet[string],
                    stdio: Stdio) =
  self.io.compileBeam(outDir, lib, modules, stdio)

method makeLocker*(self: LspProjectIO, paths: ProjectPaths, target: Target): Locker =
  newLspLocker(paths, target)

const emptyManifest = """# Do not manually edit this file, it is managed by Gleam.
#
# This file locks the dependency versions used, to make your build
# deterministic and to prevent unexpected versions from being included
# in your application.
#
# You should check this file into your source control repository.

packages = [
]

[requirements]
"""

proc notDownloaded(path, why: string): ref CompileFailure =
  compileFailure(Error(kind: ekFileIo, vFileIo: FileIoError(kind: fkFile,
    action: action(fiaRead), path: path, cause: other(why))))

method downloadDependencies*(self: LspProjectIO, paths: ProjectPaths): Manifest =
  ## Stands in for `dependencies::resolve_and_download` (step hex-client):
  ## the manifest as it is, or the empty one of a project without
  ## dependencies.
  let manifestPath = paths.manifest
  if fileExists(manifestPath):
    let parsed = parseManifest(readFile(manifestPath))
    if not parsed.isOk:
      raise compileFailure(Error(kind: ekFileIo, vFileIo: FileIoError(kind: fkFile,
        action: action(fiaParse), path: manifestPath, cause: other($parsed.error))))
    return parsed.value
  let parsed = parsePackageConfig(withFileIo(self.io.read(paths.rootConfig)))
  if not parsed.isOk:
    raise compileFailure(Error(kind: ekFileIo, vFileIo: FileIoError(kind: fkFile,
      action: action(fiaParse), path: paths.rootConfig, cause: other($parsed.error))))
  if parsed.value.dependencies.len > 0 or parsed.value.devDependencies.len > 0:
    raise notDownloaded(manifestPath,
      "the port does not download dependencies yet: run gleam deps download first")
  withFileIo(self.io.write(manifestPath, emptyManifest))
  withFileIo(self.io.write(paths.buildPackagesDirectory / "packages.toml", "[packages]\n\n[git]\n"))
  Manifest()

proc main*() =
  ## Raises `CompileFailure`.
  if isatty(stdin):
    stderr.write """Hello human!

This command is intended to be run by language server clients such
as a text editor rather than being run directly in the console.

Many editors will automatically start the language server for you
when you open a Gleam project. If yours does not you may need to
look up how to configure your editor to use a language server.

If you are seeing this in the logs of your editor you can safely
ignore this message.

If you have run `gleam lsp` yourself in your terminal then exit
this program by pressing ctrl+c.
"""

  # Create the transport. Includes the stdio (stdin and stdout) versions but this could
  # also be implemented to use sockets or HTTP.
  let (connection, ioThreads) = Connection.stdio()

  # Run the server and wait for the two threads to end, typically by trigger
  # LSP Exit event.
  newLanguageServer(connection, newLspProjectIO()).run()

  # Shut down gracefully.
  ioThreads.join()
