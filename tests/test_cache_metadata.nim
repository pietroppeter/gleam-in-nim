# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The gleam-in-nim contributors

## The cache metadata (`.cache_meta`): the XXH3 fingerprint and the bitcode
## bytes, against values the crates of the reference compiler wrote (the driver
## of tests/differential/cachemeta; tools/cachemetacheck.nim runs thousands).
import std/[strutils, tables, times, unittest]
import ../src/gleam_in_nim/[bitcode, build, src_span, xxh3]
import ../src/gleam_in_nim/build/package_compiler/inputs

proc toHex(bytes: openArray[uint8]): string =
  for b in bytes: result.add b.toHex(2).toLowerAscii

proc meta(secs: int64, nanos: int, codegen: bool, deps: seq[(string, SrcSpan)],
          source: string): CacheMetadata =
  CacheMetadata(mtime: initTime(secs, nanos), codegenPerformed: codegen,
    dependencies: deps, fingerprint: newSourceFingerprint(source),
    lineNumbers: initLineNumbers(source))

suite "xxh3":
  test "every length class":
    check xxh3x64("") == 3244421341483603138'u64
    check xxh3x64("a") == 16629034431890738719'u64
    check xxh3x64("abcd") == 7248448420886124688'u64
    check xxh3x64("hello world!") == 16237119410568907544'u64
    check xxh3x64("x".repeat(100)) == 14486255910912052802'u64
    check xxh3x64("y".repeat(200)) == 8702553569279157118'u64
    check xxh3x64("z".repeat(1000)) == 14788228288894328641'u64

suite "cache metadata":
  const cases = [
    (meta(663112800, 0, true, @[], "pub fn main() { 1 }\n"),
     "02604c86270400010000ad706140bcb4642c02040014041400"),
    (meta(663112800, 0, false, @[("gleam/io", initSrcSpan(0, 16)), ("one", initSrcSpan(17, 27))],
          "import gleam/io\nimport one\npub fn main() { io.println(\"ciao\") }\n"),
     "02604c8627040000020803676c65616d2f696f6f6e6504001104101b00b4db178cfde764d404040000101b40044000"),
    (meta(1700000000, 123456789, true, @[], "const x = \"è\"\n"),
     "0200f153650015cd5b070100006fcaf4fb07b055e30204000f040f01060b0201"),
    (meta(0, 0, false, @[], ""), "06000400000000c294d3380580062d010400040000")]

  test "the bytes are upstream's":
    for (m, expected) in cases:
      check m.toBinary.toHex == expected

  test "they read back":
    for (m, _) in cases:
      let back = fromBinary(m.toBinary)
      check back.mtime == m.mtime
      check back.dependencies == m.dependencies
      check back.fingerprint == m.fingerprint
      check back.lineNumbers.lineStarts == m.lineNumbers.lineStarts
      check back.lineNumbers.mapping == m.lineNumbers.mapping

  test "bytes that are not metadata do not read":
    let bytes = cases[0][0].toBinary
    expect BitcodeError: discard fromBinary(bytes[0 ..< bytes.len - 1])
    expect BitcodeError: discard fromBinary(bytes & @[0'u8])
    expect BitcodeError: discard fromBinary(newSeq[uint8]())
