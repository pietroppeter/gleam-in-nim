## port-of: compiler-cli/src/add.rs
## port-status: draft
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-cli/src/add.rs.

## `gleam add`: resolve and download the project with the new packages,
## then require in `gleam.toml` at least the version chosen for each, up to
## the next major, and write the same range in `manifest.toml`. The edits of
## the two files are toml_edit's (`toml_edit.nim`).

import std/[options, strutils]
import ../[error, manifest, paths, requirement]
import ../hexpm/version
import ../toml except Error
import ../build/package_loader/gleam_file
import ../error/file_io
import ./[cli, config, dependencies, fs, toml_edit]

proc versionToString*(version: Version): string =
  ## `version_to_string`: major.minor.patch, then the pre-release and the
  ## build.
  result = $version.major & "." & $version.minor & "." & $version.patch
  if version.pre.len > 0:
    result.add '-'
    for i, identifier in version.pre:
      if i != 0: result.add '.'
      case identifier.kind
      of ikNumeric: result.add $identifier.vNumeric
      of ikAlphaNumeric: result.add identifier.vAlphaNumeric
  if version.build.isSome:
    result.add '+'
    result.add version.build.get

proc readTomlEdit(path: string): string =
  ## `read_toml_edit`: the text, once it is known to be TOML.
  result = withFileIo(fs.read(path))
  var error: Option[toml.Error]
  discard toml.parse(result, error)
  if error.isSome:
    raise compileFailure(Error(kind: ekFileIo, vFileIo: FileIoError(kind: fkFile,
      action: action(fiaParse), path: path, cause: other($error.get))))

proc command*(paths: ProjectPaths, packagesToAdd: seq[string], dev: bool) =
  let config = readRootConfig(paths)
  for name in packagesToAdd:
    if name == config.name:
      raise compileFailure(Error(kind: ekCannotAddSelfAsDependency,
                                 vCannotAddSelfAsDependency: config.name))
  var newPackageRequirements: seq[(string, Requirement)]
  for specifier in packagesToAdd:
    newPackageRequirements.add parseGleamAddSpecifier(specifier)

  let manifest = resolveAndDownload(paths, newReporter(), some((newPackageRequirements, dev)),
    @[], DependencyManagerConfig(useManifest: umYes, checkMajorVersions: cmvNo))

  var gleamToml = readTomlEdit(paths.rootConfig)
  var manifestToml = readTomlEdit(paths.manifest)

  for (addedPackage, _) in newPackageRequirements:
    var found = false
    var version: Version
    for package in manifest.packages:
      if package.name == addedPackage:
        version = package.version
        found = true
        break
    doAssert found, "Added package not found in resolved manifest"
    let range = ">= " & versionToString(version) & " and < " & $(version.major + 1) & ".0.0"
    if dev:
      # the deprecated name when the file uses it
      let name = if gleamToml.hasTable("dev-dependencies"): "dev-dependencies"
                 else: "dev_dependencies"
      gleamToml = gleamToml.setValue(name, addedPackage, range)
    else:
      gleamToml = gleamToml.setValue("dependencies", addedPackage, range)
    manifestToml = manifestToml.setInlineValue("requirements", addedPackage, "version", range)

  withFileIo(fs.write(paths.rootConfig, gleamToml))
  withFileIo(fs.write(paths.manifest, manifestToml))
