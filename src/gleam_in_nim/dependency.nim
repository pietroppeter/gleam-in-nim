## port-of: compiler-core/src/dependency.rs
## port-status: draft
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
#
# Ported to Nim from the Gleam compiler, v1.19.2:
#   compiler-core/src/dependency.rs
# https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/dependency.rs
#
# Differences of form:
# - `PackageFetcher` is a closure, and `PackageFetchError` an exception it
#   raises: that is how the pubgrub port lets a provider fail (the crate's
#   `Self::Err`).
# - `resolve_versions` returns a `ResolveVersionsResult`. Its error is one of
#   the three variants of `crate::Error` that resolving raises
#   (`DependencyError` below); error.nim turns them into diagnostics.
# - The provider keeps its packages in a `ref` object: the crate needs a
#   `RefCell` because pubgrub hands it `&self`.

## Picking a version of every package a project needs: Gleam's side of the
## resolver. It turns what Hex says about packages into the questions pubgrub
## asks (`DependencyProvider`), and models optional requirements with an extra
## version, `Absent`.
import std/[algorithm, hashes, options, strutils, tables, unicode]
import ./hexpm
import ./version_ranges
import ./manifest
import ./pubgrub/solver
import ./rust_enum

export hexpm, solver

type
  PackageVersions* = Table[string, Version]

  PresenceKind* = enum
    pAbsent, pPresent

  Presence* = object
    ## A resolved package version, or `Absent` when the package is not part of
    ## the dependency tree at all.
    ##
    ## Hex's optional requirements do not pull a package in, they only
    ## constrain one that something else has already pulled in. pubgrub has no
    ## way to say "this package, if it is here at all", so absence is modelled
    ## as a version that only optional requirements admit. A package resolves
    ## to `Absent` exactly when every requirement on it was optional.
    case kind*: PresenceKind
    of pAbsent: discard
    of pPresent: vPresent*: Version

  PubgrubRange = Ranges[Presence]

func absent*(): Presence = Presence(kind: pAbsent)
func present*(version: Version): Presence = Presence(kind: pPresent, vPresent: version)

func cmp*(self, other: Presence): int =
  ## `Absent` sorts below every version.
  ##
  ## That ordering is what lets a requirement rule absence in or out.
  ## `to_presence_range` gives a mandatory requirement the lower bound
  ## `Bound::Excluded(Absent)`, which admits every version and nothing else.
  case self.kind
  of pAbsent:
    if other.kind == pAbsent: 0 else: -1
  of pPresent:
    if other.kind == pAbsent: 1 else: cmp(self.vPresent, other.vPresent)

func `==`*(a, b: Presence): bool =
  ## Derived `PartialEq`: unlike the order, it sees build metadata.
  a.kind == b.kind and (a.kind == pAbsent or a.vPresent == b.vPresent)
func `<`*(a, b: Presence): bool = cmp(a, b) < 0
func `<=`*(a, b: Presence): bool = cmp(a, b) <= 0

func hash*(self: Presence): Hash =
  case self.kind
  of pAbsent: hash(0)
  of pPresent: hash(self.vPresent)

func `$`*(self: Presence): string =
  case self.kind
  of pAbsent: "absent"
  of pPresent: $self.vPresent

func toPresenceBound(bound: Bound[Version], unbounded: Bound[Presence]): Bound[Presence] =
  case bound.kind
  of bkUnbounded: unbounded
  of bkIncluded: included(present(bound.vIncluded))
  of bkExcluded: excluded(present(bound.vExcluded))

func toPresenceRange*(range: Ranges[Version]): PubgrubRange =
  ## Lift a requirement over Hex versions into one over `Presence`.
  ##
  ## An unbounded lower end excludes `Absent`, so a mandatory requirement does
  ## not admit absence.
  result = empty[Presence]()
  for (lower, upper) in range:
    let lower = toPresenceBound(lower, excluded(absent()))
    let upper = toPresenceBound(upper, unbounded[Presence]())
    result = result.union(fromRangeBounds(lower, upper))

# --- Fetching packages ---------------------------------------------------------

