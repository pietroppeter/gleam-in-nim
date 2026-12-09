## port-of: compiler-cli/src/compile_package.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-cli/src/compile_package.rs.

## `gleam compile-package`: compile one package whose dependencies are
## already compiled, the way other build tools (rebar3, mix) call Gleam. It
## reads the `.cache` files of the packages in `--lib`, then runs the package
## compiler on `--package`, writing to `--out`.
##
## Also here, from compiler-cli/src/config.rs: `read`, which reads
## `gleam.toml`. And the `ConsoleWarningEmitter` of fs.rs.

import std/[options, sets, tables]
import ../[build, config, error, io, metadata, paths, reinterpret, uid, warning]
import ../build/[module, package_compiler, package_loader]
import ../typ/module_interface
import ./fs

type
  CompilePackage* = object
    ## The options of the command (upstream a clap struct in lib.rs).
    target*: Target
    packageDirectory*: string
    outputDirectory*: string
    librariesDirectory*: string
    javascriptPrelude*: Option[string]
    skipBeamCompilation*: bool
    noDev*: bool
    otpAppNames*: Table[string, string]

  ConsoleWarningEmitter* = ref object of WarningEmitterIO

method emitWarning*(self: ConsoleWarningEmitter, warning: Warning) =
  ## Upstream prints with colours when stderr is a terminal; the port prints
  ## without.
  stderr.write warning.toPrettyString
  stderr.flushFile

proc fail(error: Error) {.noreturn.} = raise compileFailure(error)

proc readConfig*(configPath: string): PackageConfig =
  ## compiler-cli/src/config.rs `read`.
  let toml = withFileIo(fs.read(configPath))
  let parsed = parsePackageConfig(toml)
  if not parsed.isOk:
    fail Error(kind: ekFileIo, vFileIo: FileIoError(kind: fkFile, action: action(fiaParse),
      path: configPath, cause: other($parsed.error)))
  let incompatible = parsed.value.checkGleamCompatibility()
  if incompatible.isSome:
    let e = incompatible.get
    fail Error(kind: ekIncompatibleCompilerVersion,
      vIncompatibleCompilerVersion: ErrorIncompatibleCompilerVersion(
        package: e.package, requiredVersion: e.requiredVersion, gleamVersion: e.gleamVersion))
  parsed.value

proc loadLibraries(ids: UniqueIdGenerator, lib: string): TableRef[string, ModuleInterface] =
  result = newTable[string, ModuleInterface]()
  for library in withFileIo(fs.readDir(lib)):
    let path = library.joinPath(ArtefactDirectoryName)
    if not withFileIo(newProjectIO().isDirectory(path)):
      continue
    for module in withFileIo(moduleCachesPaths(path)):
      let bytes = withFileIo(fs.readBytes(module))
      var decoded = metadata.decode(bytes, ids)
      if decoded.isNone:
        fail Error(kind: ekFileIo, vFileIo: FileIoError(kind: fkFile, action: action(fiaParse),
          path: module, cause: FileIoCause(kind: ficCacheMetadataFormatIncorrect)))
      let name = decoded.get.name
      result[name] = moveOut(decoded.get)

proc command*(options: CompilePackage) =
  ## Raises `CompileFailure` on an error, which the caller prints.
  let ids = newUniqueIdGenerator()
  let typeManifests = loadLibraries(ids, options.librariesDirectory)
  let definedModules = newTable[string, DefinedModuleOrigin]()
  let warnings = newWarningEmitter(ConsoleWarningEmitter())
  let paths = newProjectPaths(options.packageDirectory)
  let config = readConfig(paths.rootConfig)

  let io = newProjectIO()
  # Initialise the BEAM compiler instance eagerly, so we don't have to wait
  # for it to boot when we come to use it for the first time.
  if options.target == tgErlang and not options.skipBeamCompilation:
    io.initialiseBeamCompiler()
  # Upstream stops the compiler when `io` is dropped.
  defer: io.close()
  let mode = if options.noDev: mdProd else: mdDev
  let appFile =
    if options.skipBeamCompilation: none(ErlangAppCodegenConfiguration)
    else: some(ErlangAppCodegenConfiguration(
      includeDevDeps: mode.includesDevDependencies, packageNameOverrides: options.otpAppNames))
  let target =
    case options.target
    of tgErlang:
      TargetCodegenConfiguration(kind: tcErlang, appFile: appFile,
        output: if options.skipBeamCompilation: eoTextual else: eoBinary)
    of tgJavaScript:
      if options.javascriptPrelude.isNone:
        # Upstream `Error::JavaScriptPreludeRequired`, not in the port's
        # `Error` yet.
        raiseAssert "unported: Error::JavaScriptPreludeRequired"
      TargetCodegenConfiguration(kind: tcJavaScript, emitTypescriptDefinitions: false,
        emitSourceMaps: false, preludeLocation: options.javascriptPrelude.get)

  var compiler = newPackageCompiler(config, mode, options.packageDirectory,
    options.outputDirectory, options.librariesDirectory, target, ids, io)
  compiler.writeEntrypoint = false
  compiler.writeMetadata = true
  let incomplete = new HashSet[string]
  let outcome = compiler.compile(warnings, typeManifests, definedModules, newStaleTracker(),
                                 incomplete, nullTelemetry())
  # `into_result`: a partial failure is an error too.
  case outcome.kind
  of ocOk: discard
  of ocPartialFailure: fail outcome.errors
  of ocTotalFailure: fail outcome.vTotalFailure
