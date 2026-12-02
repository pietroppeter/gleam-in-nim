## A candidate for `tools/difftest.nim format`: the Nim parser and the Nim
## formatter behind the command line of `gleam format --stdin`.
##
##   nim c -d:release -o:build/gleamfmt tools/gleamfmt.nim
##   nim r tools/difftest.nim format --candidate:$PWD/build/gleamfmt
##
## Usage: gleamfmt format --stdin < source.gleam
##
## Formatted source on stdout. A source that does not parse: exit code 1 and
## gleam's syntax error on stderr.

import std/os
import gleam_in_nim/[error, format]

proc main() =
  let args = commandLineParams()
  if args != @["format", "--stdin"]:
    quit "usage: gleamfmt format --stdin < source.gleam"
  let src = stdin.readAll
  var output = ""
  let formatted = pretty(output, src)
  if not formatted.isOk:
    stderr.write prettyParseErrorString("<stdin>", src, formatted.error)
    quit 1
  stdout.write output

main()