type
  PackageFetchErrorKind* = enum
    pfeNotFoundError, pfeApiError, pfeFetchError

  PackageFetchError* = object of CatchableError
    ## The `Display` of each variant is the exception's `msg`.
    case kind*: PackageFetchErrorKind
    of pfeNotFoundError: package*: string
    of pfeApiError, pfeFetchError: discard

  PackageFetcher* = proc (package: string): Package {.closure, raises: [PackageFetchError].}

proc notFoundError*(package: string): ref PackageFetchError =
  (ref PackageFetchError)(kind: pfeNotFoundError, package: package,
    msg: "the package " & package & " was not found in the package repository")

proc fetchError*(error: string): ref PackageFetchError =
  (ref PackageFetchError)(kind: pfeFetchError, msg: error)

# --- The errors resolving raises --------------------------------------------------

type
  ResolutionFailure* = DerivationTree[string, Presence, string]
    ## Why resolution could not find a set of versions that satisfies
    ## everything.

  DependencyErrorKind* = enum
    deIncompatibleLockedVersion
    deDependencyResolutionNoSolution
    deDependencyResolutionError

  ErrorIncompatibleLockedVersion* = object of StructVariant
    error*: string
  ErrorDependencyResolutionNoSolution* = object of StructVariant
    rootPackageName*: string
    derivationTree*: ResolutionFailure

  DependencyError* = object
    ## The variants of `crate::Error` that `resolve_versions` returns.
    case kind*: DependencyErrorKind
    of deIncompatibleLockedVersion:
      vIncompatibleLockedVersion*: ErrorIncompatibleLockedVersion
    of deDependencyResolutionNoSolution:
      vDependencyResolutionNoSolution*: ErrorDependencyResolutionNoSolution
    of deDependencyResolutionError:
      vDependencyResolutionError*: string

  ResolveVersionsResult* = object
    case ok*: bool
    of true: versions*: PackageVersions
    of false: error*: DependencyError

func dependencyResolutionFailed(error: PubGrubError[string, Presence, string],
                                rootPackageName: string): DependencyError =
  ## Upstream: `Error::dependency_resolution_failed`.
  case error.kind
  of peNoSolution:
    DependencyError(kind: deDependencyResolutionNoSolution,
      vDependencyResolutionNoSolution: ErrorDependencyResolutionNoSolution(
        rootPackageName: rootPackageName, derivationTree: error.vNoSolution))
  of peErrorRetrievingDependencies:
    DependencyError(kind: deDependencyResolutionError, vDependencyResolutionError:
      "An error occurred while trying to retrieve dependencies of " & error.package &
      "@" & $error.version & ": " & error.source.msg)
  of peErrorChoosingVersion:
    DependencyError(kind: deDependencyResolutionError, vDependencyResolutionError:
      "An error occurred while choosing the version of " & error.choosingPackage &
      ": " & error.choosingSource.msg)

# --- The provider ------------------------------------------------------------------

type
  DependencyProvider* = ref object
    packages: Table[string, Package]
    remote: PackageFetcher
    locked: Table[string, Version]
    exactOnly: Table[string, Version]
      ## Map of packages where an exact version was requested
      ## We need this because by default pubgrub checks exact version by
      ## checking if a version is between the exact and the version 1 bump
      ## ahead. That default breaks on prerelease builds since a bump includes
      ## the whole patch.

  ReversePriority* = distinct int
    ## `Reverse<usize>`: the package with the fewest versions left goes first.

func `<`*(a, b: ReversePriority): bool = int(b) < int(a)
func `==`*(a, b: ReversePriority): bool = int(a) == int(b)

proc newDependencyProvider(remote: PackageFetcher, packages: Table[string, Package],
                           root: Package, locked: Table[string, Version],
                           exactOnly: Table[string, Version]): DependencyProvider =
  var packages = packages
  packages[root.name] = root
  DependencyProvider(packages: packages, locked: locked, remote: remote, exactOnly: exactOnly)

