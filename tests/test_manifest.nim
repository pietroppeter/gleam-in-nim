# SPDX-License-Identifier: Apache-2.0
#
# The port reads manifest.toml as the reference compiler does: for every document of
# tests/golden/config/manifest_cases.txt (Gleam's own manifest.toml files and mutations of
# them), the value as serde_json writes it, or the error as toml renders it, recorded from
# `toml::from_str::<Manifest>` by tests/differential/config/run.sh.
import std/[os, strutils, unittest]
import ../src/gleam_in_nim/[manifest, toml]
import differential/config/driver

suite "manifest: the reference's answers":
  test "every committed document reads to the reference's value or error":
    let dir = currentSourcePath.parentDir / "golden" / "config"
    let cases = readFile(dir / "manifest_cases.txt").splitLines
    let expected = readFile(dir / "manifest_expected.txt").splitLines
    check cases.len == expected.len
    var failed = 0
    for i in 0 ..< cases.len:
      if cases[i].len == 0: continue
      if answerHex("manifest", cases[i]) != expected[i]:
        inc failed
        if failed <= 3: checkpoint "case " & $(i + 1) & ": " & parseHexStr(cases[i]).escape
    check failed == 0

suite "manifest: serde's messages":
  proc message(input: string): string =
    let r = parseManifest(input)
    check not r.isOk
    if r.isOk: "" else: r.error.message

  test "a missing field, at the table that lacks it":
    check message("requirements = {}\n") == "missing field `packages`"
  test "a requirement that is none of the three kinds":
    check message("packages = []\n[requirements]\nx = { version = \"1.0.0\", path = \"p\" }\n") ==
      "data did not match any variant of untagged enum Requirement"
  test "an unknown source, from the flattened tag":
    check message("requirements = {}\npackages = [{ name = \"a\", version = \"1.0.0\", " &
                  "build_tools = [], requirements = [], source = \"svn\" }]\n") ==
      "unknown variant `svn`, expected one of `hex`, `git`, `local`"
  test "a checksum of odd length":
    check message("requirements = {}\npackages = [{ name = \"a\", version = \"1.0.0\", " &
                  "build_tools = [], requirements = [], source = \"hex\", outer_checksum = \"ABC\" }]\n") ==
      "Base16 data cannot have length 3 (must be even)"
