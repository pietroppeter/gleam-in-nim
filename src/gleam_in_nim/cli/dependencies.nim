## port-part-of: compiler-cli/src/dependencies.rs
## (resolving and downloading Hex and path dependencies, `update`, `cleanup`,
## `parse_gleam_add_specifier`, `Untar`; not yet git dependencies, `list`,
## `tree` and `outdated`)
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
#
# Ported to Nim from the Gleam compiler, v1.19.2:
#   compiler-cli/src/dependencies.rs
#   compiler-cli/src/dependencies/dependency_manager.rs
#   compiler-cli/src/build.rs (`download_dependencies`)
#   compiler-cli/src/hex/auth.rs (`read_env_readonly_api_key`)
# https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-cli/src/dependencies.rs

## Downloading a project's dependencies: decide which version of every
## package the project needs (keeping the versions of `manifest.toml` that
## still hold), download the Hex ones into `build/packages`, link the path
## ones, and write down what was decided (`manifest.toml`,
## `build/packages/packages.toml`).
##
## How this differs from the Rust:
##
## - No `async` and no tokio: the requests go one after the other.
## - The dependency manager of dependency_manager.rs is in this file: its
##   module and this one call each other.
## - Upstream's `HashMap`s give packages in no set order. Here they come
##   sorted by name: the resolved packages, the manifest's packages before
##   they are written (which sorts them anyway), and `packages.toml`, which
##   the reference writes in hash order.
## - Git dependencies are not ported yet: a project that has one fails with
##   an error that says so.
## - `tracing` lines are not ported.
import std/[algorithm, monotimes, options, os, sequtils, sets, strutils, tables, times]
import ../[build, config, dependency, error, hex, io, manifest, paths, requirement, toml_de,
           xxh3]
import ../config/stale_package_remover
import ../toml except Error
import ../build/telemetry
import ../build/package_loader/gleam_file
import ../io/tar_http
import ./[build_lock, fs, http, text_layout]
import ./config as cliconfig

type Untar* = ref object of TarUnpacker

proc newUntar*(): Untar = Untar()

method ioResultEntries*(self: Untar, archive: Archive): Archive = archive.entries

method ioResultUnpack*(self: Untar, path: string, archive: Archive) = archive.unpack(path)

type
  UseManifest* = enum
    umYes, umNo
  CheckMajorVersions* = enum
    cmvYes, cmvNo

proc readEnvReadonlyApiKey*(): Option[Credentials] =
  ## hex/auth.rs: the API key of `HEXPM_READ_API_KEY`, when it is set.
  let apiKey = getEnv("HEXPM_READ_API_KEY").strip
  if apiKey.len == 0: none(Credentials)
  else: some(Credentials(kind: cApiKey, value: apiKey))

proc fail(error: Error) {.noreturn.} = raise compileFailure(error)

func join(base, path: string): string =
  ## `Utf8Path::join`: an absolute `path` replaces `base`.
  if path.isAbsolute: path else: base / path

proc fileIoFailure(kind: FileKind, act: FileIoActionKind, path, cause: string) {.noreturn.} =
  fail Error(kind: ekFileIo, vFileIo: FileIoError(kind: kind, action: action(act), path: path,
                                                  cause: other(cause)))

template duplicateChecked(body: untyped): untyped =
  ## `?` on `all_direct_dependencies`: `Error::DuplicateDependency`.
  try: body
  except DuplicateDependency as error:
    fail Error(kind: ekDuplicateDependency, vDuplicateDependency: error.packageName)

# --- The manifest on the disc ---------------------------------------------------------

proc readManifestFromDisc*(paths: ProjectPaths): Manifest =
  let manifestPath = paths.manifest
  let toml = withFileIo(fs.read(manifestPath))
  let parsed = parseManifest(toml)
  if not parsed.isOk: fileIoFailure(fkFile, fiaParse, manifestPath, $parsed.error)
  parsed.value

proc writeManifestToDisc*(paths: ProjectPaths, manifest: Manifest) =
  withFileIo(fs.write(paths.manifest, manifest.toToml(paths.root)))

# --- build/packages/packages.toml ----------------------------------------------------

type
  GitState* = object
    commit*: string
    path*: Option[string]

  LocalPackages* = object
    ## What `build/packages` holds: the version of every package, and the
    ## commit and path of the git ones (a git package can move to a new
    ## commit without changing its version).
    packages*: OrderedTable[string, Version]
    git*: OrderedTable[string, GitState]

proc readGitState(v: Value): GitState =
  var state = GitState()
  discard readStruct(v, StructSpec(expecting: "struct GitState",
                                   fields: @[field("commit"), field("path", fkDefault)]),
    proc (i: int, value: Value) =
      if i == 0: state.commit = readStr(value)
      else: state.path = some(readStr(value, "a UTF-8 path string")))
  state

