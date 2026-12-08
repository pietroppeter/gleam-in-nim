## The formatter against the reference `gleam format`, on the sources of
## upstream's own formatter tests (every `assert_format*!` call of
## `format/src`), recorded by tests/differential/format/record.nim.
##
## `nim r tools/difftest.nim format --candidate:build/gleamfmt` runs the same
## comparison live, on the snapshots and on a corpus too.

import std/[json, os, sequtils, strutils, unittest]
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

# The upstream tests the recording does not see (their sources are `let`
# statements changed by code), read from tests/golden/leftovers/cases.jsonl
# (tests/differential/leftovers/record.nim): every string literal of each
# test's body, in order.
const leftovers = currentSourcePath().parentDir / "golden" / "leftovers" / "cases.jsonl"

proc leftover(test: string): seq[string] =
  for line in lines(leftovers):
    let j = parseJson(line)
    if j["test"].getStr == test:
      for s in j["strings"]: result.add s.getStr
      return
  doAssert false, "no recorded test " & test

proc emptyLinesTest(test: string): bool =
  ## `assert_format!(expected)`, then `assert_format_rewrite!(src, expected)`
  ## for the source with each line ending the test lists (none: as written).
  let strings = leftover(test)
  let (src, expected) = (strings[0], strings[1])
  result = formatted(expected) == expected
  let endings = if strings.len > 2: strings[2 .. ^1] else: @["\n"]
  for ending in endings:
    result = result and formatted(src.replace("\n", ending)) == expected

suite "format: upstream's tests that the recording does not see":
  test "empty_lines_work_with_trailing_space":
    check emptyLinesTest("empty_lines_work_with_trailing_space")
  test "empty_lines_work_with_eol_normalisation":
    check emptyLinesTest("empty_lines_work_with_eol_normalisation")
  test "empty_lines_work_with_trailing_space_and_eol_normalisation":
    check emptyLinesTest("empty_lines_work_with_trailing_space_and_eol_normalisation")
  test "can_format_big_list_without_stack_overflowing":
    # `repeat_n("    1,", 10_000).join("\n")` inside the template of the test.
    let strings = leftover("can_format_big_list_without_stack_overflowing")
    let items = newSeqWith(10_000, strings[0]).join(strings[1])
    let source = strings[2].replace("{{", "{").replace("}}", "}").replace("{items}", items)
    check source.count("    1,") == 10_000
    check formatted(source) == source
