## The formatter against the reference `gleam format`, on the sources of
## upstream's own formatter tests (every `assert_format*!` call of
## `format/src`), recorded by tests/differential/format/record.nim.
##
## `nim r tools/difftest.nim format --candidate:build/gleamfmt` runs the same
## comparison live, on the snapshots and on a corpus too.

import std/[os, strutils, unittest]
import ../tools/lexdump
import gleam_in_nim/format

const golden = currentSourcePath().parentDir / "golden" / "format"

proc readLines(name: string): seq[string] =
  result = readFile(golden / name).split('\n')
  if result.len > 0 and result[^1] == "":
    result.setLen(result.len - 1)

proc formatted(source: string): string =
  ## The formatted source, or `error` when it does not parse.
  if not pretty(result, source).isOk:
    result = "error"

suite "format: upstream's formatter tests, as the reference formats them":
  let sources = readLines("sources.txt")
  let expected = readLines("expected.txt")

  test "every recorded case is formatted the same":
    check sources.len == expected.len
    check sources.len > 700
    var different: seq[int]
    for i, line in sources:
      let got = formatted(unescapeBytes(line))
      let want = if expected[i] == "error": "error" else: unescapeBytes(expected[i])
      if got != want:
        different.add i + 1
    check different.len == 0
    if different.len > 0:
      echo "different at lines ", different[0 ..< min(20, different.len)]

  test "a module with comments, an empty line kept, a long list broken":
    let source = "// a comment\nimport gleam/io\n\n\n\npub fn main(){let xs=[1,2,3]\n\n  io.println(\"hi\")}\n"
    check formatted(source) ==
      "// a comment\nimport gleam/io\n\npub fn main() {\n  let xs = [1, 2, 3]\n\n  io.println(\"hi\")\n}\n"