proc readLocalPackages(v: Value): LocalPackages =
  var local = LocalPackages()
  discard readStruct(v, StructSpec(expecting: "struct LocalPackages",
                                   fields: @[field("packages"), field("git", fkDefault)]),
    proc (i: int, value: Value) =
      if i == 0: local.packages = readMapWithPackageNameKeys(value, readVersion)
      else:
        readMap(value, "a map", key, item):
          local.git[key.value] = readGitState(item))
  local

proc parseLocalPackages*(input: string): FromStrResult[LocalPackages] =
  fromStr(input, readLocalPackages)

proc toToml*(self: LocalPackages): string =
  ## As `toml::to_string` writes it, with the keys sorted.
  result = "[packages]\n"
  var names = toSeq(self.packages.keys)
  names.sort()
  for name in names:
    result.add name & " = \"" & $self.packages[name] & "\"\n"
  var gitNames = toSeq(self.git.keys)
  gitNames.sort()
  if gitNames.len == 0:
    result.add "\n[git]\n"
  for name in gitNames:
    let state = self.git[name]
    result.add "\n[git." & name & "]\ncommit = \"" & state.commit & "\"\n"
    if state.path.isSome: result.add "path = \"" & state.path.get & "\"\n"

proc readFromDisc*(T: typedesc[LocalPackages], paths: ProjectPaths): LocalPackages =
  let path = paths.buildPackagesToml
  if not fileExists(path): return LocalPackages()
  let parsed = parseLocalPackages(withFileIo(fs.read(path)))
  if not parsed.isOk: fileIoFailure(fkFile, fiaParse, path, $parsed.error)
  parsed.value

proc writeToDisc*(self: LocalPackages, paths: ProjectPaths) =
  withFileIo(fs.write(paths.buildPackagesToml, self.toToml))

proc fromManifest*(T: typedesc[LocalPackages], manifest: Manifest): LocalPackages =
  for p in manifest.packages:
    result.packages[p.name] = p.version
    if p.source.kind == mpsGit:
      result.git[p.name] = GitState(commit: p.source.vGit.commit, path: p.source.vGit.path)

proc extraLocalPackages*(self: LocalPackages, manifest: Manifest): seq[(string, Version)] =
  ## The packages on the disc that the manifest does not have at that version.
  for name, version in self.packages:
    var found = false
    for p in manifest.packages:
      if p.name == name and p.version == version: found = true
    if not found: result.add (name, version)

proc hasFresh(self: LocalPackages, package: ManifestPackage): bool =
  case package.source.kind
  of mpsGit:
    if package.name notin self.git: return false
    let state = self.git[package.name]
    state.commit == package.source.vGit.commit and state.path == package.source.vGit.path
  of mpsHex, mpsLocal:
    package.name in self.packages and self.packages[package.name] == package.version

proc missingLocalPackages*(self: LocalPackages, manifest: Manifest,
                           root: string): seq[ManifestPackage] =
  ## The packages to download: not the root package, not the local ones (their
  ## sources are used where they are), not those already on the disc.
  for p in manifest.packages:
    if p.name != root and not p.isLocal and not self.hasFresh(p):
      result.add p

# --- Have the requirements changed? -----------------------------------------------------

proc sameRequirements(requirement1: Requirement, requirement2: Option[Requirement],
                      rootPath: string): bool =
  if requirement2.isNone: return false
  let requirement2 = requirement2.get
  if requirement1.kind == rkPath and requirement2.kind == rkPath:
    let left = withFileIo(fs.canonicalise(rootPath.join(requirement1.vPath.path)))
    let right = withFileIo(fs.canonicalise(rootPath.join(requirement2.vPath.path)))
    return left == right
  requirement1 == requirement2

proc isSameRequirements*(requirements1, requirements2: OrderedTable[string, Requirement],
                         rootPath: string): bool =
  if requirements1.len != requirements2.len: return false
  for key, requirement1 in requirements1:
    let requirement2 =
      if key in requirements2: some(requirements2[key]) else: none(Requirement)
    if not sameRequirements(requirement1, requirement2, rootPath): return false
  true

