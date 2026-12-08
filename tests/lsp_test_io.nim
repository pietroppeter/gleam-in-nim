## port-part-of: language-server/src/tests.rs
## port-status: draft
## (the test IO that records actions, `setup_engine`, `add_path_dep` and the
## functions under it, `TestProject` and its `build_engine`; the rest of the
## request tests is tools/lspcheck.nim)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), language-server/src/tests.rs.

import std/[os, sets, tables, times]
import gleam_in_nim/[build, config, io, manifest, paths, requirement]
import gleam_in_nim/io/memory
import gleam_in_nim/hexpm/version
import gleam_in_nim/language_server/[engine, files, lib, progress]

const lspTestRootPackageName* = "app"

type
  Action* = enum
    CompilationStarted, CompilationFinished, DependencyDownloadingStarted,
    DependencyDownloadingFinished, DownloadDependencies, LockBuild, UnlockBuild

  Actions = ref object
    list: seq[Action]

  LanguageServerTestIO* = ref object of LanguageServerIO
    io*: InMemoryFileSystem
    paths*: ProjectPaths
    actions: Actions
    manifest*: Manifest

  TestReporter = ref object of ProgressReporter
    actions: Actions

  TestLocker = ref object of Locker
    actions: Actions

  Guard = ref object of LockGuard
    actions: Actions

proc newLanguageServerTestIO*(): LanguageServerTestIO =
  LanguageServerTestIO(io: newInMemoryFileSystem(), actions: Actions(),
                       paths: atFilesystemRoot(), manifest: Manifest())

proc intoActions*(self: LanguageServerTestIO): seq[Action] = self.actions.list

proc clearActions*(self: LanguageServerTestIO) = self.actions.list.setLen 0

proc record(self: LanguageServerTestIO, action: Action) = self.actions.list.add action

proc module(self: LanguageServerTestIO, path, code: string) =
  self.io.write(path, code)
  self.io.trySetModificationTime(path, getTime())

proc srcModule*(self: LanguageServerTestIO, name, code: string): string =
  result = self.paths.srcDirectory / name & ".gleam"
  self.module(result, code)

proc testModule*(self: LanguageServerTestIO, name, code: string): string =
  result = self.paths.testDirectory / name & ".gleam"
  self.module(result, code)

proc devModule*(self: LanguageServerTestIO, name, code: string): string =
  result = self.paths.devDirectory / name & ".gleam"
  self.module(result, code)

proc pathDepModule*(self: LanguageServerTestIO, dep, name, code: string): string =
  result = self.paths.root / dep / "src" / name & ".gleam"
  self.module(result, code)

proc hexDepModule*(self: LanguageServerTestIO, dep, name, code: string): string =
  result = self.paths.buildPackagesPackage(dep) / "src" / name & ".gleam"
  self.module(result, code)

# FileSystemReader and FileSystemWriter: the file system in memory.
method readDir*(self: LanguageServerTestIO, path: string): seq[string] = self.io.readDir(path)
method read*(self: LanguageServerTestIO, path: string): string = self.io.read(path)
method readBytes*(self: LanguageServerTestIO, path: string): seq[byte] = self.io.readBytes(path)
method isFile*(self: LanguageServerTestIO, path: string): bool = self.io.isFile(path)
method isDirectory*(self: LanguageServerTestIO, path: string): bool = self.io.isDirectory(path)
method modificationTime*(self: LanguageServerTestIO, path: string): Time =
  self.io.modificationTime(path)
method canonicalise*(self: LanguageServerTestIO, path: string): string = self.io.canonicalise(path)
method isSameFile*(self: LanguageServerTestIO, left, right: string): bool =
  raiseAssert "is_same_file unimplemented"
method mkdir*(self: LanguageServerTestIO, path: string) = self.io.mkdir(path)
method deleteDirectory*(self: LanguageServerTestIO, path: string) = self.io.deleteDirectory(path)
method copy*(self: LanguageServerTestIO, src, dest: string) = self.io.copy(src, dest)
method copyDir*(self: LanguageServerTestIO, src, dest: string) = self.io.copyDir(src, dest)
method hardlink*(self: LanguageServerTestIO, src, dest: string) = self.io.hardlink(src, dest)
method symlinkDir*(self: LanguageServerTestIO, src, dest: string) = self.io.symlinkDir(src, dest)
method deleteFile*(self: LanguageServerTestIO, path: string) = self.io.deleteFile(path)
method write*(self: LanguageServerTestIO, path: string, content: string) =
  self.io.write(path, content)
method writeBytes*(self: LanguageServerTestIO, path: string, content: openArray[byte]) =
  self.io.writeBytes(path, content)
method exists*(self: LanguageServerTestIO, path: string): bool = self.io.exists(path)
method exec*(self: LanguageServerTestIO, command: Command): int =
  raiseAssert "exec is not implemented"
method compileBeam*(self: LanguageServerTestIO, outDir, lib: string, modules: HashSet[string],
                    stdio: Stdio) =
  raiseAssert "compile_beam is not implemented"

method downloadDependencies*(self: LanguageServerTestIO, paths: ProjectPaths): Manifest =
  self.record(DownloadDependencies)
  self.manifest

method makeLocker*(self: LanguageServerTestIO, paths: ProjectPaths, target: Target): Locker =
  TestLocker(actions: self.actions)

method lockForBuild*(self: TestLocker): LockGuard =
  self.actions.list.add LockBuild
  Guard(actions: self.actions)

method release*(self: Guard) = self.actions.list.add UnlockBuild

