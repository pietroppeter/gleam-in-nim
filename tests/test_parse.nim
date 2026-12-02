## Golden tests: the Nim parser against trees and errors recorded from the
## reference Gleam parser at the pinned commit.
##
## `upstream-*` are the inputs of upstream's own parser tests (the `assert_*!`
## calls of compiler-core/src/parse/tests.rs, found by tools/harvest.nim);
## `grammar-*` are a small sample of the sources tools/parsefuzz.nim writes.
## `tools/parsecheck.sh golden` regenerates the files under `golden/parser`,
## and `tools/parsecheck.sh gen` or `mutate` run the same comparison live on
## as many sources as you like. The format is described in tools/parsedump.nim.

import std/[unittest, strutils, os]
import ../tools/[lexdump, parsedump]
import gleam_in_nim/parse

const golden = currentSourcePath().parentDir / "golden" / "parser"

proc readLines(name: string): seq[string] =
  result = readFile(golden / name).split('\n')
  if result.len > 0 and result[^1] == "":
    result.setLen(result.len - 1)

proc failures(name, mode: string): tuple[sources, oks, failed: int] =
  ## Replays one golden file; the expected file has `== N` before source N.
  let sources = readLines(name & ".txt")
  var expected = newSeq[string](sources.len)
  var current = -1
  for line in readLines(name & ".expected"):
    if line.startsWith("== "):
      current = parseInt(line[3 .. ^1]) - 1
    else:
      expected[current].add line & "\n"
  result.sources = sources.len
  for i, source in sources:
    if expected[i].startsWith("ok\n"):
      inc result.oks
    if dumpSource(mode, unescapeBytes(source)) != expected[i]:
      inc result.failed
      if result.failed <= 5:
        checkpoint name & ", source " & $(i + 1) & ": " & source

suite "parser: golden files from the reference parser":
  test "upstream's module tests":
    let r = failures("upstream-module", "module")
    check r.sources == 176
    check r.failed == 0

  test "upstream's statement tests":
    let r = failures("upstream-statements", "statements")
    check r.sources == 114
    check r.failed == 0

  test "sources from the grammar: modules":
    let r = failures("grammar-module", "module")
    check r.sources == 40
    check r.oks > 10 and r.oks < r.sources
    check r.failed == 0

  test "sources from the grammar: statements":
    let r = failures("grammar-statements", "statements")
    check r.sources == 100
    check r.oks > 25 and r.oks < r.sources
    check r.failed == 0

  test "sources from the grammar: constants":
    let r = failures("grammar-const", "const")
    check r.sources == 300
    check r.oks > 75 and r.oks < r.sources
    check r.failed == 0

suite "parser: the entry points":
  test "a module":
    var warnings: ParserWarnings
    let parsed = parseModule("pub fn main() { 1 + 2 * 3 }", warnings)
    check parsed.isOk
    check parsed.value.module.definitions.len == 1
    check warnings.deprecatedSyntax.len == 0

  test "an error is a value":
    var warnings: ParserWarnings
    let parsed = parseModule("pub fn main() { 1 + }", warnings)
    check not parsed.isOk
    check parsed.error.location.start == 18

  test "statements and constants":
    check parseStatementSequence("let x = 1\nx").isOk
    check parseConstValue("[1, 2, 3]").isOk
    check not parseConstValue("[1, 2").isOk