proc pathDependencyConfigsUnchanged*(requirements: OrderedTable[string, Requirement],
                                     paths: ProjectPaths): bool =
  ## True when the `gleam.toml` of no path dependency changed since the last
  ## resolution: a changed one may require other packages. Every one is
  ## fingerprinted, even after a change is found, so that the next run does
  ## not resolve again for the others. (Path dependencies of path
  ## dependencies are not checked, upstream neither.)
  result = true
  for name, requirement in requirements:
    if requirement.kind != rkPath: continue
    let configPath = paths.pathDependencyGleamTomlPath(requirement.vPath.path)
    let fingerprintPath = paths.dependencyGleamTomlFingerprintPath(name)

    # the times first, to hash only when needed
    if fileExists(fingerprintPath):
      let configTime = withFileIo(fs.modificationTime(configPath))
      let fingerprintTime = withFileIo(fs.modificationTime(fingerprintPath))
      if configTime <= fingerprintTime: continue

    let configText = withFileIo(fs.read(configPath))
    let currentFingerprint = newSourceFingerprint(configText).toNumericalString

    if not fileExists(fingerprintPath):
      # the first time this dependency is checked
      withFileIo(fs.write(fingerprintPath, currentFingerprint))
      result = false
      continue

    if withFileIo(fs.read(fingerprintPath)) != currentFingerprint:
      withFileIo(fs.write(fingerprintPath, currentFingerprint))
      result = false

# --- Packages provided by path (and, later, git) -------------------------------------------

type
  ProvidedPackageSourceKind* = enum
    ppsGit, ppsLocal
  ProvidedPackageSource* = object
    case kind*: ProvidedPackageSourceKind
    of ppsGit:
      repo*, commit*: string
      gitPath*: Option[string]
    of ppsLocal:
      path*: string

  ProvidedPackage* = object
    version*: Version
    source*: ProvidedPackageSource
    requirements*: OrderedTable[string, Range]

proc `==`(a, b: ProvidedPackageSource): bool =
  ## Two local sources are the same when they are the same directory.
  if a.kind != b.kind: return false
  case a.kind
  of ppsLocal:
    try: sameFile(a.path, b.path)
    except OSError: false
  of ppsGit: a.repo == b.repo and a.commit == b.commit and a.gitPath == b.gitPath

proc toToml(self: ProvidedPackageSource): string =
  case self.kind
  of ppsGit:
    if self.gitPath.isSome:
      "{ repo: \"" & self.repo & "\", commit: \"" & self.commit & "\", path: \"" &
        self.gitPath.get & "\" }"
    else: "{ repo: \"" & self.repo & "\", commit: \"" & self.commit & "\" }"
  of ppsLocal: "{ path: \"" & self.path & "\" }"

proc toManifestPackageSource(self: ProvidedPackageSource): ManifestPackageSource =
  case self.kind
  of ppsGit:
    ManifestPackageSource(kind: mpsGit, vGit: ManifestPackageSourceGit(
      repo: self.repo, commit: self.commit, path: self.gitPath))
  of ppsLocal:
    ManifestPackageSource(kind: mpsLocal, vLocal: ManifestPackageSourceLocal(path: self.path))

proc toHexPackage*(self: ProvidedPackage, name: string): Package =
  var requirements: Table[string, Dependency]
  for dependency, range in self.requirements:
    requirements[dependency] = Dependency(requirement: range, optional: false)
  Package(name: name, repository: "local", releases: @[
    Release(version: self.version, requirements: requirements)])

proc toManifestPackage*(self: ProvidedPackage, name: string): ManifestPackage =
  result = ManifestPackage(name: name, version: self.version, buildTools: @["gleam"],
                           source: self.source.toManifestPackageSource)
  for dependency in self.requirements.keys: result.requirements.add dependency
  result.requirements.sort()

proc exactRange(version: Version): Range =
  let parsed = Range.new("== " & $version)
  doAssert parsed.isOk, "== {version} should be a valid range"
  parsed.value

proc gitNotPorted(name: string) {.noreturn.} =
  fail Error(kind: ekShellCommand, vShellCommand: ErrorShellCommand(program: "git",
    reason: ShellCommandFailureReason(kind: scfrShellCommandError,
      vShellCommandError: "The port does not download git dependencies yet (" & name & ")\n")))

proc provideLocalPackage*(packageName, packagePath, parentPath: string, projectPaths: ProjectPaths,
                         provided: var OrderedTable[string, ProvidedPackage],
                         parents: var seq[string]): Range