proc ensurePackageFetched(self: DependencyProvider, name: string) {.raises: [PackageFetchError].} =
  ## Download information about the package from the registry into the local
  ## store. Does nothing if the packages are already known.
  ##
  ## Package versions are sorted from newest to oldest, with all pre-releases
  ## at the end to ensure that a non-prerelease version will be picked first
  ## if there is one.
  if name notin self.packages:
    var package = self.remote(name)
    # Sort the packages from newest to oldest, pres after all others
    package.releases.sort(proc (a, b: Release): int = cmp(a.version, b.version))
    package.releases.reverse()
    var pre, norm: seq[Release]
    for release in package.releases:
      if release.version.isPre: pre.add release else: norm.add release
    package.releases = norm & pre
    self.packages[name] = package

proc getDependencies*(self: DependencyProvider, package: string, version: Presence):
    Dependencies[string, Presence, string] {.raises: [PackageFetchError].} =
  if version.kind == pAbsent:
    return available[string, Presence, string](@[])
  let version = version.vPresent

  self.ensurePackageFetched(package)
  var found = -1
  let releases = self.packages.getOrDefault(package).releases
  for i, release in releases:
    if release.version == version:
      found = i
      break
  if found < 0:
    return unavailable[string, Presence, string](package & "@" & $version & " is not available")
  let release = releases[found]

  # Only use retired versions if they have been locked
  if release.isRetired and not (package in self.locked and self.locked.getOrDefault(package) == version):
    return unavailable[string, Presence, string](package & "@" & $version & " is retired")

  let absent = singleton(absent())
  var deps: seq[(string, PubgrubRange)]
  for name, dependency in release.requirements:
    let requirement = toPresenceRange(dependency.requirement.toPubgrub)
    # Admitting absence is the whole of what makes a requirement optional.
    # pubgrub then intersects it with every other requirement on the package
    # in the same pass, so the outcome does not depend on the order packages
    # happen to be visited in.
    let range = if dependency.optional: requirement.union(absent) else: requirement
    deps.add (name, range)
  available[string, Presence, string](deps)

proc prioritize*(self: DependencyProvider, package: string, range: PubgrubRange,
                 packageConflictsCounts: PackageResolutionStatistics): ReversePriority =
  var count = 0
  if package in self.packages:
    for release in self.packages[package].releases:
      if range.contains(present(release.version)): inc count
  ReversePriority(count)

proc chooseVersion*(self: DependencyProvider, package: string, range: PubgrubRange):
    Option[Presence] {.raises: [PackageFetchError].} =
  # Nothing mandatory requires this package, so it stays out of the
  # dependency tree and never needs fetching.
  if range.contains(absent()):
    return some(absent())

  self.ensurePackageFetched(package)

  var potentialVersions: seq[Version]
  for release in self.packages.getOrDefault(package).releases:
    # if an exact version of a package is specified then we only want to
    # allow that version as available.
    if package in self.exactOnly and self.exactOnly.getOrDefault(package) != release.version: continue
    if range.contains(present(release.version)):
      potentialVersions.add release.version

  # Don't resolve to a pre-releaase package unless we *have* to
  var best = none(Version)
  for version in potentialVersions:
    if not version.isPre and (best.isNone or best.get <= version): best = some(version)
  if best.isNone:
    for version in potentialVersions:
      if best.isNone or best.get <= version: best = some(version)
  best.map(present)

# --- Resolving ------------------------------------------------------------------------

proc parseExactVersion*(ver: string): Option[Version] =
  ## If the string would parse to an exact version then return the version
  let version = unicode.strip(ver)
  # Version is exact if it starts with an explicit == or a number
  if version.startsWith("==") or (version.len > 0 and version[0] in Digits):
    let version = unicode.strip(version.replace("==", ""))
    let parsed = Version.parse(version)
    if parsed.isOk: some(parsed.value) else: none(Version)
  else:
    none(Version)

