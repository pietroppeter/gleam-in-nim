## A candidate for `tools/difftest.nim format`: the Nim parser and the Nim
## formatter behind the command line of `gleam format --stdin`.
##
##   nim c -d:release -o:build/gleamfmt tools/gleamfmt.nim
##   nim r tools/difftest.nim format --candidate:$PWD/build/gleamfmt
##
## Usage: gleamfmt format --stdin < source.gleam
##
## Formatted source on stdout. A source that does not parse: exit code 1 and
## the first line of gleam's message (the rest of it is the step `parse-errors`).

import std/os
import gleam_in_nim/format

proc main() =
  let args = commandLineParams()
  if args != @["format", "--stdin"]:
    quit "usage: gleamfmt format --stdin < source.gleam"
  let src = stdin.readAll
  var output = ""
  if not pretty(output, src).isOk:
    stderr.writeLine "error: Syntax error"
    quit 1
  stdout.write output

main()
