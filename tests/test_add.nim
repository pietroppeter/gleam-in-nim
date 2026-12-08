## port-of: compiler-cli/src/add.rs
## port-status: draft
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
#
# Upstream's tests of add.rs, and the edits of cli/toml_edit.nim as the
# reference makes them (seen with `gleam add` and `gleam remove`; the whole
# commands are compared by tools/depscheck.nim).
import std/[options, unittest]
import ../src/gleam_in_nim/hexpm/version
import ../src/gleam_in_nim/cli/[add, toml_edit]

suite "add":
  test "displays_simple_version_correctly":
    check versionToString(Version(major: 1, minor: 23, patch: 4)) == "1.23.4"

  test "displays_full_version_correctly":
    let version = Version(major: 1, minor: 23, patch: 4, pre: @[
      Identifier(kind: ikNumeric, vNumeric: 123),
      Identifier(kind: ikAlphaNumeric, vAlphaNumeric: "123abc")], build: some("12345abc"))
    check versionToString(version) == "1.23.4-123.123abc+12345abc"

suite "toml_edit":
  const commented = "name = \"app\"\n\n[dependencies]\n# the stdlib\n" &
    "gleam_stdlib = \">= 0.44.0\" # trailing\n\n# comment after\n\n[dev-dependencies]\n" &
    "gleeunit = \">= 1.0.0\"\n"

  test "a value is replaced, its trailing comment dropped":
    check commented.setValue("dependencies", "gleam_stdlib", ">= 1.0.0") ==
      "name = \"app\"\n\n[dependencies]\n# the stdlib\ngleam_stdlib = \">= 1.0.0\"\n\n" &
      "# comment after\n\n[dev-dependencies]\ngleeunit = \">= 1.0.0\"\n"

  test "a new key goes after the table's last key":
    check commented.setValue("dev-dependencies", "birdie", "1") == commented & "birdie = \"1\"\n"
    check commented.setValue("dependencies", "json", "1") ==
      "name = \"app\"\n\n[dependencies]\n# the stdlib\n" &
      "gleam_stdlib = \">= 0.44.0\" # trailing\njson = \"1\"\n\n# comment after\n\n" &
      "[dev-dependencies]\ngleeunit = \">= 1.0.0\"\n"

  test "a new table goes last, after a blank line":
    check "name = \"app\"\n".setValue("dependencies", "x", "1") ==
      "name = \"app\"\n\n[dependencies]\nx = \"1\"\n"

  test "a removed key takes its comments with it":
    check commented.removeKey("dependencies", "gleam_stdlib") == some(
      "name = \"app\"\n\n[dependencies]\n\n# comment after\n\n[dev-dependencies]\n" &
      "gleeunit = \">= 1.0.0\"\n")
    check commented.removeKey("dependencies", "nope").isNone

  test "a key of an inline table":
    check "[requirements]\nx = { version = \">= 0.0.0\" }\n".setInlineValue(
      "requirements", "x", "version", ">= 1.0.0 and < 2.0.0") ==
      "[requirements]\nx = { version = \">= 1.0.0 and < 2.0.0\" }\n"

  test "hasTable":
    check commented.hasTable("dev-dependencies")
    check not commented.hasTable("dev_dependencies")
