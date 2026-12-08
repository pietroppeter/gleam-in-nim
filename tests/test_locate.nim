## What is under the cursor: the port's `findNode` and `findStatement`
## (src/gleam_in_nim/located.nim) against upstream's, at every byte of the
## modules of upstream's language server tests and type checker tests
## (tests/golden/locate, made by tools/locatecheck.sh golden).

import std/[os, strutils, tables, unittest]
import ../tools/[lexdump, locatedump]

const golden = currentSourcePath().parentDir / "golden"

proc expectedBlocks(path: string): Table[int, string] =
  var current = -1
  for line in lines(path):
    if line.startsWith("== "):
      current = parseInt(line[3 .. ^1])
      result[current] = ""
    else:
      result[current].add line & "\n"

proc check(sources, expected: string): (int, int) =
  let blocks = expectedBlocks(expected)
  var index = 0
  var identical = 0
  for line in lines(sources):
    # An empty line is a module too: upstream tests an empty file.
    inc index
    let got = dumpModuleLocate(unescapeBytes(line))
    if got == blocks[index]: inc identical
    else: checkpoint "module " & $index & " differs"
  (identical, index)

suite "what is under the cursor, against the reference":
  test "the code of upstream's language server tests":
    let (identical, total) = check(golden / "locate" / "lsp.txt", golden / "locate" / "lsp.expected")
    check identical == total

  test "the modules of upstream's type checker tests":
    let (identical, total) = check(golden / "infer" / "modules.txt", golden / "locate" / "modules.expected")
    check identical == total