proc providePackage*(packageName, packagePath: string, source: ProvidedPackageSource,
                    projectPaths: ProjectPaths,
                    provided: var OrderedTable[string, ProvidedPackage],
                    parents: var seq[string]): Range =
  ## Adds the Gleam project at `packagePath` to the provided packages, and
  ## its own path dependencies with it.
  if packageName in parents:
    # a cycle: the packages from the last time this one was seen
    var lastCycle: seq[string]
    for i in countdown(parents.high, 0):
      if parents[i] == packageName: break
      lastCycle.insert(parents[i], 0)
    lastCycle.add packageName
    fail Error(kind: ekPackageCycle, vPackageCycle: lastCycle)
  if packageName in provided:
    let package = provided[packageName]
    if package.source == source:
      # already provided from this source
      return exactRange(package.version)
    fail Error(kind: ekProvidedDependencyConflict, vProvidedDependencyConflict:
      ErrorProvidedDependencyConflict(package: packageName, source1: source.toToml,
                                      source2: package.source.toToml))
  let config = readConfig(packagePath / "gleam.toml")
  if config.name != packageName:
    fail Error(kind: ekWrongDependencyProvided, vWrongDependencyProvided:
      ErrorWrongDependencyProvided(expected: packageName, path: packagePath, found: config.name))
  var requirements = initOrderedTable[string, Range]()
  parents.add packageName
  for name, requirement in config.dependencies:
    let version = case requirement.kind
      of rkHex: requirement.vHex.version
      of rkPath:
        case source.kind
        of ppsGit: gitNotPorted(name)
        of ppsLocal:
          provideLocalPackage(name, requirement.vPath.path, packagePath, projectPaths,
                              provided, parents)
      of rkGit: gitNotPorted(name)
    requirements[name] = version
  discard parents.pop()
  provided[config.name] = ProvidedPackage(version: config.version, source: source,
                                          requirements: requirements)
  exactRange(config.version)

proc provideLocalPackage*(packageName, packagePath, parentPath: string, projectPaths: ProjectPaths,
                         provided: var OrderedTable[string, ProvidedPackage],
                         parents: var seq[string]): Range =
  let packagePath =
    if packagePath.isAbsolute: packagePath
    else: withFileIo(fs.canonicalise(parentPath.join(packagePath)))
  providePackage(packageName, packagePath, ProvidedPackageSource(kind: ppsLocal, path: packagePath),
                 projectPaths, provided, parents)

# --- Unlocking ---------------------------------------------------------------------------

proc findDepsToUnlock(package: ManifestPackage, locked: OrderedTable[string, Version],
                      manifest: Manifest): seq[string] =
  ## The dependencies of `package` that are locked, not required by the
  ## root, and not required by any other locked package.
  for dep in package.requirements:
    if dep notin locked or dep in manifest.requirements: continue
    var requiredElsewhere = false
    for p in manifest.packages:
      if p.name in locked and dep in p.requirements: requiredElsewhere = true
    if not requiredElsewhere: result.add dep

proc unlockPackages*(locked: var OrderedTable[string, Version], packagesToUnlock: openArray[string],
                     manifest: Option[Manifest]) =
  ## Unlocks the packages, and (with a manifest) their dependencies that
  ## nothing else needs.
  if manifest.isSome:
    let manifest = manifest.get
    var toUnlock = @packagesToUnlock
    while toUnlock.len > 0:
      let packageName = toUnlock.pop()
      if packageName in locked:
        locked.del packageName
        for p in manifest.packages:
          if p.name == packageName:
            toUnlock.add findDepsToUnlock(p, locked, manifest)
            break
  else:
    for packageName in packagesToUnlock: locked.del packageName

# --- Hex ---------------------------------------------------------------------------------

proc httpErrorText(error: Error): string =
  ## `Error`'s `Display`, for the errors sending a request raises.
  case error.kind
  of ekHttp: error.vHttp
  else: $error.kind

proc newPackageFetcher*(http: HttpClient, credentials: Option[Credentials]): PackageFetcher =
  ## Asks the Hex repository about a package, once: the answers are kept.
  var cache = newTable[string, Package]()
  result = proc (package: string): Package {.closure, raises: [PackageFetchError].} =
    if package in cache:
      try: return cache[package]
      except KeyError: discard
    let request = repositoryV2GetPackageRequest(package, credentials, newConfig())
    var response: HttpResponse
    try:
      response = http.send(request)
    except CompileFailure as failure:
      raise fetchError(httpErrorText(failure.error))
    except Exception as error: # a method may raise anything, as far as Nim knows
      raise fetchError(error.msg)
    try:
      result = repositoryV2GetPackageResponse(response, hexpmPublicKey)
    except ApiError as error:
      if error.kind == aeNotFound: raise notFoundError(package)
      raise (ref PackageFetchError)(kind: pfeApiError, msg: error.msg)
    except Exception as error:
      raise fetchError(error.msg)
    cache[package] = result

type VerifiedRelease* = object
  ## What the signed registry says about a resolved Hex release.
  outerChecksum*: seq[uint8]
  requirements*: seq[string]

proc resolutionError(message: string) {.noreturn.} =
  fail Error(kind: ekDependencyResolution, vDependencyResolution: DependencyError(
    kind: deDependencyResolutionError, vDependencyResolutionError: message))

