# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The gleam-in-nim contributors

## The source maps, against the 20 source map snapshots of upstream.
##
## The JavaScript generator is not ported yet, so the JavaScript and the map
## of each case are the reference compiler's (`tools/sourcemapgold.nim` wrote
## them in `tests/golden/source_maps/`). What is checked here:
##
## - reading each map and writing it again gives the same bytes;
## - feeding its tokens, in the order of the output, through the observer
##   the generator uses to a builder gives the same bytes;
## - printing it as upstream's test does gives the snapshot, byte for byte.
import std/[options, os, strutils, unittest]
import ../src/gleam_in_nim/[pretty, sourcemap, src_span]
import ../src/gleam_in_nim/javascript/source_map
import ./javascript_tests

const goldDir = currentSourcePath().parentDir / "golden" / "source_maps"

proc snapshotBody(path: string): string =
  ## The body of an insta snapshot: what follows the front matter.
  let content = readFile(path)
  let close = content.find("\n---\n", 4)
  content[close + 5 .. ^1]

suite "source maps: VLQ":
  test "the crate's own examples":
    check parseVlqSegment("AAAA") == @[0, 0, 0, 0]
    check parseVlqSegment("GAAIA") == @[3, 0, 0, 4, 0]
  test "every number up to 5000 comes back":
    for n in -5000 .. 5000:
      var s = ""
      encodeVlq(s, n)
      check parseVlqSegment(s) == @[n]

suite "source maps: upstream's 20 snapshots":
  var cases: seq[string]
  for kind, path in walkDir(goldDir):
    if kind == pcDir: cases.add path
  test "there are 20 cases":
    check cases.len == 20
  for dir in cases:
    let name = dir.extractFilename
    test name:
      let src = readFile(dir / "mod.gleam")
      let json = readFile(dir / "mod.mjs.map")
      let map = parseSourceMap(json)
      check map.toJson == json

      # The same tokens, through the observer and the builder, in the order
      # the pretty printer meets them: the order of the output.
      let tokens = map.tokens
      let builder = moduleSourceMapBuilder("my/mod")
      let lineNumbers = initLineNumbers(src)
      for token in tokens:
        # The observer remembers a byte index of the source; find the one of
        # this token's line and column.
        let index = lineNumbers.byteIndex(Position(line: token.srcLine, character: token.srcCol))
        let observer = createCursorPositionObserver(some(builder), lineNumbers, index)
        observer.observer.observeCursorPosition(token.dstLine, token.dstCol)
      check builder.intoSourcemap.toJson == json

      # Upstream's test compiles the module as `src/module.gleam`.
      let compiled = readFile(dir / "mod.mjs").replace(
        "const FILEPATH = \"src/my/mod.gleam\";", "const FILEPATH = \"src/module.gleam\";")
      let expected = snapshotBody(dir / "expected.snap")
      check assertSourceMapOutput(src, compiled, map).strip(leading = false) ==
        expected.strip(leading = false)

  test "the comment that points to the map":
    check sourcemapReference(some(moduleSourceMapBuilder("my/mod")), "my/mod").toPrettyString(80) ==
      "//# sourceMappingURL=mod.mjs.map\n"
    check sourcemapReference(none(SourceMapBuilder), "my/mod").toPrettyString(80) == ""

  test "tokens at one place of the output keep the order they came in":
    # Two observers can sit at the same place of the output (a `let` and its
    # value, say): the map keeps both, in the order they were met.
    let builder = moduleSourceMapBuilder("my/mod")
    builder.addRaw(1, 2, 0, 9, some(0))
    builder.addRaw(1, 2, 0, 4, some(0))
    builder.addRaw(0, 0, 0, 0, some(0))
    check builder.intoSourcemap.toJson ==
      """{"version":3,"file":"my/mod.mjs","sources":["mod.gleam"],"names":[],"mappings":"AAAA;EAAS,AAAL"}"""  # what the crate writes (checked with sourcemap 9.3.2)
