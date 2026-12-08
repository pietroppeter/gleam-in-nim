## port-part-of: compiler-cli/src/config.rs
## (`root_config` (`readRootConfig`), `read`, `ensure_config_exists`, `PackageKind` and `find_package_config_for_module`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-cli/src/config.rs.

## Which package a module belongs to, for `gleam run --module`: a dependency
## that has the module in its `src`, or else the root package.

import std/os
import ../[config, error, manifest, paths]
from ../io import nil
import ../error/file_io
import ../build/package_loader/gleam_file
import ./fs

type PackageKind* = enum
  pkDependency
  pkRoot

proc readConfig*(configPath: string): PackageConfig =
  ## `read`.
  let parsed = parsePackageConfig(withFileIo(fs.read(configPath)))
  if not parsed.isOk:
    raise compileFailure(Error(kind: ekFileIo, vFileIo: FileIoError(kind: fkFile,
      action: action(fiaParse), path: configPath, cause: other($parsed.error))))
  parsed.value

proc readRootConfig*(paths: ProjectPaths): PackageConfig =
  ## `root_config`
  readConfig(paths.rootConfig)

proc ensureConfigExists*(paths: ProjectPaths) =
  ## Fails when the project has no `gleam.toml`.
  let path = paths.rootConfig
  if not fileExists(path):
    raise compileFailure(Error(kind: ekFileIo, vFileIo: FileIoError(kind: fkFile,
      action: action(fiaRead), path: path, cause: other("File not found"))))

proc packageRoot*(package: ManifestPackage, projectPaths: ProjectPaths): string =
  case package.source.kind
  # `Utf8Path::join`, which keeps `..` (std/os's `/` would fold it away)
  of mpsLocal: io.joinPath(projectPaths.root, package.source.vLocal.path)
  of mpsHex, mpsGit: projectPaths.buildPackagesPackage(package.name)

proc findPackageConfigForModule*(modPath: string, manifest: Manifest,
                                 projectPaths: ProjectPaths): (PackageConfig, PackageKind) =
  ## Get the config for a dependency module. Return the config for the current
  ## project if a dependency doesn't have a config file.
  for package in manifest.packages:
    # Not a Gleam package
    if "gleam" notin package.buildTools: continue
    let root = packageRoot(package, projectPaths)
    let modulePath = io.joinPath(io.joinPath(root, "src"), modPath & ".gleam")
    # This package doesn't have the module we're looking for
    if not fileExists(modulePath): continue
    return (readConfig(io.joinPath(root, "gleam.toml")), pkDependency)
  (readRootConfig(projectPaths), pkRoot)
