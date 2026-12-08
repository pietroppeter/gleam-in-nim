## port-of: compiler-core/src/paths.rs
## port-status: verified
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/paths.rs.

## Where a project keeps its files: sources, build directories, the caches.
##
## Upstream finds the user's cache directory with the crate dirs-next; the port
## uses `std/os.getCacheDir`, which looks in the same places (XDG_CACHE_HOME or
## ~/.cache on Linux, ~/Library/Caches on macOS, the local app data on
## Windows).

from std/os import getCacheDir
import ./[build, io, manifest]

const ArtefactDirectoryName* = "_gleam_artefacts"

type ProjectPaths* = object
  root: string

func newProjectPaths*(root: string): ProjectPaths = ProjectPaths(root: root)

func atFilesystemRoot*(): ProjectPaths =
  newProjectPaths(when defined(windows): r"C:\" else: "/")

func root*(self: ProjectPaths): string = self.root

func rootConfig*(self: ProjectPaths): string = self.root.joinPath("gleam.toml")

func readme*(self: ProjectPaths): string = self.root.joinPath("README.md")

func manifest*(self: ProjectPaths): string = self.root.joinPath("manifest.toml")

func srcDirectory*(self: ProjectPaths): string = self.root.joinPath("src")

func testDirectory*(self: ProjectPaths): string = self.root.joinPath("test")

func devDirectory*(self: ProjectPaths): string = self.root.joinPath("dev")

func buildDirectory*(self: ProjectPaths): string = self.root.joinPath("build")

func buildPackagesDirectory*(self: ProjectPaths): string =
  self.buildDirectory.joinPath("packages")

func buildGitDirectory*(self: ProjectPaths): string = self.buildDirectory.joinPath("git")

func buildGitRepo*(self: ProjectPaths, name: string): string =
  self.buildGitDirectory.joinPath(name)

func buildPackagesToml*(self: ProjectPaths): string =
  self.buildPackagesDirectory.joinPath("packages.toml")

func buildPackagesPackage*(self: ProjectPaths, packageName: string): string =
  self.buildPackagesDirectory.joinPath(packageName)

# build_deps_package_config
func buildPackagesPackageConfig*(self: ProjectPaths, packageName: string): string =
  self.buildPackagesPackage(packageName).joinPath("gleam.toml")

func buildExportHexTarball*(self: ProjectPaths, packageName, version: string): string =
  self.buildDirectory.joinPath(packageName & "-" & version & ".tar")

func buildDirectoryForMode*(self: ProjectPaths, mode: Mode): string =
  self.buildDirectory.joinPath($mode)

func erlangShipmentDirectory*(self: ProjectPaths): string =
  self.buildDirectory.joinPath("erlang-shipment")

func buildDocumentationDirectory*(self: ProjectPaths, package: string): string =
  self.buildDirectoryForMode(mdDev).joinPath("docs").joinPath(package)

func buildDirectoryForTarget*(self: ProjectPaths, mode: Mode, target: Target): string =
  let target = case target
    of tgErlang: "erlang"
    of tgJavaScript: "javascript"
  self.buildDirectoryForMode(mode).joinPath(target)

func buildDirectoryForPackage*(self: ProjectPaths, mode: Mode, target: Target,
                               applicationName: string): string =
  ## Note this uses the "application name", not the name of this package.
  ## This is because in BEAM applications one can specify an application
  ## name that is not the same as the Hex package name. Ideally we would
  ## always use the package name, but the BEAM runtime knows nothing
  ## about packages, only applications, so it will look on the filesystem
  ## for the application name when loading it.
  self.buildDirectoryForTarget(mode, target).joinPath(applicationName)

func buildPackagesEbinsGlob*(self: ProjectPaths, mode: Mode, target: Target): string =
  self.buildDirectoryForPackage(mode, target, "*").joinPath("ebin")

func buildConfigurationFingerprint*(self: ProjectPaths, mode: Mode, target: Target): string =
  ## A path to a special file that contains the version of gleam
  ## that last built the artefacts along with build-impacting
  ## configuration, such as whether to generate source maps. If
  ## this file does not match the current version of gleam we
  ## will rebuild from scratch
  self.buildDirectoryForTarget(mode, target).joinPath("fingerprint")

func pathDependencyGleamTomlPath*(self: ProjectPaths, dependencyPath: string): string =
  ## The path to the source gleam.toml file for a path dependency.
  # `Utf8Path::join`: an absolute path replaces the root
  (if (dependencyPath.len > 0 and dependencyPath[0] == '/'): dependencyPath else: self.root.joinPath(dependencyPath)).joinPath("gleam.toml")

func dependencyGleamTomlFingerprintPath*(self: ProjectPaths, dependencyName: string): string =
  self.buildPackagesDirectory.joinPath(dependencyName & ".config_fingerprint")

proc defaultGlobalGleamCache*(): string =
  getCacheDir().joinPath("gleam")

proc globalHexpmCache(): string =
  defaultGlobalGleamCache().joinPath("hex").joinPath("hexpm")

proc globalPackagesCache*(): string = globalHexpmCache().joinPath("packages")

proc globalPackageCachePackageTarball*(checksum: Base16Checksum): string =
  globalPackagesCache().joinPath(encodeUpper(checksum.bytes) & ".tar")

proc globalHexpmOauthCredentialsPath*(): string =
  globalHexpmCache().joinPath("credentials.toml")

proc globalHexpmLegacyCredentialsPath*(): string =
  globalHexpmCache().joinPath("credentials")

func unnest*(within: string): string =
  ## A relative path of `..` for each component of `within`.
  for _ in within.components:
    result = result.joinPath("..")