proc rootDependencies(baseRequirements: seq[(string, Range)], locked: Table[string, Version],
                      requirements: var Table[string, Dependency]): Option[DependencyError] =
  # Record all of the already locked versions as hard requirements
  for name, version in locked:
    requirements[name] = Dependency(optional: false, requirement: version.toRange)

  for (name, range) in baseRequirements:
    if name notin locked:
      # If the package was not already locked then we can use the specified
      # version requirement without modification.
      requirements[name] = Dependency(optional: false, requirement: range)
    else:
      # If the version was locked we verify that the requirement is compatible
      # with the locked version.
      let lockedVersion = locked[name]
      let compatible = range.toPubgrub.contains(lockedVersion)
      if not compatible:
        return some(DependencyError(kind: deIncompatibleLockedVersion,
          vIncompatibleLockedVersion: ErrorIncompatibleLockedVersion(error:
            name & " is specified with the requirement `" & $range &
            "`, but it is locked to " & $lockedVersion & ", which is incompatible.")))
  none(DependencyError)

proc resolveVersions*(packageFetcher: PackageFetcher, providedPackages: Table[string, Package],
                      rootName: string, dependencies: seq[(string, Range)],
                      locked: Table[string, Version]): ResolveVersionsResult =
  let rootVersion = Version.new(0, 0, 0)
  var requirements: Table[string, Dependency]
  let failed = rootDependencies(dependencies, locked, requirements)
  if failed.isSome:
    return ResolveVersionsResult(ok: false, error: failed.get)

  # Creating a map of all the required packages that have exact versions
  # specified
  var exactDeps: Table[string, Version]
  for name, dependency in requirements:
    let version = parseExactVersion(dependency.requirement.asStr)
    if version.isSome: exactDeps[name] = version.get

  let root = Package(name: rootName, repository: "local", releases: @[Release(
    version: rootVersion, requirements: requirements)])

  let provider = newDependencyProvider(packageFetcher, providedPackages, root, locked, exactDeps)
  let resolved = resolve[string, Presence, string, ReversePriority, DependencyProvider](
    provider, rootName, present(rootVersion))
  if not resolved.ok:
    return ResolveVersionsResult(ok: false, error: dependencyResolutionFailed(resolved.error, rootName))
  var packages: PackageVersions
  for (name, version) in resolved.solution:
    # Packages that only ever had optional requirements on them are not part
    # of the dependency tree.
    if version.kind == pAbsent: continue
    if name == rootName: continue
    packages[name] = version.vPresent
  ResolveVersionsResult(ok: true, versions: packages)

# --- Updates --------------------------------------------------------------------------

type
  PackageVersionDiffs* = Table[string, (Version, Version)]
    ## Used to compare 2 versions of a package.

proc resolveVersionsDiffs(packageFetcher: PackageFetcher, versions: PackageVersions,
                          checkMajorVersions: bool): PackageVersionDiffs =
  for package, version in versions:
    var hexPackage: Package
    try:
      hexPackage = packageFetcher(package)
    except PackageFetchError:
      continue
    var latest = none(Version)
    for release in hexPackage.releases:
      if not release.version.isPre and (latest.isNone or latest.get <= release.version):
        latest = some(release.version)
    if latest.isNone: continue
    let latestVersion = latest.get

    # If we're checking for major version updates, only include the package if
    # a new major version is available. Otherwise, include the package if there
    # is any new version available.
    if checkMajorVersions:
      if latestVersion.major <= version.major: continue
    else:
      if latestVersion <= version: continue
    result[package] = (version, latestVersion)

proc checkForMajorVersionUpdates*(manifest: Manifest, packageFetcher: PackageFetcher): PackageVersionDiffs =
  ## Check for major version updates for direct dependencies that are being
  ## blocked by some version constraints.
  var versions: PackageVersions
  for manifestPackage in manifest.packages:
    # It makes sense to check for major version upgrades only for packages
    # that are actually published. git and path dependencies are skipped.
    if manifestPackage.source.kind == mpsHex and manifestPackage.name in manifest.requirements:
      versions[manifestPackage.name] = manifestPackage.version
  resolveVersionsDiffs(packageFetcher, versions, true)

proc checkForVersionUpdates*(manifest: Manifest, packageFetcher: PackageFetcher): PackageVersionDiffs =
  ## Check for version updates for direct and transitive dependencies that are
  ## being blocked by some version constraints.
  var versions: PackageVersions
  for manifestPackage in manifest.packages:
    if manifestPackage.source.kind == mpsHex:
      versions[manifestPackage.name] = manifestPackage.version
  resolveVersionsDiffs(packageFetcher, versions, false)