proc verifiedReleases*(packageFetcher: PackageFetcher, resolved: seq[(string, Version)],
                      provided: OrderedTable[string, ProvidedPackage]): Table[string, VerifiedRelease] =
  ## The checksum and requirements of each resolved Hex release, from the
  ## registry records whose signatures were checked while resolving.
  for (name, version) in resolved:
    if name in provided: continue
    var package: Package
    try: package = packageFetcher(name)
    except PackageFetchError as error: resolutionError(error.msg)
    var found = false
    for release in package.releases:
      if release.version == version:
        found = true
        if release.outerChecksum.len == 0:
          resolutionError("The signed registry metadata for " & name & "@" & $version &
                          " did not include a checksum")
        var requirements: seq[string]
        for requirement in release.requirements.keys: requirements.add requirement
        result[name] = VerifiedRelease(outerChecksum: release.outerChecksum,
                                       requirements: requirements)
        break
    if not found:
      resolutionError("The signed registry metadata for " & name &
                      " did not include the release " & $version)

proc hexManifestPackage*(name: string, version: Version, verified: VerifiedRelease,
                        meta: ReleaseMeta): ManifestPackage =
  ManifestPackage(name: name, version: version, otpApp: some(meta.app),
    buildTools: meta.buildTools, requirements: verified.requirements,
    source: ManifestPackageSource(kind: mpsHex, vHex: ManifestPackageSourceHex(
      outerChecksum: Base16Checksum(bytes: verified.outerChecksum))))

proc lookupHexPackage(name: string, version: Version, verified: VerifiedRelease,
                      credentials: Option[Credentials], http: HttpClient): ManifestPackage =
  let release = getPackageRelease(name, version, credentials, newConfig(), http)
  hexManifestPackage(name, version, verified, release.meta)

# --- Printing versions -------------------------------------------------------------------

proc formatVersions(versions: PackageVersionDiffs): seq[seq[string]] =
  for name, (current, latest) in versions: result.add @[name, $current, $latest]
  result.sort(proc (a, b: seq[string]): int =
    for i in 0 ..< min(a.len, b.len):
      result = cmp(a[i], b[i])
      if result != 0: return
    result = cmp(a.len, b.len))

proc prettyPrintMajorVersionsAvailable*(versions: PackageVersionDiffs): string =
  "\nThe following dependencies have new major versions available:\n\n" &
    spaceTable(["Package", "Current", "Latest"], formatVersions(versions))

# --- The dependency manager (dependency_manager.rs) ----------------------------------------

type
  DependencyManagerConfig* = object
    useManifest*: UseManifest
      ## `umNo`: the manifest is not read, so the latest versions are
      ## resolved, not the locked ones.
    checkMajorVersions*: CheckMajorVersions
      ## `cmvYes`: say which direct dependencies have a new major version
      ## that their requirements keep out.

  DependencyManager* = object
    packageFetcher: PackageFetcher
    http: HttpClient
    mode: Mode
    useManifest: UseManifest
    telemetry: Telemetry
    checkMajorVersions: CheckMajorVersions

proc intoDependencyManager*(self: DependencyManagerConfig, packageFetcher: PackageFetcher,
                            http: HttpClient, telemetry: Telemetry,
                            mode: Mode): DependencyManager =
  DependencyManager(packageFetcher: packageFetcher, http: http, telemetry: telemetry, mode: mode,
                    useManifest: self.useManifest, checkMajorVersions: self.checkMajorVersions)

proc ensurePackagesExistLocally*(manifest: Manifest, packages: openArray[string]) =
  ## Fails unless every package is in the manifest.
  var missing: seq[string]
  for name in packages:
    var found = false
    for p in manifest.packages:
      if p.name == name: found = true
    if not found: missing.add name
  if missing.len > 0:
    fail Error(kind: ekPackagesToUpdateNotExist, vPackagesToUpdateNotExist: missing)

