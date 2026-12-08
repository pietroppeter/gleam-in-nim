## port-of: compiler-core/src/build/package_compiler.rs
## port-status: verified
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-core/src/build/package_compiler.rs.

## Compile one package: load its modules (new ones parsed, unchanged ones from
## their caches), type them in order, generate their code, and write their
## caches.
##
## Ported here:
## - `PackageCompiler`, `PackageModulesAnalyser`, `StdlibPackage`,
##   `CheckModuleConflicts`, the Erlang entry point module.
## - The types the loaders share (`Input`, `CachedModule`, `CacheMetadata`,
##   `Loaded`, `UncompiledModule`, `CachedWarnings`) are in
##   `package_compiler/inputs.nim`, a leaf module (decision 0014).
##
## Not yet: making Elixir available (`elixir_libraries.rs`); a package with
## Elixir files raises.
##
## Errors: upstream returns `Outcome`; inside, a `CompileFailure` is raised for
## `Err(error)` and caught at the edge (porting guide).

import std/[options, sets, strutils, tables, times]
import ../[analyse, ast, build, codegen, io, metadata, paths, src_span, typ, uid, warning]
import ../analyse/inferred
import ../error as crateerror
import ../typ/[error as typerror, module_interface, prelude, printer]
import ../javascript
import ./[module, native_file_copier, package_loader, telemetry]
import ../config
import ../version_ranges, ../hexpm/version
import ./package_compiler/inputs
import ./package_loader/gleam_file

export module, inputs, telemetry, config, StdlibPackage

type
  Compiled* = object
    modules*: seq[BuildModule]
      ## The modules which were just compiled
    cachedModuleNames*: seq[string]
      ## The names of all cached modules, which are not present in the `modules` field.

  CheckModuleConflicts* = enum
    cmcCheck
    cmcDoNotCheck

  PackageCompiler* = object
    io*: FileSystem
    output*: string ## upstream `out`
    lib*: string
    root*: string
    mode*: Mode
    target*: TargetCodegenConfiguration
    config*: PackageConfig
    ids*: UniqueIdGenerator
    writeMetadata*: bool
    performCodegen*: bool
    compileModules*: bool
      ## If set to false the compiler won't load and analyse any of the package's
      ## modules and always succeed compilation returning no compile modules.
      ##
      ## Code generation is still carried out so that a root package will have an
      ## entry point nonetheless.
    writeEntrypoint*: bool
    copyNativeFiles*: bool
    subprocessStdio*: Stdio
    targetSupport*: TargetSupport
    cachedWarnings*: CachedWarnings
    checkModuleConflicts*: CheckModuleConflicts

func shouldCheck*(self: CheckModuleConflicts): bool = self == cmcCheck

proc newPackageCompiler*(config: PackageConfig, mode: Mode, root, output, lib: string,
                         target: TargetCodegenConfiguration, ids: UniqueIdGenerator,
                         io: FileSystem): PackageCompiler =
  PackageCompiler(
    io: io,
    ids: ids,
    output: output,
    lib: lib,
    root: root,
    mode: mode,
    config: config,
    target: target,
    writeMetadata: true,
    performCodegen: true,
    compileModules: true,
    writeEntrypoint: false,
    copyNativeFiles: true,
    subprocessStdio: sdInherit,
    targetSupport: tsNotEnforced,
    cachedWarnings: cwIgnore,
    checkModuleConflicts: cmcDoNotCheck)

# -- The analyser ---------------------------------------------------------------

type PackageModulesAnalyser = object
  ## A structure we use to hold data about used to analyse the packages of a
  ## module.
  packageConfig: PackageConfig
  targetSupport: TargetSupport
  target: Target
  ids: UniqueIdGenerator
  warnings: WarningEmitter
  moduleInterfaces: TableRef[string, ModuleInterface]
  incompleteModules: ref HashSet[string]
  directDependencies: HashSet[string]
    ## The direct dependencies of this package, as needed by the
    ## `ModuleAnalyzerConstructor`.
  devDependencies: HashSet[string]
    ## The dev dependencies of this package, as needed by the
    ## `ModuleAnalyzerConstructor`.
  skippedModules: OrderedTable[string, SkippedModule]
    ## Keeps track of the modules whose analysis had to be skipped because
    ## other modules they depend on failed to compile.
  failedModules: Table[string, FailedModule]
    ## Keeps track of the modules whose compilation failed because of some
    ## error.
  analysedModules: seq[BuildModule]
    ## Keeps track of the modules that could be analysed successfully.

