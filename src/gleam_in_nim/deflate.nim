# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2013-2014 RAD Game Tools and Valve Software
# SPDX-FileCopyrightText: 2010-2014 Rich Geldreich and Tenacious Software LLC
# SPDX-FileCopyrightText: 2017 Frommi
#
# Translated to Nim from the crate miniz_oxide 0.8.9 (MIT OR Zlib OR
# Apache-2.0, taken here under Apache-2.0), src/deflate/core.rs and
# src/deflate/buffer.rs, and from flate2 1.1.9 (MIT OR Apache-2.0),
# src/gz/mod.rs (`GzBuilder::into_header`) and src/gz/write.rs: the versions of
# the reference compiler's Cargo.lock. Not a port of a Gleam file (decision
# 0021).

## Compressing with DEFLATE as the reference compiler does: the same bytes,
## so that a package tarball made by the port has the checksum the reference
## gives it. Only what flate2's `GzEncoder` with `Compression::default()`
## uses: level 6, lazy matching, the `compress_normal` path, no zlib header.
##
## How this differs from the Rust:
##
## - The whole input is compressed in one call, with `Finish`: the crate's
##   output does not depend on how the input is cut into calls (each match
##   is looked for with a full lookahead of 258 bytes either way), and the
##   differential test (`tests/differential/deflate`) feeds flate2 the way
##   tar does.
## - The output goes to a growing `seq[byte]`, never to a buffer that can be
##   full: the crate's "flush remaining" bookkeeping is not needed.
## - The fast path (level 1), stored blocks only (level 0), RLE, filtered
##   and the zlib wrapper are not translated.

import ./flate

const lenSym: array[256, uint8] = [
  1, 2, 3, 4, 5, 6, 7, 8, 9, 9, 10, 10, 11, 11, 12, 12,
  13, 13, 13, 13, 14, 14, 14, 14, 15, 15, 15, 15, 16, 16, 16, 16,
  17, 17, 17, 17, 17, 17, 17, 17, 18, 18, 18, 18, 18, 18, 18, 18,
  19, 19, 19, 19, 19, 19, 19, 19, 20, 20, 20, 20, 20, 20, 20, 20,
  21, 21, 21, 21, 21, 21, 21, 21, 21, 21, 21, 21, 21, 21, 21, 21,
  22, 22, 22, 22, 22, 22, 22, 22, 22, 22, 22, 22, 22, 22, 22, 22,
  23, 23, 23, 23, 23, 23, 23, 23, 23, 23, 23, 23, 23, 23, 23, 23,
  24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24,
  25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25,
  25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25,
  26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26,
  26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26,
  27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27,
  27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27,
  28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28,
  28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 29
]
const lenExtra: array[256, uint8] = [
  0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1,
  2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2,
  3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3,
  3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3,
  4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4,
  4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4,
  4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4,
  4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4,
  5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5,
  5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5,
  5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5,
  5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5,
  5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5,
  5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5,
  5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5,
  5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 0
]
const smallDistSym: array[512, uint8] = [
  0, 1, 2, 3, 4, 4, 5, 5, 6, 6, 6, 6, 7, 7, 7, 7,
  8, 8, 8, 8, 8, 8, 8, 8, 9, 9, 9, 9, 9, 9, 9, 9,
  10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10,
  11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11,
  12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12,
  12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12,
  13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13,
  13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13,
  14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14,
  14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14,
  14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14,
  14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14, 14,
  15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15,
  15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15,
  15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15,
  15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15, 15,
  16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16,
  16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16,
  16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16,
  16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16,
  16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16,
  16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16,
  16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16,
  16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16,
  17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17,
  17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17,
  17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17,
  17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17,
  17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17,
  17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17,
  17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17,
  17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17, 17
]
const smallDistExtra: array[512, uint8] = [
  0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2,
  3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3,
  4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4,
  4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4,
  5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5,
  5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5,
  5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5,
  5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5,
  6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6,
  6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6,
  6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6,
  6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6,
  6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6,
  6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6,
  6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6,
  6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6,
  7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
  7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
  7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
  7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
  7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
  7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
  7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
  7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
  7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
  7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
  7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
  7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
  7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
  7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
  7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
  7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7
]
const largeDistSym: array[128, uint8] = [
  0, 0, 18, 19, 20, 20, 21, 21, 22, 22, 22, 22, 23, 23, 23, 23,
  24, 24, 24, 24, 24, 24, 24, 24, 25, 25, 25, 25, 25, 25, 25, 25,
  26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26,
  27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27,
  28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28,
  28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28,
  29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29,
  29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29, 29
]
const largeDistExtra: array[128, uint8] = [
  0, 0, 8, 8, 9, 9, 9, 9, 10, 10, 10, 10, 10, 10, 10, 10,
  11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11,
  12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12,
  12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12,
  13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13,
  13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13,
  13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13,
  13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13
]

