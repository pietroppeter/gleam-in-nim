# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: Individual contributors of toml-rs
#
# The crate toml 1.1.4 tests its parser through serde and snapshot files that are not in the
# published crate. Here the port is held to the crate's answers instead: for every document of
# tests/golden/toml/cases.txt, the table (keys, values, spans) and every error as the crate's
# `Display` renders it, recorded by tests/differential/toml/run.sh in expected_de.txt. The
# tests of `translate_position` at the end of src/de/error.rs are ported below.
import std/[options, os, strutils, unittest]
import ../src/gleam_in_nim/toml
import differential/toml/driver

suite "toml: the crate's answers":
  test "every committed document gives the crate's table and errors":
    let dir = currentSourcePath.parentDir / "golden" / "toml"
    let cases = readFile(dir / "cases.txt").splitLines
    let expected = readFile(dir / "expected_de.txt").splitLines
    check cases.len == expected.len
    var failed = 0
    for i in 0 ..< cases.len:
      if cases[i].len == 0: continue
      if answerHex(cases[i], de = true) != expected[i]:
        inc failed
        if failed <= 3: checkpoint "case " & $(i + 1) & ": " & parseHexStr(cases[i]).escape
    check failed == 0

suite "toml: upstream's tests of translate_position":
  test "empty": check translatePosition("", 0) == (0, 0)
  test "start": check translatePosition("Hello", 0) == (0, 0)
  test "end": check translatePosition("Hello", 4) == (0, 4)
  test "after": check translatePosition("Hello", 5) == (0, 5)
  test "first_line": check translatePosition("Hello\nWorld\n", 2) == (0, 2)
  test "end_of_line": check translatePosition("Hello\nWorld\n", 5) == (0, 5)
  test "start_of_second_line": check translatePosition("Hello\nWorld\n", 6) == (1, 0)
  test "second_line": check translatePosition("Hello\nWorld\n", 8) == (1, 2)

suite "toml: the message Gleam prints":
  test "a version without its patch number":
    var error = none(Error)
    discard parse("name = \"app\"\nversion = \"1.0\" x\n", error)
    check error.isSome
    check $error.get == "TOML parse error at line 2, column 17\n  |\n2 | version = \"1.0\" x\n" &
      "  |                 ^\nunexpected key or value, expected newline, `#`\n"