proc performVersionResolution(self: DependencyManager, projectPaths: ProjectPaths,
                              config: PackageConfig, manifest: Option[Manifest],
                              packagesToUpdate: seq[string]): Manifest =
  self.telemetry.resolvingPackageVersions()
  let dependencies = duplicateChecked(config.dependenciesFor(self.mode))
  var locked = duplicateChecked(config.locked(manifest))
  if packagesToUpdate.len > 0:
    unlockPackages(locked, packagesToUpdate, manifest)

  # the packages provided by path instead of downloaded from Hex, and what
  # the project itself requires
  var provided = initOrderedTable[string, ProvidedPackage]()
  var rootRequirements: seq[(string, Range)]
  for name, requirement in dependencies:
    var parents: seq[string]
    let version = case requirement.kind
      of rkHex: requirement.vHex.version
      of rkPath:
        provideLocalPackage(name, requirement.vPath.path, projectPaths.root, projectPaths,
                            provided, parents)
      of rkGit: gitNotPorted(name)
    rootRequirements.add (name, version)

  var providedHexPackages: Table[string, Package]
  for name, package in provided: providedHexPackages[name] = package.toHexPackage(name)

  var lockedTable: Table[string, Version]
  for name, version in locked: lockedTable[name] = version
  let resolution = resolveVersions(self.packageFetcher, providedHexPackages, config.name,
                                   rootRequirements, lockedTable)
  if not resolution.ok:
    fail Error(kind: ekDependencyResolution, vDependencyResolution: resolution.error)
  var resolved: seq[(string, Version)]
  for name, version in resolution.versions: resolved.add (name, version)
  resolved.sort(proc (a, b: (string, Version)): int = cmp(a[0], b[0]))

  let verified = verifiedReleases(self.packageFetcher, resolved, provided)

  # Hex packages take their OTP application and build tools from the API;
  # local packages are described by their own gleam.toml
  let credentials = readEnvReadonlyApiKey()
  var packages: seq[ManifestPackage]
  for (name, version) in resolved:
    if name in provided:
      packages.add provided[name].toManifestPackage(name)
    else:
      packages.add lookupHexPackage(name, version, verified[name], credentials, self.http)
  Manifest(packages: packages, requirements: duplicateChecked(config.allDirectDependencies))

proc resolveVersions*(self: DependencyManager, paths: ProjectPaths, config: PackageConfig,
                      packagesToUpdate: seq[string]): Resolved =
  ## The versions of every dependency. With `useManifest = umNo` it resolves
  ## them all again, whatever the manifest locks.
  if not fileExists(paths.manifest):
    # no manifest: all there is to do is resolve
    let manifest = self.performVersionResolution(paths, config, none(Manifest), @[])
    ensurePackagesExistLocally(manifest, packagesToUpdate)
    return Resolved.allAdded(manifest)

  let existingManifest = readManifestFromDisc(paths)
  ensurePackagesExistLocally(existingManifest, packagesToUpdate)

  var requirementsChanged = true
  var manifestForResolver = none(Manifest)
  case self.useManifest
  of umNo: discard
  of umYes:
    let configDependencies = duplicateChecked(config.allDirectDependencies)
    let same = isSameRequirements(existingManifest.requirements, configDependencies, paths.root)
    # the same requirements always resolve to the versions of the manifest
    if packagesToUpdate.len == 0 and same and
        pathDependencyConfigsUnchanged(configDependencies, paths):
      return Resolved.noChange(existingManifest)
    # otherwise the manifest informs the resolution
    requirementsChanged = not same
    manifestForResolver = some(existingManifest)

  let newManifest = self.performVersionResolution(paths, config, manifestForResolver,
                                                  packagesToUpdate)
  Resolved(packageChanges: PackageChanges.betweenManifests(existingManifest, newManifest),
           manifest: newManifest, requirementsChanged: requirementsChanged)

proc removeUnusedGitClones*(paths: ProjectPaths, manifest: Manifest)

proc gitRepoDirName*(repo: string): string =
  ## The directory of a repository's clone in `build/git`: its name and a hash.
  var trimmed = repo
  while trimmed.endsWith('/'): trimmed.setLen(trimmed.len - 1)
  while trimmed.endsWith(".git"): trimmed.setLen(trimmed.len - 4)
  var name = trimmed
  for i in countdown(trimmed.high, 0):
    if trimmed[i] in {'/', ':', '\\'}:
      name = trimmed[i + 1 .. ^1]
      break
  if name.len == 0: name = "repo"
  name & "-" & toHex(xxh3x64(repo)).toLowerAscii

proc removeExtraPackages*(paths: ProjectPaths, local: LocalPackages, manifest: Manifest,
                          telemetry: Telemetry) =
  ## Deletes the packages no longer required, and their build artefacts.
  let guards = lockAllBuild(paths, telemetry)
  defer:
    for guard in guards: guard.release()
  for (packageName, version) in local.extraLocalPackages(manifest):
    let path = paths.buildPackagesPackage(packageName)
    if dirExists(path) or fileExists(path):
      withFileIo(fs.deleteDirectory(path))
    for mode in Mode:
      for target in Target:
        var name = packageName
        for p in manifest.packages:
          if p.name == packageName:
            name = p.applicationName
            break
        let path = paths.buildDirectoryForPackage(mode, target, name)
        if dirExists(path) or fileExists(path):
          withFileIo(fs.deleteDirectory(path))
  removeUnusedGitClones(paths, manifest)

