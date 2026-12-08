## port-part-of: compiler-core/src/manifest.rs
## port-status: draft
# SPDX-License-Identifier: Apache-2.0
#
# Upstream's tests of writing manifest.toml (`manifest_toml_format`,
# `git_package_path_with_backslashes_is_normalised`), of `manifest_update_tests`,
# of config/stale_package_remover.rs and of `PackageConfig::locked` (config.rs).
import std/[algorithm, options, tables, unittest]
import ../src/gleam_in_nim/[config, manifest, requirement]
import ../src/gleam_in_nim/config/stale_package_remover
import ../src/gleam_in_nim/hexpm/version

const home = "/home/louis/packages/some_folder"
const package = "/home/louis/packages/path/to/package"
const gleamRepo = "https://github.com/gleam-lang/gleam.git"
const commit = "bd9fe02f72250e6a136967917bcb1bdccaffa3c8"

proc hexReq(range: string): Requirement = Requirement.hex(range).get
proc v(major, minor, patch: uint32): Version = Version.new(major, minor, patch)
proc hexSource(bytes: seq[uint8]): ManifestPackageSource =
  ManifestPackageSource(kind: mpsHex, vHex: ManifestPackageSourceHex(
    outerChecksum: Base16Checksum(bytes: bytes)))
proc gitSource(path: Option[string]): ManifestPackageSource =
  ManifestPackageSource(kind: mpsGit, vGit: ManifestPackageSourceGit(
    repo: gleamRepo, commit: commit, path: path))
proc pkg(name: string, version: Version, buildTools: seq[string],
         source: ManifestPackageSource, requirements: seq[string] = @[],
         otpApp = none(string)): ManifestPackage =
  ManifestPackage(name: name, version: version, buildTools: buildTools,
                  otpApp: otpApp, requirements: requirements, source: source)

