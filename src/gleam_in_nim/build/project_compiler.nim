## port-of: compiler-core/src/build/project_compiler.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-core/src/build/project_compiler.rs.

## Compile a whole project: every dependency first, in an order where a
## package comes after the packages it needs, then the root package. Gleam
## packages go through the package compiler, one after the other, sharing one
## table of module interfaces; Erlang packages are handed to rebar3, Elixir
## packages to mix.
##
## Ported here: `Options`, `Built`, `ProjectCompiler`, `usable_build_tools`,
## `order_packages`, the build configuration fingerprint.
##
## `Built::get_main_function` came with `gleam run` (step everyday-commands).
##
## Errors: upstream returns `Result` from `compile` and `Outcome` from
## `compile_root_package`. Inside, a `CompileFailure` is raised for
## `Err(error)`, as in the package compiler; `compile` catches it and returns
## a `BuildResult`.

import std/[algorithm, options, sets, tables]
from std/os import isAbsolute
import ../[build, config, dep_tree, io, manifest, paths, uid, warning]
import ../analyse/inferred
import ../error as crateerror
import ../hexpm/version
import ../javascript
import ../typ/[main_function, module_interface]
import ./[elixir_libraries, module, package_compiler, package_loader, telemetry]
import ./package_compiler/inputs
import ./package_loader/gleam_file

export module

const
  RebarExecutable = when defined(windows): "rebar3.cmd" else: "rebar3"
    ## On Windows we have to call rebar3 via a little wrapper script.
  ElixirExecutable = when defined(windows): "elixir.bat" else: "elixir"

type
  Options* = object
    mode*: Mode
    target*: Option[Target]
    compile*: Compile
    codegen*: Codegen
    warningsAsErrors*: bool
    rootTargetSupport*: TargetSupport
    noPrintProgress*: bool
    erlangOutput*: ErlangOutput

  Built* = object
    rootPackage*: Package
    moduleInterfaces*: TableRef[string, ModuleInterface]

  BuildResult* = object
    ## Upstream's `Result<Built>`.
    isOk*: bool
    value*: Built
    error*: crateerror.Error

  ProjectCompiler* = ref object
    config*: PackageConfig
      ## The gleam.toml config for the root package of the project
    packages*: Table[string, ManifestPackage]
    importableModules: TableRef[string, ModuleInterface]
    definedModules*: TableRef[string, DefinedModuleOrigin]
    staleModules: StaleTracker
    incompleteModules: ref HashSet[string]
      ## The set of modules that have had partial compilation done since the
      ## last successful compilation.
    warnings: WarningEmitter
    telemetry: Telemetry
    options: Options
    paths: ProjectPaths
    ids: UniqueIdGenerator
    io*: FileSystem
    subprocessStdio*: Stdio
      ## We may want to silence subprocess stdout if we are running in LSP mode.
      ## The language server talks over stdio so printing would break that.

  BuildTool* = enum
    btGleam
    btRebar3
    btMix

proc fail(error: crateerror.Error) {.noreturn.} = raise compileFailure(error)

proc minimumRequiredVersion*(self: Built): Version =
  var found = false
  for moduleInterface in self.moduleInterfaces.values:
    if not found or result < moduleInterface.minimumRequiredVersion:
      result = moduleInterface.minimumRequiredVersion
      found = true
  if not found:
    result = Version.new(0, 1, 0)

# TODO: test that tests cannot be imported into src
# TODO: test that dep cycles are not allowed between packages

proc newProjectCompiler*(config: PackageConfig, options: Options,
                         packages: seq[ManifestPackage], telemetry: Telemetry,
                         warningEmitter: WarningEmitterIO, paths: ProjectPaths,
                         io: FileSystem): ProjectCompiler =
  var byName: Table[string, ManifestPackage]
  for p in packages:
    byName[p.name] = p
  ProjectCompiler(
    importableModules: newTable[string, ModuleInterface](),
    definedModules: newTable[string, DefinedModuleOrigin](),
    staleModules: newStaleTracker(),
    incompleteModules: new HashSet[string],
    ids: newUniqueIdGenerator(),
    warnings: newWarningEmitter(warningEmitter),
    subprocessStdio: sdInherit,
    telemetry: telemetry,
    packages: byName,
    options: options,
    config: config,
    paths: paths,
    io: io)

func mode*(self: ProjectCompiler): Mode = self.options.mode

func target*(self: ProjectCompiler): Target = self.options.target.get(self.config.target)

