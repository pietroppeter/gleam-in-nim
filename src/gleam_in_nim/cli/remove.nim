## port-of: compiler-cli/src/remove.rs
## port-status: draft
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-cli/src/remove.rs.

## `gleam remove`: take the packages out of `gleam.toml` (the first of
## `dependencies`, `dev_dependencies` and `dev-dependencies` that has each),
## then clean the manifest and `build/packages` of what is no longer needed.

import std/[options, os]
import ../[error, paths]
import ../toml except Error
import ../build/package_loader/gleam_file
import ../error/file_io
import ./[cli, dependencies, fs, toml_edit]

proc command*(paths: ProjectPaths, packages: seq[string]) =
  let rootConfig = paths.rootConfig
  var text = withFileIo(fs.read(rootConfig))
  var error: Option[toml.Error]
  discard toml.parse(text, error)
  if error.isSome:
    raise compileFailure(Error(kind: ekFileIo, vFileIo: FileIoError(kind: fkFile,
      action: action(fiaParse), path: rootConfig, cause: other($error.get))))

  var packagesNotExist: seq[string]
  for package in packages:
    var removed = false
    for table in ["dependencies", "dev_dependencies", "dev-dependencies"]:
      let edited = text.removeKey(table, package)
      if edited.isSome:
        text = edited.get
        removed = true
        break
    if not removed: packagesNotExist.add package

  if packagesNotExist.len > 0:
    raise compileFailure(Error(kind: ekRemovedPackagesNotExist,
                               vRemovedPackagesNotExist: packagesNotExist))

  withFileIo(fs.write(rootConfig, rendered(text)))

  if fileExists(paths.manifest):
    discard cleanup(paths, newReporter())