suite "manifest: writing manifest.toml":
  test "manifest_toml_format":
    let manifest = Manifest(
      requirements: {"zzz": hexReq("> 0.0.0"), "aaa": hexReq("> 0.0.0"),
                     "awsome_local2": Requirement.git(gleamRepo, "bd9fe02f"),
                     "awsome_local3": Requirement.gitWithPath(gleamRepo, "bd9fe02f", "packages/sub"),
                     "awsome_local1": Requirement.path("../path/to/package"),
                     "gleam_stdlib": hexReq("~> 0.17"),
                     "gleeunit": hexReq("~> 0.1")}.toOrderedTable,
      packages: @[
        pkg("gleam_stdlib", v(0, 17, 1), @["gleam"], hexSource(@[1'u8, 22])),
        pkg("aaa", v(0, 4, 0), @["rebar3", "make"], hexSource(@[3'u8, 22]),
            @["zzz", "gleam_stdlib"], some("aaa_app")),
        pkg("zzz", v(0, 4, 0), @["mix"], hexSource(@[3'u8, 22])),
        pkg("awsome_local2", v(1, 2, 3), @["gleam"], gitSource(none(string))),
        pkg("awsome_local3", v(1, 2, 3), @["gleam"], gitSource(some("packages/sub"))),
        pkg("awsome_local1", v(1, 2, 3), @["gleam"], ManifestPackageSource(
          kind: mpsLocal, vLocal: ManifestPackageSourceLocal(path: package))),
        pkg("gleeunit", v(0, 4, 0), @["gleam"], hexSource(@[3'u8, 46]), @["gleam_stdlib"])])
    check manifest.toToml(home) == """# Do not manually edit this file, it is managed by Gleam.
#
# This file locks the dependency versions used, to make your build
# deterministic and to prevent unexpected versions from being included
# in your application.
#
# You should check this file into your source control repository.

packages = [
  { name = "aaa", version = "0.4.0", build_tools = ["rebar3", "make"], requirements = ["gleam_stdlib", "zzz"], otp_app = "aaa_app", source = "hex", outer_checksum = "0316" },
  { name = "awsome_local1", version = "1.2.3", build_tools = ["gleam"], requirements = [], source = "local", path = "../path/to/package" },
  { name = "awsome_local2", version = "1.2.3", build_tools = ["gleam"], requirements = [], source = "git", repo = "https://github.com/gleam-lang/gleam.git", commit = "bd9fe02f72250e6a136967917bcb1bdccaffa3c8" },
  { name = "awsome_local3", version = "1.2.3", build_tools = ["gleam"], requirements = [], source = "git", repo = "https://github.com/gleam-lang/gleam.git", commit = "bd9fe02f72250e6a136967917bcb1bdccaffa3c8", path = "packages/sub" },
  { name = "gleam_stdlib", version = "0.17.1", build_tools = ["gleam"], requirements = [], source = "hex", outer_checksum = "0116" },
  { name = "gleeunit", version = "0.4.0", build_tools = ["gleam"], requirements = ["gleam_stdlib"], source = "hex", outer_checksum = "032E" },
  { name = "zzz", version = "0.4.0", build_tools = ["mix"], requirements = [], source = "hex", outer_checksum = "0316" },
]

[requirements]
aaa = { version = "> 0.0.0" }
awsome_local1 = { path = "../path/to/package" }
awsome_local2 = { git = "https://github.com/gleam-lang/gleam.git", ref = "bd9fe02f" }
awsome_local3 = { git = "https://github.com/gleam-lang/gleam.git", ref = "bd9fe02f", path = "packages/sub" }
gleam_stdlib = { version = "~> 0.17" }
gleeunit = { version = "~> 0.1" }
zzz = { version = "> 0.0.0" }
"""

  test "git_package_path_with_backslashes_is_normalised":
    let manifest = Manifest(packages: @[
      pkg("wibble", v(1, 0, 0), @["gleam"], gitSource(some("packages\\wibble")))])
    check manifest.toToml(home) == """# Do not manually edit this file, it is managed by Gleam.
#
# This file locks the dependency versions used, to make your build
# deterministic and to prevent unexpected versions from being included
# in your application.
#
# You should check this file into your source control repository.

packages = [
  { name = "wibble", version = "1.0.0", build_tools = ["gleam"], requirements = [], source = "git", repo = "https://github.com/gleam-lang/gleam.git", commit = "bd9fe02f72250e6a136967917bcb1bdccaffa3c8", path = "packages/wibble" },
]

[requirements]
"""

  test "a written manifest reads back to the same value":
    let manifest = Manifest(
      requirements: {"gleam_stdlib": hexReq(">= 0.44.0 and < 2.0.0")}.toOrderedTable,
      packages: @[pkg("gleam_stdlib", v(0, 62, 1), @["gleam"], hexSource(@[0xAB'u8, 0x01]))])
    let back = parseManifest(manifest.toToml("/"))
    check back.isOk
    check back.value.toToml("/") == manifest.toToml("/")

suite "manifest: manifest_update_tests":
  proc hexPkg(name: string, version: Version): ManifestPackage =
    pkg(name, version, @[], hexSource(@[]))

  test "resolved_with_updated":
    let old = Manifest(packages: @[
      hexPkg("unchanged1", v(3, 0, 0)), hexPkg("unchanged2", v(0, 1, 0)),
      hexPkg("changed1", v(3, 0, 0)), hexPkg("changed2", v(0, 1, 0)),
      hexPkg("removed1", v(10, 0, 0)), hexPkg("removed2", v(20, 1, 0))])
    let new = Manifest(packages: @[
      hexPkg("new1", v(1, 0, 0)), hexPkg("new2", v(2, 1, 0)),
      hexPkg("unchanged1", v(3, 0, 0)), hexPkg("unchanged2", v(0, 1, 0)),
      hexPkg("changed1", v(5, 0, 0)), hexPkg("changed2", v(3, 0, 0))])
    var changes = PackageChanges.betweenManifests(old, new)
    changes.added.sort(proc (a, b: (string, Version)): int = cmp(a[0], b[0]))
    changes.changed.sort(proc (a, b: Changed): int = cmp(a.name, b.name))
    changes.removed.sort()
    check changes.added == @[("new1", v(1, 0, 0)), ("new2", v(2, 1, 0))]
    check changes.changed == @[Changed(name: "changed1", old: v(3, 0, 0), new: v(5, 0, 0)),
                               Changed(name: "changed2", old: v(0, 1, 0), new: v(3, 0, 0))]
    check changes.removed == @["removed1", "removed2"]

  test "resolved_with_source_type_change":
    let local = ManifestPackageSource(kind: mpsLocal,
                                      vLocal: ManifestPackageSourceLocal(path: "wibble"))
    let old = Manifest(packages: @[pkg("wibble", v(1, 0, 0), @[], local)])
    let new = Manifest(packages: @[pkg("wibble", v(1, 0, 0), @[], hexSource(@[]))])
    let changes = PackageChanges.betweenManifests(old, new)
    check changes.changed.len == 0
    check changes.removed == @["wibble"]
    check changes.added == @[("wibble", v(1, 0, 0))]

  test "resolved_with_git_path_change_same_commit":
    let old = Manifest(packages: @[pkg("wibble", v(1, 0, 0), @[], gitSource(some("packages/a")))])
    let new = Manifest(packages: @[pkg("wibble", v(1, 0, 0), @[], gitSource(some("packages/b")))])
    let changes = PackageChanges.betweenManifests(old, new)
    check changes.changedGit == @[ChangedGit(name: "wibble", oldHash: commit, newHash: commit)]
    check changes.added.len == 0
    check changes.changed.len == 0
    check changes.removed.len == 0

suite "config: stale_package_remover and locked":
  proc manifestPackage(name, version: string, requirements: seq[string]): ManifestPackage =
    pkg(name, Version.parse(version).value, @[], hexSource(@[]), requirements)
  proc lockedVersions(pairs: openArray[(string, string)]): Table[string, Version] =
    for (name, version) in pairs: result[name] = Version.parse(version).value
  proc asTable(t: OrderedTable[string, Version]): Table[string, Version] =
    for k, v in t: result[k] = v
  proc config(deps, devDeps: openArray[(string, string)]): PackageConfig =
    result = defaultPackageConfig()
    result.dependencies = initOrderedTable[string, Requirement]()
    result.devDependencies = initOrderedTable[string, Requirement]()
    for (name, range) in deps: result.dependencies[name] = hexReq(range)
    for (name, range) in devDeps: result.devDependencies[name] = hexReq(range)

  test "optional_package_not_in_manifest":
    let requirements = {"required_package": hexReq("1.0.0")}.toOrderedTable
    let manifest = Manifest(requirements: requirements, packages: @[
      manifestPackage("required_package", "1.0.0", @["optional_package"])])
    check freshAndLocked(requirements, manifest).asTable ==
      lockedVersions({"required_package": "1.0.0"})

  test "locked_no_manifest":
    let c = config({"prod1": "~> 1.0", "prod2": "~> 2.0"}, {"dev1": "~> 1.0", "dev2": "~> 2.0"})
    check c.locked(none(Manifest)).len == 0

  test "locked_no_changes":
    let c = config({"prod1": "~> 1.0", "prod2": "~> 2.0"}, {"dev1": "~> 1.0", "dev2": "~> 2.0"})
    let manifest = Manifest(requirements: c.allDirectDependencies, packages: @[
      manifestPackage("prod1", "1.1.0", @[]), manifestPackage("prod2", "1.2.0", @[]),
      manifestPackage("dev1", "1.1.0", @[]), manifestPackage("dev2", "1.2.0", @[])])
    check c.locked(some(manifest)).asTable == lockedVersions(
      {"prod1": "1.1.0", "prod2": "1.2.0", "dev1": "1.1.0", "dev2": "1.2.0"})

  test "locked_some_removed":
    let c = config({"prod1": "~> 1.0"}, {"dev2": "~> 2.0"})
    let manifest = Manifest(requirements: c.allDirectDependencies, packages: @[
      manifestPackage("prod1", "1.1.0", @[]), manifestPackage("prod2", "1.2.0", @[]),
      manifestPackage("dev1", "1.1.0", @[]), manifestPackage("dev2", "1.2.0", @[])])
    check c.locked(some(manifest)).asTable == lockedVersions(
      {"prod1": "1.1.0", "dev2": "1.2.0"})

  test "locked_some_changed":
    let c = config({"prod1": "~> 3.0", "prod2": "~> 2.0"}, {"dev1": "~> 3.0", "dev2": "~> 2.0"})
    let manifest = Manifest(
      requirements: {"prod1": hexReq("~> 1.0"), "prod2": hexReq("~> 2.0"),
                     "dev1": hexReq("~> 1.0"), "dev2": hexReq("~> 2.0")}.toOrderedTable,
      packages: @[
        manifestPackage("prod1", "1.1.0", @[]), manifestPackage("prod2", "1.2.0", @[]),
        manifestPackage("dev1", "1.1.0", @[]), manifestPackage("dev2", "1.2.0", @[])])
    check c.locked(some(manifest)).asTable == lockedVersions(
      {"prod2": "1.2.0", "dev2": "1.2.0"})

  test "locked_nested_are_removed_too":
    let c = config({"1": "~> 2.0", "2": "~> 1.0"}, [])
    let manifest = Manifest(
      requirements: {"1": hexReq("~> 1.0"), "2": hexReq("~> 1.0")}.toOrderedTable,
      packages: @[
        manifestPackage("1", "1.1.0", @["1.1", "1.2"]),
        manifestPackage("1.1", "1.1.0", @["1.1.1", "1.1.2"]),
        manifestPackage("1.1.1", "1.1.0", @["shared"]),
        manifestPackage("1.1.2", "1.1.0", @[]),
        manifestPackage("1.2", "1.1.0", @["1.2.1", "1.2.2"]),
        manifestPackage("1.2.1", "1.1.0", @[]),
        manifestPackage("1.2.2", "1.1.0", @[]),
        manifestPackage("2", "2.1.0", @["2.1", "2.2"]),
        manifestPackage("2.1", "2.1.0", @["2.1.1", "2.1.2"]),
        manifestPackage("2.1.1", "2.1.0", @[]),
        manifestPackage("2.1.2", "2.1.0", @[]),
        manifestPackage("2.2", "2.1.0", @["2.2.1", "2.2.2", "shared"]),
        manifestPackage("2.2.1", "2.1.0", @[]),
        manifestPackage("2.2.2", "2.1.0", @[]),
        manifestPackage("shared", "2.1.0", @[])])
    check c.locked(some(manifest)).asTable == lockedVersions({
      "2": "2.1.0", "2.1": "2.1.0", "2.1.1": "2.1.0", "2.1.2": "2.1.0", "2.2": "2.1.0",
      "2.2.1": "2.1.0", "2.2.2": "2.1.0", "shared": "2.1.0"})

  test "locked_unlock_new":
    let c = config({"1": "~> 1.0", "2": "~> 1.0", "3": "~> 3.0"}, [])
    let manifest = Manifest(
      requirements: {"1": hexReq("~> 1.0"), "2": hexReq("~> 1.0")}.toOrderedTable,
      packages: @[manifestPackage("1", "1.1.0", @["3"]), manifestPackage("2", "1.1.0", @["3"]),
                  manifestPackage("3", "1.1.0", @[])])
    check c.locked(some(manifest)).asTable == lockedVersions({"1": "1.1.0", "2": "1.1.0"})
