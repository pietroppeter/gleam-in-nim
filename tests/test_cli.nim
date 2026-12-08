## port-part-of: compiler-cli/src/lib.rs
## (its `mod tests`: the help text of every command, and `parse_otp_app_names`)
## port-status: draft
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2018 The Gleam contributors
#
# `command_help_text` renders the long help of `gleam` and of each of its
# commands, as upstream's test does, and compares it with upstream's snapshot
# (copied unchanged to tests/golden/cli/).

import std/[options, os, strutils, tables, unittest]
import gleam_in_nim/clap
import gleam_in_nim/cli/lib
import ../tools/snapshots

const golden = currentSourcePath().parentDir / "golden" / "cli"

proc commandHelpText*(): string =
  let command = gleamCommand(version = "x.y.z")
  result = command.renderHelp(command.name, useLong = true)
  for sub in command.subcommands:
    result.add "\n\n=== Subcommand " & sub.name & " ===\n\n"
    result.add sub.renderHelp(sub.name, useLong = true)

suite "compiler-cli lib.rs":
  test "command_help_text":
    let snap = parseSnap(readFile(golden / "gleam_cli__tests__command_help_text.snap"))
    let expected = snap.sections[0].text.strip(leading = false, chars = {'\n'})
    let actual = commandHelpText().strip(leading = false, chars = {'\n'})
    if actual != expected:
      writeFile("build/command_help_text.txt", actual)
      checkpoint "written to build/command_help_text.txt"
    check actual == expected

  test "parse_otp_app_names_test":
    check parseOtpAppNames("").get.len == 0
    check parseOtpAppNames("one=two").get == {"one": "two"}.toTable
    check parseOtpAppNames("one=two,three=four").get == {"one": "two", "three": "four"}.toTable
    check parseOtpAppNames("one").isNone