const
  lenSymOffset = 256
  bitmasks: array[17, uint32] = [0x0000'u32, 0x0001, 0x0003, 0x0007, 0x000F, 0x001F,
    0x003F, 0x007F, 0x00FF, 0x01FF, 0x03FF, 0x07FF, 0x0FFF, 0x1FFF, 0x3FFF, 0x7FFF, 0xFFFF]
  numProbes: array[11, uint32] = [0'u32, 1, 6, 32, 16, 32, 128, 256, 512, 768, 1500]
  huffmanLengthOrder: array[19, uint8] = [16'u8, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12,
    3, 13, 2, 14, 1, 15]
  maxHuffSymbols = 288
  maxHuffSymbols0 = 288
  maxHuffSymbols1 = 32
  maxHuffSymbols2 = 19
  maxSupportedHuffCodesize = 15
  lzDictSize = 32_768
  lzDictSizeMask = lzDictSize - 1
  minMatchLen = 3
  maxMatchLen = 258
  lzCodeBufSize = 64 * 1024
  lzCodeBufMask = lzCodeBufSize - 1
  lzDictFullSize = lzDictSize + maxMatchLen - 1 + 1
  lzHashBits = 15
  lzHashShift = (lzHashBits + 2) div 3
  lzHashSize = 1 shl lzHashBits
  greedyParsingFlag = 0x0000_4000'u32
  litlenTable = 0
  distTable = 1
  huffCodesTable = 2

type
  Flush = enum flNone, flFinish

  SymFreq = object
    key, symIndex: uint16

  Output = object
    ## `OutputBufferOxide` over a growing buffer.
    buf: seq[byte]
    pos: int
    bitBuffer: uint32
    bitsIn: uint32

  Saved = object
    pos: int
    bitBuffer, bitsIn: uint32

  Huffman = object
    count: array[3, array[maxHuffSymbols, uint16]]
    codes: array[3, array[maxHuffSymbols, uint16]]
    codeSizes: array[3, array[maxHuffSymbols, uint8]]

  Dict = object
    maxProbes: array[2, uint32]
    dict: seq[uint8]   ## lzDictFullSize
    next: seq[uint16]  ## lzDictSize
    hash: seq[uint16]  ## lzDictSize
    codeBufDictPos, lookaheadSize, lookaheadPos, size: uint
    loopLen: int

  Lz = object
    codes: seq[uint8]  ## lzCodeBufSize
    codePosition, flagPosition: int
    totalBytes, numFlagsLeft: uint32

  Compressor = object
    flags: uint32
    greedyParsing: bool
    blockIndex: uint32
    savedMatchDist, savedMatchLen: uint32
    savedLit: uint8
    flush: Flush
    srcPos: int
    savedBitBuffer, savedBitsIn: uint32
    huff: ref Huffman
    dict: Dict
    lz: Lz
    output: Output

func updateHash(currentHash: uint16, b: uint8): uint16 =
  ((currentHash shl lzHashShift) xor uint16(b)) and uint16(lzHashSize - 1)

func readU16Le(s: openArray[uint8], pos: uint): uint16 =
  uint16(s[pos]) or (uint16(s[pos + 1]) shl 8)

# --- output ------------------------------------------------------------------------------

proc ensure(o: var Output, extra: int) =
  if o.buf.len < o.pos + extra + 16: o.buf.setLen(max(o.buf.len * 2, o.pos + extra + 16))

proc putBits(o: var Output, bits, len: uint32) =
  doAssert bits <= ((1'u32 shl len) - 1'u32)
  o.bitBuffer = o.bitBuffer or (bits shl o.bitsIn)
  o.bitsIn += len
  o.ensure(4)
  while o.bitsIn >= 8:
    o.buf[o.pos] = byte(o.bitBuffer and 0xFF)
    inc o.pos
    o.bitBuffer = o.bitBuffer shr 8
    o.bitsIn -= 8

proc putBitsNoFlush(o: var Output, bits, len: uint32) =
  o.bitBuffer = o.bitBuffer or (bits shl o.bitsIn)
  o.bitsIn += len

func save(o: Output): Saved = Saved(pos: o.pos, bitBuffer: o.bitBuffer, bitsIn: o.bitsIn)

proc load(o: var Output, s: Saved) =
  o.pos = s.pos
  o.bitBuffer = s.bitBuffer
  o.bitsIn = s.bitsIn

proc padToBytes(o: var Output) =
  if o.bitsIn != 0: o.putBits(0, 8 - o.bitsIn)

proc writeBytes(o: var Output, bytes: openArray[uint8]) =
  o.ensure(bytes.len)
  for b in bytes:
    o.buf[o.pos] = b
    inc o.pos

type BitBuffer = object
  bitBuffer: uint64
  bitsIn: uint32

proc putFast(bb: var BitBuffer, bits: uint64, len: uint32) =
  bb.bitBuffer = bb.bitBuffer or (bits shl bb.bitsIn)
  bb.bitsIn += len

proc flush(bb: var BitBuffer, o: var Output) =
  o.ensure(8)
  var v = bb.bitBuffer
  for i in 0 ..< 8:
    o.buf[o.pos + i] = byte(v and 0xFF)
    v = v shr 8
  o.pos += int(bb.bitsIn shr 3)
  bb.bitBuffer = bb.bitBuffer shr (bb.bitsIn and not 7'u32)
  bb.bitsIn = bb.bitsIn and 7

# --- Huffman tables ----------------------------------------------------------------------

proc radixSortSymbols(symbols0, symbols1: var seq[SymFreq]): seq[SymFreq] =
  var hist: array[2, array[256, int]]
  for freq in symbols0:
    inc hist[0][int(freq.key and 0xFF)]
    inc hist[1][int((freq.key shr 8) and 0xFF)]
  var nPasses = 2
  if symbols0.len == hist[1][0]: dec nPasses
  var current = symbols0
  var other = symbols1
  for pass in 0 ..< nPasses:
    var offsets: array[256, int]
    var offset = 0
    for i in 0 ..< 256:
      offsets[i] = offset
      offset += hist[pass][i]
    for sym in current:
      let j = int((sym.key shr (pass * 8)) and 0xFF)
      other[offsets[j]] = sym
      inc offsets[j]
    swap(current, other)
  current

proc calculateMinimumRedundancy(symbols: var seq[SymFreq]) =
  let n = symbols.len
  case n
  of 0: discard
  of 1: symbols[0].key = 1
  else:
    symbols[0].key += symbols[1].key
    var root = 0
    var leaf = 2
    for next in 1 ..< n - 1:
      if leaf >= n or symbols[root].key < symbols[leaf].key:
        symbols[next].key = symbols[root].key
        symbols[root].key = uint16(next)
        inc root
      else:
        symbols[next].key = symbols[leaf].key
        inc leaf
      if leaf >= n or (root < next and symbols[root].key < symbols[leaf].key):
        symbols[next].key = symbols[next].key + symbols[root].key
        symbols[root].key = uint16(next)
        inc root
      else:
        symbols[next].key = symbols[next].key + symbols[leaf].key
        inc leaf
    symbols[n - 2].key = 0
    for next in countdown(n - 3, 0):
      symbols[next].key = symbols[int(symbols[next].key)].key + 1
    var avbl = 1
    var used = 0
    var dpth = 0'u16
    var root2 = n - 2
    var next = n - 1
    while avbl > 0:
      while root2 >= 0 and symbols[root2].key == dpth:
        inc used
        dec root2
      while avbl > used:
        symbols[next].key = dpth
        dec next
        dec avbl
      avbl = 2 * used
      inc dpth
      used = 0

proc enforceMaxCodeSize(numCodes: var array[33, int32], codeListLen, maxCodeSize: int) =
  if codeListLen <= 1: return
  for i in maxCodeSize + 1 .. 32: numCodes[maxCodeSize] += numCodes[i]
  var total = 0'u32
  var shift = 0
  for i in countdown(maxCodeSize, 1):
    total += uint32(numCodes[i]) shl shift
    inc shift
  var k = 1'u32 shl maxCodeSize
  while k < total:
    dec numCodes[maxCodeSize]
    for i in countdown(maxCodeSize - 1, 1):
      if numCodes[i] != 0:
        dec numCodes[i]
        numCodes[i + 1] += 2
        break
    inc k

func reverseBits16(x: uint16): uint16 =
  var v = x
  for i in 0 ..< 16:
    result = (result shl 1) or (v and 1)
    v = v shr 1

proc optimizeTable(h: var Huffman, tableNum, tableLen, codeSizeLimit: int, staticTable: bool) =
  var numCodes: array[33, int32]
  var nextCode: array[maxSupportedHuffCodesize + 1, uint32]
  if staticTable:
    for i in 0 ..< tableLen: inc numCodes[int(h.codeSizes[tableNum][i])]
  else:
    var symbols0: seq[SymFreq]
    for i in 0 ..< tableLen:
      if h.count[tableNum][i] != 0:
        symbols0.add SymFreq(key: h.count[tableNum][i], symIndex: uint16(i))
    var symbols1 = newSeq[SymFreq](symbols0.len)
    var symbols = radixSortSymbols(symbols0, symbols1)
    calculateMinimumRedundancy(symbols)
    for symbol in symbols: inc numCodes[int(symbol.key)]
    enforceMaxCodeSize(numCodes, symbols.len, codeSizeLimit)
    for i in 0 ..< maxHuffSymbols:
      h.codeSizes[tableNum][i] = 0
      h.codes[tableNum][i] = 0
    var last = symbols.len
    for i in 1 .. codeSizeLimit:
      let first = last - int(numCodes[i])
      for s in first ..< last:
        h.codeSizes[tableNum][int(symbols[s].symIndex)] = uint8(i)
      last = first
  var j = 0'i32
  nextCode[1] = 0
  for i in 2 .. codeSizeLimit:
    j = (j + numCodes[i - 1]) shl 1
    nextCode[i] = uint32(j)
  for i in 0 ..< tableLen:
    let codeSize = int(h.codeSizes[tableNum][i])
    if codeSize == 0: continue
    let code = nextCode[codeSize]
    inc nextCode[codeSize]
    h.codes[tableNum][i] = reverseBits16(uint16(code and 0xFFFF)) shr (16 - codeSize)

proc startStaticBlock(h: var Huffman, o: var Output) =
  for i in 0 ..< 144: h.codeSizes[litlenTable][i] = 8
  for i in 144 ..< 256: h.codeSizes[litlenTable][i] = 9
  for i in 256 ..< 280: h.codeSizes[litlenTable][i] = 7
  for i in 280 ..< 288: h.codeSizes[litlenTable][i] = 8
  for i in 0 ..< 32: h.codeSizes[distTable][i] = 5
  h.optimizeTable(litlenTable, 288, 15, true)
  h.optimizeTable(distTable, 32, 15, true)
  o.putBits(0b01, 2)

type Rle = object
  zCount: uint32
  repeatCount: uint16
  prevCodeSize: uint8

proc rlePrevCodeSize(r: var Rle, packed: var seq[uint8], h: var Huffman) =
  if r.repeatCount != 0:
    if r.repeatCount < 3:
      h.count[huffCodesTable][int(r.prevCodeSize)] += r.repeatCount
      for _ in 0 ..< int(r.repeatCount): packed.add r.prevCodeSize
    else:
      h.count[huffCodesTable][16] += 1
      packed.add 16
      packed.add uint8(r.repeatCount - 3)
    r.repeatCount = 0

proc rleZeroCodeSize(r: var Rle, packed: var seq[uint8], h: var Huffman) =
  if r.zCount != 0:
    if r.zCount < 3:
      h.count[huffCodesTable][0] += uint16(r.zCount)
      for _ in 0 ..< int(r.zCount): packed.add 0
    elif r.zCount <= 10:
      h.count[huffCodesTable][17] += 1
      packed.add 17
      packed.add uint8(r.zCount - 3)
    else:
      h.count[huffCodesTable][18] += 1
      packed.add 18
      packed.add uint8(r.zCount - 11)
    r.zCount = 0

proc startDynamicBlock(h: var Huffman, o: var Output) =
  h.count[0][256] = 1
  h.optimizeTable(0, maxHuffSymbols0, 15, false)
  h.optimizeTable(1, maxHuffSymbols1, 15, false)
  var numLitCodes = 286
  for i in countdown(285, 257):
    if h.codeSizes[0][i] == 0: dec numLitCodes else: break
  var numDistCodes = 30
  for i in countdown(29, 1):
    if h.codeSizes[1][i] == 0: dec numDistCodes else: break
  var toPack: seq[uint8]
  for i in 0 ..< numLitCodes: toPack.add h.codeSizes[0][i]
  for i in 0 ..< numDistCodes: toPack.add h.codeSizes[1][i]
  var rle = Rle(prevCodeSize: 0xFF)
  for i in 0 ..< maxHuffSymbols2: h.count[huffCodesTable][i] = 0
  var packed: seq[uint8]
  for codeSize in toPack:
    if codeSize == 0:
      rle.rlePrevCodeSize(packed, h)
      inc rle.zCount
      if rle.zCount == 138: rle.rleZeroCodeSize(packed, h)
    else:
      rle.rleZeroCodeSize(packed, h)
      if codeSize != rle.prevCodeSize:
        rle.rlePrevCodeSize(packed, h)
        h.count[huffCodesTable][int(codeSize)] += 1
        packed.add codeSize
      else:
        inc rle.repeatCount
        if rle.repeatCount == 6: rle.rlePrevCodeSize(packed, h)
    rle.prevCodeSize = codeSize
  if rle.repeatCount != 0: rle.rlePrevCodeSize(packed, h)
  else: rle.rleZeroCodeSize(packed, h)
  h.optimizeTable(2, maxHuffSymbols2, 7, false)
  o.putBitsNoFlush(2, 2)
  o.putBitsNoFlush(uint32(numLitCodes - 257), 5)
  o.putBitsNoFlush(uint32(numDistCodes - 1), 5)
  var numBitLengths = 18
  for i in countdown(18, 0):
    if h.codeSizes[huffCodesTable][int(huffmanLengthOrder[i])] == 0: dec numBitLengths
    else: break
  numBitLengths = max(4, numBitLengths + 1)
  o.putBits(uint32(numBitLengths - 4), 4)
  for i in 0 ..< numBitLengths:
    o.putBits(uint32(h.codeSizes[huffCodesTable][int(huffmanLengthOrder[i])]), 3)
  var index = 0
  while index < packed.len:
    let code = int(packed[index])
    inc index
    doAssert code < maxHuffSymbols2
    o.putBits(uint32(h.codes[huffCodesTable][code]), uint32(h.codeSizes[huffCodesTable][code]))
    if code >= 16:
      o.putBits(uint32(packed[index]), [2'u32, 3, 7][code - 16])
      inc index

# --- the dictionary ----------------------------------------------------------------------

func probesFromFlags(flags: uint32): array[2, uint32] =
  [1'u32 + ((flags and 0xFFF) + 2) div 3, 1'u32 + (((flags and 0xFFF) shr 2) + 2) div 3]

proc readUnalignedU64(d: Dict, pos: uint): uint64 =
  let p = pos and lzDictSizeMask
  for i in countdown(7, 0): result = (result shl 8) or uint64(d.dict[p + uint(i)])

proc findMatch(d: Dict, lookaheadPos, maxDist: uint, maxMatchLenIn: uint32,
               matchDistIn, matchLenIn: uint32): (uint32, uint32) =
  let maxLen = min(uint32(maxMatchLen), maxMatchLenIn)
  var matchLen = max(matchLenIn, 1'u32)
  var matchDist = matchDistIn
  if maxLen <= matchLen: return (matchDist, matchLen)
  let pos = lookaheadPos and lzDictSizeMask
  var probePos = pos
  var numProbesLeft = if matchLen < 32: d.maxProbes[0] else: d.maxProbes[1]
  var c01 = readU16Le(d.dict, pos + uint(matchLen) - 1)
  let s01 = readU16Le(d.dict, pos)
  while true: # 'outer
    var dist: uint
    block found:
      while true:
        dec numProbesLeft
        if numProbesLeft == 0: return (matchDist, matchLen)
        for _ in 0 ..< 3:
          let nextProbePos = uint(d.next[probePos])
          dist = (lookaheadPos - nextProbePos) and 0xFFFF
          if nextProbePos == 0 or dist > maxDist or uint(matchLen) - 1 >= uint(maxMatchLen):
            return (matchDist, matchLen)
          probePos = nextProbePos and lzDictSizeMask
          if readU16Le(d.dict, probePos + uint(matchLen) - 1) == c01: break found
    if dist == 0: return (matchDist, matchLen)
    if readU16Le(d.dict, probePos) != s01: continue
    var p = pos + 2
    var q = probePos + 2
    var continueOuter = false
    for _ in 0 ..< d.loopLen:
      let xorData = d.readUnalignedU64(p) xor d.readUnalignedU64(q)
      if xorData == 0:
        p += 8
        q += 8
      else:
        var trailing = 0
        var x = xorData
        while (x and 1) == 0:
          x = x shr 1
          inc trailing
        let probeLen = p - pos + uint(trailing shr 3)
        if probeLen > uint(matchLen):
          matchDist = uint32(dist)
          matchLen = min(maxLen, uint32(probeLen))
          if matchLen >= maxLen: return (matchDist, matchLen)
          let at = pos + uint(matchLen)
          c01 = readU16Le(d.dict, (if at >= 1: at - 1 else: 0))
        continueOuter = true
        break
    if continueOuter: continue
    return (uint32(dist), min(maxLen, uint32(maxMatchLen)))

# --- the LZ codes ------------------------------------------------------------------------

proc writeCode(lz: var Lz, val: uint8) =
  lz.codes[lz.codePosition and 0xFFFF] = val
  inc lz.codePosition

proc initFlag(lz: var Lz) =
  if lz.numFlagsLeft == 8:
    lz.codes[lz.flagPosition and 0xFFFF] = 0
    dec lz.codePosition
  else:
    lz.codes[lz.flagPosition and 0xFFFF] = lz.codes[lz.flagPosition and 0xFFFF] shr lz.numFlagsLeft

proc plantFlag(lz: var Lz) =
  lz.flagPosition = lz.codePosition
  inc lz.codePosition

proc consumeFlag(lz: var Lz) =
  dec lz.numFlagsLeft
  if lz.numFlagsLeft == 0:
    lz.numFlagsLeft = 8
    lz.plantFlag()

proc compressLzCodes(h: Huffman, o: var Output, codes: seq[uint8], usedLen: int) =
  var flags = 1'u32
  var bb = BitBuffer(bitBuffer: uint64(o.bitBuffer), bitsIn: o.bitsIn)
  let usedLen = min(codes.len, usedLen)
  var i = 0
  while i < usedLen:
    if flags == 1:
      flags = uint32(codes[i]) or 0x100
      inc i
    if (flags and 1) == 1:
      flags = flags shr 1
      let matchLen = int(codes[i and lzCodeBufMask])
      let matchDist = uint16(codes[(i + 1) and lzCodeBufMask]) or
        (uint16(codes[(i + 2) and lzCodeBufMask]) shl 8)
      i += 3
      let lenSymbol = int(lenSym[matchLen] and 31) + lenSymOffset
      bb.putFast(uint64(h.codes[0][lenSymbol]), uint32(h.codeSizes[0][lenSymbol]))
      bb.putFast(uint64(matchLen) and uint64(bitmasks[int(lenExtra[matchLen] and 7)]),
                 uint32(lenExtra[matchLen]))
      var sym, numExtraBits: int
      if matchDist < 512:
        sym = int(smallDistSym[int(matchDist)])
        numExtraBits = int(smallDistExtra[int(matchDist)])
      else:
        sym = int(largeDistSym[int(matchDist shr 8)])
        numExtraBits = int(largeDistExtra[int(matchDist shr 8)])
      bb.putFast(uint64(h.codes[1][sym]), uint32(h.codeSizes[1][sym]))
      bb.putFast(uint64(matchDist) and uint64(bitmasks[numExtraBits and 15]), uint32(numExtraBits))
    else:
      for _ in 0 ..< 3:
        flags = flags shr 1
        let lit = int(codes[i and lzCodeBufMask])
        inc i
        bb.putFast(uint64(h.codes[0][lit]), uint32(h.codeSizes[0][lit]))
        if (flags and 1) == 1 or i >= usedLen: break
    bb.flush(o)
  o.bitsIn = 0
  o.bitBuffer = 0
  while bb.bitsIn != 0:
    let n = min(bb.bitsIn, 16'u32)
    o.putBits(uint32(bb.bitBuffer and 0xFFFF_FFFF'u64) and bitmasks[int(n)], n)
    bb.bitBuffer = bb.bitBuffer shr n
    bb.bitsIn -= n
  o.putBits(uint32(h.codes[0][256]), uint32(h.codeSizes[0][256]))

proc compressBlock(h: var Huffman, o: var Output, lz: Lz, staticBlock: bool) =
  if staticBlock: h.startStaticBlock(o)
  else: h.startDynamicBlock(o)
  compressLzCodes(h, o, lz.codes, lz.codePosition)

proc flushBlock(d: var Compressor, flush: Flush) =
  var o = move d.output
  o.bitBuffer = d.savedBitBuffer
  o.bitsIn = d.savedBitsIn
  d.lz.initFlag()
  o.putBits(if flush == flFinish: 1 else: 0, 1)
  var saved = o.save()
  let useStatic = d.lz.totalBytes < 48
  compressBlock(d.huff[], o, d.lz, useStatic)
  let expanded = d.lz.totalBytes > 32 and
    o.pos - saved.pos + 1 >= int(d.lz.totalBytes) and
    d.dict.lookaheadPos - d.dict.codeBufDictPos <= d.dict.size
  if expanded:
    # a stored block is smaller
    o.load(saved)
    o.putBits(0, 2)
    o.padToBytes()
    o.putBits(d.lz.totalBytes and 0xFFFF, 16)
    o.putBits((not d.lz.totalBytes) and 0xFFFF, 16)
    let start = int(d.dict.codeBufDictPos and lzDictSizeMask)
    let stop = int((d.dict.codeBufDictPos + uint(d.lz.totalBytes)) and lzDictSizeMask)
    if start < stop:
      o.writeBytes(d.dict.dict.toOpenArray(start, stop - 1))
    elif d.lz.totalBytes > 0:
      o.writeBytes(d.dict.dict.toOpenArray(start, lzDictSize - 1))
      if stop > 0: o.writeBytes(d.dict.dict.toOpenArray(0, stop - 1))
  if flush == flFinish:
    o.padToBytes()
  for i in 0 ..< maxHuffSymbols0: d.huff.count[0][i] = 0
  for i in 0 ..< maxHuffSymbols1: d.huff.count[1][i] = 0
  d.lz.codePosition = 1
  d.lz.flagPosition = 0
  d.lz.numFlagsLeft = 8
  d.dict.codeBufDictPos += uint(d.lz.totalBytes)
  d.lz.totalBytes = 0
  inc d.blockIndex
  saved = o.save()
  d.savedBitBuffer = saved.bitBuffer
  d.savedBitsIn = saved.bitsIn
  # the bits not yet whole bytes stay in the saved bit buffer
  o.bitBuffer = 0
  o.bitsIn = 0
  d.output = move o

proc recordLiteral(h: var Huffman, lz: var Lz, lit: uint8) =
  inc lz.totalBytes
  lz.writeCode(lit)
  lz.codes[lz.flagPosition and 0xFFFF] = lz.codes[lz.flagPosition and 0xFFFF] shr 1
  lz.consumeFlag()
  h.count[0][int(lit)] += 1

proc recordMatch(h: var Huffman, lz: var Lz, matchLen: uint32, matchDistIn: uint32) =
  lz.totalBytes += matchLen
  let matchDist = matchDistIn - 1
  let len = uint8(matchLen - minMatchLen)
  lz.writeCode(len)
  lz.writeCode(uint8(matchDist and 0xFF))
  lz.writeCode(uint8((matchDist shr 8) and 0xFF))
  let f = lz.flagPosition and 0xFFFF
  lz.codes[f] = (lz.codes[f] shr 1) or 0x80
  lz.consumeFlag()
  let symbol = if matchDist < 512: int(smallDistSym[int(matchDist)])
               else: int(largeDistSym[int((matchDist shr 8) and 127)])
  h.count[1][symbol] += 1
  h.count[0][int(lenSym[int(len)] and 31) + lenSymOffset] += 1

proc compressNormal(d: var Compressor, input: openArray[uint8]) =
  var srcPos = d.srcPos
  var lookaheadSize = d.dict.lookaheadSize
  var lookaheadPos = d.dict.lookaheadPos
  var savedLit = d.savedLit
  var savedMatchDist = d.savedMatchDist
  var savedMatchLen = d.savedMatchLen
  while srcPos < input.len or (d.flush != flNone and lookaheadSize != 0):
    let srcBufLeft = input.len - srcPos
    let numBytesToProcess = min(srcBufLeft, maxMatchLen - int(lookaheadSize))
    if lookaheadSize + d.dict.size >= uint(minMatchLen - 1) and numBytesToProcess > 0:
      var dstPos = (lookaheadPos + lookaheadSize) and lzDictSizeMask
      var insPos = lookaheadPos + lookaheadSize - 2
      var hash = updateHash(uint16(d.dict.dict[insPos and lzDictSizeMask]),
                            d.dict.dict[(insPos + 1) and lzDictSizeMask])
      lookaheadSize += uint(numBytesToProcess)
      for k in srcPos ..< srcPos + numBytesToProcess:
        let c = input[k]
        d.dict.dict[dstPos] = c
        if dstPos < uint(maxMatchLen - 1): d.dict.dict[lzDictSize + int(dstPos)] = c
        hash = updateHash(hash, c)
        d.dict.next[insPos and lzDictSizeMask] = d.dict.hash[int(hash)]
        d.dict.hash[int(hash)] = uint16(insPos and 0xFFFF)
        dstPos = (dstPos + 1) and lzDictSizeMask
        inc insPos
      srcPos += numBytesToProcess
    else:
      for k in srcPos ..< srcPos + numBytesToProcess:
        let c = input[k]
        let dstPos = (lookaheadPos + lookaheadSize) and lzDictSizeMask
        d.dict.dict[dstPos] = c
        if dstPos < uint(maxMatchLen - 1): d.dict.dict[lzDictSize + int(dstPos)] = c
        inc lookaheadSize
        if lookaheadSize + d.dict.size >= uint(minMatchLen):
          let insPos = lookaheadPos + lookaheadSize - 3
          let hash = ((uint32(d.dict.dict[insPos and lzDictSizeMask]) shl (lzHashShift * 2)) xor
            ((uint32(d.dict.dict[(insPos + 1) and lzDictSizeMask]) shl lzHashShift) xor
              uint32(c))) and uint32(lzHashSize - 1)
          d.dict.next[insPos and lzDictSizeMask] = d.dict.hash[int(hash)]
          d.dict.hash[int(hash)] = uint16(insPos and 0xFFFF)
      srcPos += numBytesToProcess
    d.dict.size = min(uint(lzDictSize) - lookaheadSize, d.dict.size)
    if d.flush == flNone and lookaheadSize < uint(maxMatchLen): break

    var lenToMove = 1'u
    var curMatchDist = 0'u32
    var curMatchLen = if savedMatchLen != 0: savedMatchLen else: uint32(minMatchLen) - 1
    let curPos = lookaheadPos and lzDictSizeMask
    (curMatchDist, curMatchLen) = d.dict.findMatch(lookaheadPos, d.dict.size,
      uint32(lookaheadSize), curMatchDist, curMatchLen)
    let farAndSmall = curMatchLen == uint32(minMatchLen) and curMatchDist >= 8 * 1024
    if farAndSmall or curPos == uint(curMatchDist):
      curMatchDist = 0
      curMatchLen = 0
    if savedMatchLen != 0:
      if curMatchLen > savedMatchLen:
        recordLiteral(d.huff[], d.lz, savedLit)
        if curMatchLen >= 128:
          recordMatch(d.huff[], d.lz, curMatchLen, curMatchDist)
          savedMatchLen = 0
          lenToMove = uint(curMatchLen)
        else:
          savedLit = d.dict.dict[curPos]
          savedMatchDist = curMatchDist
          savedMatchLen = curMatchLen
      else:
        recordMatch(d.huff[], d.lz, savedMatchLen, savedMatchDist)
        lenToMove = uint(savedMatchLen - 1)
        savedMatchLen = 0
    elif curMatchDist == 0:
      recordLiteral(d.huff[], d.lz, d.dict.dict[min(curPos, uint(d.dict.dict.len - 1))])
    elif d.greedyParsing or curMatchLen >= 128:
      recordMatch(d.huff[], d.lz, curMatchLen, curMatchDist)
      lenToMove = uint(curMatchLen)
    else:
      savedLit = d.dict.dict[min(curPos, uint(d.dict.dict.len - 1))]
      savedMatchDist = curMatchDist
      savedMatchLen = curMatchLen
    lookaheadPos += lenToMove
    doAssert lookaheadSize >= lenToMove
    lookaheadSize -= lenToMove
    d.dict.size = min(d.dict.size + lenToMove, uint(lzDictSize))
    let lzBufTight = d.lz.codePosition > lzCodeBufSize - 8
    let fat = ((d.lz.codePosition * 115) shr 7) >= int(d.lz.totalBytes)
    let bufFat = d.lz.totalBytes > 31 * 1024 and fat
    if lzBufTight or bufFat:
      d.srcPos = srcPos
      d.dict.lookaheadSize = lookaheadSize
      d.dict.lookaheadPos = lookaheadPos
      d.flushBlock(flNone)
  d.srcPos = srcPos
  d.dict.lookaheadSize = lookaheadSize
  d.dict.lookaheadPos = lookaheadPos
  d.savedLit = savedLit
  d.savedMatchDist = savedMatchDist
  d.savedMatchLen = savedMatchLen

proc newCompressor(level: int): Compressor =
  ## `create_comp_flags_from_zip_params(level, -15, Default)`: raw deflate.
  let probes = numProbes[min(10, level)]
  let greedy = if level <= 3: greedyParsingFlag else: 0'u32
  result.flags = probes or greedy
  result.greedyParsing = (result.flags and greedyParsingFlag) != 0
  result.huff = new Huffman
  result.dict = Dict(maxProbes: probesFromFlags(result.flags),
    dict: newSeq[uint8](lzDictFullSize), next: newSeq[uint16](lzDictSize),
    hash: newSeq[uint16](lzDictSize), loopLen: 32)
  result.lz = Lz(codes: newSeq[uint8](lzCodeBufSize), codePosition: 1, flagPosition: 0,
                 numFlagsLeft: 8)

proc deflateRaw*(data: openArray[byte], level = 6): seq[byte] =
  ## Raw DEFLATE of `data`, as miniz_oxide writes it at `level` (2 to 9).
  doAssert level >= 2, "the fast and stored paths are not translated"
  var d = newCompressor(level)
  d.flush = flFinish
  d.compressNormal(data)
  # `compress_inner`: everything read and looked at, the last block
  doAssert d.srcPos == data.len and d.dict.lookaheadSize == 0
  d.flushBlock(flFinish)
  result = d.output.buf
  result.setLen(d.output.pos)

proc gzipEncode*(data: openArray[byte]): seq[byte] =
  ## flate2's `GzEncoder` with `Compression::default()` and the default
  ## header: no name, no time, the operating system "unknown" (255).
  result = @[0x1f'u8, 0x8b, 8, 0, 0, 0, 0, 0, 0, 255]
  result.add deflateRaw(data, 6)
  let crc = crc32(data)
  for i in 0 ..< 4: result.add byte((crc shr (8 * i)) and 0xFF)
  let size = uint32(data.len and 0xFFFF_FFFF)
  for i in 0 ..< 4: result.add byte((size shr (8 * i)) and 0xFF)
