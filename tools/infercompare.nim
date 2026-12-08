## Compares the oracle's output with inferdump's, both normalised by
## tools/debugsort.nim, source by source.
##
## Usage: infercompare REFERENCE NIM
##
## A source the Nim side cannot type yet (`unported`, with the step that will
## port it) is counted, not compared. Prints one `ERROR` line per source that
## differs, then a summary; exits with 1 when any differs.

import std/[algorithm, os, strutils, tables]

proc blocks(path: string): OrderedTable[int, string] =
  var current = -1
  for line in lines(path):
    if line.startsWith("== "):
      current = parseInt(line[3 .. ^1])
      result[current] = ""
    elif current >= 0:
      result[current].add line & "\n"

proc main() =
  let args = commandLineParams()
  if args.len != 2:
    quit "usage: infercompare REFERENCE NIM"
  let reference = blocks(args[0])
  let nim = blocks(args[1])
  var same, differ, missing = 0
  var unported = initCountTable[string]()
  for index, expected in reference:
    if index notin nim:
      inc missing
      echo "ERROR ", index, ": no output from the Nim side"
      continue
    let got = nim[index]
    if got.startsWith("unported\n"):
      unported.inc got.splitLines()[1]
    elif got == expected:
      inc same
    else:
      inc differ
      echo "ERROR ", index, ": differs (", expected.splitLines()[0], " / ", got.splitLines()[0], ")"
  unported.sort()
  var total = 0
  for step, count in unported:
    echo "unported ", count, ": ", step
    total += count
  echo "identical ", same, ", different ", differ + missing, ", unported ", total,
    " of ", reference.len, " sources"
  if differ + missing > 0:
    quit 1

when isMainModule:
  main()