proc newPackageModulesAnalyser(compiler: PackageCompiler, warnings: WarningEmitter,
                               moduleInterfaces: TableRef[string, ModuleInterface],
                               incompleteModules: ref HashSet[string]): PackageModulesAnalyser =
  result = PackageModulesAnalyser(
    packageConfig: compiler.config,
    targetSupport: compiler.targetSupport,
    target: compiler.target.target,
    ids: compiler.ids,
    warnings: warnings,
    moduleInterfaces: moduleInterfaces,
    incompleteModules: incompleteModules)
  for name in compiler.config.dependenciesFor(compiler.mode).keys:
    result.directDependencies.incl name
  for name in compiler.config.devDependencies.keys:
    result.devDependencies.incl name

proc analysedPackage(config: PackageConfig): AnalysedPackage =
  ## The analyser's own stand-in keeps the globs as written and matches them itself.
  var globs = none(seq[string])
  if config.internalModules.isSome:
    var written: seq[string]
    for glob in config.internalModules.get: written.add glob.glob
    globs = some(written)
  var gleamVersion = none(Ranges[Version])
  if config.gleamVersion.isSome:
    # `GleamVersion::as_pubgrub`: what `track_feature_usage` checks features against
    gleamVersion = some(config.gleamVersion.get.range.toPubgrub)
  AnalysedPackage(name: config.name, gleamVersion: gleamVersion, internalModules: globs)

proc inferModule(self: PackageModulesAnalyser, path, code: string, origin: Origin,
                 moduleAst: UntypedModule): Outcome[TypedModule, seq[typerror.Error]] =
  ## Performs type inference for the given untyped module.
  let lineNumbers = initLineNumbers(code)
  let emitter = newTypeWarningEmitter(path, code, self.warnings)
  let sink: WarningSink = proc (warning: typerror.Warning) = emitter.emit(warning)
  ModuleAnalyzerConstructor(
    target: self.target,
    ids: self.ids,
    origin: origin,
    importableModules: self.moduleInterfaces[],
    warnings: sink,
    directDependencies: self.directDependencies,
    devDependencies: self.devDependencies,
    targetSupport: self.targetSupport,
    packageConfig: analysedPackage(self.packageConfig),
  ).inferModule(moduleAst, lineNumbers, path)

proc skipIfErroringDependencies(self: var PackageModulesAnalyser, path, name, code: string,
                                dependencies: seq[(string, SrcSpan)]): bool =
  ## Given an uncompiled module, this goes through the modules it depends on
  ## to see if any of them was skipped because of errors.
  ## If the module should be skipped because of this, it is marked as skipped
  ## and this will return `true`.
  var reasonToSkip: Option[(SrcSpan, SkipReason)]
  for (dependency, importLocation) in dependencies:
    if dependency in self.failedModules:
      # We import a failing module directly, this module must be
      # skipped too.
      reasonToSkip = some((importLocation,
        SkipReason(kind: srDependencyHasError, vDependencyHasError: dependency)))
      break
    elif dependency in self.skippedModules:
      # We import a module that's not directly failing, but had
      # to be skipped. This module must be skipped too!
      let skipped = self.skippedModules[dependency]
      reasonToSkip = some((importLocation, SkipReason(kind: srDependencyWasSkipped,
        vDependencyWasSkipped: SkipReasonDependencyWasSkipped(
          name: dependency, erroringModule: skipped.reason.erroringModule))))
      break
  if reasonToSkip.isNone: return false
  let (location, reason) = reasonToSkip.get
  self.skippedModules[name] = SkippedModule(
    path: path, name: name, code: code, location: location, reason: reason)
  true

