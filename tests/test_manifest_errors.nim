## port-part-of: compiler-core/src/manifest.rs
## port-part-of-note: the tests of reading a manifest with a wrong name or path, at the end of that file
## port-status: conformant
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/manifest.rs.

## Each test reads the manifest written in the Rust test (taken from upstream's
## source, not retyped) and compares the error with upstream's snapshot.

import std/[os, strutils]
import gleam_in_nim/[manifest, toml_de]
import gleam_in_nim/toml except Error
import ../tools/[harvest, snapshots]

const refDir = currentSourcePath().parentDir / "golden" / "units"  # copies of the reference files
let rust = readFile(refDir / "compiler-core/src/manifest.rs")

proc manifestOf(test: string): string =
  ## The TOML of the test: the first string literal of its body.
  stringLiterals(rustFunctionBody(rust, test))[0]

proc checkError(test: string) =
  let r = parseManifest(manifestOf(test))
  doAssert not r.isOk, test
  let snap = loadSnap(refDir, "compiler-core/src/snapshots/gleam_core__manifest__" & test & ".snap")
  doAssert ($r.error).strip == snap.section("").strip, test & "\n" & $r.error

block invalidRequirementsDependencyName: checkError("invalid_requirements_dependency_name")
block invalidPackagesDependencyName: checkError("invalid_packages_dependency_name")
block invalidPackagesOtpAppName: checkError("invalid_packages_otp_app_name")
block gitPackageWithEscapingPath: checkError("git_package_with_escaping_path")

block noOtpApp:
  doAssert parseManifest(manifestOf("no_otp_app")).isOk

echo "manifest errors: 5 tests passed"