method compilationStarted*(self: TestReporter) = self.actions.list.add CompilationStarted
method compilationFinished*(self: TestReporter) = self.actions.list.add CompilationFinished
method dependencyDownloadingStarted*(self: TestReporter) =
  self.actions.list.add DependencyDownloadingStarted
method dependencyDownloadingFinished*(self: TestReporter) =
  self.actions.list.add DependencyDownloadingFinished

proc reporter*(self: LanguageServerTestIO): ProgressReporter =
  ## Upstream the test IO is the progress reporter too.
  TestReporter(actions: self.actions)

proc writeTomlFromManifest(engine: LanguageServerEngine, tomlPath: string,
                           package: ManifestPackage) =
  let compiler = engine.compiler.projectCompiler
  let toml = "name = \"" & package.name & "\"\n    version = \"" & $package.version & "\""
  compiler.packages[package.name] = package
  compiler.io.write(tomlPath, toml)

proc requirementFor(package: ManifestPackage): Requirement =
  case package.source.kind
  of mpsHex:
    Requirement(kind: rkHex, vHex: RequirementHex(version: Range.new("1.0.0").value))
  of mpsLocal:
    Requirement(kind: rkPath, vPath: RequirementPath(path: package.source.vLocal.path))
  of mpsGit:
    Requirement(kind: rkGit, vGit: RequirementGit(git: package.source.vGit.repo,
                                                  `ref`: package.source.vGit.commit))

proc addPackageFromManifest*(engine: LanguageServerEngine, tomlPath: string,
                             package: ManifestPackage) =
  engine.compiler.projectCompiler.config.dependencies[package.name] = requirementFor(package)
  writeTomlFromManifest(engine, tomlPath, package)

proc addDevPackageFromManifest*(engine: LanguageServerEngine, tomlPath: string,
                                package: ManifestPackage) =
  engine.compiler.projectCompiler.config.devDependencies[package.name] = requirementFor(package)
  writeTomlFromManifest(engine, tomlPath, package)

proc addPathDep*(engine: LanguageServerEngine, name: string) =
  let path = engine.paths.root / name
  addPackageFromManifest(engine, path / "gleam.toml", ManifestPackage(
    name: name, version: Version.new(1, 0, 0), buildTools: @["gleam"],
    source: ManifestPackageSource(kind: mpsLocal, vLocal: ManifestPackageSourceLocal(path: path))))

proc setupEngine*(io: LanguageServerTestIO): LanguageServerEngine =
  var config = defaultPackageConfig()
  config.name = lspTestRootPackageName
  newLanguageServerEngine(config, io.reporter, newFileSystemProxy(io), io.paths)

proc hexManifestPackage(name: string): ManifestPackage =
  ManifestPackage(name: name, version: Version.new(1, 0, 0), buildTools: @["gleam"],
    source: ManifestPackageSource(kind: mpsHex, vHex: ManifestPackageSourceHex()))

proc addHexPackage*(self: LanguageServerTestIO, name: string) =
  self.manifest.packages.add hexManifestPackage(name)

# -- `TestProject`: the project of a request test ------------------------------------

type
  TestProject* = object
    ## The modules of a test's project; `src` is the module `app`, where the
    ## cursor is.
    src*: string
    rootPackageModules*, dependencyModules*, testModules*, devModules*: seq[(string, string)]
    hexModules*, devHexModules*, indirectHexModules*: seq[(string, string)]
    packageModules*: seq[(string, seq[(string, string)])]
      ## Upstream a `HashMap`, so its order is not fixed; here the order the
      ## test added them in.

proc buildEngine*(self: TestProject, io: LanguageServerTestIO): LanguageServerEngine =
  io.addHexPackage("hex")
  for (name, code) in self.hexModules: discard io.hexDepModule("hex", name, code)
  for (name, code) in self.devHexModules: discard io.hexDepModule("dev_hex", name, code)
  for (name, code) in self.indirectHexModules: discard io.hexDepModule("indirect_hex", name, code)
  for (package, modules) in self.packageModules:
    io.addHexPackage(package)
    for (name, code) in modules: discard io.hexDepModule(package, name, code)

  result = setupEngine(io)

  # Add an external dependency and all its modules
  addPathDep(result, "dep")
  for (name, code) in self.dependencyModules: discard io.pathDepModule("dep", name, code)
  # Add all the modules belonging to the root package
  for (name, code) in self.rootPackageModules: discard io.srcModule(name, code)
  # Add all the test modules
  for (name, code) in self.testModules: discard io.testModule(name, code)
  # Add all the dev modules
  for (name, code) in self.devModules: discard io.devModule(name, code)

  for package in io.manifest.packages:
    let tomlPath = result.paths.buildPackagesPackageConfig(package.name)
    addPackageFromManifest(result, tomlPath, package)

  # Add an indirect dependency manifest
  writeTomlFromManifest(result, result.paths.buildPackagesPackageConfig("indirect_hex"),
                        hexManifestPackage("indirect_hex"))
  # Add a dev dependency
  addDevPackageFromManifest(result, result.paths.buildPackagesPackageConfig("dev_hex"),
                            hexManifestPackage("dev_hex"))

proc positionedWithIo*(self: TestProject): (LanguageServerEngine, LanguageServerTestIO) =
  ## Upstream `positioned_with_io`, without the position: the engine after the
  ## first compile, with the module `app` written last.
  let io = newLanguageServerTestIO()
  let engine = self.buildEngine(io)
  # Add the final module we're going to be positioning the cursor in.
  discard io.srcModule(lspTestRootPackageName, self.src)
  discard engine.compilePlease()
  (engine, io)