proc registerModuleInterface(self: var PackageModulesAnalyser, module: BuildModule) =
  ## This adds the compiled module's interface to all the module interfaces
  ## so that its types can be imported into other modules.
  ##
  ## This also cheks the module is not empty and raises a warning if it is.
  # Emit the empty module warning if the module has no definitions at all.
  # Modules with only private definitions already emit their own warnings.
  let moduleInterface = module.ast.typeInfo
  if moduleInterface.values.len == 0 and moduleInterface.types.len == 0:
    self.warnings.emit warning.Warning(kind: wkEmptyModule, vEmptyModule: WarningEmptyModule(
      path: module.inputPath, name: module.name))
  self.moduleInterfaces[module.name] = moduleInterface

proc registerFailedModule(self: var PackageModulesAnalyser, path, name, code: string,
                          names: Names, errors: seq[typerror.Error]) =
  ## Registers the given module has failed with some errors.
  self.failedModules[name] = FailedModule(names: names, path: path, src: code, errors: errors)

proc intoOutcome(self: PackageModulesAnalyser): Outcome[seq[BuildModule], crateerror.Error] =
  ## After typing all the modules, turn this struct into an outcome, based
  ## on the error we've ran into during the analysis of the given modules.
  # There's three possible outcomes:
  # - all modules could be analysed, success
  # - no module could be analysed, total failure
  # - there's a mix of analysed and failed modules, partial failure

  # All modules could be analysed: there's no failure at all.
  if self.failedModules.len == 0:
    return Outcome[seq[BuildModule], crateerror.Error](kind: ocOk, vOk: self.analysedModules)

  var skipped: seq[SkippedModule]
  for module in self.skippedModules.values: skipped.add module
  let error = crateerror.Error(kind: ekType, vType: crateerror.ErrorType(
    skippedModules: skipped, failedModules: self.failedModules))

  # No module could be analysed.
  if self.analysedModules.len == 0:
    return Outcome[seq[BuildModule], crateerror.Error](kind: ocTotalFailure, vTotalFailure: error)

  # There's a mix of analysed and failed modules.
  Outcome[seq[BuildModule], crateerror.Error](kind: ocPartialFailure,
    partial: self.analysedModules, errors: error)

proc analyse(self: var PackageModulesAnalyser,
             uncompiledModules: seq[UncompiledModule]): Outcome[seq[BuildModule], crateerror.Error] =
  # Insert the prelude
  # DUPE: preludeinsertion
  # TODO: Currently we do this here and also in the tests. It would be better
  # to have one place where we create all this required state for use in each
  # place.
  self.moduleInterfaces[PRELUDE_MODULE_NAME] = buildPrelude(self.ids)

  for uncompiled in uncompiledModules:
    # We first need to check if the module can actually be compiled.
    # If we weren't able to compile one of the modules it depends on, then
    # we have to skip this one to avoid reporting false errors.
    if self.skipIfErroringDependencies(uncompiled.path, uncompiled.name, uncompiled.code,
                                       uncompiled.dependencies):
      continue

    let outcome = self.inferModule(uncompiled.path, uncompiled.code, uncompiled.origin,
                                   uncompiled.ast)
    case outcome.kind
    of ocOk:
      # In case of success we register the typed module and its
      # interface, making sure the module is no longer considered
      # incomplete.
      var module = BuildModule(
        name: uncompiled.name, code: uncompiled.code, inputPath: uncompiled.path,
        mtime: uncompiled.mtime, origin: uncompiled.origin,
        dependencies: uncompiled.dependencies, extra: uncompiled.extra, ast: outcome.vOk)
      module.attachDocAndModuleComments()
      self.incompleteModules[].excl module.name
      self.registerModuleInterface(module)
      self.analysedModules.add module

    of ocPartialFailure:
      # If there's some errors in the module we mark it as incomplete
      # (so it won't be reloaded from the cache) and register the
      # failure.
      # We still register the successfully type checked interface so
      # that it can be used by the language server, even in case of
      # errors.
      let names = outcome.partial.names
      var module = BuildModule(
        name: uncompiled.name, code: uncompiled.code, inputPath: uncompiled.path,
        mtime: uncompiled.mtime, origin: uncompiled.origin,
        dependencies: uncompiled.dependencies, extra: uncompiled.extra, ast: outcome.partial)
      module.attachDocAndModuleComments()
      self.incompleteModules[].incl module.name
      self.registerFailedModule(uncompiled.path, uncompiled.name, uncompiled.code,
                                names, outcome.errors)
      self.registerModuleInterface(module)
      self.analysedModules.add module

    of ocTotalFailure:
      # In case of a total failure the module interface could not be
      # built at all! We just record that analysis failed.
      self.registerFailedModule(uncompiled.path, uncompiled.name, uncompiled.code,
                                initNames(), outcome.vTotalFailure)

  self.intoOutcome()

