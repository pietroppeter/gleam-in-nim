# SPDX-License-Identifier: BSD-3-Clause
# SPDX-FileCopyrightText: 2016 Armin Ronacher
#
# Not a port of a Gleam file. Ported to Nim from the Rust crate sourcemap 9.3.2
# (Armin Ronacher and contributors, BSD-3-Clause), the version in the lock file
# of the reference compiler:
#   src/builder.rs, src/types.rs, src/encoder.rs, src/decoder.rs, src/vlq.rs
# https://github.com/getsentry/rust-sourcemap
# The licence of the crate, with its copyright notice, is in
# LICENSES/BSD-3-Clause-sourcemap.txt (decision 0014).
#
# What differs from the crate: only what the Gleam compiler and its tests use
# is here. A builder that takes sources and raw tokens, the map it becomes, the
# JSON of that map, and reading such a JSON back. No names, no source contents,
# no source root, no range mappings, no index maps, no debug ids: the compiler
# never sets them, so the JSON never has them. A missing id is `noId` (-1)
# where the crate has `u32::MAX`, and numbers are `int`.

## Source maps (revision 3): which place of the source each place of the
## generated file comes from.
##
## A map is a list of tokens. A token says: line and column `dst` of the
## generated file is line and column `src` of source number `srcId`. All four
## numbers start from zero. In the JSON the tokens are the string `mappings`:
## one group per generated line, separated by `;`, the tokens of a line
## separated by `,`, every number written as the difference from the one
## before it, in base 64 with a variable length (VLQ).
import std/[algorithm, json, options, strutils, tables]

const noId* = -1 ## The id of a source or of a name that is not there.

type
  RawToken* = object
    ## One mapping, as numbers. Lines and columns start from zero.
    dstLine*: int
    dstCol*: int
    srcLine*: int
    srcCol*: int
    srcId*: int
    nameId*: int

  SourceMapBuilder* = ref object
    ## Collects sources and tokens, in any order, and becomes a `SourceMap`.
    ## A `ref`, because upstream shares one builder between all the observers
    ## of a module (`Rc<RefCell<SourceMapBuilder>>`).
    file: Option[string]
    sourceIds: Table[string, int]
    sources: seq[string]
    tokens: seq[RawToken]

  SourceMap* = object
    ## A finished map: its tokens are sorted by where they are in the
    ## generated file.
    file: Option[string]
    tokens: seq[RawToken]
    sources: seq[string]

  SourceMapError* = object of ValueError
    ## A JSON that is not a source map this module can read.

# The builder -----------------------------------------------------------------

proc newSourceMapBuilder*(file = none(string)): SourceMapBuilder =
  ## Creates a new source map builder and sets the file.
  SourceMapBuilder(file: file)

proc addSource*(self: SourceMapBuilder, src: string): int =
  ## Registers a new source with the builder and returns the source ID.
  ## A source that is already there keeps its ID.
  let count = self.sources.len
  result = self.sourceIds.mgetOrPut(src, count)
  if result == count:
    self.sources.add src

proc addRaw*(
    self: SourceMapBuilder, dstLine, dstCol, srcLine, srcCol: int,
    source = none(int), name = none(int)): RawToken {.discardable.} =
  ## Adds a new mapping to the builder.
  result = RawToken(
    dstLine: dstLine, dstCol: dstCol, srcLine: srcLine, srcCol: srcCol,
    srcId: source.get(noId), nameId: name.get(noId))
  self.tokens.add result

proc intoSourcemap*(self: SourceMapBuilder): SourceMap =
  ## Converts the builder into a sourcemap.
  ##
  ## The tokens are sorted by generated line and column. The crate sorts with
  ## an unstable sort, here the sort is stable: tokens at the same place keep
  ## the order they were added in.
  var tokens = self.tokens
  tokens.sort(proc(a, b: RawToken): int = cmp((a.dstLine, a.dstCol), (b.dstLine, b.dstCol)))
  SourceMap(file: self.file, tokens: tokens, sources: self.sources)

# The map ---------------------------------------------------------------------

func getFile*(self: SourceMap): Option[string] =
  ## Returns the embedded filename in case there is one.
  self.file

func sources*(self: SourceMap): seq[string] =
  ## The sources of the map, in the order of their IDs.
  self.sources

func tokens*(self: SourceMap): seq[RawToken] =
  ## The tokens of the map, in the order of the generated file.
  self.tokens

func getSrc*(self: RawToken): (int, int) =
  ## Get the source line and column.
  (self.srcLine, self.srcCol)

func getDst*(self: RawToken): (int, int) =
  ## Get the destination (generated) line and column.
  (self.dstLine, self.dstCol)

func hasSource*(self: RawToken): bool =
  self.srcId != noId

func hasName*(self: RawToken): bool =
  self.nameId != noId

# VLQ -------------------------------------------------------------------------

const b64Chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

func encodeVlq*(output: var string, num: int) =
  ## Writes one number: the sign goes in the lowest bit, then five bits per
  ## character from the low end, and the sixth bit of a character says that
  ## another character follows.
  var num = if num < 0: ((-num) shl 1) + 1 else: num shl 1
  while true:
    var digit = num and 0b11111
    num = num shr 5
    if num > 0:
      digit = digit or (1 shl 5)
    output.add b64Chars[digit]
    if num == 0:
      break

