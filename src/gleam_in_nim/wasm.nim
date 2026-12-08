## port-of: compiler-wasm/src/lib.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-wasm/src/lib.rs.

## The compiler in the browser: the functions the Gleam playground calls.
## Each project is a virtual file system and a list of warnings, kept by id.
##
## How this differs from the Rust:
##
## - Upstream builds this crate to WebAssembly with `wasm-bindgen`. The port
##   builds it with Nim's JavaScript backend; `wasm/js_api.nim` exports these
##   procs to JavaScript under upstream's names. The procs here are plain Nim,
##   so the upstream tests run on both backends.
## - `initialise_panic_hook` sets up `console_error_panic_hook` and
##   `tracing_wasm`, which have no counterpart: a Nim defect already reaches the
##   JavaScript console. It is in `js_api.nim`, doing nothing.
## - A `Result<_, String>` is an `(isOk, value, error)` object, `WasmResult`.

import std/[options, sets, strutils, tables]
import ./[build, config, error, io, rust_enum, uid, warning]
import ./build/[package_compiler, package_loader, telemetry]
import ./analyse
import ./format
import ./hexpm/version
import ./typ/module_interface
import ./wasm/wasm_filesystem

export options

type
  Project = ref object
    fs: WasmFileSystem
    warnings: VectorWarningEmitterIO

  WasmResult*[T] = object
    ## Upstream `Result<T, String>`.
    case isOk*: bool
    of true: value*: T
    of false: error*: string

var projects {.threadvar.}: Table[int, Project]

proc ok[T](value: T): WasmResult[T] = WasmResult[T](isOk: true, value: value)
proc ok(): WasmResult[Unit] = WasmResult[Unit](isOk: true)
proc err[T](message: string): WasmResult[T] = WasmResult[T](isOk: false, error: message)

proc getProject(projectId: int): Project =
  if projectId notin projects:
    projects[projectId] = Project(fs: newWasmFileSystem(),
      warnings: newVectorWarningEmitterIO())
  projects[projectId]

proc getFilesystem(projectId: int): WasmFileSystem = getProject(projectId).fs

proc getWarnings(projectId: int): VectorWarningEmitterIO = getProject(projectId).warnings

proc resetFilesystem*(projectId: int) =
  ## Reset the virtual file system to an empty state.
  getFilesystem(projectId).reset()

proc deleteProject*(projectId: int) =
  ## Delete project, freeing any memory associated with it.
  projects.del projectId

proc writeModule*(projectId: int, moduleName, code: string) =
  ## Write a Gleam module to the `/src` directory of the virtual file system.
  getFilesystem(projectId).write("/src/" & moduleName & ".gleam", code)

proc writeFile*(projectId: int, path, content: string) =
  ## Write a file to the virtual file system.
  getFilesystem(projectId).write(path, content)

proc writeFileBytes*(projectId: int, path: string, content: openArray[byte]) =
  ## Write a non-text file to the virtual file system.
  getFilesystem(projectId).writeBytes(path, content)

proc readFileBytes*(projectId: int, path: string): Option[seq[byte]] =
  ## Read a file from the virtual file system.
  try: some(getFilesystem(projectId).readBytes(path))
  except FileIoFailure: none(seq[byte])

proc doCompilePackage(project: Project, target: Target): Outcome[Compiled, Error] =
  let ids = newUniqueIdGenerator()
  let typeManifests = newTable[string, ModuleInterface]()
  let definedModules = newTable[string, DefinedModuleOrigin]()
  let warningEmitter = newWarningEmitter(project.warnings)
  var config = defaultPackageConfig()
  config.name = "library"
  config.version = Version.new(1, 0, 0)
  config.target = target

  let codegen =
    case target
    of tgErlang:
      # The wasm compiler is used for the Gleam playground, so we want
      # to produce textual Erlang files that can be displayed, rather
      # than the binary format that is used to run the code.
      TargetCodegenConfiguration(kind: tcErlang,
        appFile: none(ErlangAppCodegenConfiguration), output: eoTextual)
    of tgJavaScript:
      TargetCodegenConfiguration(kind: tcJavaScript, emitTypescriptDefinitions: false,
        emitSourceMaps: false, preludeLocation: "./gleam_prelude.mjs")

  let lib = "/lib"
  let output = "/build"
  let package = "/"
  var compiler = newPackageCompiler(config, mdDev, package, output, lib, codegen, ids,
    project.fs)
  compiler.writeEntrypoint = false
  compiler.writeMetadata = false
  compiler.targetSupport = tsEnforced
  compiler.compile(warningEmitter, typeManifests, definedModules, newStaleTracker(),
    new HashSet[string], nullTelemetry())

proc compilePackage*(projectId: int, target: string): WasmResult[Unit] =
  ## Run the package compiler. If this succeeds you can use
  let target =
    case target.toLowerAscii
    of "erl", "erlang": tgErlang
    of "js", "javascript": tgJavaScript
    else:
      return err[Unit]("Unknown target `" & target & "`, expected `erlang` or `javascript`")

  # `into_result`: a partial failure is an error too.
  let outcome = doCompilePackage(getProject(projectId), target)
  case outcome.kind
  of ocOk: ok()
  of ocPartialFailure: err[Unit](outcome.errors.prettyString)
  of ocTotalFailure: err[Unit](outcome.vTotalFailure.prettyString)

proc readCompiledJavascript*(projectId: int, moduleName: string): Option[string] =
  ## Get the compiled JavaScript output for a given module.
  ##
  ## You need to call `compile_package` before calling this function.
  try: some(getFilesystem(projectId).read("/build/" & moduleName & ".mjs"))
  except FileIoFailure: none(string)

proc readCompiledErlang*(projectId: int, moduleName: string): Option[string] =
  ## Get the compiled Erlang output for a given module.
  ##
  ## You need to call `compile_package` before calling this function.
  let path = "/build/_gleam_artefacts/" & moduleName.replace('/', '@') & ".erl"
  try: some(getFilesystem(projectId).read(path))
  except FileIoFailure: none(string)

proc resetWarnings*(projectId: int) =
  ## Clear any stored warnings. This is performed automatically when before compilation.
  getWarnings(projectId).reset()

proc popWarning*(projectId: int): Option[string] =
  ## Pop the latest warning from the compiler.
  let warning = getWarnings(projectId).pop()
  if warning.isSome: some(warning.get.toPrettyString) else: none(string)

proc formatSource*(source: string): WasmResult[string] =
  ## Format the given source code using the Gleam formatter.
  var output = ""
  let formatted = pretty(output, source)
  if not formatted.isOk:
    let e = Error(kind: ekParse,
      vParse: ErrorParse(path: "<stdin>", src: source, error: formatted.error))
    return err[string](e.prettyString)
  ok(output)
