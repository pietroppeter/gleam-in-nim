## port-of: compiler-core/src/build/package_loader.rs
## port-status: verified
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2022 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-core/src/build/package_loader.rs.

## Loads the modules of a package, in the order of their imports: the ones
## whose cache is fresh as interfaces read from the cache, the others as
## parsed sources to compile. A module whose dependency is compiled again is
## compiled again too.
##
## `CodegenRequired`, `GleamFile` and `CacheFiles` are in
## `package_loader/gleam_file.nim`, and the names of the Erlang modules in
## `package_loader/erlang_modules.nim` (decision 0014). Errors are raised as
## `CompileFailure`.

import std/[algorithm, options, sets, tables]
import ../[build, dep_tree, error, io, metadata, paths, reinterpret, src_span, typ, uid, warning]
import ../typ/module_interface
import ./module_loader
import ./package_compiler/inputs
import ./package_loader/[erlang_modules, gleam_file]

export gleam_file

type
  StaleTracker* = ref object
    ## The modules compiled again in this build: a module that imports one of
    ## them must be compiled again too.
    names: HashSet[string]

  PackageLoader* = object
    io*: FileSystem
    ids*: UniqueIdGenerator
    mode*: Mode
    paths*: ProjectPaths
    warnings*: WarningEmitter
    codegen*: CodegenRequired
    artefactDirectory*: string
    packageName*: string
    target*: Target
    staleModules*: StaleTracker
    alreadyDefinedModules*: TableRef[string, DefinedModuleOrigin]
      ## Upstream a `&mut imbl::HashMap`, shared with the caller.
    incompleteModules*: HashSet[string]
    cachedWarnings*: CachedWarnings

  Inputs = object
    package: string ## The name of the package for which we're loading the inputs.
    collection: Table[string, (DefinedModuleOrigin, Input)]
    alreadyDefinedModules: TableRef[string, DefinedModuleOrigin]

func newStaleTracker*(): StaleTracker = StaleTracker()

proc add(self: StaleTracker, name: string) = self.names.incl name

func includesAny(self: StaleTracker, names: seq[(string, SrcSpan)]): bool =
  for (name, _) in names:
    if name in self.names: return true
  false

proc empty*(self: StaleTracker) = self.names.clear()

func isEmpty*(self: StaleTracker): bool = self.names.len == 0

proc newPackageLoader*(io: FileSystem, ids: UniqueIdGenerator, mode: Mode, root: string,
                       cachedWarnings: CachedWarnings, warnings: WarningEmitter,
                       codegen: CodegenRequired, artefactDirectory: string,
                       target: Target, packageName: string, staleModules: StaleTracker,
                       alreadyDefinedModules: TableRef[string, DefinedModuleOrigin],
                       incompleteModules: HashSet[string]): PackageLoader =
  PackageLoader(
    io: io,
    ids: ids,
    mode: mode,
    paths: newProjectPaths(root),
    warnings: warnings,
    codegen: codegen,
    target: target,
    packageName: packageName,
    cachedWarnings: cachedWarnings,
    artefactDirectory: artefactDirectory,
    staleModules: staleModules,
    alreadyDefinedModules: alreadyDefinedModules,
    incompleteModules: incompleteModules,
  )

# -- Inputs ------------------------------------------------------------------

proc insert(self: var Inputs, input: Input) =
  ## Insert a module into the hashmap. If there is already a module with the
  ## same name then an error is raised.
  let name = input.name
  let origin = DefinedModuleOrigin(packageName: self.package, path: input.sourcePath)

  if name in self.alreadyDefinedModules:
    let first = self.alreadyDefinedModules[name]
    self.alreadyDefinedModules[name] = origin
    raise compileFailure(Error(kind: ekDuplicateModule,
      vDuplicateModule: ErrorDuplicateModule(module: name, first: first, second: origin)))
  self.alreadyDefinedModules[name] = origin

  if name in self.collection:
    let first = self.collection[name][0]
    self.collection[name] = (origin, input)
    raise compileFailure(Error(kind: ekDuplicateModule,
      vDuplicateModule: ErrorDuplicateModule(module: name, first: first, second: origin)))
  self.collection[name] = (origin, input)

# -- The loader ----------------------------------------------------------------

proc ensureGleamModuleDoesNotOverwriteStandardErlangModule(input: Input) =
  # We only need to check uncached modules as it's not possible for these
  # to have compiled successfully.
  if input.kind != inNew: return
  let module = input.vNew
  if module.name in standardErlangModules:
    raise compileFailure(Error(kind: ekGleamModuleWouldOverwriteStandardErlangModule,
      vGleamModuleWouldOverwriteStandardErlangModule:
        ErrorGleamModuleWouldOverwriteStandardErlangModule(
          name: module.name, path: module.path)))

proc loadCachedModule(self: PackageLoader, info: CachedModule): ModuleInterface =
  let cacheFiles = newCacheFiles(self.artefactDirectory, info.name)
  let bytes = withFileIo(self.io.readBytes(cacheFiles.cachePath))
  var decoded = metadata.decode(bytes, self.ids)
  if decoded.isNone:
    raise compileFailure(Error(kind: ekFileIo, vFileIo: FileIoError(
      kind: fkFile, action: action(fiaParse), path: cacheFiles.cachePath,
      cause: FileIoCause(kind: ficCacheMetadataFormatIncorrect))))
  result = moveOut(decoded.get)

  # Discard warnings if they should not be cached
  if not self.cachedWarnings.shouldUse:
    result.warnings.setLen 0