# -- The compiler ---------------------------------------------------------------

proc stdlibPackage(self: PackageCompiler): StdlibPackage =
  if "gleam_stdlib" in self.config.dependencies or
      "gleam_stdlib" in self.config.devDependencies:
    spPresent
  else:
    spMissing

proc emitWarnings(self: PackageCompiler, warnings: WarningEmitter, module: ModuleInterface) =
  for cached in module.warnings:
    let src = withFileIo(self.io.read(module.srcPath))
    let boxed = new typerror.Warning
    boxed[] = cached
    warnings.emit warning.Warning(kind: wkType, vType: WarningType(
      path: module.srcPath, src: src, warning: boxed))

proc compileErlangToBeam(self: PackageCompiler, modules: HashSet[string]) =
  if modules.len == 0:
    return
  withFileIo(self.io.compileBeam(self.output, self.lib, modules, self.subprocessStdio))

proc copyProjectNativeFiles(self: PackageCompiler, destinationDir: string,
                            precompiledErlangFileNames: HashSet[string],
                            toCompileModules: var HashSet[string]) =
  # TODO: unit test
  let privSource = self.root.joinPath("priv")
  let privBuild = self.output.joinPath("priv")
  if withFileIo(self.io.isDirectory(privSource)) and not withFileIo(self.io.isDirectory(privBuild)):
    withFileIo(self.io.symlinkDir(privSource, privBuild))

  var copier = newNativeFileCopier(self.io, self.root, destinationDir,
    self.checkModuleConflicts.shouldCheck, precompiledErlangFileNames)
  let copied = copier.run()

  for path in copied.toCompile: toCompileModules.incl path

  # If there are any Elixir files then we need to locate Elixir
  # installed on this system for use in compilation.
  if copied.anyElixir:
    # Upstream `ElixirLibraries::make_available` (elixir_libraries.rs), not
    # ported yet: it asks the `elixir` executable where its libraries are.
    raiseAssert "unported: ElixirLibraries::make_available"

const erlangEntrypointTemplate = staticRead("../templates/gleam@@main.erl")

proc renderErlangEntrypointModule(self: PackageCompiler, output: string,
                                  modulesToCompile: var HashSet[string]) =
  let name = self.config.name & "@@main.erl"
  let path = output.joinPath(name)

  # If the entrypoint module has already been created then we don't need
  # to write and compile it again.
  if withFileIo(self.io.isFile(path)):
    return

  # askama drops the newline that ends the template file.
  var module = erlangEntrypointTemplate.replace("{{ application }}", self.config.name)
  if module.endsWith("\n"): module.setLen(module.len - 1)
  withFileIo(self.io.write(path, module))
  modulesToCompile.incl name

proc modulesInEbin(self: PackageCompiler): seq[string] =
  ## Every module (Gleam or native) that currently has a compiled `.beam`
  ## file in the `ebin` directory. We can't rely on
  ## `compile_erlang_to_beam`'s return value alone for this, as it only
  ## reports modules that were *just* compiled: a source file that is
  ## unchanged since the previous build is skipped by `NativeFileCopier`
  ## (or the cache, for Gleam modules) and so wouldn't be recompiled, even
  ## though its `.beam` file (and thus the need for it to appear in the
  ## `.app` file's `modules` list) is still there from that previous
  ## build.
  let entrypointName = self.config.name & "@@main"
  for path in filesWithExtension(self.io, self.output.joinPath("ebin"), "beam"):
    let stem = path.fileStem
    if stem.isSome and stem.get != entrypointName:
      result.add stem.get

