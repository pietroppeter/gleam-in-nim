## port-of: language-server/src/compiler.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), language-server/src/compiler.rs.

## The project compiler as the language server runs it: again and again,
## reusing what it knows about the dependencies, and keeping the typed
## modules of the root package for the answers of the engine.
##
## How this differs from the Rust: upstream is generic over the IO; here it
## is any `FileSystem`. A `LockGuard` is released by `release` in a
## `finally`, where upstream drops it. `ModuleSourceInformation` lives in
## reference.nim, which needed it first.

import std/[options, tables]
import ../[analyse, build, config, error, io, manifest, paths, src_span, warning]
import ../build/[module, project_compiler, telemetry]
import ../typ/module_interface
import ./[lib, reference]

export reference.ModuleSourceInformation

type
  LspProjectCompiler* = ref object
    ## A wrapper around the project compiler which makes it possible to repeatedly
    ## recompile the top level package, reusing the information about the already
    ## compiled dependency packages.
    projectCompiler*: ProjectCompiler
    modules*: Table[string, ref BuildModule]
      ## Information on compiled modules, shared with the engine's view.
    sources*: Table[string, ModuleSourceInformation]
    warnings*: VectorWarningEmitterIO ## The storage for the warning emitter.
    locker*: Locker
      ## A lock to ensure that multiple instances of the LSP don't try and use
      ## build directory at the same time.

proc newLspProjectCompiler*(manifest: Manifest, config: PackageConfig, paths: ProjectPaths,
                            io: FileSystem, locker: Locker): LspProjectCompiler =
  ## Raises `CompileFailure`.
  let target = config.target
  let name = config.name
  let warnings = newVectorWarningEmitterIO()

  # The build caches do not contain all the information we need in the
  # LSP (e.g. the typed AST) so delete the caches for the top level
  # package before we run for the first time.
  block:
    let guard = locker.lockForBuild()
    try:
      let path = paths.buildDirectoryForPackage(mdLsp, target, name)
      io.deleteDirectory(path)
    finally:
      guard.release()

  let options = Options(
    warningsAsErrors: false,
    mode: mdLsp,
    target: none(Target),
    codegen: cgNone,
    compile: cpAll,
    rootTargetSupport: tsEnforced,
    noPrintProgress: false,
    erlangOutput: eoBinary)
  let projectCompiler = newProjectCompiler(config, options, manifest.packages,
                                           nullTelemetry(), warnings, paths, io)

  # To avoid the Erlang compiler printing to stdout (and thus
  # violating LSP which is currently using stdout) we silence it.
  projectCompiler.subprocessStdio = sdNull

  LspProjectCompiler(locker: locker, warnings: warnings, projectCompiler: projectCompiler)

proc takeWarnings*(self: LspProjectCompiler): seq[Warning] = self.warnings.take()

proc getSource*(self: LspProjectCompiler, module: string): Option[ModuleSourceInformation] =
  if module in self.sources: some(self.sources[module]) else: none(ModuleSourceInformation)

proc getModuleInterface*(self: LspProjectCompiler, name: string): Option[ModuleInterface] =
  let modules = self.projectCompiler.getImportableModules()
  if name in modules: some(modules[name]) else: none(ModuleInterface)

proc compileLocked(self: LspProjectCompiler): Outcome[seq[string], Error] =
  # Verify that the build directory was created using the same version of
  # Gleam as we are running. If it is not then we discard the build
  # directory as the cache files may be in a different format.
  try:
    self.projectCompiler.checkGleamVersionAndBuildConfiguration()
  except CompileFailure as e:
    return Outcome[seq[string], Error](kind: ocTotalFailure, vTotalFailure: e.error)

  self.projectCompiler.resetStateForNewCompileRun()

  let compiledDependencies =
    try: self.projectCompiler.compileDependencies()
    except CompileFailure as e:
      return Outcome[seq[string], Error](kind: ocTotalFailure, vTotalFailure: e.error)

  # Store the compiled dependency module information
  for module in compiledDependencies:
    let source = ModuleSourceInformation(path: module.inputPath,
                                         lineNumbers: initLineNumbers(module.code))
    self.sources[module.name] = source

  # Since cached modules are not recompiled we need to manually add them
  for name, module in self.projectCompiler.getImportableModules():
    # It we already have the source for an importable module it means
    # that we already have all the information we are adding here, so
    # we can skip past to to avoid doing extra work for no gain.
    if name in self.sources or name == "gleam":
      continue
    self.sources[name] = ModuleSourceInformation(path: module.srcPath,
                                                 lineNumbers: module.lineNumbers)

  # Warnings from dependencies are not fixable by the programmer so
  # we don't bother them with diagnostics for them.
  discard self.takeWarnings()

  # Compile the root package, that is, the one that the programmer is
  # working in.
  var modules: seq[BuildModule]
  var error = none(Error)
  var outcome = self.projectCompiler.compileRootPackage()
  case outcome.kind
  of ocOk: modules = move outcome.vOk.modules
  of ocPartialFailure:
    modules = move outcome.partial.modules
    error = some(outcome.errors)
  of ocTotalFailure: error = some(outcome.vTotalFailure)

  # Record the compiled dependency modules
  var compiledModules: seq[string]
  for m in compiledDependencies: compiledModules.add m.inputPath

  # Store the compiled module information
  for i in 0 ..< modules.len:
    template module: untyped = modules[i]
    let source = ModuleSourceInformation(path: module.inputPath,
                                         lineNumbers: initLineNumbers(module.code))
    # Record that this one has been compiled. This is returned by this
    # function and is used to determine what diagnostics to reset.
    compiledModules.add module.inputPath
    # Register information for the LS to use
    self.sources[module.name] = source
    let name = module.name
    let built = new BuildModule
    built[] = move modules[i]  # upstream moves it in
    self.modules[name] = built

  if error.isNone:
    Outcome[seq[string], Error](kind: ocOk, vOk: compiledModules)
  else:
    Outcome[seq[string], Error](kind: ocPartialFailure, partial: compiledModules,
                                errors: error.get)

proc compile*(self: LspProjectCompiler): Outcome[seq[string], Error] =
  ## Compiles the root package again (and any dependency that changed); the
  ## paths of the modules compiled.
  # Lock the build directory to ensure to ensure we are the only one compiling
  let guard =
    try: self.locker.lockForBuild()
    except CompileFailure as e:
      return Outcome[seq[string], Error](kind: ocTotalFailure, vTotalFailure: e.error)
  try:
    self.compileLocked()
  finally:
    guard.release()