func parseVlqSegment*(segment: string): seq[int] =
  ## Parses a VLQ segment into the numbers it holds.
  var cur = 0
  var shift = 0
  for c in segment:
    let enc = b64Chars.find(c)
    if enc < 0:
      raise newException(SourceMapError, "not a base 64 character in a segment: " & $c)
    let val = enc and 0b11111
    let cont = enc shr 5
    if shift > 60:
      raise newException(SourceMapError, "a number of a segment is too large")
    cur += val shl shift
    shift += 5
    if cont == 0:
      let sign = cur and 1
      cur = cur shr 1
      if sign != 0:
        cur = -cur
      result.add cur
      cur = 0
      shift = 0
  if cur != 0 or shift != 0:
    raise newException(SourceMapError, "a segment ends in the middle of a number")
  elif result.len == 0:
    raise newException(SourceMapError, "a segment with no numbers")

# Writing ---------------------------------------------------------------------

func serializeMappings(sm: SourceMap): string =
  # dst == minified == generated
  var prevDstLine = 0
  var prevDstCol = 0
  var prevSrcLine = 0
  var prevSrcCol = 0
  var prevNameId = 0
  var prevSrcId = 0

  for idx, token in sm.tokens:
    if token.dstLine != prevDstLine:
      prevDstCol = 0
      while token.dstLine != prevDstLine:
        result.add ';'
        inc prevDstLine
    elif idx > 0:
      if token == sm.tokens[idx - 1]:
        continue
      result.add ','

    encodeVlq(result, token.dstCol - prevDstCol)
    prevDstCol = token.dstCol

    if token.hasSource:
      encodeVlq(result, token.srcId - prevSrcId)
      prevSrcId = token.srcId
      encodeVlq(result, token.srcLine - prevSrcLine)
      prevSrcLine = token.srcLine
      encodeVlq(result, token.srcCol - prevSrcCol)
      prevSrcCol = token.srcCol
      if token.hasName:
        encodeVlq(result, token.nameId - prevNameId)
        prevNameId = token.nameId

func jsonString(s: string): string =
  ## A JSON string as `serde_json` writes it.
  result = "\""
  for c in s:
    case c
    of '"': result.add "\\\""
    of '\\': result.add "\\\\"
    of '\b': result.add "\\b"
    of '\f': result.add "\\f"
    of '\n': result.add "\\n"
    of '\r': result.add "\\r"
    of '\t': result.add "\\t"
    of '\x00' .. '\x07', '\x0b', '\x0e' .. '\x1f':
      result.add "\\u00" & toHex(ord(c), 2).toLowerAscii
    else: result.add c
  result.add '"'

func toJson*(self: SourceMap): string =
  ## The map as the JSON that goes in a `.map` file (the crate's `to_writer`):
  ## one line, no spaces, the fields in the crate's order.
  result = "{\"version\":3"
  if self.file.isSome:
    result.add ",\"file\":" & jsonString(self.file.get)
  result.add ",\"sources\":["
  for i, source in self.sources:
    if i > 0: result.add ','
    result.add jsonString(source)
  result.add "],\"names\":[],\"mappings\":"
  result.add jsonString(serializeMappings(self))
  result.add '}'

# Reading ---------------------------------------------------------------------

proc parseSourceMap*(content: string): SourceMap =
  ## Reads the JSON of a map (the crate's `decode_regular`). Names are read
  ## as ids only: a map made by the Gleam compiler has none.
  let raw =
    try: parseJson(content)
    except JsonParsingError as e: raise newException(SourceMapError, e.msg)
  if raw.kind != JObject:
    raise newException(SourceMapError, "a source map is a JSON object")
  if raw.hasKey("sections"):
    raise newException(SourceMapError, "index maps (with `sections`) are not read")
  if raw.hasKey("file") and raw["file"].kind == JString:
    result.file = some(raw["file"].getStr)
  if raw.hasKey("sources"):
    for source in raw["sources"]:
      result.sources.add source.getStr
  let names = if raw.hasKey("names"): raw["names"].len else: 0
  let mappings = if raw.hasKey("mappings"): raw["mappings"].getStr else: ""

  # Source IDs, lines, columns, and names are "running" values.
  # Each token (except the first) contains the delta from the previous value.
  var runningSrcId = 0
  var runningSrcLine = 0
  var runningSrcCol = 0
  var runningNameId = 0

  var dstLine = -1
  for line in mappings.split(';'):
    inc dstLine
    if line.len == 0:
      continue
    var dstCol = 0
    for segment in line.split(','):
      if segment.len == 0:
        continue
      let nums = parseVlqSegment(segment)
      if nums.len notin [1, 4, 5]:
        raise newException(SourceMapError, "a segment of " & $nums.len & " numbers")
      dstCol += nums[0]
      var token = RawToken(
        dstLine: dstLine, dstCol: dstCol, srcLine: noId, srcCol: noId, srcId: noId,
        nameId: noId)
      if nums.len > 1:
        runningSrcId += nums[1]
        if runningSrcId >= result.sources.len:
          raise newException(SourceMapError, "no source number " & $runningSrcId)
        runningSrcLine += nums[2]
        runningSrcCol += nums[3]
        token.srcId = runningSrcId
        token.srcLine = runningSrcLine
        token.srcCol = runningSrcCol
        if nums.len > 4:
          runningNameId += nums[4]
          if runningNameId >= names:
            raise newException(SourceMapError, "no name number " & $runningNameId)
          token.nameId = runningNameId
      result.tokens.add token