proc readSourcesAndCaches(self: PackageLoader): Table[string, (DefinedModuleOrigin, Input)] =
  var inputs = Inputs(package: self.packageName,
                      alreadyDefinedModules: self.alreadyDefinedModules)

  let src = self.paths.srcDirectory
  var loader = ModuleLoader(
    io: self.io,
    warnings: self.warnings,
    mode: self.mode,
    target: self.target,
    codegen: self.codegen,
    packageName: self.packageName,
    artefactDirectory: self.artefactDirectory,
    origin: orSrc,
    incompleteModules: self.incompleteModules,
  )

  template loadDirectory(dir: string) =
    for (ok, file, warning) in iterateFilesInDirectory(self.io, dir):
      if ok:
        let input = loader.load(file)
        inputs.insert(input)
      else:
        self.warnings.emit(warning)

  # Src
  loadDirectory(src)

  # Test and dev
  if self.mode.includesDevCode:
    let test = self.paths.testDirectory
    loader.origin = orTest
    loadDirectory(test)

    let dev = self.paths.devDirectory
    loader.origin = orDev
    loadDirectory(dev)

  # If we are compiling for Erlang then modules all live in a single
  # namespace. If we were to name a module the same as a module that
  # is included in the standard Erlang distribution then this new
  # Gleam module would overwrite the existing Erlang one, likely
  # resulting in cryptic errors.
  # This would most commonly happen for modules like "user" and
  # "code". Emit an error so this never happens.
  if self.target.isErlang:
    for (_, input) in inputs.collection.values:
      ensureGleamModuleDoesNotOverwriteStandardErlangModule(input)

  inputs.collection

proc loadStaleModule(self: PackageLoader, cached: CachedModule): UncompiledModule =
  let mtime = withFileIo(self.io.modificationTime(cached.sourcePath))

  # We need to delete any existing cache files for this module.
  # While we figured it out this time because the module has stale dependencies,
  # next time the dependencies might no longer be stale, but we still need to be able to tell
  # that this module needs to be recompiled until it successfully compiles at least once.
  # This can happen if the stale dependency includes breaking changes.
  let cacheFiles = newCacheFiles(self.artefactDirectory, cached.name)
  cacheFiles.delete(self.io)

  readSource(self.io, self.target, cached.origin, cached.sourcePath, cached.name,
             self.packageName, mtime, self.warnings)

proc convertDepsTreeError(self: PackageLoader, e: DepTreeError,
                          depLocationMap: Table[string, Borrowed[Input]]): Error =
  let modules = e.vCycle
  var located: seq[(string, ImportCycleLocationDetails)]
  for i, module in modules:
    # cycles are in order of reference so get next in list or loop back to first
    let indexOfImported = if i == 0: modules.len - 1 else: i - 1
    let importedModule = modules[indexOfImported]
    let input = depLocationMap[module][]
    var details: ImportCycleLocationDetails
    case input.kind
    of inNew:
      let module = input.vNew
      for (name, location) in module.dependencies:
        if name == importedModule:
          details = ImportCycleLocationDetails(location: location, path: module.path,
                                               src: module.code)
          break
    of inCached:
      let cachedModule = input.vCached
      for (name, location) in cachedModule.dependencies:
        if name == importedModule:
          let src = withFileIo(self.io.read(cachedModule.sourcePath))
          details = ImportCycleLocationDetails(location: location,
                                               path: cachedModule.sourcePath, src: src)
          break
    located.add (module, details)
  Error(kind: ekImportCycle, vImportCycle: located)

proc run*(self: PackageLoader): Loaded =
  # First read the source files. This will use the `ModuleLoader`, which
  # will check the mtimes and hashes of sources and caches to determine
  # which should be loaded.
  var inputs = self.readSourcesAndCaches()

  # Check for any removed modules, by looking at cache files that don't exist in inputs.
  # Delete the cache files for removed modules and mark them as stale
  # to trigger refreshing dependent modules.
  var removed: seq[string]
  for module in modulesWithMetaFiles(self.io, self.artefactDirectory):
    if module notin inputs: removed.add module
  for module in removed:
    newCacheFiles(self.artefactDirectory, module).delete(self.io)
    self.staleModules.add(module)

  # Determine order in which modules are to be processed
  var depLocationMap: Table[string, Borrowed[Input]]
    ## Upstream borrows the inputs; a copy cost a module's tree each.
  var deps: seq[(string, seq[string])]
  for entry in inputs.values:
    template module: untyped = entry[1]
    let name = module.name
    depLocationMap[name] = module.borrow
    deps.add (name, module.dependencies)
  # Making sure that the module order is deterministic, to prevent different
  # compilations of the same project compiling in different orders. This could impact
  # any bugged outcomes, though not any where the compiler is working correctly, so it's
  # mostly to aid debugging.
  deps.sort(proc (a, b: (string, seq[string])): int = cmp(a[0], b[0]))
  let sequence =
    try:
      toposortDeps(deps)
    except DepTreeFailure as failure:
      raise compileFailure(self.convertDepsTreeError(failure.error, depLocationMap))

  # Now that we have loaded sources and caches we check to see if any of
  # the caches need to be invalidated because their dependencies have
  # changed.
  for name in sequence:
    var entry: typeof(inputs[name])
    discard inputs.pop(name, entry)
    template input: untyped = entry[1]

    case input.kind
    of inNew:
      # A new uncached module is to be compiled
      self.staleModules.add(input.vNew.name)
      result.toCompile.add move input.vNew[]
    of inCached:
      let module = input.vCached
      if self.staleModules.includesAny(module.dependencies):
        # A cached module with dependencies that are stale must be
        # recompiled as the changes in the dependencies may have affect
        # the output, making the cache invalid.
        self.staleModules.add(module.name)
        result.toCompile.add self.loadStaleModule(module)
      else:
        # A cached module with no stale dependencies can be used as-is
        # and does not need to be recompiled.
        result.cached.add self.loadCachedModule(module)
