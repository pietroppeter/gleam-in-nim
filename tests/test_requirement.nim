## port-part-of: compiler-core/src/requirement.rs
## port-part-of-note: the tests at the end of that file
## port-status: conformant
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/requirement.rs.

## Upstream's tests of reading requirements from TOML; the three errors are
## compared with upstream's snapshots.

import std/[os, options, strutils, tables]
import gleam_in_nim/[requirement, toml_de]
import gleam_in_nim/toml except Error
import ../tools/snapshots

proc readDeps(v: Value): Table[string, Requirement] =
  ## `HashMap<String, Requirement>`
  readMap(v, "a map", key, item):
    result[key.value] = readRequirement(item)

proc snapshot(name: string): string =
  const refDir = currentSourcePath().parentDir / "golden" / "units"  # copies of the reference files
  loadSnap(refDir, "compiler-core/src/snapshots/gleam_core__requirement__tests__" & name &
           ".snap").section("")

proc errorOf(toml: string): string =
  # Nim drops the newline right after `"""`, Rust's `r#"` keeps it
  let r = fromStr("\n" & toml, readDeps)
  doAssert not r.isOk
  $r.error

block readRequirement:
  let toml = """
            short = "~> 0.5"
            hex = { version = "~> 1.0.0" }
            local = { path = "/path/to/package" }
            github = { git = "https://github.com/gleam-lang/otp.git", ref = "4d34935" }
        """
  let r = fromStr("\n" & toml, readDeps)
  doAssert r.isOk
  let deps = r.value
  doAssert deps["short"] == Requirement.hex("~> 0.5").get
  doAssert deps["hex"] == Requirement.hex("~> 1.0.0").get
  doAssert deps["local"] == Requirement.path("/path/to/package")
  doAssert deps["github"] == Requirement.git("https://github.com/gleam-lang/otp.git", "4d34935")

block readWrongVersion:
  let toml = """
            short = ">= 2.0 and < 3.0.0"
        """
  doAssert errorOf(toml).strip == snapshot("read_wrong_version").strip

block readGitRequirementWithEscapingPath:
  let toml = """
            monorepo = { git = "https://github.com/gleam-lang/gleam.git", ref = "main", path = "../escape" }
        """
  doAssert errorOf(toml).strip == snapshot("read_git_requirement_with_escaping_path").strip

block readGitRequirementWithEmptyPath:
  let toml = """
            monorepo = { git = "https://github.com/gleam-lang/gleam.git", ref = "main", path = "" }
        """
  doAssert errorOf(toml).strip == snapshot("read_git_requirement_with_empty_path").strip

echo "requirement: 4 tests passed"
