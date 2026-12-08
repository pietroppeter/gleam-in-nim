# SPDX-License-Identifier: Apache-2.0
#
# Not a port of a Gleam file. Upstream reads gzip with the crate flate2; this
# is inflate written from RFC 1951 (DEFLATE) and the gzip wrapper from RFC
# 1952 (decision 0018). Only decompression: what the Hex client reads.

## Reading gzip: the registry sends its records gzipped, and a package's
## `contents.tar.gz` is one too.

type
  FlateError* = object of CatchableError

  BitReader = object
    data: ptr UncheckedArray[byte]
    len: int
    pos: int       ## next byte
    bits: uint32   ## bits read but not used, lowest first
    count: int     ## how many

  Huffman = object
    counts: array[16, int]   ## codes of each length
    symbols: seq[int]        ## symbols ordered by code

proc fail(message: string) {.noreturn.} =
  raise newException(FlateError, message)

proc need(r: var BitReader, n: int) =
  while r.count < n:
    if r.pos >= r.len: fail("unexpected end of the compressed data")
    r.bits = r.bits or (uint32(r.data[r.pos]) shl r.count)
    inc r.pos
    r.count += 8

proc take(r: var BitReader, n: int): int =
  if n == 0: return 0
  r.need(n)
  result = int(r.bits and ((1'u32 shl n) - 1))
  r.bits = r.bits shr n
  r.count -= n

proc toByte(r: var BitReader) =
  ## Drops the bits left in the current byte.
  r.bits = 0
  r.count = 0

proc build(lengths: openArray[int]): Huffman =
  ## The canonical Huffman code of RFC 1951, 3.2.2, from the code length of
  ## each symbol.
  for length in lengths: inc result.counts[length]
  result.counts[0] = 0
  var offsets: array[16, int]
  for i in 1 ..< 15: offsets[i + 1] = offsets[i] + result.counts[i]
  result.symbols = newSeq[int](lengths.len)
  for symbol, length in lengths:
    if length != 0:
      result.symbols[offsets[length]] = symbol
      inc offsets[length]

proc decode(r: var BitReader, h: Huffman): int =
  ## One symbol, reading the code a bit at a time (codes are stored with
  ## their first bit lowest).
  var code, first, index = 0
  for length in 1 .. 15:
    code = code or r.take(1)
    let count = h.counts[length]
    if code - count < first: return h.symbols[index + (code - first)]
    index += count
    first = (first + count) shl 1
    code = code shl 1
  fail("invalid Huffman code")

const
  lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59,
                67, 83, 99, 115, 131, 163, 195, 227, 258]
  lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
  distBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769,
              1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
  distExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
  codeLengthOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

proc fixedCodes(): (Huffman, Huffman) =
  var lengths: array[288, int]
  for i in 0 .. 143: lengths[i] = 8
  for i in 144 .. 255: lengths[i] = 9
  for i in 256 .. 279: lengths[i] = 7
  for i in 280 .. 287: lengths[i] = 8
  var distances: array[30, int]
  for i in 0 .. 29: distances[i] = 5
  (build(lengths), build(distances))

proc dynamicCodes(r: var BitReader): (Huffman, Huffman) =
  let literals = r.take(5) + 257
  let distances = r.take(5) + 1
  let codeLengths = r.take(4) + 4
  if literals > 286 or distances > 30: fail("too many codes")
  var lengthLengths: array[19, int]
  for i in 0 ..< codeLengths: lengthLengths[codeLengthOrder[i]] = r.take(3)
  let lengthCode = build(lengthLengths)
  var lengths = newSeq[int](literals + distances)
  var i = 0
  while i < lengths.len:
    let symbol = r.decode(lengthCode)
    if symbol < 16:
      lengths[i] = symbol
      inc i
    else:
      var (value, times) = (0, 0)
      case symbol
      of 16:
        if i == 0: fail("a repeat with nothing before it")
        value = lengths[i - 1]
        times = 3 + r.take(2)
      of 17: times = 3 + r.take(3)
      else: times = 11 + r.take(7)
      if i + times > lengths.len: fail("too many code lengths")
      for _ in 0 ..< times:
        lengths[i] = value
        inc i
  if lengths[256] == 0: fail("no end-of-block code")
  (build(lengths[0 ..< literals]), build(lengths[literals .. ^1]))

proc codesInto(r: var BitReader, output: var seq[byte], literal, distance: Huffman) =
  while true:
    let symbol = r.decode(literal)
    if symbol < 256:
      output.add byte(symbol)
    elif symbol == 256:
      return
    else:
      let index = symbol - 257
      if index >= 29: fail("an invalid length code")
      let length = lengthBase[index] + r.take(lengthExtra[index])
      let code = r.decode(distance)
      if code >= 30: fail("an invalid distance code")
      let back = distBase[code] + r.take(distExtra[code])
      if back > output.len: fail("a distance too far back")
      let start = output.len - back
      for i in 0 ..< length: output.add output[start + i]

proc inflateInto(r: var BitReader, output: var seq[byte]) =
  var last = false
  while not last:
    last = r.take(1) == 1
    case r.take(2)
    of 0:
      r.toByte()
      if r.pos + 4 > r.len: fail("unexpected end of the compressed data")
      let length = int(r.data[r.pos]) or (int(r.data[r.pos + 1]) shl 8)
      let check = int(r.data[r.pos + 2]) or (int(r.data[r.pos + 3]) shl 8)
      if length != (not check and 0xffff): fail("a stored block with a wrong length")
      r.pos += 4
      if r.pos + length > r.len: fail("unexpected end of the compressed data")
      for i in 0 ..< length: output.add r.data[r.pos + i]
      r.pos += length
    of 1:
      let (literal, distance) = fixedCodes()
      r.codesInto(output, literal, distance)
    of 2:
      let (literal, distance) = r.dynamicCodes()
      r.codesInto(output, literal, distance)
    else: fail("an invalid block type")

proc reader(data: openArray[byte], start: int): BitReader =
  BitReader(data: cast[ptr UncheckedArray[byte]](if data.len > 0: unsafeAddr data[0] else: nil),
            len: data.len, pos: start)

proc inflate*(data: openArray[byte]): seq[byte] =
  ## A raw DEFLATE stream (RFC 1951).
  var r = reader(data, 0)
  r.inflateInto(result)

proc crc32*(crc: uint32, data: openArray[byte]): uint32 =
  ## The CRC-32 of gzip (RFC 1952, 8) of what gave `crc`, followed by `data`
  ## (start from 0).
  var table {.global.}: array[256, uint32]
  if table[1] == 0:
    for n in 0 ..< 256:
      var c = uint32(n)
      for _ in 0 ..< 8:
        c = if (c and 1) != 0: 0xedb88320'u32 xor (c shr 1) else: c shr 1
      table[n] = c
  var c = crc xor 0xffffffff'u32
  for b in data: c = table[(c xor uint32(b)) and 0xff] xor (c shr 8)
  c xor 0xffffffff'u32

proc crc32*(data: openArray[byte]): uint32 =
  ## The CRC-32 of gzip (RFC 1952, 8).
  crc32(0, data)

proc gunzipInto(data: openArray[byte], output: var seq[byte]) =
  const fhcrc = 2; const fextra = 4; const fname = 8; const fcomment = 16
  if data.len < 18 or data[0] != 0x1f or data[1] != 0x8b: fail("not gzip data")
  if data[2] != 8: fail("an unknown compression method")
  let flags = int(data[3])
  var pos = 10
  if (flags and fextra) != 0:
    if pos + 2 > data.len: fail("unexpected end of the gzip header")
    pos += 2 + (int(data[pos]) or (int(data[pos + 1]) shl 8))
  for flag in [fname, fcomment]:
    if (flags and flag) != 0:
      while pos < data.len and data[pos] != 0: inc pos
      inc pos
  if (flags and fhcrc) != 0: pos += 2
  if pos > data.len: fail("unexpected end of the gzip header")
  var r = reader(data, pos)
  r.inflateInto(output)
  r.toByte()
  if r.pos + 8 > data.len: fail("unexpected end of the gzip trailer")
  var crc, size = 0'u32
  for i in 0 ..< 4:
    crc = crc or (uint32(data[r.pos + i]) shl (8 * i))
    size = size or (uint32(data[r.pos + 4 + i]) shl (8 * i))
  if crc != crc32(output): fail("a wrong CRC-32")
  if size != uint32(output.len and 0xffffffff): fail("a wrong size")

proc gunzip*(data: openArray[byte]): seq[byte] =
  ## The first member of a gzip file (RFC 1952), checked against its CRC-32
  ## and size. flate2's `GzDecoder`, which upstream uses, also reads only the
  ## first member.
  gunzipInto(data, result)

proc gunzipPrefix*(data: openArray[byte]): tuple[output: seq[byte], failure: string] =
  ## What a reader streaming the gzip file gets: the bytes decoded before the
  ## first problem, then the problem (empty when there is none). flate2's
  ## `GzDecoder` reads lazily, so a reader that stops early (a tar reader at
  ## the end-of-archive block) never sees a broken trailer; `tar.nim` raises
  ## `failure` only when a read reaches the end of `output`.
  try:
    gunzipInto(data, result.output)
  except FlateError as error:
    result.failure = error.msg
