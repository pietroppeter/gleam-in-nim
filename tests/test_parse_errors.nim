## port-part-of: compiler-core/src/parse/tests.rs
## port-status: conformant
##
## Upstream's syntax error snapshots (every `assert_error!` and
## `assert_module_error!` of parse/tests.rs that has one), replayed: the Nim
## parser finds the error and error.nim prints it, as `Error::pretty_string`
## does. Recorded by tests/differential/parse_errors/record.nim.

import std/[os, strutils, unittest]
import ../tools/lexdump
import gleam_in_nim/[error, parse]

const golden = currentSourcePath().parentDir / "golden" / "parse_errors"
const path = "/src/parse/error.gleam" # the path upstream's tests give

proc printed(mode, src: string): string =
  ## The error as the snapshot shows it, or what went wrong instead.
  if mode == "module":
    var warnings: ParserWarnings
    let parsed = parseModule(src, warnings)
    if parsed.isOk: return "parsed"
    result = prettyParseErrorString(path, src, parsed.error)
  else:
    let parsed = parseStatementSequence(src)
    if parsed.isOk: return "parsed"
    result = prettyParseErrorString(path, src, parsed.error)
  result = result.strip(leading = false, chars = {'\n'})

suite "parse errors: upstream's snapshots":
  test "every syntax error is printed as gleam prints it":
    var lines = readFile(golden / "cases.txt").split('\n')
    if lines[^1] == "": lines.setLen(lines.len - 1)
    check lines.len mod 3 == 0
    check lines.len div 3 == 203
    var different = 0
    for i in countup(0, lines.len - 1, 3):
      let src = unescapeBytes(lines[i + 1])
      let want = unescapeBytes(lines[i + 2])
      let got = printed(lines[i], src)
      if got != want:
        inc different
        if different <= 3:
          checkpoint "source: " & lines[i + 1] & "\nwant:\n" & want & "\ngot:\n" & got
    check different == 0

  test "an unexpected end of file points at the last byte":
    let got = printed("statements", "let x =")
    check "1 │ let x =" in got
    check "I was expecting a value after this" in got