proc removeUnusedGitClones*(paths: ProjectPaths, manifest: Manifest) =
  let gitDirectory = paths.buildGitDirectory
  if not dirExists(gitDirectory): return
  var expected: HashSet[string]
  for p in manifest.packages:
    if p.source.kind == mpsGit and p.source.vGit.path.isSome:
      expected.incl gitRepoDirName(p.source.vGit.repo)
  for entry in withFileIo(fs.readDir(gitDirectory)):
    if entry.extractFilename notin expected:
      withFileIo(fs.deleteDirectory(entry))

proc addMissingPackages(paths: ProjectPaths, fsio: FileSystem, manifest: Manifest,
                        local: LocalPackages, projectName: string, telemetry: Telemetry,
                        http: HttpClient) =
  let missing = local.missingLocalPackages(manifest, projectName)
  var missingHex, missingGit: seq[ManifestPackage]
  for p in missing:
    if p.isGit: missingGit.add p
    elif p.isHex: missingHex.add p
  if missingHex.len == 0 and missingGit.len == 0: return
  let downloader = newDownloader(fsio, fsio, http, newUntar(), readEnvReadonlyApiKey(), paths)
  let start = getMonoTime()
  telemetry.downloadingPackage("packages")
  downloader.downloadHexPackages(missingHex, projectName)
  for p in missingGit: gitNotPorted(p.name)
  telemetry.packagesDownloaded(start, missingHex.len + missingGit.len)

proc resolveAndDownloadVersions*(self: DependencyManager, paths: ProjectPaths,
                                 newPackage: Option[(seq[(string, Requirement)], bool)],
                                 packagesToUpdate: seq[string]): Manifest =
  # before taking the build lock, so that no build directory is made where
  # there is no gleam.toml
  ensureConfigExists(paths)
  let guard = BuildLock.newPackages(paths).lock(self.telemetry)
  defer: guard.release()
  let fsio = newProjectIO()

  var config = readConfig(paths.rootConfig)
  let projectName = config.name

  # the packages to add, if any (`gleam add`)
  if newPackage.isSome:
    let (packagesToAdd, dev) = newPackage.get
    if not dev:
      var alreadyDev: seq[string]
      for (package, requirement) in packagesToAdd:
        if package in config.devDependencies: alreadyDev.add package
        else: config.dependencies[package] = requirement
      if alreadyDev.len > 0:
        fail Error(kind: ekAddedDependenciesAreAlreadyDevDependencies,
                   vAddedDependenciesAreAlreadyDevDependencies: alreadyDev)
    else:
      var alreadyRegular: seq[string]
      for (package, requirement) in packagesToAdd:
        if package in config.dependencies:
          # the same requirement again changes nothing (`gleam add wibble@1`,
          # then `gleam add wibble@1 --dev`); another is an error
          if config.dependencies[package] != requirement: alreadyRegular.add package
        else:
          config.devDependencies[package] = requirement
      if alreadyRegular.len > 0:
        fail Error(kind: ekAddedDevDependenciesAreAlreadyDependencies,
                   vAddedDevDependenciesAreAlreadyDependencies: alreadyRegular)

  let resolved = self.resolveVersions(paths, config, packagesToUpdate)
  let local = LocalPackages.readFromDisc(paths)

  # packages no longer required, after a change of gleam.toml
  removeExtraPackages(paths, local, resolved.manifest, self.telemetry)

  # from Hex to the global cache, and into build/packages
  addMissingPackages(paths, fsio, resolved.manifest, local, projectName, self.telemetry, self.http)

  if resolved.anyChanges:
    writeManifestToDisc(paths, resolved.manifest)
  LocalPackages.fromManifest(resolved.manifest).writeToDisc(paths)

  self.telemetry.resolvedPackageVersions(resolved.packageChanges)

  if self.checkMajorVersions == cmvYes:
    let available = checkForMajorVersionUpdates(resolved.manifest, self.packageFetcher)
    if available.len > 0:
      stderr.write prettyPrintMajorVersionsAvailable(available) & "\n"
  resolved.manifest

# --- The commands -------------------------------------------------------------------------

proc resolveAndDownload*(paths: ProjectPaths, telemetry: Telemetry,
                         newPackage: Option[(seq[(string, Requirement)], bool)],
                         packagesToUpdate: seq[string],
                         config: DependencyManagerConfig,
                         http: HttpClient = nil): Manifest =
  ## Resolves the versions of the dependencies and downloads them. `http` is
  ## the HTTPS client of the command line unless a test gives another.
  let http = if http.isNil: HttpClient(newHttpClient()) else: http
  let packageFetcher = newPackageFetcher(http, readEnvReadonlyApiKey())
  let manager = config.intoDependencyManager(packageFetcher, http, telemetry, mdDev)
  manager.resolveAndDownloadVersions(paths, newPackage, packagesToUpdate)

