## The messages of the type errors (error/type_errors.nim) against upstream's,
## on tests/golden/errors/oracle.jsonl: every error value upstream's type
## checker tests raise, with the message the reference prints for it,
## recorded by `bash tools/errorcheck.sh --golden` (so CI needs no cargo).

import std/[json, os, strutils, unittest]
import gleam_in_nim/error
import gleam_in_nim/typ/[error as typerror, printer]
import ../tools/errorcheck

const golden = currentSourcePath().parentDir / "golden" / "errors" / "oracle.jsonl"

suite "type error messages":
  test "every recorded error prints as the reference prints it":
    var total, different = 0
    for line in lines(golden):
      if line.len == 0: continue
      let c = parseJson(line)
      inc total
      let printed = printErrors(c)
      if printed != c["pretty"].getStr:
        inc different
        checkpoint c["name"].getStr & ":\n--- upstream\n" & c["pretty"].getStr &
          "\n--- port\n" & printed
    check total > 600
    check different == 0

  test "the modules that failed are printed sorted by path":
    proc reserved(name: string): FailedModule =
      FailedModule(path: "/src/" & name & ".gleam", src: "", names: initNames(),
        errors: @[Error(kind: erReservedModuleName,
          vReservedModuleName: ErrorReservedModuleName(name: name))])
    let printed = prettyTypeErrorString(@[reserved("b"), reserved("a")])
    check printed.find("`a`") < printed.find("`b`")
    check printed.startsWith("error: Reserved module name\n")
