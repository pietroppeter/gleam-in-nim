## port-of: compiler-core/src/dependency.rs
## port-status: draft
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
#
# The tests of compiler-core/src/dependency.rs (Gleam v1.19.2), translated.
# The six error messages are upstream's insta snapshots, copied unchanged to
# tests/golden/dependency/.
import std/[algorithm, options, os, strutils, tables, unittest]
import ../src/gleam_in_nim/[dependency, error, manifest, requirement]
import ../tools/snapshots

const golden = currentSourcePath().parentDir / "golden" / "dependency"

proc snapshot(name: string): string =
  ## Insta compares without the trailing newlines.
  parseSnap(readFile(golden / "gleam_core__dependency__tests__" & name & ".snap")).section("").strip(leading = false)

proc v(s: string): Version = Version.parse(s).value
proc r(s: string): Range = Range.new(s).value

proc releaseWithOptional(version: string, requirements: seq[(string, string)],
                         optionalRequirements: seq[(string, string)]): Release =
  var allRequirements: Table[string, Dependency]
  for (name, range) in requirements:
    allRequirements[name] = Dependency(requirement: r(range), optional: false)
  for (name, range) in optionalRequirements:
    allRequirements[name] = Dependency(requirement: r(range), optional: true)
  Release(version: v(version), requirements: allRequirements, outerChecksum: @[1'u8, 2, 3])

proc release(version: string, requirements: seq[(string, string)] = @[]): Release =
  releaseWithOptional(version, requirements, @[])

proc retiredRelease(version: string, requirements: seq[(string, string)],
                    reason: RetirementReason, message: string): Release =
  result = release(version, requirements)
  result.retirementStatus = some(RetirementStatus(reason: reason, message: message))

proc remote(dependencies: seq[(string, seq[Release])]): PackageFetcher =
  var deps: Table[string, Package]
  for (package, releases) in dependencies:
    deps[package] = Package(name: package, repository: "hexpm", releases: releases)
  result = proc (package: string): Package {.closure, raises: [PackageFetchError].} =
    if package notin deps: raise notFoundError(package)
    deps.getOrDefault(package)

proc makeRemote(): PackageFetcher =
  remote(@[
    ("gleam_stdlib", @[release("0.1.0"), release("0.2.0"), release("0.2.2"), release("0.3.0")]),
    ("gleam_otp", @[
      release("0.1.0", @[("gleam_stdlib", ">= 0.1.0")]),
      release("0.2.0", @[("gleam_stdlib", ">= 0.1.0")]),
      release("0.3.0-rc1", @[("gleam_stdlib", ">= 0.1.0")]),
      release("0.3.0-rc2", @[("gleam_stdlib", ">= 0.1.0")])]),
    ("package_with_retired", @[
      release("0.1.0"),
      retiredRelease("0.2.0", @[], rrSecurity, "it's bad")]),
    ("package_with_optional", @[
      releaseWithOptional("0.1.0", @[], @[("gleam_stdlib", ">= 0.1.0 and < 0.3.0")])]),
    ("package_with_optional_chain", @[
      releaseWithOptional("0.1.0", @[], @[
        ("pkg_that_gains_a_dep", ">= 0.1.0 and < 0.2.0"),
        ("indirect_optional_target", ">= 0.1.0 and < 0.2.0")])]),
    ("pkg_that_gains_a_dep", @[
      release("0.1.0", @[("indirect_optional_target", ">= 0.1.0")]),
      release("0.2.0")]),
    ("indirect_optional_target", @[release("0.1.0"), release("0.2.0")]),
    ("direct_pkg_with_major_version", @[
      release("0.1.0", @[("gleam_stdlib", ">= 0.1.0 and < 0.3.0")]),
      release("1.0.0", @[("gleam_stdlib", ">= 0.1.0 and < 0.3.0")]),
      release("1.1.0", @[("gleam_stdlib", ">= 0.1.0 and < 0.3.0")])]),
    ("depends_on_old_version_of_direct_pkg", @[
      release("0.1.0", @[("direct_pkg_with_major_version", ">= 0.1.0 and < 0.3.0")])]),
    ("this_pkg_depends_on_indirect_pkg", @[
      release("0.1.0", @[("indirect_pkg_with_major_version", ">= 0.1.0 and < 1.0.0")])]),
    ("indirect_pkg_with_major_version", @[
      release("0.1.0", @[("gleam_stdlib", ">= 0.1.0 and < 0.3.0")]),
      release("1.0.0", @[("gleam_stdlib", ">= 0.1.0 and < 0.3.0")]),
      release("1.1.0", @[("gleam_stdlib", ">= 0.1.0 and < 0.3.0")])]),
  ])

proc resolve(fetcher: PackageFetcher, requirements: seq[(string, string)],
             locked: seq[(string, string)] = @[],
             provided = initTable[string, Package]()): ResolveVersionsResult =
  var lockedTable: Table[string, Version]
  for (name, version) in locked: lockedTable[name] = v(version)
  var ranges: seq[(string, Range)]
  for (name, range) in requirements: ranges.add (name, r(range))
  resolveVersions(fetcher, provided, "app", ranges, lockedTable)

proc picked(resolved: ResolveVersionsResult): seq[(string, string)] =
  ## The resolved versions, sorted by name, as text.
  doAssert resolved.ok, prettyDependencyErrorString(resolved.error)
  for name, version in resolved.versions: result.add (name, $version)
  result.sort()

proc message(resolved: ResolveVersionsResult): string =
  doAssert not resolved.ok
  doAssert resolved.error.kind == deDependencyResolutionNoSolution, "expected a resolution error message"
  prettyDependencyErrorString(resolved.error).strip(leading = false)

suite "compiler-core/src/dependency.rs":
  test "resolution_with_locked":
    check makeRemote().resolve(@[("gleam_stdlib", "~> 0.1")], @[("gleam_stdlib", "0.1.0")]).picked ==
      @[("gleam_stdlib", "0.1.0")]

  test "resolution_without_deps":
    check makeRemote().resolve(@[]).picked.len == 0

  test "resolution_1_dep":
    check makeRemote().resolve(@[("gleam_stdlib", "~> 0.1")]).picked == @[("gleam_stdlib", "0.3.0")]

  test "resolution_with_nested_deps":
    check makeRemote().resolve(@[("gleam_otp", "~> 0.1")]).picked ==
      @[("gleam_otp", "0.2.0"), ("gleam_stdlib", "0.3.0")]

  test "resolution_with_optional_deps":
    check makeRemote().resolve(@[("package_with_optional", "~> 0.1")]).picked ==
      @[("package_with_optional", "0.1.0")]

  test "resolution_with_optional_deps_explicitly_provided":
    check makeRemote().resolve(@[("gleam_stdlib", "~> 0.1"), ("package_with_optional", "~> 0.1")]).picked ==
      @[("gleam_stdlib", "0.2.2"), ("package_with_optional", "0.1.0")]

  test "resolution_with_optional_deps_not_pulled_in_by_provided_package":
    let gleamStdlib = makeRemote()("gleam_stdlib")
    let provided = {"gleam_stdlib": gleamStdlib}.toTable
    check makeRemote().resolve(@[("package_with_optional", "~> 0.1")], provided = provided).picked ==
      @[("package_with_optional", "0.1.0")]

  test "resolution_with_optional_dep_on_package_pulled_in_by_another_optional_dep":
    check makeRemote().resolve(@[("package_with_optional_chain", "~> 0.1"),
                                 ("pkg_that_gains_a_dep", "~> 0.1")]).picked ==
      @[("indirect_optional_target", "0.1.0"), ("package_with_optional_chain", "0.1.0"),
        ("pkg_that_gains_a_dep", "0.1.0")]

  test "resolution_with_optional_deps_incompatible":
    check not makeRemote().resolve(@[("package_with_optional", "~> 0.1"), ("gleam_stdlib", "~> 0.3")]).ok

  test "resolution_with_optional_deps_required_by_nested_deps":
    check makeRemote().resolve(@[("package_with_optional", "~> 0.1"), ("gleam_otp", "~> 0.1")]).picked ==
      @[("gleam_otp", "0.2.0"), ("gleam_stdlib", "0.2.2"), ("package_with_optional", "0.1.0")]

  test "resolution_locked_to_older_version":
    check makeRemote().resolve(@[("gleam_otp", "~> 0.1.0")]).picked ==
      @[("gleam_otp", "0.1.0"), ("gleam_stdlib", "0.3.0")]

  test "resolution_retired_versions_not_used_by_default":
    # Uses the older version that hasn't been retired
    check makeRemote().resolve(@[("package_with_retired", "> 0.0.0")]).picked ==
      @[("package_with_retired", "0.1.0")]

  test "resolution_retired_versions_can_be_used_if_locked":
    # Uses the locked version even though it's retired
    check makeRemote().resolve(@[("package_with_retired", "> 0.0.0")],
                               @[("package_with_retired", "0.2.0")]).picked ==
      @[("package_with_retired", "0.2.0")]

  test "resolution_prerelease_can_be_selected":
    check makeRemote().resolve(@[("gleam_otp", "~> 0.3.0-rc1")]).picked ==
      @[("gleam_otp", "0.3.0-rc2"), ("gleam_stdlib", "0.3.0")]

  test "resolution_exact_prerelease_can_be_selected":
    check makeRemote().resolve(@[("gleam_otp", "0.3.0-rc1")]).picked ==
      @[("gleam_otp", "0.3.0-rc1"), ("gleam_stdlib", "0.3.0")]

  test "resolution_not_found_dep":
    let err = makeRemote().resolve(@[("unknown", "~> 0.1")])
    check not err.ok
    check err.error.kind == deDependencyResolutionError
    check err.error.vDependencyResolutionError ==
      "An error occurred while choosing the version of unknown: " &
      "the package unknown was not found in the package repository"

  test "resolution_no_matching_version":
    check not makeRemote().resolve(@[("gleam_stdlib", "~> 99.0")]).ok

  test "resolution_locked_version_doesnt_satisfy_requirements":
    let err = makeRemote().resolve(@[("gleam_stdlib", "~> 0.1.0")], @[("gleam_stdlib", "0.2.0")])
    check not err.ok
    check err.error.kind == deIncompatibleLockedVersion
    check err.error.vIncompatibleLockedVersion.error ==
      "gleam_stdlib is specified with the requirement `~> 0.1.0`, " &
      "but it is locked to 0.2.0, which is incompatible."

  test "resolution_with_exact_dep":
    check makeRemote().resolve(@[("gleam_stdlib", "0.1.0")]).picked == @[("gleam_stdlib", "0.1.0")]

  test "parse_exact_version_test":
    check parseExactVersion("1.0.0") == some(v("1.0.0"))
    check parseExactVersion("==1.0.0") == some(v("1.0.0"))
    check parseExactVersion("== 1.0.0") == some(v("1.0.0"))
    check parseExactVersion("~> 1.0.0").isNone
    check parseExactVersion(">= 1.0.0").isNone

  proc hexPackage(name, version: string, requirements: seq[string] = @[]): ManifestPackage =
    ManifestPackage(name: name, version: v(version), buildTools: @["gleam"],
      requirements: requirements, source: ManifestPackageSource(kind: mpsHex,
        vHex: ManifestPackageSourceHex(outerChecksum: Base16Checksum(bytes: @[1'u8, 2, 3]))))

  proc hexRequirement(range: string): Requirement =
    Requirement(kind: rkHex, vHex: RequirementHex(version: r(range)))

  test "resolve_major_version_upgrades":
    var manifest = Manifest(packages: @[
      hexPackage("direct_pkg_with_major_version", "0.1.0"),
      hexPackage("depends_on_old_version_of_direct_pkg", "0.1.0", @["direct_pkg_with_major_version"]),
      hexPackage("pkg_depends_on_indirect_pkg", "0.1.0", @["indirect_pkg_with_major_version"]),
      hexPackage("indirect_pkg_with_major_version", "0.1.0")])
    manifest.requirements["package_depends_on_indirect_pkg"] = hexRequirement("> 0.1.0 and <= 1.0.0")
    manifest.requirements["direct_pkg_with_major_version"] = hexRequirement("> 0.1.0 and <= 2.0.0")
    manifest.requirements["depends_on_old_version_of_direct_pkg"] = hexRequirement("> 0.1.0 and <= 1.0.0")
    let result = checkForMajorVersionUpdates(manifest, makeRemote())
    # indirect package with major version will not be in the result even
    # though a major version of it is available
    check result.len == 1
    check result["direct_pkg_with_major_version"] == (v("0.1.0"), v("1.1.0"))

  test "git_deps_are_not_checked_on_hex_for_major_version_updates":
    var manifest = Manifest(packages: @[ManifestPackage(name: "wibble", version: v("0.1.0"),
      buildTools: @["gleam"], source: ManifestPackageSource(kind: mpsGit,
        vGit: ManifestPackageSourceGit(repo: "repo", commit: "commit")))])
    manifest.requirements["wibble"] = Requirement(kind: rkGit,
      vGit: RequirementGit(git: "git", `ref`: "ref"))
    # There's a package on hex with the same name of the git dependency and a
    # new major version. Those are not the same package though!!
    let remote = remote(@[("wibble", @[release("2.0.0")])])
    check checkForMajorVersionUpdates(manifest, remote).len == 0

  test "local_deps_are_not_checked_on_hex_for_major_version_updates":
    var manifest = Manifest(packages: @[ManifestPackage(name: "wibble", version: v("0.1.0"),
      buildTools: @["gleam"], source: ManifestPackageSource(kind: mpsLocal,
        vLocal: ManifestPackageSourceLocal(path: "path")))])
    manifest.requirements["wibble"] = Requirement(kind: rkPath, vPath: RequirementPath(path: "path"))
    # There's a package on hex with the same name of the local dependency and
    # a new major version. Those are not the same package though!!
    let remote = remote(@[("wibble", @[release("2.0.0")])])
    check checkForMajorVersionUpdates(manifest, remote).len == 0

  test "resolution_error_message":
    let remote = remote(@[
      ("wibble", @[release("1.2.0", @[("wobble", ">= 1.0.0 and < 2.0.0")]),
                   release("1.3.0", @[("wobble", ">= 2.0.0 and < 3.0.0")])]),
      ("wobble", @[release("1.1.0", @[("woo", ">= 1.0.0 and < 2.0.0")]),
                   release("2.0.0", @[("waa", ">= 1.0.0 and < 2.0.0")])]),
      ("woo", @[release("1.0.0"), release("2.0.0")]),
      ("waa", @[release("1.0.0"), release("2.0.0")])])
    check remote.resolve(@[("wibble", ">= 1.0.0 and < 2.0.0"), ("woo", ">= 2.0.0 and < 3.0.0"),
                           ("waa", ">= 2.0.0 and < 3.0.0")]).message ==
      snapshot("resolution_error_message")

  test "resolution_error_message_for_requirement_with_no_lower_bound":
    let remote = remote(@[("wibble", @[release("1.2.0"), release("1.3.0")])])
    check remote.resolve(@[("wibble", "< 1.0.0")]).message ==
      snapshot("resolution_error_message_for_requirement_with_no_lower_bound")

  test "resolution_error_message_for_optional_requirement":
    check makeRemote().resolve(@[("package_with_optional", "~> 0.1"), ("gleam_stdlib", "~> 0.3")]).message ==
      snapshot("resolution_error_message_for_optional_requirement")

  test "resolution_error_message_for_optional_requirement_with_no_lower_bound":
    let remote = remote(@[
      ("wibble", @[releaseWithOptional("1.0.0", @[], @[("wobble", "< 3.0.0")])]),
      ("wobble", @[release("2.0.0"), release("3.0.0")])])
    check remote.resolve(@[("wibble", "~> 1.0"), ("wobble", ">= 3.0.0")]).message ==
      snapshot("resolution_error_message_for_optional_requirement_with_no_lower_bound")

  test "adding_package_version_that_does_not_exist":
    let remote = remote(@[("wibble", @[release("1.2.0"), release("1.3.0")])])
    check remote.resolve(@[("wibble", "1.0.0")]).message ==
      snapshot("adding_package_version_that_does_not_exist")

  test "adding_package_version_that_does_not_exist_2":
    let remote = remote(@[("wibble", @[release("1.2.0"), release("1.3.0")])])
    check remote.resolve(@[("wibble", "> 2.0.0")]).message ==
      snapshot("adding_package_version_that_does_not_exist_2")
