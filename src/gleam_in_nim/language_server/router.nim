## port-of: language-server/src/router.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), language-server/src/router.rs.

## The language server serves every Gleam project open in the editor: the
## router finds the project a file belongs to (the nearest `gleam.toml` above
## its `src`, `test` or `dev` directory) and keeps one engine per project,
## made again when the build directory goes or `gleam.toml` changes.
##
## How this differs from the Rust: an error is the raised `CompileFailure`
## where upstream returns `Err`.

import std/[options, tables, times]
import ../[build, config, error, io, paths]
import ../build/package_loader/gleam_file
import ../error/file_io
import ./[engine, feedback, files, progress]

type
  Project* = ref object
    engine*: LanguageServerEngine
    feedback*: FeedbackBookKeeper
    gleamTomlModificationTime*: Time
    gleamTomlFingerprint*: SourceFingerprint

  Router* = ref object
    io: FileSystemProxy
    engines: Table[string, Project]
    progressReporter: ProgressReporter

proc newRouter*(progressReporter: ProgressReporter, io: FileSystemProxy): Router =
  Router(io: io, progressReporter: progressReporter)

func endsWithComponent(path, name: string): bool =
  ## `Utf8Path::ends_with` for one component.
  path.fileName == some(name)

proc findGleamProjectParent*(io: FileSystem, path: string): Option[string] =
  ## The root of the project a path belongs to: the nearest directory above it
  ## with a `gleam.toml`, and for a module, one where the module is under
  ## `src`, `test` or `dev`.
  let isModule = path.extension == some("gleam")
  var directory = path

  let isDirectory = path.extension.isNone
  if isDirectory:
    directory = directory.joinPath("src")

  while true:
    let parent = directory.parent
    if parent.isNone: break
    let root = parent.get
    if not io.isFile(root.joinPath("gleam.toml")):
      directory = root
      continue

    if isModule and not (directory.endsWithComponent("test") or
        directory.endsWithComponent("src") or directory.endsWithComponent("dev")):
      directory = root
      continue

    return some(root)
  none(string)

proc projectPath*(self: Router, path: string): Option[string] =
  findGleamProjectParent(self.io, path)

proc gleamTomlChanged(paths: ProjectPaths, project: Project, io: FileSystemProxy): bool =
  let configPath = paths.rootConfig
  if withFileIo(io.modificationTime(configPath)) == project.gleamTomlModificationTime:
    return false # Not changed
  let toml = withFileIo(io.read(configPath))
  project.gleamTomlFingerprint != newSourceFingerprint(toml)

proc deleteEngineForPath*(self: Router, path: string) =
  let root = findGleamProjectParent(self.io, path)
  if root.isSome:
    self.engines.del root.get

proc newProject(path: string, io: FileSystemProxy, progressReporter: ProgressReporter): Project =
  let paths = newProjectPaths(path)
  let configPath = paths.rootConfig
  let modificationTime = withFileIo(io.modificationTime(configPath))
  let toml = withFileIo(io.read(configPath))
  let parsed = parsePackageConfig(toml)
  if not parsed.isOk:
    raise compileFailure(Error(kind: ekFileIo, vFileIo: FileIoError(kind: fkFile,
      action: action(fiaParse), path: configPath, cause: other($parsed.error))))
  let engine = newLanguageServerEngine(parsed.value, progressReporter, io, paths)
  Project(engine: engine, feedback: FeedbackBookKeeper(),
          gleamTomlModificationTime: modificationTime,
          gleamTomlFingerprint: newSourceFingerprint(toml))

proc projectForPath*(self: Router, path: string): Option[Project] =
  ## The project of a path (made the first time, or again when its build
  ## directory went or its `gleam.toml` changed), none outside a project.
  ## Raises `CompileFailure`.
  var path = path
  if path notin self.engines:
    let root = findGleamProjectParent(self.io, path)
    if root.isNone:
      return none(Project)
    path = root.get

  if path in self.engines:
    let paths = newProjectPaths(path)
    if not self.io.exists(paths.buildDirectory) or
        gleamTomlChanged(paths, self.engines[path], self.io):
      self.engines.del path

  if path notin self.engines:
    self.engines[path] = newProject(path, self.io, self.progressReporter)
  some(self.engines[path])
