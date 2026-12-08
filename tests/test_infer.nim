## Golden tests: the Nim type checker against what the reference type checker
## makes of the sources of upstream's `assert_infer!` and `assert_error!`
## tests (tests/golden/infer/statements.*, from tools/infercheck.sh golden).
##
## Each source is typed as upstream's test helper `compile_statement_sequence`
## types it, printed by tools/inferdump.nim and normalised by
## tools/debugsort.nim, and must be identical to the reference's output. A
## source that reaches a part of the type checker a later step ports prints
## `unported`: the test counts those, and fails if the count grows, so a
## step that ports more lowers `stillUnported` here.

import std/[unittest, strutils, os, tables]
import ../tools/[lexdump, inferdump, debugsort]

const golden = currentSourcePath().parentDir / "golden" / "infer"
const stillUnported = 126
  ## The sources that reach case expressions, bit arrays or constructor
  ## patterns (step infer-patterns).

proc expectedBlocks(): Table[int, string] =
  var current = -1
  var lines = readFile(golden / "statements.expected").splitLines
  if lines.len > 0 and lines[^1].len == 0:
    lines.setLen(lines.len - 1) # the file's final newline ends the last block
  for line in lines:
    if line.startsWith("== "):
      current = parseInt(line[3 .. ^1])
      result[current] = ""
    elif current >= 0:
      result[current].add line & "\n"

suite "type checker: statements, against the reference":
  test "every source is typed as the reference types it, or is unported":
    let expected = expectedBlocks()
    var identical, unported = 0
    var index = 0
    for line in readFile(golden / "statements.txt").splitLines:
      if line.len == 0: continue
      inc index
      let got = dumpStatements(unescapeBytes(line))
      if got.startsWith("unported\n"):
        inc unported
        continue
      let normalised = normalise(got.strip(leading = false).splitLines).join("\n") & "\n"
      check normalised == expected[index]
      if normalised == expected[index]:
        inc identical
    check unported <= stillUnported
    check identical + unported == expected.len
