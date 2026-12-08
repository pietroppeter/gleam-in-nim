## port-part-of: compiler-cli/src/build.rs
## (`main` and `main_with_warnings`; `download_dependencies` is in cli/dependencies.nim)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-cli/src/build.rs.

## `gleam build`, once the dependencies are on disk: read the root
## `gleam.toml`, take the lock of the build directory, and run the project
## compiler with the packages of the manifest.
##
## Errors: upstream returns `Result<Built>`; here `CompileFailure` is raised,
## as in `compile_package.nim`, and the command line prints it.

import std/[monotimes, options, os, tables, times]
import ../[build, config, error, io, manifest, paths, warning]
from ../toml import `$`
import ../build/[module, project_compiler, telemetry]
import ../error/file_io
import ../build/package_loader/gleam_file
import ./[build_lock, cli, compile_package, fs, config, dependencies]

export config.readRootConfig, dependencies.downloadDependencies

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
