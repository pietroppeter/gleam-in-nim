## port-part-of: compiler-core/src/build/tests.rs
## port-part-of: compiler-core/src/build.rs
## port-part-of: compiler-core/src/paths.rs
## port-part-of-note: the unit tests of those files: which build tools can build a package,
## which modes compile `dev/` and `test/`, and where the Hex cache keeps tarballs
## port-status: conformant
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2022 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), the files above.

import std/strutils
import gleam_in_nim/[build, error, manifest, paths]
import gleam_in_nim/build/project_compiler

proc withBuildTools(tools: openArray[string]): ManifestPackage =
  ## `ManifestPackage::default().with_build_tools(...)`
  ManifestPackage(buildTools: @tools)

proc unsupported(package: ManifestPackage): seq[string] =
  ## The build tools of the `Error::UnsupportedBuildTool` raised, with an empty package name.
  try:
    discard usableBuildTools(package)
    doAssert false, "expected an error"
  except CompileFailure as failure:
    doAssert failure.error.kind == ekUnsupportedBuildTool
    doAssert failure.error.vUnsupportedBuildTool.package == ""
    return failure.error.vUnsupportedBuildTool.buildTools

# compiler-core/src/build/tests.rs

block usableBuildToolUnknown:
  doAssert unsupported(withBuildTools(["unknown"])) == @["unknown"]

block usableBuildToolNone:
  doAssert unsupported(ManifestPackage()).len == 0

block usableBuildToolOnlyMix:
  doAssert usableBuildTools(withBuildTools(["mix"])) == @[btMix]

block usableBuildToolOnlyRebar3:
  doAssert usableBuildTools(withBuildTools(["rebar3"])) == @[btRebar3]

block usableBuildToolOnlyGleam:
  doAssert usableBuildTools(withBuildTools(["gleam"])) == @[btGleam]

block usableBuildToolMixThenRebar3:
  doAssert usableBuildTools(withBuildTools(["mix", "rebar3"])) == @[btMix, btRebar3]

# compiler-core/src/build.rs

block modeIncludesDevCode:
  doAssert mdDev.includesDevCode
  doAssert mdLsp.includesDevCode
  doAssert not mdProd.includesDevCode

# compiler-core/src/paths.rs

block paths:
  doAssert defaultGlobalGleamCache().endsWith("gleam")
  doAssert globalPackagesCache().endsWith("hex/hexpm/packages")
  doAssert globalPackageCachePackageTarball(Base16Checksum(bytes: @[0'u8, 0, 0, 0])).endsWith(
    "hex/hexpm/packages/00000000.tar")
  doAssert globalPackageCachePackageTarball(Base16Checksum(bytes: @[0x3A'u8, 0x21, 0xF4])).endsWith(
    "hex/hexpm/packages/3A21F4.tar")

echo "build units: 8 tests passed"
