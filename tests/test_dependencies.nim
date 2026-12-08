## port-part-of: compiler-cli/src/dependencies/tests.rs
## port-status: draft
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2024 The Gleam contributors
#
# Upstream's tests of dependencies.rs that do not need git, a terminal table of `list` and
# `tree`, or the network: specifiers of `gleam add`, the packages on the disc, provided
# packages, unlocking, `gleam remove`'s manifest, the signed release details, and the
# fingerprints of path dependencies. `hello_world` is upstream's compiler-cli/test fixture,
# copied to tests/data.
import std/[algorithm, options, os, strutils, tables, times, unittest]
import ../src/gleam_in_nim/[config, dependency, error, manifest, paths, requirement]
import ../src/gleam_in_nim/cli/dependencies
import ../src/gleam_in_nim/toml except Error
import ../src/gleam_in_nim/hexpm/version

const fixtures = currentSourcePath.parentDir / "data"

proc v(text: string): Version = Version.parse(text).value
proc hexReq(range: string): Requirement = Requirement.hex(range).get
proc range(text: string): Range = Range.new(text).value
proc hexPackage(name, version: string, requirements: seq[string] = @[],
                checksum: seq[uint8] = @[1'u8, 2, 3, 4]): ManifestPackage =
  ManifestPackage(name: name, version: v(version), buildTools: @["gleam"],
    requirements: requirements, source: ManifestPackageSource(kind: mpsHex,
      vHex: ManifestPackageSourceHex(outerChecksum: Base16Checksum(bytes: checksum))))
proc errorOf(body: proc ()): Error =
  try:
    body()
    raiseAssert "no error"
  except CompileFailure as failure: failure.error

template inTempDir(body: untyped) =
  let dir {.inject.} = getTempDir() / "gleam_in_nim_deps_" & $getCurrentProcessId() & "_" &
                       $epochTime().int64
  createDir(dir)
  try: body
  finally: removeDir(dir)

suite "dependencies: parse_gleam_add_specifier":
  test "parse_gleam_add_specifier_invalid_semver":
    check errorOf(proc () = discard parseGleamAddSpecifier("some_package@1.2.3.4")).kind ==
      ekInvalidVersionFormat
  test "parse_gleam_add_specifier_non_numeric_version":
    check errorOf(proc () = discard parseGleamAddSpecifier("some_package@not_a_version")).kind ==
      ekInvalidVersionFormat
  test "parse_gleam_add_specifier_default":
    check parseGleamAddSpecifier("some_package") == ("some_package", hexReq(">= 0.0.0"))
  test "parse_gleam_add_specifier_major_only":
    check parseGleamAddSpecifier("wobble@1") == ("wobble", hexReq(">= 1.0.0 and < 2.0.0"))
  test "parse_gleam_add_specifier_major_and_minor":
    check parseGleamAddSpecifier("wibble@1.2") == ("wibble", hexReq(">= 1.2.0 and < 2.0.0"))
  test "parse_gleam_add_specifier_major_minor_and_patch":
    check parseGleamAddSpecifier("bobble@1.2.3") == ("bobble", hexReq("1.2.3"))

suite "dependencies: the packages on the disc":
  test "missing_local_packages":
    let manifest = Manifest(packages: @[
      hexPackage("root", "1.0.0"),
      hexPackage("local1", "1.0.0", checksum = @[1'u8, 2, 3, 4, 5]),
      hexPackage("local2", "3.0.0", checksum = @[1'u8, 2, 3, 4, 5])])
    let local = LocalPackages(packages: {"local2": v("2.0.0"), "local3": v("3.0.0")}.toOrderedTable)
    var missing = local.missingLocalPackages(manifest, "root")
    missing.sort(cmp)
    check missing == @[hexPackage("local1", "1.0.0", checksum = @[1'u8, 2, 3, 4, 5]),
                       hexPackage("local2", "3.0.0", checksum = @[1'u8, 2, 3, 4, 5])]

  test "extra_local_packages":
    let local = LocalPackages(packages: {"local1": v("1.0.0"), "local2": v("2.0.0"),
                                         "local3": v("3.0.0")}.toOrderedTable)
    var extra = local.extraLocalPackages(Manifest(packages: @[
      hexPackage("local1", "1.0.0"), hexPackage("local2", "3.0.0", checksum = @[4'u8, 5])]))
    extra.sort(proc (a, b: (string, Version)): int = cmp(a[0], b[0]))
    check extra == @[("local2", v("2.0.0")), ("local3", v("3.0.0"))]

  test "local_packages_deserialise_ok":
    let parsed = parseLocalPackages("\n[packages]\ngleam_stdlib = \"1.0.0\"\ngleam_otp = \"1.1.0\"\n")
    check parsed.isOk
    check parsed.value.packages == {"gleam_stdlib": v("1.0.0"), "gleam_otp": v("1.1.0")}.toOrderedTable
    check parsed.value.git.len == 0

  test "local_packages_deserialise_invalid_name":
    let parsed = parseLocalPackages("\n[packages]\ngleam_stdlib = \"1.0.0\"\n\"../../stuff\" = \"1.1.0\"\n")
    check not parsed.isOk
    check $parsed.error == """TOML parse error at line 2, column 1
  |
2 | [packages]
  | ^^^^^^^^^^
invalid value: string "../../stuff", expected a package name containing only lowercase letter, numbers, and underscores
"""

  test "packages.toml as the reference writes it":
    let local = LocalPackages(packages: {"gleeunit": v("1.11.0"),
                                         "gleam_stdlib": v("1.3.1")}.toOrderedTable)
    check local.toToml == "[packages]\ngleam_stdlib = \"1.3.1\"\ngleeunit = \"1.11.0\"\n\n[git]\n"

suite "dependencies: provided packages":
  let projectPaths = newProjectPaths(getCurrentDir())

  test "provide_wrong_package":
    var provided = initOrderedTable[string, ProvidedPackage]()
    var parents = @["root", "subpackage"]
    let error = errorOf(proc () = discard provideLocalPackage("wrong_name",
      fixtures / "hello_world", "./", projectPaths, provided, parents))
    check error.kind == ekWrongDependencyProvided
    check error.vWrongDependencyProvided.expected == "wrong_name"
    check error.vWrongDependencyProvided.found == "hello_world"

  test "provide_existing_package":
    var provided = initOrderedTable[string, ProvidedPackage]()
    var parents = @["root", "subpackage"]
    check provideLocalPackage("hello_world", fixtures / "hello_world", "./", projectPaths,
                              provided, parents) == range("== 0.1.0")
    check provideLocalPackage("hello_world", fixtures / "hello_world", "./", projectPaths,
                              provided, parents) == range("== 0.1.0")

  test "provide_conflicting_package":
    var provided = initOrderedTable[string, ProvidedPackage]()
    var parents = @["root", "subpackage"]
    check provideLocalPackage("hello_world", fixtures / "hello_world", "./", projectPaths,
                              provided, parents) == range("== 0.1.0")
    let error = errorOf(proc () = discard providePackage("hello_world", "./test/other",
      ProvidedPackageSource(kind: ppsLocal, path: "./test/other"), projectPaths, provided, parents))
    check error.kind == ekProvidedDependencyConflict
    check error.vProvidedDependencyConflict.package == "hello_world"

  test "provided_is_absolute":
    var provided = initOrderedTable[string, ProvidedPackage]()
    var parents = @["root", "subpackage"]
    let relative = (fixtures / "hello_world").relativePath(getCurrentDir())
    check provideLocalPackage("hello_world", relative, "./", projectPaths, provided,
                              parents) == range("== 0.1.0")
    let package = provided["hello_world"]
    check package.source.kind == ppsLocal
    check package.source.path.isAbsolute

  test "provided_recursive":
    var provided = initOrderedTable[string, ProvidedPackage]()
    var parents = @["root", "hello_world", "subpackage"]
    let error = errorOf(proc () = discard provideLocalPackage("hello_world",
      fixtures / "hello_world", "./", projectPaths, provided, parents))
    check error.kind == ekPackageCycle
    check error.vPackageCycle == @["subpackage", "hello_world"]

  test "provided_local_to_hex":
    let provided = ProvidedPackage(version: v("1.0.0"),
      source: ProvidedPackageSource(kind: ppsLocal, path: "canonical/path/to/package"),
      requirements: {"req_1": range("~> 1.0.0"), "req_2": range("== 1.0.0")}.toOrderedTable)
    let hex = provided.toHexPackage("package")
    check hex.name == "package"
    check hex.repository == "local"
    check hex.releases.len == 1
    check hex.releases[0].version == v("1.0.0")
    check hex.releases[0].outerChecksum.len == 0
    check hex.releases[0].requirements["req_1"] == Dependency(requirement: range("~> 1.0.0"))
    check hex.releases[0].requirements["req_2"] == Dependency(requirement: range("== 1.0.0"))

  test "provided_local_to_manifest":
    let provided = ProvidedPackage(version: v("1.0.0"),
      source: ProvidedPackageSource(kind: ppsLocal, path: "canonical/path/to/package"),
      requirements: {"req_1": range("~> 1.0.0"), "req_2": range("== 1.0.0")}.toOrderedTable)
    check provided.toManifestPackage("package") == ManifestPackage(name: "package",
      version: v("1.0.0"), buildTools: @["gleam"], requirements: @["req_1", "req_2"],
      source: ManifestPackageSource(kind: mpsLocal,
        vLocal: ManifestPackageSourceLocal(path: "canonical/path/to/package")))

  test "verified_requirements_equality_with_canonicalized_paths":
    inTempDir:
      createDir(dir / "subdir")
      writeFile(dir / "subdir" / "file.txt", "content")
      let canonical = expandFilename(dir / "subdir" / "file.txt")
      let relative = dir & "/./subdir/../subdir/./file.txt"
      check isSameRequirements({"dep1": Requirement.path(canonical)}.toOrderedTable,
                               {"dep1": Requirement.path(relative)}.toOrderedTable, dir)

suite "dependencies: git clones":
  test "git_repo_dir_name_uses_repo_basename_and_hash_of_full_url":
    check gitRepoDirName("https://github.com/gleam-lang/gleam") == "gleam-4d40009bf5eb0110"
    check gitRepoDirName("https://github.com/gleam-lang/gleam.git") == "gleam-ea2aeaa3761e8bc6"
    check gitRepoDirName("git@github.com:gleam-lang/gleam.git") == "gleam-102c9e1e5cf87965"
    check gitRepoDirName("C:\\src\\gleam.git") == "gleam-ab03c1f252f639da"

  test "remove_unused_git_clones_sweeps_unexpected_directories":
    inTempDir:
      let paths = newProjectPaths(dir)
      let repo = "https://github.com/gleam-lang/gleam.git"
      let expectedClone = paths.buildGitRepo(gitRepoDirName(repo))
      let staleClone = paths.buildGitRepo("other-0011223344556677")
      let staleStaging = paths.buildGitRepo(gitRepoDirName(repo) & "-staging")
      for d in [expectedClone, staleClone, staleStaging]: createDir(d)
      let manifest = Manifest(packages: @[ManifestPackage(name: "wibble", version: v("1.0.0"),
        buildTools: @["gleam"], source: ManifestPackageSource(kind: mpsGit,
          vGit: ManifestPackageSourceGit(repo: repo,
            commit: "95cd2c2f45907e5571e9b5fcdfb27ff35cdcdd29", path: some("wibble"))))])
      removeUnusedGitClones(paths, manifest)
      check dirExists(expectedClone)
      check not dirExists(staleClone)
      check not dirExists(staleStaging)

  test "remove_unused_git_clones_missing_directory_is_noop":
    inTempDir:
      removeUnusedGitClones(newProjectPaths(dir), Manifest())

suite "dependencies: path dependency fingerprints":
  const depConfig = "name = \"dep\"\nversion = \"1.0.0\"\n\n[dependencies]\n"

  test "test_path_dependency_config_updates":
    inTempDir:
      let paths = newProjectPaths(dir)
      createDir(dir / "dep")
      createDir(dir / "build" / "packages")
      let depConfigPath = dir / "dep" / "gleam.toml"
      writeFile(depConfigPath, depConfig)
      let requirements = {"dep": Requirement.path("dep")}.toOrderedTable

      check not pathDependencyConfigsUnchanged(requirements, paths) # fresh: resolve
      let fingerprintPath = dir / "build" / "packages" / "dep.config_fingerprint"
      check fileExists(fingerprintPath)
      check pathDependencyConfigsUnchanged(requirements, paths)

      # an older fingerprint: the contents are compared, and are the same
      setLastModificationTime(fingerprintPath, getTime() - initDuration(seconds = 10))
      check pathDependencyConfigsUnchanged(requirements, paths)

      # new contents: changed, then the fingerprint is up to date
      writeFile(depConfigPath, depConfig & "blah = \">= 1.0.0\"\n")
      setLastModificationTime(depConfigPath, getTime() + initDuration(seconds = 1))
      check not pathDependencyConfigsUnchanged(requirements, paths)
      setLastModificationTime(fingerprintPath, getTime() + initDuration(seconds = 2))
      check pathDependencyConfigsUnchanged(requirements, paths)

      # a newer fingerprint: the contents are not even read
      writeFile(depConfigPath, depConfig & "blah = \">= 1.0.0\"\nwub = \">= 1.0.0\"\n")
      setLastModificationTime(depConfigPath, getTime() + initDuration(seconds = 3))
      setLastModificationTime(fingerprintPath, getTime() + initDuration(seconds = 10))
      check pathDependencyConfigsUnchanged(requirements, paths)

  test "test_path_dependency_config_updates_with_multiple_dependencies":
    inTempDir:
      let paths = newProjectPaths(dir)
      createDir(dir / "build" / "packages")
      var requirements = initOrderedTable[string, Requirement]()
      for name in ["dep1", "dep2", "dep3"]:
        createDir(dir / name)
        writeFile(dir / name / "gleam.toml", depConfig)
        requirements[name] = Requirement.path(name)
      check not pathDependencyConfigsUnchanged(requirements, paths)
      for name in ["dep1", "dep2", "dep3"]:
        check fileExists(dir / "build" / "packages" / (name & ".config_fingerprint"))
      check pathDependencyConfigsUnchanged(requirements, paths)

suite "dependencies: unlocking":
  proc unlockManifest(packages: seq[(string, string, seq[string])],
                      requirements: seq[(string, string)] = @[]): Manifest =
    for (name, version, reqs) in packages:
      result.packages.add hexPackage(name, version, reqs, checksum = @[])
    for (name, r) in requirements: result.requirements[name] = hexReq(r)
  proc lockedOf(pairs: openArray[(string, string)]): OrderedTable[string, Version] =
    for (name, version) in pairs: result[name] = v(version)

  test "test_unlock_package":
    var locked = lockedOf({"package_a": "1.0.0", "package_b": "2.0.0", "package_c": "3.0.0",
                           "package_d": "4.0.0"})
    let manifest = unlockManifest(@[("package_a", "1.0.0", @["package_b"]),
      ("package_b", "2.0.0", @["package_c"]), ("package_c", "3.0.0", @[]),
      ("package_d", "4.0.0", @[])])
    unlockPackages(locked, ["package_a"], some(manifest))
    check "package_a" notin locked
    check "package_b" notin locked
    check "package_c" notin locked
    check "package_d" in locked

  test "test_unlock_package_without_manifest":
    var locked = lockedOf({"package_a": "1.0.0", "package_b": "2.0.0", "package_c": "3.0.0"})
    unlockPackages(locked, ["package_a"], none(Manifest))
    check "package_a" notin locked
    check "package_b" in locked
    check "package_c" in locked

  test "test_unlock_nonexistent_package":
    let initial = lockedOf({"package_a": "1.0.0", "package_b": "2.0.0"})
    var locked = initial
    let manifest = unlockManifest(@[("package_a", "1.0.0", @["package_b"]),
                                    ("package_b", "2.0.0", @[])])
    unlockPackages(locked, ["nonexistent_package"], some(manifest))
    check locked == initial

  test "test_unlock_multiple_packages":
    var locked = lockedOf({"package_a": "1.0.0", "package_b": "2.0.0", "package_c": "3.0.0",
                           "package_d": "4.0.0", "package_e": "5.0.0"})
    let manifest = unlockManifest(@[("package_a", "1.0.0", @["package_b"]),
      ("package_b", "2.0.0", @["package_c"]), ("package_c", "3.0.0", @[]),
      ("package_d", "4.0.0", @["package_e"]), ("package_e", "5.0.0", @[])])
    unlockPackages(locked, ["package_a", "package_d"], some(manifest))
    check locked.len == 0

  test "test_unlock_packages_empty_input":
    let initial = lockedOf({"package_a": "1.0.0", "package_b": "2.0.0"})
    var locked = initial
    let manifest = unlockManifest(@[("package_a", "1.0.0", @["package_b"]),
                                    ("package_b", "2.0.0", @[])])
    unlockPackages(locked, [], some(manifest))
    check locked == initial

  test "test_unlock_package_preserve_shared_deps":
    var locked = lockedOf({"package_a": "1.0.0", "package_b": "2.0.0", "package_c": "3.0.0"})
    let manifest = unlockManifest(@[("package_a", "1.0.0", @["package_c"]),
      ("package_b", "2.0.0", @["package_c"]), ("package_c", "3.0.0", @[])])
    unlockPackages(locked, ["package_a"], some(manifest))
    check "package_a" notin locked
    check "package_b" in locked
    check "package_c" in locked

  test "test_unlock_package_with_root_dep":
    var locked = lockedOf({"package_a": "1.0.0", "package_b": "2.0.0", "package_c": "3.0.0"})
    let manifest = unlockManifest(@[("package_a", "1.0.0", @["package_b"]),
      ("package_b", "2.0.0", @["package_c"]), ("package_c", "3.0.0", @[])],
      @[("package_b", ">= 2.0.0")])
    unlockPackages(locked, ["package_a"], some(manifest))
    check "package_a" notin locked
    check "package_b" in locked
    check "package_c" in locked

  test "test_unlock_root_dep_package":
    var locked = lockedOf({"package_a": "1.0.0", "package_b": "2.0.0", "package_c": "3.0.0"})
    let manifest = unlockManifest(@[("package_a", "1.0.0", @["package_b"]),
      ("package_b", "2.0.0", @[]), ("package_c", "3.0.0", @[])], @[("package_a", ">= 1.0.0")])
    unlockPackages(locked, ["package_a"], some(manifest))
    check "package_a" notin locked
    check "package_b" notin locked
    check "package_c" in locked

  test "test_unlock_package_with_and_without_root_dep":
    var locked = lockedOf({"package_a": "1.0.0", "package_b": "2.0.0", "package_c": "3.0.0"})
    let manifest = unlockManifest(@[("package_a", "1.0.0", @["package_b", "package_c"]),
      ("package_b", "2.0.0", @[]), ("package_c", "3.0.0", @[])], @[("package_b", ">= 2.0.0")])
    unlockPackages(locked, ["package_a"], some(manifest))
    check "package_a" notin locked
    check "package_b" in locked
    check "package_c" notin locked

suite "dependencies: gleam remove's manifest":
  proc packageConfig(deps, devDeps: openArray[(string, string)]): PackageConfig =
    result = defaultPackageConfig()
    result.name = "the_package"
    result.dependencies = initOrderedTable[string, Requirement]()
    result.devDependencies = initOrderedTable[string, Requirement]()
    for (name, r) in deps: result.dependencies[name] = hexReq(r)
    for (name, r) in devDeps: result.devDependencies[name] = hexReq(r)
  proc requirementsOf(pairs: openArray[(string, string)]): OrderedTable[string, Requirement] =
    result = initOrderedTable[string, Requirement]()
    for (name, r) in pairs: result[name] = hexReq(r)
  proc sameRequirements(a, b: OrderedTable[string, Requirement]): bool =
    if a.len != b.len: return false
    for name, r in a:
      if name notin b or b[name] != r: return false
    true

  test "test_remove_do_nothing":
    let config = packageConfig({"a": "~>1.0"}, {"b": "~>2.0"})
    var manifest = Manifest(requirements: requirementsOf({"a": "~>1.0", "b": "~>2.0"}),
      packages: @[hexPackage("a", "1.0.0"), hexPackage("b", "2.0.8")])
    let copy = manifest
    removeExtraRequirements(config, manifest)
    check sameRequirements(manifest.requirements, copy.requirements)
    check manifest.packages == copy.packages

  test "test_remove_simple":
    let config = packageConfig([], [])
    var manifest = Manifest(requirements: requirementsOf({"a": "~>1.0"}),
                            packages: @[hexPackage("a", "1.0.0")])
    removeExtraRequirements(config, manifest)
    check manifest.requirements.len == 0
    check manifest.packages.len == 0

  test "test_remove_package_with_transitive_dependencies":
    let config = packageConfig([], [])
    var manifest = Manifest(requirements: requirementsOf({"a": "~>1.0"}), packages: @[
      hexPackage("a", "1.0.0", @["b"]), hexPackage("b", "1.2.3", @["c"]),
      hexPackage("c", "2.0.0")])
    removeExtraRequirements(config, manifest)
    check manifest.requirements.len == 0
    check manifest.packages.len == 0

  test "test_remove_package_with_shared_transitive_dependencies":
    let config = packageConfig({"a": "~>1.0"}, [])
    var manifest = Manifest(requirements: requirementsOf({"a": "~>1.0", "b": "~>1.0"}), packages: @[
      hexPackage("a", "1.0.0", @["c"]), hexPackage("b", "1.2.3", @["c", "d"]),
      hexPackage("c", "2.0.0"), hexPackage("d", "0.1.0")])
    removeExtraRequirements(config, manifest)
    check sameRequirements(manifest.requirements, config.dependencies)
    check manifest.packages == @[hexPackage("a", "1.0.0", @["c"]), hexPackage("c", "2.0.0")]

  test "test_remove_package_that_is_also_a_transitive_dependency":
    let config = packageConfig({"a": "~>1.0"}, [])
    var manifest = Manifest(requirements: requirementsOf({"a": "~>1.0", "b": "~>1.0"}), packages: @[
      hexPackage("a", "1.0.0", @["b", "c"]), hexPackage("b", "1.2.3", @["c", "d"]),
      hexPackage("c", "2.0.0"), hexPackage("d", "0.1.0")])
    let copy = manifest
    removeExtraRequirements(config, manifest)
    check sameRequirements(manifest.requirements, config.dependencies)
    check manifest.packages == copy.packages

suite "dependencies: printing and checking":
  test "test_pretty_print_major_versions_available":
    var versions: PackageVersionDiffs
    versions["very_long_package_name"] = (v("18.382.43"), v("19.0.38"))
    versions["gleam_stdlib"] = (v("0.45.0"), v("1.0.0"))
    versions["short_name"] = (v("1.0.0"), v("2.0.0"))
    check prettyPrintMajorVersionsAvailable(versions) == "\n" & """
The following dependencies have new major versions available:

Package                 Current    Latest
-------                 -------    ------
gleam_stdlib            0.45.0     1.0.0
short_name              1.0.0      2.0.0
very_long_package_name  18.382.43  19.0.38
"""

  test "test_ensure_packages_exist_locally_all_present":
    let manifest = Manifest(packages: @[hexPackage("package_a", "1.0.0"),
      hexPackage("package_b", "2.0.0"), hexPackage("package_c", "3.0.0")])
    ensurePackagesExistLocally(manifest, ["package_a", "package_b"])

  test "test_ensure_packages_exist_locally_some_missing":
    let manifest = Manifest(packages: @[hexPackage("package_a", "1.0.0"),
                                        hexPackage("package_b", "2.0.0")])
    let error = errorOf(proc () = ensurePackagesExistLocally(manifest,
      ["package_a", "package_b", "missing_package", "another_missing"]))
    check error.kind == ekPackagesToUpdateNotExist
    check error.vPackagesToUpdateNotExist.len == 2
    check "missing_package" in error.vPackagesToUpdateNotExist
    check "another_missing" in error.vPackagesToUpdateNotExist

suite "dependencies: the signed release details":
  proc fakeFetcher(packages: Table[string, Package]): PackageFetcher =
    result = proc (package: string): Package {.closure, raises: [PackageFetchError].} =
      if package notin packages: raise notFoundError(package)
      try: packages[package]
      except KeyError: raise notFoundError(package)
  proc signedPackage(name, version: string, checksum: seq[uint8],
                     requirements: seq[string]): Package =
    var reqs: Table[string, Dependency]
    for r in requirements: reqs[r] = Dependency(requirement: range("~> 1.0"))
    Package(name: name, repository: "hexpm", releases: @[Release(version: v(version),
      requirements: reqs, outerChecksum: checksum)])
  proc resolutionMessage(body: proc ()): string =
    let error = errorOf(body)
    check error.kind == ekDependencyResolution
    error.vDependencyResolution.vDependencyResolutionError

  test "verified_releases_reads_signed_metadata":
    let fetcher = fakeFetcher({"wibble": signedPackage("wibble", "1.0.0", @[1'u8, 2, 3],
                                                       @["gleam_stdlib"])}.toTable)
    let releases = verifiedReleases(fetcher, @[("wibble", v("1.0.0"))],
                                    initOrderedTable[string, ProvidedPackage]())
    check releases == {"wibble": VerifiedRelease(outerChecksum: @[1'u8, 2, 3],
                                                 requirements: @["gleam_stdlib"])}.toTable

  test "verified_releases_errors_when_version_absent":
    let fetcher = fakeFetcher({"wibble": Package(name: "wibble", repository: "hexpm")}.toTable)
    check resolutionMessage(proc () = discard verifiedReleases(fetcher,
      @[("wibble", v("1.0.0"))], initOrderedTable[string, ProvidedPackage]())) ==
      "The signed registry metadata for wibble did not include the release 1.0.0"

  test "verified_releases_errors_when_checksum_empty":
    let fetcher = fakeFetcher({"wibble": signedPackage("wibble", "1.0.0", @[], @[])}.toTable)
    check resolutionMessage(proc () = discard verifiedReleases(fetcher,
      @[("wibble", v("1.0.0"))], initOrderedTable[string, ProvidedPackage]())) ==
      "The signed registry metadata for wibble@1.0.0 did not include a checksum"

  test "verified_releases_skips_provided_packages":
    let fetcher = fakeFetcher({"wibble": signedPackage("wibble", "2.0.0", @[0x0A'u8, 0x0B],
                                                       @[])}.toTable)
    let provided = {"wobble": ProvidedPackage(version: v("1.0.0"),
      source: ProvidedPackageSource(kind: ppsLocal, path: "path/to/wobble"))}.toOrderedTable
    let releases = verifiedReleases(fetcher, @[("wibble", v("2.0.0")), ("wobble", v("1.0.0"))],
                                    provided)
    check releases == {"wibble": VerifiedRelease(outerChecksum: @[0x0A'u8, 0x0B])}.toTable

  test "hex_manifest_package_uses_verified_checksum_and_requirements":
    let package = hexManifestPackage("wibble", v("1.0.0"),
      VerifiedRelease(outerChecksum: @[1'u8, 2, 3], requirements: @["gleam_stdlib"]),
      ReleaseMeta(app: "wibble_app", buildTools: @["gleam"]))
    check package == ManifestPackage(name: "wibble", version: v("1.0.0"),
      buildTools: @["gleam"], otpApp: some("wibble_app"), requirements: @["gleam_stdlib"],
      source: ManifestPackageSource(kind: mpsHex, vHex: ManifestPackageSourceHex(
        outerChecksum: Base16Checksum(bytes: @[1'u8, 2, 3]))))

suite "dependencies: list, tree and outdated":
  proc pkg(name, version: string, requirements: seq[string] = @[]): ManifestPackage =
    hexPackage(name, version, requirements, @[3'u8, 22])

  test "list_manifest_format":
    let manifest = Manifest(packages: @[pkg("root", "1.0.0"),
      pkg("aaa", "0.4.2", @["zzz", "gleam_stdlib"]), pkg("zzz", "0.4.0")])
    check listManifestPackages(manifest) ==
      "Package  Version\n-------  -------\nroot     1.0.0\naaa      0.4.2\nzzz      0.4.0\n"

  test "tree_format":
    let packages = @[pkg("deps_proj", "1.0.0", @["gleam_regexp", "gleam_stdlib"]),
      pkg("gleam_stdlib", "0.52.0"), pkg("gleam_regexp", "1.0.0", @["gleam_stdlib"])]
    check listPackageAndDependenciesTree(TreeOptions(), packages, "deps_proj") ==
      "deps_proj v1.0.0\n├── gleam_regexp v1.0.0\n│   └── gleam_stdlib v0.52.0\n" &
      "└── gleam_stdlib v0.52.0\n"

  let three = @[pkg("gleam_stdlib", "0.52.0"),
    pkg("deps_proj", "1.0.0", @["gleam_stdlib", "gleam_regexp"]),
    pkg("gleam_regexp", "1.0.0", @["gleam_stdlib"])]

  test "tree_package_format":
    check listPackageAndDependenciesTree(TreeOptions(package: some("gleam_regexp")), three,
      "deps_proj") == "gleam_regexp v1.0.0\n└── gleam_stdlib v0.52.0\n"

  test "tree_invert_format":
    check listPackageAndDependenciesTree(TreeOptions(invert: some("gleam_stdlib")), three,
      "deps_proj") == "gleam_stdlib v0.52.0\n├── deps_proj v1.0.0\n" &
      "└── gleam_regexp v1.0.0\n    └── deps_proj v1.0.0\n"

  test "list_tree_invalid_package_format":
    check listPackageAndDependenciesTree(TreeOptions(package: some("zzzzzz")), three,
      "deps_proj") == "Package not found. Please check the package name.\n"

  test "test_pretty_print_outdated_versions":
    var versions: PackageVersionDiffs
    versions["gleam_stdlib"] = (v("0.45.0"), v("0.46.0"))
    versions["wisp"] = (v("2.1.0"), v("2.1.1"))
    versions["very_long_package_name"] = (v("12.12.12"), v("120.12.12"))
    check prettyPrintOutdatedVersions(12, versions) ==
      "3 of 12 packages have newer versions available.\n\n" &
      "Package                 Current   Latest\n" &
      "-------                 -------   ------\n" &
      "gleam_stdlib            0.45.0    0.46.0\n" &
      "very_long_package_name  12.12.12  120.12.12\n" &
      "wisp                    2.1.0     2.1.1\n"

  test "test_pretty_print_outdated_versions_no_updates":
    var versions: PackageVersionDiffs
    check prettyPrintOutdatedVersions(12, versions) ==
      "0 of 12 packages have newer versions available.\n"

suite "dependencies: git sources":
  const wibbleRepo = "https://github.com/gleam-lang/wibble.git"
  const commit = "95cd2c2f45907e5571e9b5fcdfb27ff35cdcdd29"

  proc gitSource(path: Option[string]): ProvidedPackageSource =
    ProvidedPackageSource(kind: ppsGit, repo: wibbleRepo, commit: commit, gitPath: path)

  test "provided_git_to_hex":
    let provided = ProvidedPackage(version: v("1.0.0"),
      source: ProvidedPackageSource(kind: ppsGit, repo: "https://github.com/gleam-lang/gleam.git",
        commit: "bd9fe02f72250e6a136967917bcb1bdccaffa3c8", gitPath: none(string)),
      requirements: {"req_1": range("~> 1.0.0"), "req_2": range("== 1.0.0")}.toOrderedTable)
    let hex = provided.toHexPackage("package")
    check hex.name == "package"
    check hex.repository == "local"
    check hex.releases.len == 1
    check hex.releases[0].version == v("1.0.0")
    check hex.releases[0].outerChecksum.len == 0
    check hex.releases[0].requirements.len == 2
    check hex.releases[0].requirements["req_1"] == Dependency(requirement: range("~> 1.0.0"))
    check hex.releases[0].requirements["req_2"] == Dependency(requirement: range("== 1.0.0"))

  test "provided_git_to_manifest":
    let provided = ProvidedPackage(version: v("1.0.0"),
      source: ProvidedPackageSource(kind: ppsGit, repo: "https://github.com/gleam-lang/gleam.git",
        commit: "bd9fe02f72250e6a136967917bcb1bdccaffa3c8", gitPath: none(string)),
      requirements: {"req_1": range("~> 1.0.0"), "req_2": range("== 1.0.0")}.toOrderedTable)
    check provided.toManifestPackage("package") == ManifestPackage(name: "package",
      version: v("1.0.0"), buildTools: @["gleam"], requirements: @["req_1", "req_2"],
      source: ManifestPackageSource(kind: mpsGit, vGit: ManifestPackageSourceGit(
        repo: "https://github.com/gleam-lang/gleam.git",
        commit: "bd9fe02f72250e6a136967917bcb1bdccaffa3c8", path: none(string))))

  test "provided_git_path_package_resolves_repo_relative_path":
    # upstream's `./test` folder holds the fixture `hello_world`, as tests/data does
    let repoRoot = expandFilename(fixtures)
    check resolveGitPathPackage("hello_world", "../hello_world", wibbleRepo,
      repoRoot / "hello_world", repoRoot) == (repoRoot / "hello_world", "hello_world")

  test "provided_git_path_package_child_uses_canonical_parent_location":
    inTempDir:
      let repo = dir / "repo"
      createDir(repo / "packages" / "package_a")
      createDir(repo / "packages" / "package_b")
      writeFile(repo / "packages" / "package_a" / "gleam.toml", "\nname = \"package_a\"\n" &
        "version = \"0.1.0\"\n\n[dependencies]\npackage_b = { path = \"../package_b\" }\n")
      writeFile(repo / "packages" / "package_b" / "gleam.toml",
        "\nname = \"package_b\"\nversion = \"0.2.0\"\n")
      var provided = initOrderedTable[string, ProvidedPackage]()
      var parents = @["root"]
      let repoRoot = expandFilename(repo)
      check providePackage("package_a", expandFilename(repo / "packages" / "package_a"),
        gitSource(some("packages/package_a")), newProjectPaths(getCurrentDir()), provided,
        parents, repoRoot) == range("== 0.1.0")
      let source = provided["package_b"].source
      check source.kind == ppsGit and source.repo == wibbleRepo and source.commit == commit
      check source.gitPath == some("packages/package_b")

  test "provided_git_path_package_to_repo_root_has_no_path":
    inTempDir:
      let repo = dir / "repo"
      createDir(repo / "backends" / "package_a")
      writeFile(repo / "gleam.toml", "\nname = \"package_b\"\nversion = \"0.2.0\"\n")
      writeFile(repo / "backends" / "package_a" / "gleam.toml", "\nname = \"package_a\"\n" &
        "version = \"0.1.0\"\n\n[dependencies]\npackage_b = { path = \"../..\" }\n")
      var provided = initOrderedTable[string, ProvidedPackage]()
      var parents = @["root"]
      let repoRoot = expandFilename(repo)
      check providePackage("package_a", expandFilename(repo / "backends" / "package_a"),
        gitSource(some("backends/package_a")), newProjectPaths(getCurrentDir()), provided,
        parents, repoRoot) == range("== 0.1.0")
      # a path dependency at the repository's root is the same as the git
      # dependency with no path, or it would be reported as a conflict
      let source = provided["package_b"].source
      check source.kind == ppsGit and source.repo == wibbleRepo and source.commit == commit
      check source.gitPath.isNone

  proc notFound(package, path, parentPath, repoRoot: string): Error =
    errorOf(proc () = discard resolveGitPathPackage(package, path, wibbleRepo, parentPath, repoRoot))

  test "provided_git_path_package_rejects_missing_directory":
    inTempDir:
      createDir(dir / "repo" / "parent")
      let repoRoot = expandFilename(dir / "repo")
      let error = notFound("missing", "../missing", repoRoot / "parent", repoRoot)
      check error.kind == ekGitDependencyPathNotFound
      check error.vGitDependencyPathNotFound == ErrorGitDependencyPathNotFound(
        package: "missing", path: "../missing", repo: wibbleRepo)

  test "resolve_git_subdir_accepts_directory_inside_repo":
    inTempDir:
      let clone = dir / "clone"
      createDir(clone / "sub")
      check resolveGitSubdir(clone, "sub") == some(expandFilename(clone) / "sub")

  test "resolve_git_subdir_rejects_missing_directory":
    inTempDir:
      createDir(dir / "clone")
      check resolveGitSubdir(dir / "clone", "missing").isNone

  test "resolve_git_subdir_rejects_symlink_escaping_repo":
    inTempDir:
      createDir(dir / "clone")
      createDir(dir / "outside")
      createSymlink(dir / "outside", dir / "clone" / "escape")
      check resolveGitSubdir(dir / "clone", "escape").isNone

  test "provided_git_path_package_rejects_escaping_path":
    inTempDir:
      createDir(dir / "repo" / "parent")
      createDir(dir / "outside")
      let repoRoot = expandFilename(dir / "repo")
      let error = notFound("package_a", "../../outside", repoRoot / "parent", repoRoot)
      check error.kind == ekGitDependencyPathNotFound
      check error.vGitDependencyPathNotFound == ErrorGitDependencyPathNotFound(
        package: "package_a", path: "../../outside", repo: wibbleRepo)

  test "provided_git_path_package_rejects_symlink_escaping_repo":
    inTempDir:
      createDir(dir / "repo" / "parent")
      createDir(dir / "outside")
      createSymlink(dir / "outside", dir / "repo" / "escape")
      let repoRoot = expandFilename(dir / "repo")
      let error = notFound("escape", "../escape", repoRoot / "parent", repoRoot)
      check error.kind == ekGitDependencyPathNotFound
      check error.vGitDependencyPathNotFound == ErrorGitDependencyPathNotFound(
        package: "escape", path: "../escape", repo: wibbleRepo)

  test "git_staging_path_is_clone_path_with_staging_suffix":
    let paths = newProjectPaths("/app")
    let repo = "https://github.com/gleam-lang/gleam.git"
    check paths.buildGitRepo(gitRepoDirName(repo)) == "/app/build/git/gleam-ea2aeaa3761e8bc6"
    check gitStagingPath(paths, repo, "wibble") ==
      "/app/build/git/gleam-ea2aeaa3761e8bc6-wibble-staging"

  test "git_checkout_cleanup_deletes_staging_directory":
    inTempDir:
      let stagingPath = dir / "clone-staging"
      createDir(stagingPath)
      writeFile(stagingPath / "gleam.toml", "name = \"wibble\"")
      GitCheckout(commit: commit, stagingPath: some(stagingPath)).cleanup()
      check not dirExists(stagingPath)

  test "git_checkout_cleanup_without_staging_is_noop":
    GitCheckout(commit: commit).cleanup()

  test "test_pretty_print_version_updates":
    var versions: PackageVersionDiffs
    versions["gleam_stdlib"] = (v("0.45.0"), v("0.46.0"))
    versions["wisp"] = (v("2.1.0"), v("2.1.1"))
    versions["very_long_package_name"] = (v("12.12.12"), v("120.12.12"))
    check prettyPrintVersionUpdates(versions).strip(leading = false) == """
Package                 Current   Latest
-------                 -------   ------
gleam_stdlib            0.45.0    0.46.0
very_long_package_name  12.12.12  120.12.12
wisp                    2.1.0     2.1.1"""