proc performErlangCodegen(self: PackageCompiler, output: ErlangOutput,
                          modules: seq[BuildModule], cachedModuleNames: seq[string],
                          appFileConfig: Option[ErlangAppCodegenConfiguration]) =
  var written: HashSet[string]
  let buildDir = self.output.joinPath(ArtefactDirectoryName)
  let includeDir = self.output.joinPath("include")
  let io = self.io

  withFileIo(io.mkdir(buildDir))

  # We don't want to copy the precompiled Erlang files of deps over, so
  # we make sure the native file copier will ignore those.
  var precompiledErlangFileNames: HashSet[string]
  for module in modules: precompiledErlangFileNames.incl moduleErlangName(module.name) & ".erl"
  for name in cachedModuleNames: precompiledErlangFileNames.incl moduleErlangName(name) & ".erl"

  if self.copyNativeFiles:
    self.copyProjectNativeFiles(buildDir, precompiledErlangFileNames, written)

  if appFileConfig.isSome and self.writeEntrypoint:
    self.renderErlangEntrypointModule(buildDir, written)

  # NOTE: This must come after `copy_project_native_files` to ensure that
  # we overwrite any precompiled Erlang that was included in the Hex
  # package. Otherwise we will build the potentially outdated precompiled
  # version and not the newly compiled version.
  withFileIo(newErlang(buildDir, includeDir).render(output, io, modules, self.root))

  if appFileConfig.isSome:
    for module in modules:
      case output
      of eoBinary: written.incl module.compiledErlangPath
      of eoTextual: written.incl module.compiledTextualErlangPath
    self.compileErlangToBeam(written)

    let compiledModules = self.modulesInEbin()
    withFileIo(newErlangApp(self.output.joinPath("ebin"), appFileConfig.get).render(
      io, self.config, compiledModules))

proc linkModuleSourceFileToOut(self: PackageCompiler, module: BuildModule) =
  ## Link the module source .gleam file to the output directory.
  ## This is done if we are generating source maps because source
  ## maps include a reference to the source file, so the source
  ## file needs to be accessible to the user of the source file.
  let source = module.inputPath
  let destination = self.output.joinPath(module.name).withExtension("gleam")
  let fileAtDestination = withFileIo(self.io.exists(destination))

  # If the file does not exist then linking is needed. It could already
  # exist due to having been linked by a previous compilation run.
  if not fileAtDestination:
    withFileIo(self.io.hardlink(source, destination))
    return

  # If file is already there then there is nothing to do.
  #
  # If there is already a file there but it is not a link that means
  # it is a link to the source file for a previous module that had
  # the same name.
  if withFileIo(self.io.isSameFile(source, destination)):
    return

  withFileIo(self.io.deleteFile(destination))
  withFileIo(self.io.hardlink(source, destination))

proc performJavascriptCodegen(self: PackageCompiler, modules: seq[BuildModule],
                              typescript, sourcemaps: bool, preludeLocation: string) =
  var written: HashSet[string]
  let typescript = if typescript: tsEmit else: tsNone
  withFileIo(newJavaScript(self.output, typescript, sourcemaps, preludeLocation,
                           self.root).render(self.io, modules, self.stdlibPackage))

  if self.copyNativeFiles:
    self.copyProjectNativeFiles(self.output, initHashSet[string](), written)

  # Source maps files include a reference to the source Gleam file, so if
  # we are generating source maps we need to make the source file available
  # in the build directory next to the JavaScript file and the source map.
  if sourcemaps:
    for module in modules:
      self.linkModuleSourceFileToOut(module)

proc performCodegen(self: PackageCompiler, modules: seq[BuildModule],
                    cachedModuleNames: seq[string]) =
  if not self.performCodegen:
    return
  case self.target.kind
  of tcJavaScript:
    self.performJavascriptCodegen(modules, self.target.emitTypescriptDefinitions,
                                  self.target.emitSourceMaps, self.target.preludeLocation)
  of tcErlang:
    self.performErlangCodegen(self.target.output, modules, cachedModuleNames,
                              self.target.appFile)

