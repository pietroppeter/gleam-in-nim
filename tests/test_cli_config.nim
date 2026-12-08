## port-part-of: compiler-cli/src/config.rs
## port-part-of-note: the tests at the end of that file
## port-status: conformant
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-cli/src/config.rs.

## Upstream's tests of `package_root`: where a dependency's files are.

import std/options
import gleam_in_nim/[manifest, paths]
import gleam_in_nim/hexpm/version
import gleam_in_nim/cli/config as cliconfig

let projectPaths = newProjectPaths("/app")

proc package(source: ManifestPackageSource): ManifestPackage =
  ManifestPackage(name: "the_package", version: Version.new(1, 0, 0), buildTools: @["gleam"],
                  otpApp: none(string), requirements: @[], source: source)

block packageRootHex:
  let p = package(ManifestPackageSource(kind: mpsHex, vHex: ManifestPackageSourceHex()))
  doAssert packageRoot(p, projectPaths) == "/app/build/packages/the_package"

block packageRootGit:
  let p = package(ManifestPackageSource(kind: mpsGit, vGit: ManifestPackageSourceGit(
    repo: "repo", commit: "commit", path: none(string))))
  doAssert packageRoot(p, projectPaths) == "/app/build/packages/the_package"

block packageRootLocal:
  let p = package(ManifestPackageSource(kind: mpsLocal, vLocal: ManifestPackageSourceLocal(
    path: "../wibble")))
  doAssert packageRoot(p, projectPaths) == "/app/../wibble"

echo "cli config: 3 tests passed"
