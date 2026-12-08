## port-part-of: compiler-cli/src/build.rs
## (`main`, `main_with_warnings`, and a stand-in for `download_dependencies` until the step hex-client)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-cli/src/build.rs.

## `gleam build`, once the dependencies are on disk: read the root
## `gleam.toml`, take the lock of the build directory, and run the project
## compiler with the packages of the manifest.
##
## Also here, from compiler-cli/src/config.rs: `root_config`.
##
## Errors: upstream returns `Result<Built>`; here `CompileFailure` is raised,
## as in `compile_package.nim`, and the command line prints it.

import std/[monotimes, options, os, tables, times]
import ../[build, config, error, io, manifest, paths, warning]
from ../toml import `$`
import ../build/[module, project_compiler, telemetry]
import ../error/file_io
import ../build/package_loader/gleam_file
import ./[build_lock, cli, compile_package, fs]

proc readRootConfig*(paths: ProjectPaths): PackageConfig =
  ## compiler-cli/src/config.rs `root_config` and `read` (renamed: `paths.rootConfig` is the path).
  let configPath = paths.rootConfig
  let toml = withFileIo(fs.read(configPath))
  let parsed = parsePackageConfig(toml)
  if not parsed.isOk:
    raise compileFailure(Error(kind: ekFileIo, vFileIo: FileIoError(kind: fkFile,
      action: action(fiaParse), path: configPath, cause: other($parsed.error))))
  parsed.value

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

proc downloadDependencies*(paths: ProjectPaths, telemetry: Telemetry): Manifest =
  ## A stand-in for `download_dependencies`, which resolves and downloads the
  ## dependencies (dependencies.rs, the step hex-client). This one takes them
  ## as they are: it reads `manifest.toml` and expects the packages in
  ## `build/packages`, where an earlier `gleam build` put them. A project with
  ## no dependencies and no manifest gets the empty manifest upstream writes.
  let manifestPath = paths.manifest
  if not fileExists(manifestPath):
    let config = readRootConfig(paths)
    if config.dependencies.len == 0 and config.devDependencies.len == 0:
      telemetry.resolvingPackageVersions()
      fs.write(manifestPath, emptyManifest)
      return Manifest()
    raise compileFailure(Error(kind: ekFileIo, vFileIo: FileIoError(kind: fkFile,
      action: action(fiaRead), path: manifestPath,
      cause: other("the port does not download dependencies yet: run gleam build first"))))
  let parsed = parseManifest(withFileIo(fs.read(manifestPath)))
  if not parsed.isOk:
    raise compileFailure(Error(kind: ekFileIo, vFileIo: FileIoError(kind: fkFile,
      action: action(fiaParse), path: manifestPath, cause: other($parsed.error))))
  parsed.value

proc mainWithWarnings*(paths: ProjectPaths, options: Options, manifest: Manifest,
                       warnings: WarningEmitterIO): Built =
  let performCodegen = options.codegen
  let rootConfig = readRootConfig(paths)
  let telemetry: Telemetry =
    if options.noPrintProgress: nullTelemetry() else: newReporter()
  let target = options.target.get(rootConfig.target)
  let io = newProjectIO()
  try:
    # Initialise the BEAM compiler instance eagerly, so we don't have to wait
    # for it to boot when we come to use it for the first time.
    if target.isErlang:
      io.initialiseBeamCompiler()
    let start = getMonoTime()
    let lock = BuildLock.newTarget(paths, options.mode, target)

    # Compiling packages
    let guard = lock.lock(telemetry)
    try:
      let compiler = newProjectCompiler(rootConfig, options, manifest.packages, telemetry,
                                        warnings, paths, io)
      let built = compiler.compile()
      if not built.isOk:
        raise compileFailure(built.error)
      result = built.value
    finally:
      guard.release()

    case performCodegen
    of cgAll, cgDepsOnly: telemetry.compiledPackage(getMonoTime() - start)
    of cgNone: telemetry.checkedPackage(getMonoTime() - start)
  finally:
    io.close()

proc main*(paths: ProjectPaths, options: Options, manifest: Manifest): Built =
  mainWithWarnings(paths, options, manifest, ConsoleWarningEmitter())
