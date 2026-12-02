# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: Individual contributors of toml-rs
#
# The tests of toml_parser 1.1.3 (src/lexer/test.rs and the tests at the end of
# src/decoder/string.rs and src/decoder/scalar.rs) are tables of inputs and snapshots of the
# crate's Debug output. Their inputs are replayed from tests/golden/toml/cases.txt, with the
# answers of the Rust crate itself as expected results (tokens, events, decoded values and
# errors), next to every gleam.toml and manifest.toml of the pinned Gleam checkout and a
# thousand random mutations of them. See tests/differential/toml/run.sh.
import std/[options, os, strutils, unittest]
import ../src/gleam_in_nim/toml_parser
import differential/toml/driver

suite "toml_parser: the crate's answers":
  test "every committed document is lexed, parsed and decoded as the crate does":
    let dir = currentSourcePath.parentDir / "golden" / "toml"
    let cases = readFile(dir / "cases.txt").splitLines
    let expected = readFile(dir / "expected.txt").splitLines
    check cases.len == expected.len
    var failed = 0
    for i in 0 ..< cases.len:
      if cases[i].len == 0: continue
      if answerHex(cases[i]) != expected[i]:
        inc failed
        if failed <= 3: checkpoint "case " & $(i + 1) & ": " & parseHexStr(cases[i]).escape
    check failed == 0

suite "toml_parser: small cases":
  test "the lexer keeps every byte, and ends with Eof":
    let source = newSource("a = 'b' # c\r\n")
    var kinds: seq[TokenKind]
    var stop = 0
    for t in source.tokens:
      check t.span.start == stop
      stop = t.span.`end`
      kinds.add t.kind
    check kinds == @[tkAtom, tkWhitespace, tkEquals, tkWhitespace, tkLiteralString,
                     tkWhitespace, tkComment, tkNewline, tkEof]

  test "a byte order mark is skipped":
    check newSource("\xEF\xBB\xBFa").tokens[0].span == newSpan(3, 4)

  test "errors are reported, with spans in the document":
    let errors = new seq[ParseError]
    var output = ""
    let raw = newSource("x = 0X1F").get(newSpan(4, 8)).get
    let kind = raw.decodeScalar(output, collectErrors(errors))
    check kind == scalarInteger(irHex)
    check output == "1F"
    check errors[].len == 1
    check errors[0].description == "radix must be lowercase"
    check errors[0].unexpected.get == newSpan(4, 6)