proc encodeAndWriteMetadata(self: PackageCompiler, modules: var seq[BuildModule]) =
  if not self.writeMetadata:
    return
  if modules.len == 0:
    return

  let artefactDir = self.output.joinPath(ArtefactDirectoryName)

  for module in modules.mitems:
    let cacheFiles = newCacheFiles(artefactDir, module.name)

    let bytes =
      if self.cachedWarnings.shouldUse:
        metadata.encode(module.ast.typeInfo)
      else:
        # Dependency packages don't get warnings persisted as the
        # programmer doesn't want to be told every time about warnings they
        # cannot fix directly.
        let warnings = move module.ast.typeInfo.warnings
        module.ast.typeInfo.warnings = @[]
        let encoded = metadata.encode(module.ast.typeInfo)
        module.ast.typeInfo.warnings = warnings
        encoded

    # Write cache file
    withFileIo(self.io.writeBytes(cacheFiles.cachePath, bytes))

    # Write cache metadata
    let info = CacheMetadata(
      mtime: module.mtime,
      codegenPerformed: self.performCodegen,
      dependencies: module.dependencies,
      fingerprint: newSourceFingerprint(module.code),
      lineNumbers: module.ast.typeInfo.lineNumbers)
    withFileIo(self.io.writeBytes(cacheFiles.metaPath, info.toBinary))

proc compile*(self: PackageCompiler, warnings: WarningEmitter,
              existingModules: TableRef[string, ModuleInterface],
              alreadyDefinedModules: TableRef[string, DefinedModuleOrigin],
              staleModules: StaleTracker,
              incompleteModules: ref HashSet[string],
              telemetry: Telemetry): Outcome[Compiled, crateerror.Error] =
  ## Compile the package.
  ## Returns a list of modules that were compiled. Any modules that were read
  ## from the cache will not be returned.
  # TODO: return the cached modules.
  type Result = Outcome[Compiled, crateerror.Error]
  try:
    # Ensure that the package is compatible with this version of Gleam
    let incompatible = self.config.checkGleamCompatibility()
    if incompatible.isSome:
      let e = incompatible.get
      raise compileFailure(crateerror.Error(kind: ekIncompatibleCompilerVersion,
        vIncompatibleCompilerVersion: ErrorIncompatibleCompilerVersion(
          package: e.package, requiredVersion: e.requiredVersion, gleamVersion: e.gleamVersion)))

    let artefactDirectory = self.output.joinPath(ArtefactDirectoryName)
    let codegenRequired = if self.performCodegen: crYes else: crNo

    let loader = newPackageLoader(
      self.io, self.ids, self.mode, self.root, self.cachedWarnings, warnings,
      codegenRequired, artefactDirectory, self.target.target, self.config.name,
      staleModules, alreadyDefinedModules, incompleteModules[])

    let loaded = if self.compileModules: loader.run() else: Loaded()

    var cachedModuleNames: seq[string]

    # Load the cached modules that have previously been compiled
    for module in loaded.cached:
      # Emit any cached warnings.
      # Note that `self.cached_warnings` is set to `Ignore` (such as for
      # dependency packages) then this field will not be populated.
      self.emitWarnings(warnings, module)

      cachedModuleNames.add module.name

      # Register the cached module so its type information etc can be
      # used for compiling futher modules.
      existingModules[module.name] = module

    if loaded.toCompile.len > 0:
      # Print that work is being done
      if self.performCodegen:
        telemetry.compilingPackage(self.config.name)
      else:
        telemetry.checkingPackage(self.config.name)

    # Type check the modules that are new or have changed
    var analyser = newPackageModulesAnalyser(self, warnings, existingModules,
                                             incompleteModules)
    let outcome = analyser.analyse(loaded.toCompile)

    var modules: seq[BuildModule]
    case outcome.kind
    of ocOk: modules = outcome.vOk
    of ocPartialFailure:
      return Result(kind: ocPartialFailure,
        partial: Compiled(modules: outcome.partial, cachedModuleNames: cachedModuleNames),
        errors: outcome.errors)
    of ocTotalFailure:
      return Result(kind: ocTotalFailure, vTotalFailure: outcome.vTotalFailure)

    self.performCodegen(modules, cachedModuleNames)
    self.encodeAndWriteMetadata(modules)

    Result(kind: ocOk, vOk: Compiled(modules: modules, cachedModuleNames: cachedModuleNames))
  except CompileFailure as failure:
    Result(kind: ocTotalFailure, vTotalFailure: failure.error)