proc resetStateForNewCompileRun*(self: ProjectCompiler) =
  # We make sure the stale module tracker is empty before we start, to
  # avoid mistakenly thinking a module is stale due to outdated state
  # from a previous build. A ProjectCompiler instance is re-used by the
  # LSP engine so state could be reused if we don't reset it.
  self.staleModules.empty()

  # We also clear the defined modules, otherwise the language server
  # would start throwing errors for modules defined twice when compiling
  # a second time!
  self.definedModules.clear()

proc retainOnlyProductionPackages(self: ProjectCompiler) =
  var production: HashSet[string]
  var queue: seq[string]
  for name in self.config.dependencies.keys: queue.add name
  while queue.len > 0:
    let name = queue.pop()
    if not production.containsOrIncl(name) and name in self.packages:
      queue.add self.packages[name].requirements
  var gone: seq[string]
  for name in self.packages.keys:
    if name notin production: gone.add name
  for name in gone:
    self.packages.del name

# -- The build configuration fingerprint -----------------------------------------

type BitFlags = object
  bits: uint8

proc set(self: var BitFlags, bit: uint8, value: bool) =
  if value:
    self.bits = self.bits or (1'u8 shl bit)
  else:
    self.bits = self.bits and not (1'u8 shl bit)

proc checkGleamVersionAndBuildConfiguration*(self: ProjectCompiler) =
  ## Checks that version file found in the build directory matches the
  ## current version of gleam, and if build-impacting configuration
  ## options are the same. If not, we will clear the build directory
  ## before continuing. This will ensure that upgrading gleam will not
  ## leave one with confusing or hard to debug states, and changing
  ## config won't result in anything being missing.
  ##
  ## Raises `CompileFailure`.
  let buildPath = self.paths.buildDirectoryForTarget(self.mode, self.target)
  let path = self.paths.buildConfigurationFingerprint(self.mode, self.target)

  let js = self.target.isJavascript
  var flags = BitFlags()
  flags.set(0, js and self.config.javascript.typescriptDeclarations)
  flags.set(1, js and self.config.javascript.sourceMaps)

  let fingerprint = CompilerVersion & " " & $flags.bits

  if self.io.isFile(path):
    let previous = withFileIo(self.io.read(path))
    if previous == fingerprint:
      return

  # Either file is missing our the config does not match. Time to rebuild
  withFileIo(self.io.deleteDirectory(buildPath))

  # Recreate build directory with new updated version file
  withFileIo(self.io.mkdir(buildPath))
  withFileIo(self.io.write(path, fingerprint))

# -- Packages ---------------------------------------------------------------------

proc usableBuildTools*(package: ManifestPackage): seq[BuildTool] =
  ## Determine the build tool we should use to build this package.
  ## Raises `CompileFailure`.
  var rebar3Present = false
  var mixPresent = false

  for tool in package.buildTools:
    case tool
    of "gleam": return @[btGleam]
    of "rebar", "rebar3": rebar3Present = true
    of "mix": mixPresent = true
    else: discard

  if mixPresent and rebar3Present:
    return @[btMix, btRebar3]
  elif mixPresent:
    return @[btMix]
  elif rebar3Present:
    return @[btRebar3]

  fail crateerror.Error(kind: ekUnsupportedBuildTool,
    vUnsupportedBuildTool: ErrorUnsupportedBuildTool(
      package: package.name, buildTools: package.buildTools))

proc orderPackages(packages: Table[string, ManifestPackage]): seq[string] =
  ## Raises `CompileFailure` on a cycle.
  # Making sure that the package order is deterministic, to prevent different
  # compilations of the same project compiling in different orders. This could
  # impact any bugged outcomes, though not any where the compiler is working
  # correctly, so it's mostly to aid debugging.
  var names: seq[string]
  for name in packages.keys: names.add name
  names.sort()
  var inputs: seq[(string, seq[string])]
  for name in names:
    inputs.add (name, packages[name].requirements)
  try:
    toposortDeps(inputs)
  except DepTreeFailure as e:
    # convert_deps_tree_error
    fail crateerror.Error(kind: ekPackageCycle, vPackageCycle: e.error.vCycle)

proc readPackageConfig(path: string, io: FileSystem): PackageConfig =
  ## `PackageConfig::read`. Raises `CompileFailure`.
  let toml = withFileIo(io.read(path))
  let parsed = parsePackageConfig(toml)
  if not parsed.isOk:
    fail crateerror.Error(kind: ekFileIo, vFileIo: FileIoError(kind: fkFile,
      action: action(fiaParse), path: path, cause: other($parsed.error)))
  parsed.value

proc compileGleamPackage(self: ProjectCompiler, config: PackageConfig, isRoot: bool,
                         rootPath: string): Outcome[Compiled, crateerror.Error] =
  let outPath = self.paths.buildDirectoryForPackage(self.mode, self.target, config.name)
  let libPath = self.paths.buildDirectoryForTarget(self.mode, self.target)
  let mode = if isRoot: self.mode else: mdProd
  let target =
    case self.target
    of tgErlang:
      var packageNameOverrides: Table[string, string]
      for p in self.packages.values:
        if p.otpApp.isSome:
          packageNameOverrides[p.name] = p.otpApp.get
      TargetCodegenConfiguration(kind: tcErlang,
        output: self.options.erlangOutput,
        appFile: some(ErlangAppCodegenConfiguration(
          includeDevDeps: isRoot and self.mode.includesDevDependencies,
          packageNameOverrides: packageNameOverrides)))
    of tgJavaScript:
      TargetCodegenConfiguration(kind: tcJavaScript,
        emitTypescriptDefinitions: self.config.javascript.typescriptDeclarations,
        emitSourceMaps: self.config.javascript.sourceMaps,
        # This path is relative to each package output directory
        preludeLocation: "../prelude.mjs")

  var compiler = newPackageCompiler(config, mode, rootPath, outPath, libPath, target,
                                    self.ids, self.io)
  compiler.writeMetadata = true
  compiler.writeEntrypoint = isRoot
  compiler.performCodegen = self.options.codegen.shouldCodegen(isRoot)
  compiler.compileModules = not (self.options.compile == cpDepsOnly and isRoot)
  compiler.subprocessStdio = self.subprocessStdio
  compiler.targetSupport =
    if isRoot:
      # When compiling the root package it is context specific as to whether we need to
      # enforce that all functions have an implementation for the current target.
      # Typically we do, but if we are using `gleam run -m $module` to run a module that
      # belongs to a dependency we don't need to enforce this as we don't want to fail
      # compilation. It's impossible for a dependecy module to call functions from the root
      # package, so it's OK if they could not be compiled.
      self.options.rootTargetSupport
    else:
      # When compiling dependencies we don't enforce that all functions have an
      # implementation for the current target. It is OK if they have APIs that are
      # unaccessible so long as they are not used by the root package.
      tsNotEnforced
  if isRoot:
    compiler.cachedWarnings = cwUse
    # We only check for conflicting Gleam files if this is the root
    # package, since Hex packages are bundled with the Gleam source files
    # and compiled Erlang files next to each other.
    compiler.checkModuleConflicts = cmcCheck
  else:
    compiler.cachedWarnings = cwIgnore
    compiler.checkModuleConflicts = cmcDoNotCheck

  # Compile project to Erlang or JavaScript source code
  compiler.compile(self.warnings, self.importableModules, self.definedModules,
                   self.staleModules, self.incompleteModules, self.telemetry)

proc intoResult[T](outcome: Outcome[T, crateerror.Error]): T =
  ## `Outcome::into_result`. Raises `CompileFailure`.
  case outcome.kind
  of ocOk: outcome.vOk
  of ocPartialFailure: fail outcome.errors
  of ocTotalFailure: fail outcome.vTotalFailure

proc compileRebar3DepPackage(self: ProjectCompiler, package: ManifestPackage) =
  # TODO: extract and unit test
  let applicationName = package.applicationName
  let packageName = package.name
  let mode = self.mode
  let target = self.target

  let packageBuild = self.paths.buildDirectoryForPackage(mode, target, applicationName)

  # TODO: test
  if self.io.isDirectory(packageBuild):
    # using_precompiled_rebar3_package
    return

  # TODO: test
  if not self.options.codegen.shouldCodegen(false):
    # skipping_rebar3_build_as_codegen_disabled
    return

  # TODO: test
  if target != tgErlang:
    # skipping_rebar3_build_for_non_erlang_target
    return

  # Print that work is being done
  self.telemetry.compilingPackage(packageName)

  let package = self.paths.buildPackagesPackage(packageName)

  # copying_package_to_build
  withFileIo(self.io.mkdir(packageBuild))
  withFileIo(self.io.copyDir(package, packageBuild))

  let env = @[
    ("ERL_LIBS", "../*/ebin"),
    ("REBAR_BARE_COMPILER_OUTPUT_DIR", packageBuild),
    ("REBAR_PROFILE", "prod"),
    ("REBAR_SKIP_PROJECT_PLUGINS", "true"),
    ("TERM", "dumb"),
  ]
  let args = @["bare", "compile", "--paths", "../*/ebin"]

  let status = withFileIo(self.io.exec(Command(program: RebarExecutable, args: args,
    env: env, cwd: some(packageBuild), stdio: self.subprocessStdio)))

  if status != 0:
    fail crateerror.Error(kind: ekShellCommand, vShellCommand: ErrorShellCommand(
      program: "rebar3", reason: ShellCommandFailureReason(kind: scfrUnknown)))

proc compileMixDepPackage(self: ProjectCompiler, package: ManifestPackage) =
  let applicationName = package.applicationName
  let packageName = package.name
  let mode = self.mode
  let target = self.target
  let mixTarget = "prod"

  let dest = self.paths.buildDirectoryForPackage(mode, target, applicationName)

  # TODO: test
  if self.io.isDirectory(dest):
    # using_precompiled_mix_package
    return

  # TODO: test
  if not self.options.codegen.shouldCodegen(false):
    # skipping_mix_build_as_codegen_disabled
    return

  # TODO: test
  if target != tgErlang:
    # skipping_mix_build_for_non_erlang_target
    return

  # Print that work is being done
  self.telemetry.compilingPackage(packageName)

  let buildDir = self.paths.buildDirectoryForTarget(mode, target)
  let projectDir = self.paths.buildPackagesPackage(packageName)
  let mixBuildDir = projectDir.joinPath("_build").joinPath(mixTarget)
  let mixBuildLibDir = mixBuildDir.joinPath("lib")
  let up = unnest(projectDir)
  let mixPath = proc (path: string): string = up.joinPath(path)
  let ebins = self.paths.buildPackagesEbinsGlob(mode, target)

  # Elixir core libs must be loaded
  makeAvailable(self.io, buildDir, self.subprocessStdio)

  # Prevent Mix.Compilers.ApplicationTracer warnings
  # mix would make this if it didn't exist, but we make it anyway as
  # we need to link the compiled dependencies into there
  withFileIo(self.io.mkdir(mixBuildLibDir))
  let deps = package.requirements
  for dep in deps:
    # TODO: unit test
    let depSource = buildDir.joinPath(dep)
    let depDest = mixBuildLibDir.joinPath(dep)
    if self.io.isDirectory(depSource) and not self.io.isDirectory(depDest):
      # linking_{dep}_to_build
      withFileIo(self.io.symlinkDir(depSource, depDest))

  let env = @[
    ("MIX_BUILD_PATH", mixPath(mixBuildDir)),
    ("MIX_ENV", mixTarget),
    ("MIX_QUIET", "1"),
    ("TERM", "dumb"),
  ]
  let args = @[
    "-pa",
    mixPath(ebins),
    "-S",
    "mix",
    "compile",
    "--no-deps-check",
    "--no-load-deps",
    "--no-protocol-consolidation",
  ]

  let status = withFileIo(self.io.exec(Command(program: ElixirExecutable, args: args,
    env: env, cwd: some(projectDir), stdio: self.subprocessStdio)))

  if status == 0:
    # TODO: unit test
    let source = mixBuildDir.joinPath("lib").joinPath(applicationName)
    if self.io.isDirectory(source) and not self.io.isDirectory(dest):
      # linking_{application_name}_to_build
      withFileIo(self.io.symlinkDir(source, dest))
  else:
    fail crateerror.Error(kind: ekShellCommand, vShellCommand: ErrorShellCommand(
      program: "mix", reason: ShellCommandFailureReason(kind: scfrUnknown)))

proc compileGleamDepPackage(self: ProjectCompiler, package: ManifestPackage): seq[BuildModule] =
  # TODO: Test
  let packageRoot =
    case package.source.kind
    of mpsLocal:
      let path = package.source.vLocal.path
      if not path.isAbsolute:
        # If the path is relative it is relative to the root of the
        # project, not to the current working directory. The language server
        # could have the working directory and the project root in different
        # places.
        withFileIo(self.io.canonicalise(self.paths.root.joinPath(path)))
      else:
        # If the path is absolute we can use it as-is.
        path
    of mpsGit, mpsHex:
      # Hex and Git packages are downloaded into the project's build
      # directory.
      self.paths.buildPackagesPackage(package.name)
  let configPath = packageRoot.joinPath("gleam.toml")
  let config = readPackageConfig(configPath, self.io)
  self.compileGleamPackage(config, false, packageRoot).intoResult.modules

proc loadCacheOrCompilePackage(self: ProjectCompiler, name: string): seq[BuildModule] =
  # TODO: We could remove this clone if we split out the compilation of
  # packages into their own classes and then only mutate self after we no
  # longer need to have the package borrowed from self.packages.
  doAssert name in self.packages, "Missing package"
  let package = self.packages[name]
  try:
    let tools = usableBuildTools(package)
    if tools == @[btGleam]:
      result = self.compileGleamDepPackage(package)
    elif tools == @[btRebar3]:
      self.compileRebar3DepPackage(package)
    elif tools == @[btMix]:
      self.compileMixDepPackage(package)
    elif tools == @[btMix, btRebar3]:
      try:
        self.compileMixDepPackage(package)
      except CompileFailure:
        self.compileRebar3DepPackage(package)
  except CompileFailure:
    # TODO: test. This one is not covered by the integration tests.
    # removing_failed_build
    let path = self.paths.buildDirectoryForPackage(self.mode, self.target,
                                                   package.applicationName)
    withFileIo(self.io.deleteDirectory(path))
    raise

proc compileDependencies*(self: ProjectCompiler): seq[BuildModule] =
  ## Raises `CompileFailure`.
  doAssert self.staleModules.isEmpty,
    "The project compiler stale tracker was not emptied from the previous compilation"

  let sequence = orderPackages(self.packages)
  for name in sequence:
    result.add self.loadCacheOrCompilePackage(name)

proc writePrelude(self: ProjectCompiler) =
  # Only the JavaScript target has a prelude to write.
  if not self.target.isJavascript:
    return

  let build = self.paths.buildDirectoryForTarget(self.mode, self.target)

  # Write the JavaScript prelude
  let path = build.joinPath("prelude.mjs")
  if not self.io.isFile(path):
    withFileIo(self.io.write(path, PRELUDE))

  # Write the TypeScript prelude, if asked for
  if self.config.javascript.typescriptDeclarations:
    let path = build.joinPath("prelude.d.mts")
    if not self.io.isFile(path):
      withFileIo(self.io.write(path, PRELUDE_TS_DEF))

proc compileRootPackage*(self: ProjectCompiler): Outcome[Package, crateerror.Error] =
  let config = self.config
  var outcome = self.compileGleamPackage(config, true, self.paths.root)
  case outcome.kind
  of ocOk:
    Outcome[Package, crateerror.Error](kind: ocOk, vOk: Package(config: config,
      modules: move outcome.vOk.modules, cachedModuleNames: outcome.vOk.cachedModuleNames))
  of ocPartialFailure:
    Outcome[Package, crateerror.Error](kind: ocPartialFailure,
      partial: Package(config: config, modules: move outcome.partial.modules,
        cachedModuleNames: outcome.partial.cachedModuleNames),
      errors: outcome.errors)
  of ocTotalFailure:
    Outcome[Package, crateerror.Error](kind: ocTotalFailure,
      vTotalFailure: outcome.vTotalFailure)

proc compile*(self: ProjectCompiler): BuildResult =
  ## Compiles all packages in the project and returns the compiled
  ## information from the root package
  try:
    self.resetStateForNewCompileRun()

    # In production mode, skip dev-only dependencies entirely so they
    # are never compiled.
    if self.mode == mdProd:
      self.retainOnlyProductionPackages()

    # Each package may specify a Gleam version that it supports, so we
    # verify that this version is appropriate.
    self.checkGleamVersionAndBuildConfiguration()

    # The JavaScript target requires a prelude module to be written.
    self.writePrelude()

    # Dependencies are compiled first.
    discard self.compileDependencies()

    # We reset the warning count as we don't want to fail the build if a
    # dependency has warnings, only if the root package does.
    self.warnings.resetCount()

    let rootPackage = self.compileRootPackage().intoResult

    # TODO: test
    if self.options.warningsAsErrors and self.warnings.count > 0:
      fail crateerror.Error(kind: ekForbiddenWarnings, vForbiddenWarnings: self.warnings.count)

    BuildResult(isOk: true,
      value: Built(rootPackage: rootPackage, moduleInterfaces: self.importableModules))
  except CompileFailure as failure:
    BuildResult(isOk: false, error: failure.error)

proc getImportableModules*(self: ProjectCompiler): TableRef[string, ModuleInterface] =
  self.importableModules

proc getMainFunction*(self: Built, module: string, target: Target): ModuleFunction =
  ## `Built::get_main_function`. Raises `CompileFailure` for upstream's `Err`.
  if module notin self.moduleInterfaces:
    raise compileFailure(crateerror.Error(kind: ekModuleDoesNotExist,
      vModuleDoesNotExist: crateerror.ErrorModuleDoesNotExist(module: module)))
  self.moduleInterfaces[module].getMainFunction(target)