proc downloadDependencies*(paths: ProjectPaths, telemetry: Telemetry): Manifest =
  ## build.rs `download_dependencies`: what `gleam build` and the other
  ## commands call first.
  resolveAndDownload(paths, telemetry, none((seq[(string, Requirement)], bool)), @[],
    DependencyManagerConfig(useManifest: umYes, checkMajorVersions: cmvNo))

proc update*(paths: ProjectPaths, packages: seq[string], telemetry: Telemetry) =
  ## `gleam update [PACKAGES]`: all packages to their latest allowed version,
  ## or only the ones named.
  let useManifest = if packages.len == 0: umNo else: umYes
  discard resolveAndDownload(paths, telemetry, none((seq[(string, Requirement)], bool)),
    packages, DependencyManagerConfig(useManifest: useManifest, checkMajorVersions: cmvYes))

proc removeExtraRequirements*(config: PackageConfig, manifest: var Manifest) =
  ## Drops from the manifest the requirements gleam.toml no longer has, and
  ## the packages only they needed.
  proc isExtra(name: string): bool =
    name notin config.devDependencies and name notin config.dependencies
  # a requirement that is also another package's dependency is not unlocked
  # by force: it goes when the packages that need it go
  var extraRequirements: seq[string]
  for name in manifest.requirements.keys:
    var unlockable = true
    for p in manifest.packages:
      if name in p.requirements: unlockable = false
    if isExtra(name) and unlockable: extraRequirements.add name
  var kept = initOrderedTable[string, Requirement]()
  for name, requirement in manifest.requirements:
    if not isExtra(name): kept[name] = requirement
  manifest.requirements = kept
  var locked = duplicateChecked(config.locked(some(manifest)))
  unlockPackages(locked, extraRequirements, some(manifest))
  var packages: seq[ManifestPackage]
  for p in manifest.packages:
    if p.name in locked: packages.add p
  manifest.packages = packages

proc cleanup*(paths: ProjectPaths, telemetry: Telemetry): Manifest =
  ## Removes from manifest.toml the requirements and packages that gleam.toml
  ## no longer has (`gleam remove`).
  ensureConfigExists(paths)
  let guard = BuildLock.newPackages(paths).lock(telemetry)
  defer: guard.release()

  let config = readRootConfig(paths)
  let oldManifest = readManifestFromDisc(paths)
  var manifest = oldManifest
  removeExtraRequirements(config, manifest)

  let local = LocalPackages.readFromDisc(paths)
  removeExtraPackages(paths, local, manifest, telemetry)

  writeManifestToDisc(paths, manifest)
  LocalPackages.fromManifest(manifest).writeToDisc(paths)

  let changes = PackageChanges.betweenManifests(oldManifest, manifest)
  telemetry.resolvedPackageVersions(changes)

  # a removed dependency still imported would otherwise build, and crash
  # at run time: clean the root package's build cache
  if changes.anyChanges:
    for mode in Mode:
      for target in Target:
        let lock = BuildLock.newTarget(paths, mode, target).lock(telemetry)
        defer: lock.release()
        let directory = paths.buildDirectoryForPackage(mode, target, config.name)
        if dirExists(directory) or fileExists(directory):
          withFileIo(fs.deleteDirectory(directory))
  manifest

proc invalidVersionFormat(input, error: string) {.noreturn.} =
  fail Error(kind: ekInvalidVersionFormat, vInvalidVersionFormat:
    ErrorInvalidVersionFormat(input: input, error: error))

proc parseGleamAddSpecifier*(package: string): (string, Requirement) =
  ## `wibble`, `wibble@1`, `wibble@1.2` or `wibble@1.2.3`, as `gleam add`
  ## takes them.
  let at = package.find('@')
  if at < 0:
    # the latest version available
    return (package, Requirement.hex(">= 0.0.0").get)
  let name = package[0 ..< at]
  let version = package[at + 1 .. ^1]
  let parts = version.split('.')
  let major = parts[0]
  let minor = if parts.len > 1: parts[1] else: "0"
  # the next major version is the bound
  var num: int
  try:
    if major.len == 0 or major[0] notin {'0' .. '9', '+'}: raise newException(ValueError, "")
    num = parseInt(major)
    if num < 0: raise newException(ValueError, "")
  except ValueError:
    invalidVersionFormat(version, "Failed to parse semantic major version as integer")
  let maxVer = $(num + 1) & ".0.0"
  let range = case parts.len
    of 1, 2: ">= " & major & "." & minor & ".0 and < " & maxVer
    of 3: version
    else:
      invalidVersionFormat(version, "Expected up to 3 numbers in version specifier " &
                                    "(MAJOR.MINOR.PATCH), found " & $parts.len)
  let requirement = Requirement.hex(range)
  if requirement.isNone:
    invalidVersionFormat(range, $Range.new(range).error)
  (name, requirement.get)
