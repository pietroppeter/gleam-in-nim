# SPDX-License-Identifier: Zlib
# SPDX-FileCopyrightText: 2024 Trifecta Tech Foundation
# SPDX-FileCopyrightText: 1995-2024 Jean-loup Gailly, Mark Adler and the zlib-ng contributors
#
# An altered version, translated to Nim, of the compressor of the Rust crate
# zlib-rs 0.6.7 (Zlib licence, text in LICENSES/Zlib-zlib-rs.txt), itself a
# port of zlib-ng: src/deflate.rs, src/deflate/algorithm/medium.rs,
# src/deflate/longest_match.rs, src/deflate/hash_calc.rs (`StandardHashCalc`),
# src/deflate/slide_hash.rs, src/deflate/sym_buf.rs, src/deflate/pending.rs,
# src/deflate/compare256.rs and src/deflate/trees_tbl.rs. It is the version of
# the reference compiler's Cargo.lock, and the backend its flate2 compresses
# with. Not a port of a Gleam file (decision 0022).
# https://github.com/trifectatechfoundation/zlib-rs/tree/v0.6.7

## DEFLATE as the reference compiler compresses: the same bytes, so that a
## package tarball made by the port has the checksum the reference gives it.
##
## Only what flate2's `Compress::new(Compression::default(), false)` uses: a
## raw stream (no zlib or gzip wrapper, `wrap` 0), a window of 32 KiB, memory
## level 8, the default strategy, and level 6, whose algorithm is zlib-ng's
## `deflate_medium` (levels 3 to 6 share it; the others are not translated).
##
## The output depends on how the input is cut into calls, so the call is
## kept: `compress` takes a piece of input and room for output, as zlib's
## `deflate` does. (The hash of a position reads four bytes of the window,
## and the bytes past the input given so far are whatever the window held
## before; `deflate_medium` also forgets its look-ahead match between calls.)
##
## How this differs from the Rust:
##
## - The window, hash tables and buffers are `seq`s, not one allocation.
## - `data_type` (`detect_data_type`) and `matches` are not kept: neither
##   changes the output. Neither are the gzip header fields, dictionaries,
##   `params`, or the flush modes other than `NoFlush` and `Finish`.
## - `usize` arithmetic that may wrap (`opt_len`, `static_len`) is `uint`, and
##   the `u16` fields stay `uint16`, which wrap in Nim as in a release build.

import std/bitops

const
  wBits = 15
  wSize = 1 shl wBits
  wMask = wSize - 1
  windowSize = 2 * wSize
  hashSize = 65536
  memLevel = 8
  litBufsize = 1 shl (memLevel + 6)
  stdMinMatch = 3
  stdMaxMatch = 258
  wantMinMatch = 4
  minLookahead = stdMaxMatch + stdMinMatch + 1
  maxDist = wSize - minLookahead

  lengthCodes = 29
  literals = 256
  lCodes = literals + 1 + lengthCodes
  dCodes = 30
  blCodes = 19
  heapSize = 2 * lCodes + 1
  maxBits = 15
  maxBlBits = 7
  endBlock = 256
  rep3to6 = 16
  repz3to10 = 17
  repz11to138 = 18

  extraLbits: array[lengthCodes, uint8] = [
    0'u8, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
  extraDbits: array[dCodes, uint8] = [
    0'u8, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12,
    13, 13]
  extraBlbits: array[blCodes, uint8] = [0'u8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 3, 7]
  blOrder: array[blCodes, uint8] = [
    16'u8, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

type
  Value = object
    ## `a` is the frequency or the code, `b` the father or the length.
    a, b: uint16

  Config = object
    goodLength, maxLazy, niceLength, maxChain: uint16

const configurationTable: array[3 .. 6, Config] = [
  Config(goodLength: 4, maxLazy: 6, niceLength: 16, maxChain: 6),
  Config(goodLength: 4, maxLazy: 12, niceLength: 32, maxChain: 24),
  Config(goodLength: 8, maxLazy: 16, niceLength: 32, maxChain: 32),
  Config(goodLength: 8, maxLazy: 16, niceLength: 128, maxChain: 128)]

# trees_tbl.rs: the tables of zlib's trees.h, computed here as zlib's
# `tr_static_init` computes them.

proc makeLengthCode(): array[stdMaxMatch - stdMinMatch + 1, uint8] =
  var length = 0
  for code in 0 ..< lengthCodes - 1:
    for _ in 0 ..< (1 shl extraLbits[code]):
      result[length] = uint8(code)
      inc length
  result[length - 1] = uint8(lengthCodes - 1)

proc makeBaseLength(): array[lengthCodes, uint8] =
  var length = 0
  for code in 0 ..< lengthCodes - 1:
    result[code] = uint8(length)
    length += 1 shl extraLbits[code]

proc makeDistCode(): array[512, uint8] =
  var dist = 0
  for code in 0 ..< 16:
    for _ in 0 ..< (1 shl extraDbits[code]):
      result[dist] = uint8(code)
      inc dist
  dist = dist shr 7
  for code in 16 ..< dCodes:
    for _ in 0 ..< (1 shl (int(extraDbits[code]) - 7)):
      result[256 + dist] = uint8(code)
      inc dist

proc makeBaseDist(): array[dCodes, uint16] =
  var dist = 0
  for code in 0 ..< 16:
    result[code] = uint16(dist)
    dist += 1 shl extraDbits[code]
  dist = dist shr 7
  for code in 16 ..< dCodes:
    result[code] = uint16(dist shl 7)
    dist += 1 shl (int(extraDbits[code]) - 7)

proc genCodes(tree: var openArray[Value], maxCode: int, blCount: openArray[uint16]) =
  var nextCode: array[maxBits + 1, uint16]
  var code = 0'u16
  for bits in 1 .. maxBits:
    code = (code + blCount[bits - 1]) shl 1
    nextCode[bits] = code
  for n in 0 .. maxCode:
    let len = tree[n].b
    if len == 0: continue
    tree[n].a = reverseBits(nextCode[len]) shr (16'u16 - len)
    nextCode[len] += 1

proc makeStaticLtree(): array[lCodes + 2, Value] =
  var blCount: array[maxBits + 1, uint16]
  for n in 0 ..< lCodes + 2:
    let len = if n <= 143: 8 elif n <= 255: 9 elif n <= 279: 7 else: 8
    result[n].b = uint16(len)
    blCount[len] += 1
  genCodes(result, lCodes + 1, blCount)

proc makeStaticDtree(): array[dCodes, Value] =
  for n in 0 ..< dCodes:
    result[n] = Value(a: reverseBits(uint16(n)) shr 11, b: 5)

const
  lengthCode = makeLengthCode()
  baseLength = makeBaseLength()
  distCode = makeDistCode()
  baseDist = makeBaseDist()
  staticLtree = makeStaticLtree()
  staticDtree = makeStaticDtree()

func dCode(dist: int): uint8 =
  if dist < 256: distCode[dist] else: distCode[256 + (dist shr 7)]

func encodeLen(ltree: openArray[Value], lc: uint8): (uint64, int) =
  var lc = int(lc)
  let code = int(lengthCode[lc])
  let node = ltree[code + literals + 1]
  var bits = uint64(node.a)
  var len = int(node.b)
  let extra = int(extraLbits[code])
  if extra != 0:
    lc -= int(baseLength[code])
    bits = bits or (uint64(lc) shl len)
    len += extra
  (bits, len)

func encodeDist(dtree: openArray[Value], dist: uint16): (uint64, int) =
  var dist = dist - 1
  let code = int(dCode(int(dist)))
  let node = dtree[code]
  var bits = uint64(node.a)
  var len = int(node.b)
  let extra = int(extraDbits[code])
  if extra != 0:
    dist -= baseDist[code]
    bits = bits or (uint64(dist) shl len)
    len += extra
  (bits, len)

proc makeStaticLtreeEncodings(): array[256, Value] =
  for lc in 0 ..< 256:
    let (code, len) = encodeLen(makeStaticLtree(), uint8(lc))
    result[lc] = Value(a: uint16(code), b: uint16(len))

const staticLtreeEncodings = makeStaticLtreeEncodings()

type
  Flush* = enum
    ## The flush modes kept (`DeflateFlush`), with zlib's numbers.
    NoFlush = 0, Finish = 4

  ReturnCode* = enum
    Ok, StreamEnd, BufError

  BlockState = enum
    NeedMore, BlockDone, FinishStarted, FinishDone

  Status = enum
    stInit, stBusy, stFinish

  TreeKind = enum
    tkLiteral, tkDistance, tkBitLength

  TreeDesc = object
    dynTree: seq[Value]
    maxCode: int
    kind: TreeKind

  Heap = object
    heap: array[2 * lCodes + 1, uint32]
    heapLen, heapMax: int
    depth: array[2 * lCodes + 1, uint8]

  Match = object
    matchStart, matchLength, strstart, orgstart: uint16

  Deflate* = ref object
    ## A `DeflateStream` with its `State`.
    input: ptr UncheckedArray[byte]
    nextIn, availIn: int
    output: ptr seq[byte]
    availOut: int
    totalIn*, totalOut*: int

    status: Status
    lastFlush: int
    level: int
    window: seq[byte]
    prev: seq[uint16]
    head: seq[uint16]
    pending: seq[byte]
    pendingOut: int
    bitBuffer: uint64
    bitsValid: int
    symBuf: seq[byte]
    symFilled: int
    strstart, blockStart, lookahead, insert: int
    optLen, staticLen: uint
    goodMatch, niceMatch, maxChainLength, maxLazyMatch: uint16
    matchStart, prevLength: uint16
    lDesc, dDesc, blDesc: TreeDesc

# pending.rs and the BitWriter of deflate.rs

proc pendingLen(s: Deflate): int = s.pending.len - s.pendingOut

proc extend(s: Deflate, bytes: openArray[byte]) = s.pending.add bytes

proc extendLe(s: Deflate, value: uint64, count: int) =
  for i in 0 ..< count: s.pending.add byte((value shr (8 * i)) and 0xff)

proc advance(s: Deflate, n: int) =
  s.pendingOut += n
  if s.pendingOut == s.pending.len:
    s.pending.setLen 0
    s.pendingOut = 0

proc flushBits(s: Deflate) =
  let removed = ((max(s.bitsValid - 7, 0) + 7) div 8) * 8
  let keepBytes = s.bitsValid div 8
  s.extendLe(s.bitBuffer, keepBytes)
  s.bitsValid -= removed
  s.bitBuffer = if removed >= 64: 0'u64 else: s.bitBuffer shr removed

proc emitAlign(s: Deflate) =
  let keepBytes = (s.bitsValid + 7) div 8
  s.extendLe(s.bitBuffer, keepBytes)
  s.bitBuffer = 0
  s.bitsValid = 0

proc sendBits(s: Deflate, val: uint64, len: int) =
  let totalBits = len + s.bitsValid
  if totalBits < 64:
    s.bitBuffer = s.bitBuffer or (val shl s.bitsValid)
    s.bitsValid = totalBits
  elif s.bitsValid == 64:
    s.extendLe(s.bitBuffer, 8)
    s.bitBuffer = val
    s.bitsValid = totalBits - 64
  else:
    s.bitBuffer = s.bitBuffer or (val shl s.bitsValid)
    s.extendLe(s.bitBuffer, 8)
    s.bitBuffer = val shr (64 - s.bitsValid)
    s.bitsValid = totalBits - 64

proc sendCode(s: Deflate, code: int, tree: openArray[Value]) =
  s.sendBits(uint64(tree[code].a), int(tree[code].b))

proc emitTree(s: Deflate, blockType: int, isLast: bool) =
  s.sendBits((uint64(blockType) shl 1) or uint64(ord(isLast)), 3)

proc emitEndBlock(s: Deflate, ltree: openArray[Value]) = s.sendCode(endBlock, ltree)

proc emitDist(s: Deflate, ltree, dtree: openArray[Value], lc: uint8, dist: uint16) =
  var (bits, len) = encodeLen(ltree, lc)
  let (distBits, distLen) = encodeDist(dtree, dist)
  bits = bits or (distBits shl len)
  len += distLen
  s.sendBits(bits, len)

proc emitDistStatic(s: Deflate, lc: uint8, dist: uint16) =
  let pre = staticLtreeEncodings[lc]
  var bits = uint64(pre.a)
  var len = int(pre.b)
  let (distBits, distLen) = encodeDist(staticDtree, dist)
  bits = bits or (distBits shl len)
  len += distLen
  s.sendBits(bits, len)

iterator symbols(s: Deflate): (uint16, uint8) =
  var i = 0
  while i + 3 <= s.symFilled:
    yield (uint16(s.symBuf[i]) or (uint16(s.symBuf[i + 1]) shl 8), s.symBuf[i + 2])
    i += 3

proc sendTree(s: Deflate, tree, blTree: openArray[Value], maxCode: int) =
  var prevlen = -1
  var nextlen = int(tree[0].b)
  var count = 0
  var maxCount = 7
  var minCount = 4
  if nextlen == 0:
    maxCount = 138
    minCount = 3
  for n in 0 .. maxCode:
    let curlen = nextlen
    nextlen = int(tree[n + 1].b)
    inc count
    if count < maxCount and curlen == nextlen:
      continue
    elif count < minCount:
      while true:
        s.sendCode(curlen, blTree)
        dec count
        if count == 0: break
    elif curlen != 0:
      if curlen != prevlen:
        s.sendCode(curlen, blTree)
        dec count
      s.sendCode(rep3to6, blTree)
      s.sendBits(uint64(count - 3), 2)
    elif count <= 10:
      s.sendCode(repz3to10, blTree)
      s.sendBits(uint64(count - 3), 3)
    else:
      s.sendCode(repz11to138, blTree)
      s.sendBits(uint64(count - 11), 7)
    count = 0
    prevlen = curlen
    if nextlen == 0:
      maxCount = 138
      minCount = 3
    elif curlen == nextlen:
      maxCount = 6
      minCount = 3
    else:
      maxCount = 7
      minCount = 4

# sym_buf.rs and the tallies of State

proc clearSymBuf(s: Deflate) =
  for b in s.symBuf.mitems: b = 0
  s.symFilled = 0

proc shouldFlushBlock(s: Deflate): bool = s.symFilled == s.symBuf.len - 3

proc tallyLit(s: Deflate, c: uint8): bool =
  s.symBuf[s.symFilled + 2] = c
  s.symFilled += 3
  s.lDesc.dynTree[c].a += 1
  s.shouldFlushBlock

proc tallyDist(s: Deflate, dist, len: int): bool =
  s.symBuf[s.symFilled] = byte(dist and 0xff)
  s.symBuf[s.symFilled + 1] = byte((dist shr 8) and 0xff)
  s.symBuf[s.symFilled + 2] = byte(len)
  s.symFilled += 3
  let d = dist - 1
  doAssert d < maxDist, "tally_dist: bad match"
  s.lDesc.dynTree[int(lengthCode[len]) + literals + 1].a += 1
  s.dDesc.dynTree[dCode(d)].a += 1
  s.shouldFlushBlock

proc initBlock(s: Deflate) =
  for i in 0 ..< lCodes: s.lDesc.dynTree[i].a = 0
  for i in 0 ..< dCodes: s.dDesc.dynTree[i].a = 0
  for i in 0 ..< blCodes: s.blDesc.dynTree[i].a = 0
  s.lDesc.dynTree[endBlock].a = 1
  s.optLen = 0
  s.staticLen = 0
  s.clearSymBuf()

# The trees: build_tree, gen_bitlen, scan_tree, build_bl_tree, and the Heap.

proc initialize(h: var Heap, tree: var seq[Value], elems: int): int =
  result = -1
  h.heapLen = 0
  h.heapMax = heapSize
  for n in 0 ..< elems:
    if tree[n].a > 0:
      inc h.heapLen
      h.heap[h.heapLen] = uint32(n)
      result = n
      h.depth[n] = 0
    else:
      tree[n].b = 0

proc pqdownheap(h: var Heap, tree: seq[Value], k: int) =
  template freqAndDepth(i: untyped): uint32 =
    (uint32(tree[int(i)].a) shl 8) or uint32(h.depth[int(i)])
  var k = k
  let v = h.heap[k]
  let vVal = freqAndDepth(v)
  var j = k shl 1
  while j <= h.heapLen:
    var jVal = freqAndDepth(h.heap[j])
    if j < h.heapLen:
      let j1Val = freqAndDepth(h.heap[j + 1])
      if j1Val <= jVal:
        inc j
        jVal = j1Val
    if vVal <= jVal: break
    h.heap[k] = h.heap[j]
    k = j
    j = j shl 1
  h.heap[k] = v

proc pqremove(h: var Heap, tree: seq[Value]): uint32 =
  result = h.heap[1]
  h.heap[1] = h.heap[h.heapLen]
  dec h.heapLen
  h.pqdownheap(tree, 1)

proc constructHuffmanTree(h: var Heap, tree: var seq[Value], node: int) =
  var node = node
  while true:
    let n = int(h.pqremove(tree))
    let m = int(h.heap[1])
    dec h.heapMax
    h.heap[h.heapMax] = uint32(n)
    dec h.heapMax
    h.heap[h.heapMax] = uint32(m)
    tree[node].a = tree[n].a + tree[m].a
    h.depth[node] = max(h.depth[n], h.depth[m]) + 1
    tree[n].b = uint16(node)
    tree[m].b = uint16(node)
    h.heap[1] = uint32(node)
    inc node
    h.pqdownheap(tree, 1)
    if h.heapLen < 2: break
  dec h.heapMax
  h.heap[h.heapMax] = h.heap[1]

template staticTree(kind: TreeKind): openArray[Value] =
  (case kind
   of tkLiteral: staticLtree.toOpenArray(0, staticLtree.high)
   of tkDistance: staticDtree.toOpenArray(0, staticDtree.high)
   of tkBitLength: staticDtree.toOpenArray(0, -1))

func elems(kind: TreeKind): int =
  case kind
  of tkLiteral: lCodes
  of tkDistance: dCodes
  of tkBitLength: blCodes

func extraBase(kind: TreeKind): int = (if kind == tkLiteral: literals + 1 else: 0)

func maxLength(kind: TreeKind): uint16 = (if kind == tkBitLength: maxBlBits else: maxBits)

func extraBits(kind: TreeKind, n: int): int =
  case kind
  of tkLiteral: int(extraLbits[n])
  of tkDistance: int(extraDbits[n])
  of tkBitLength: int(extraBlbits[n])

proc genBitlen(s: Deflate, h: var Heap, desc: var TreeDesc): array[maxBits + 1, uint16] =
  let maxCode = desc.maxCode
  let base = desc.kind.extraBase
  let maxLength = desc.kind.maxLength
  let hasStatic = desc.kind != tkBitLength
  template tree: untyped = desc.dynTree
  tree[int(h.heap[h.heapMax])].b = 0
  var overflow = 0
  for hh in h.heapMax + 1 ..< heapSize:
    let n = int(h.heap[hh])
    var bits = tree[int(tree[n].b)].b + 1
    if bits > maxLength:
      bits = maxLength
      inc overflow
    tree[n].b = bits
    if n > maxCode: continue
    result[bits] += 1
    var xbits = 0
    if n >= base: xbits = desc.kind.extraBits(n - base)
    let f = uint(tree[n].a)
    s.optLen += f * uint(int(bits) + xbits)
    if hasStatic:
      s.staticLen += f * uint(int(staticTree(desc.kind)[n].b) + xbits)
  if overflow == 0: return
  while true:
    var bits = int(maxLength) - 1
    while result[bits] == 0: dec bits
    result[bits] -= 1
    result[bits + 1] += 2
    result[maxLength] -= 1
    overflow -= 2
    if overflow <= 0: break
  var hh = heapSize
  for bits in countdown(maxLength, 1'u16):
    var n = result[bits]
    while n != 0:
      dec hh
      let m = int(h.heap[hh])
      if m > maxCode: continue
      if tree[m].b != bits:
        s.optLen += uint(bits * tree[m].a)
        s.optLen -= uint(tree[m].b * tree[m].a)
        tree[m].b = bits
      dec n

proc buildTree(s: Deflate, desc: var TreeDesc) =
  let elements = desc.kind.elems
  var h: Heap
  var maxCode = h.initialize(desc.dynTree, elements)
  while h.heapLen < 2:
    inc h.heapLen
    let node =
      if maxCode < 2:
        inc maxCode
        maxCode
      else: 0
    h.heap[h.heapLen] = uint32(node)
    desc.dynTree[node].a = 1
    h.depth[node] = 0
    s.optLen -= 1
    if desc.kind != tkBitLength:
      s.staticLen -= uint(staticTree(desc.kind)[node].b)
  desc.maxCode = maxCode
  var n = h.heapLen div 2
  while n >= 1:
    h.pqdownheap(desc.dynTree, n)
    dec n
  h.constructHuffmanTree(desc.dynTree, elements)
  let blCount = s.genBitlen(h, desc)
  genCodes(desc.dynTree, maxCode, blCount)

proc scanTree(blTree: var seq[Value], tree: var seq[Value], maxCode: int) =
  var prevlen = -1
  var nextlen = int(tree[0].b)
  var count = 0
  var maxCount = 7
  var minCount = 4
  if nextlen == 0:
    maxCount = 138
    minCount = 3
  tree[maxCode + 1].b = 0xffff
  for n in 0 .. maxCode:
    let curlen = nextlen
    nextlen = int(tree[n + 1].b)
    inc count
    if count < maxCount and curlen == nextlen:
      continue
    elif count < minCount:
      blTree[curlen].a += uint16(count)
    elif curlen != 0:
      if curlen != prevlen: blTree[curlen].a += 1
      blTree[rep3to6].a += 1
    elif count <= 10:
      blTree[repz3to10].a += 1
    else:
      blTree[repz11to138].a += 1
    count = 0
    prevlen = curlen
    if nextlen == 0:
      maxCount = 138
      minCount = 3
    elif curlen == nextlen:
      maxCount = 6
      minCount = 3
    else:
      maxCount = 7
      minCount = 4

proc buildBlTree(s: Deflate): int =
  scanTree(s.blDesc.dynTree, s.lDesc.dynTree, s.lDesc.maxCode)
  scanTree(s.blDesc.dynTree, s.dDesc.dynTree, s.dDesc.maxCode)
  s.buildTree(s.blDesc)
  var maxBlindex = blCodes - 1
  while maxBlindex >= 3:
    if s.blDesc.dynTree[blOrder[maxBlindex]].b != 0: break
    dec maxBlindex
  s.optLen += uint(3 * (maxBlindex + 1) + 5 + 5 + 4)
  maxBlindex

proc sendAllTrees(s: Deflate, lcodes, dcodes, blcodes: int) =
  s.sendBits(uint64(lcodes - 257), 5)
  s.sendBits(uint64(dcodes - 1), 5)
  s.sendBits(uint64(blcodes - 4), 4)
  for rank in 0 ..< blcodes:
    s.sendBits(uint64(s.blDesc.dynTree[blOrder[rank]].b), 3)
  s.sendTree(s.lDesc.dynTree, s.blDesc.dynTree, lcodes - 1)
  s.sendTree(s.dDesc.dynTree, s.blDesc.dynTree, dcodes - 1)

proc storedBlock(s: Deflate, first, last: int, isLast: bool) =
  ## `zng_tr_stored_block` for the bytes `window[first ..< last]`.
  s.emitTree(0, isLast)
  s.emitAlign()
  let storedLen = uint16(last - first)
  s.extendLe(uint64(storedLen), 2)
  s.extendLe(uint64(not storedLen), 2)
  if storedLen > 0: s.extend(s.window.toOpenArray(first, last - 1))

proc flushBlock(s: Deflate, windowOffset: int, storedLen: uint32, last: bool) =
  ## `zng_tr_flush_block`; a `windowOffset` below 0 is `None`.
  var optLenb, staticLenb: uint
  var maxBlindex = 0
  if s.symFilled == 0:
    optLenb = 0
    staticLenb = 0
    s.staticLen = 7
  else:
    s.buildTree(s.lDesc)
    s.buildTree(s.dDesc)
    maxBlindex = s.buildBlTree()
    optLenb = (s.optLen + 3 + 7) shr 3
    staticLenb = (s.staticLen + 3 + 7) shr 3
    if staticLenb <= optLenb:
      optLenb = staticLenb
  if uint(storedLen) + 4 <= optLenb and windowOffset >= 0:
    s.storedBlock(windowOffset, windowOffset + int(storedLen), last)
  elif staticLenb == optLenb:
    s.emitTree(1, last)
    for (dist, lc) in s.symbols:
      if dist == 0: s.sendCode(int(lc), staticLtree)
      else: s.emitDistStatic(lc, dist)
    s.emitEndBlock(staticLtree)
  else:
    s.emitTree(2, last)
    s.sendAllTrees(s.lDesc.maxCode + 1, s.dDesc.maxCode + 1, maxBlindex + 1)
    for (dist, lc) in s.symbols:
      if dist == 0: s.sendCode(int(lc), s.lDesc.dynTree)
      else: s.emitDist(s.lDesc.dynTree, s.dDesc.dynTree, lc, dist)
    s.emitEndBlock(s.lDesc.dynTree)
  s.initBlock()
  if last: s.emitAlign()

proc flushPending(s: Deflate) =
  s.flushBits()
  let len = min(s.pendingLen, s.availOut)
  if len == 0: return
  s.output[].add s.pending.toOpenArray(s.pendingOut, s.pendingOut + len - 1)
  s.totalOut += len
  s.availOut -= len
  s.advance(len)

proc flushBlockOnly(s: Deflate, isLast: bool) =
  s.flushBlock(if s.blockStart >= 0: s.blockStart else: -1,
               uint32(s.strstart - s.blockStart), isLast)
  s.blockStart = s.strstart
  s.flushPending()

# hash_calc.rs (`StandardHashCalc`, the variant of every level but 9) and
# slide_hash.rs

func hashOf(val: uint32): int = int(((val * 2654435761'u32) shr 16) and uint32(hashSize - 1))

proc readLe32(s: Deflate, at: int): uint32 =
  uint32(s.window[at]) or (uint32(s.window[at + 1]) shl 8) or
    (uint32(s.window[at + 2]) shl 16) or (uint32(s.window[at + 3]) shl 24)

proc quickInsertString(s: Deflate, str: int): uint16 =
  let hm = hashOf(s.readLe32(str))
  result = s.head[hm]
  if result != uint16(str and 0xffff):
    s.prev[str and wMask] = result
    s.head[hm] = uint16(str and 0xffff)

proc insertString(s: Deflate, str, count: int) =
  let sliceLen = min(windowSize - str, count + 3)
  for i in 0 .. sliceLen - 4:
    let idx = uint16(str and 0xffff) + uint16(i and 0xffff)
    let hm = hashOf(s.readLe32(str + i))
    let head = s.head[hm]
    if head != idx:
      s.prev[int(idx) and wMask] = head
      s.head[hm] = idx

proc slideHash(s: Deflate) =
  for m in s.head.mitems: m = if m >= wSize: m - wSize else: 0
  for m in s.prev.mitems: m = if m >= wSize: m - wSize else: 0

# fill_window and read_buf_window

proc readBuf(s: Deflate, offset, size: int): int =
  let len = min(s.availIn, size)
  if len == 0: return 0
  s.availIn -= len
  copyMem(addr s.window[offset], addr s.input[s.nextIn], len)
  s.nextIn += len
  s.totalIn += len
  len

proc fillWindow(s: Deflate) =
  while true:
    var more = windowSize - s.lookahead - s.strstart
    if s.strstart >= wSize + maxDist:
      copyMem(addr s.window[0], addr s.window[wSize], wSize)
      if s.matchStart >= uint16(wSize):
        s.matchStart -= uint16(wSize)
      else:
        s.matchStart = 0
        s.prevLength = 0
      s.strstart -= wSize
      s.blockStart -= wSize
      s.insert = min(s.insert, s.strstart)
      s.slideHash()
      more += wSize
    if s.availIn == 0: break
    doAssert more >= 2, "more < 2"
    let n = s.readBuf(s.strstart + s.lookahead, more)
    s.lookahead += n
    if s.lookahead + s.insert >= stdMinMatch:
      let str = s.strstart - s.insert
      if str >= 1:
        discard s.quickInsertString(str + 2 - stdMinMatch)
      var count = s.insert
      if s.lookahead == 1: dec count
      if count > 0:
        s.insertString(str, count)
        s.insert -= count
    if not (s.lookahead < minLookahead and s.availIn != 0): break

# longest_match.rs (`longest_match`, not the slow variant) and compare256.rs

proc readLe64(s: Deflate, at: int): uint64 =
  for i in countdown(7, 0): result = (result shl 8) or uint64(s.window[at + i])

proc compare256(s: Deflate, a, b: int): int =
  while result < 256 and s.window[a + result] == s.window[b + result]: inc result

proc equal8(s: Deflate, a, b: int): bool =
  for i in 0 ..< 8:
    if s.window[a + i] != s.window[b + i]: return false
  true

proc longestMatch(s: Deflate, curMatch: uint16): (int, uint16) =
  var curMatch = curMatch
  var matchStart = s.matchStart
  let strstart = s.strstart
  var bestLen = if s.prevLength > 0: int(s.prevLength) else: stdMinMatch - 1
  proc offsetFor(bestLen: int): int =
    result = bestLen - 1
    if bestLen >= 4:
      result -= 2
      if bestLen >= 8: result -= 4
  var offset = offsetFor(bestLen)
  var mbaseEnd = offset
  var chainLength = s.maxChainLength
  if bestLen >= int(s.goodMatch): chainLength = chainLength shr 2
  let niceMatch = int(s.niceMatch)
  let limit = uint16(max(strstart - maxDist, 0))
  let earlyExit = s.level < 5
  var scanEnd = strstart + offset
  let lookahead = s.lookahead

  # `goto_next_in_chain!`: on to the next match of the chain, or give up.
  template nextInChain(): untyped =
    chainLength -= 1
    if chainLength > 0:
      curMatch = s.prev[int(curMatch) and wMask]
      if curMatch > limit: continue
    return (bestLen, matchStart)

  while true:
    if int(curMatch) >= strstart: break
    var len = 0
    if bestLen < 8:
      let scanVal = s.readLe64(strstart)
      while true:
        let cmp = scanVal xor s.readLe64(int(curMatch))
        if cmp == 0: break
        let cmpLen = countTrailingZeroBits(cmp) div 8
        if cmpLen > bestLen:
          len = cmpLen
          break
        nextInChain()
    else:
      while true:
        if s.equal8(mbaseEnd + int(curMatch), scanEnd) and s.equal8(int(curMatch), strstart):
          break
        nextInChain()
    if len == 0:
      len = s.compare256(strstart + 2, int(curMatch) + 2) + 2
    if len > bestLen:
      matchStart = curMatch
      if len >= lookahead: return (lookahead, matchStart)
      bestLen = len
      if bestLen >= niceMatch: return (bestLen, matchStart)
      offset = offsetFor(bestLen)
      scanEnd = strstart + offset
      mbaseEnd = offset
    elif earlyExit:
      break
    nextInChain()
  (bestLen, matchStart)

# algorithm/medium.rs

proc emitMatch(s: Deflate, m: Match): bool =
  if int(m.matchLength) < wantMinMatch:
    for i in 0 ..< int(m.matchLength):
      result = s.tallyLit(s.window[s.strstart + i]) or result
  else:
    result = s.tallyDist(int(m.strstart - m.matchStart), int(m.matchLength) - stdMinMatch)
  s.lookahead -= int(m.matchLength)

proc insertMatch(s: Deflate, m: Match) =
  var m = m
  if s.lookahead <= int(m.matchLength) + wantMinMatch: return
  if int(m.matchLength) < wantMinMatch:
    m.strstart += 1
    m.matchLength -= 1
    if m.matchLength > 0 and m.strstart >= m.orgstart:
      if m.strstart + m.matchLength > m.orgstart:
        s.insertString(int(m.strstart), int(m.matchLength))
      else:
        s.insertString(int(m.strstart), int(m.orgstart - m.strstart + 1))
    return
  if int(m.matchLength) <= 16 * int(s.maxLazyMatch) and s.lookahead >= wantMinMatch:
    m.matchLength -= 1
    m.strstart += 1
    if m.strstart >= m.orgstart:
      if m.strstart + m.matchLength > m.orgstart:
        s.insertString(int(m.strstart), int(m.matchLength))
      else:
        s.insertString(int(m.strstart), int(m.orgstart - m.strstart + 1))
    elif m.orgstart < m.strstart + m.matchLength:
      s.insertString(int(m.orgstart), int(m.strstart + m.matchLength - m.orgstart))
  else:
    m.strstart += m.matchLength
    m.matchLength = 0
    if int(m.strstart) >= stdMinMatch - 2:
      discard s.quickInsertString(int(m.strstart) + 2 - stdMinMatch)

proc fizzleMatches(s: Deflate, current, next: var Match) =
  if current.matchLength <= 1: return
  if current.matchLength > 1 + next.matchStart: return
  if current.matchLength > 1 + next.strstart: return
  let m0 = -int(current.matchLength) + 1 + int(next.matchStart)
  let o0 = -int(current.matchLength) + 1 + int(next.strstart)
  if s.window[m0] != s.window[o0]: return
  let limit = if next.strstart > uint16(maxDist): next.strstart - uint16(maxDist) else: 0'u16
  var c = current
  var n = next
  # The reversed iterators over window[..match_start] and window[..strstart]:
  # `None` (-1) once past the start.
  let mFrom = int(n.matchStart)
  let oFrom = int(n.strstart)
  var k = 1
  var changed = 0
  while (if mFrom - k >= 0: int(s.window[mFrom - k]) else: -1) ==
        (if oFrom - k >= 0: int(s.window[oFrom - k]) else: -1):
    inc k
    if c.matchLength < 1: break
    if n.strstart <= limit: break
    if n.matchLength >= 256: break
    if n.matchStart <= 1: break
    n.strstart -= 1
    n.matchStart -= 1
    n.matchLength += 1
    c.matchLength -= 1
    inc changed
  if changed == 0: return
  if c.matchLength <= 1 and n.matchLength != 2:
    n.orgstart += 1
    current = c
    next = n

proc deflateMedium(s: Deflate, flush: Flush): BlockState =
  let earlyExit = s.level < 5
  var currentMatch, nextMatch: Match
  while true:
    var hashHead: uint16
    if s.lookahead < minLookahead:
      s.fillWindow()
      if s.lookahead < minLookahead and flush == NoFlush: return NeedMore
      if s.lookahead == 0: break
      nextMatch.matchLength = 0
    if not earlyExit and nextMatch.matchLength > 0:
      currentMatch = nextMatch
      nextMatch.matchLength = 0
    else:
      hashHead = 0
      if s.lookahead >= wantMinMatch:
        hashHead = s.quickInsertString(s.strstart)
      currentMatch.strstart = uint16(s.strstart and 0xffff)
      currentMatch.orgstart = currentMatch.strstart
      let dist = s.strstart - int(hashHead)
      if dist <= maxDist and dist > 0 and hashHead != 0:
        let (matchLength, matchStart) = s.longestMatch(hashHead)
        s.matchStart = matchStart
        currentMatch.matchLength = uint16(matchLength)
        currentMatch.matchStart = matchStart
        if int(currentMatch.matchLength) < wantMinMatch:
          currentMatch.matchLength = 1
        if currentMatch.matchStart >= currentMatch.strstart:
          currentMatch.matchLength = 1
      else:
        currentMatch.matchStart = 0
        currentMatch.matchLength = 1
    s.insertMatch(currentMatch)
    if not earlyExit and s.lookahead > minLookahead and
        int(currentMatch.strstart + currentMatch.matchLength) < windowSize - minLookahead:
      s.strstart = int(currentMatch.strstart + currentMatch.matchLength)
      hashHead = s.quickInsertString(s.strstart)
      nextMatch.strstart = uint16(s.strstart and 0xffff)
      nextMatch.orgstart = nextMatch.strstart
      let dist = s.strstart - int(hashHead)
      if dist <= maxDist and dist > 0 and hashHead != 0:
        let (matchLength, matchStart) = s.longestMatch(hashHead)
        s.matchStart = matchStart
        nextMatch.matchLength = uint16(matchLength)
        nextMatch.matchStart = matchStart
        if nextMatch.matchStart >= nextMatch.strstart:
          nextMatch.matchLength = 1
        if int(nextMatch.matchLength) < wantMinMatch:
          nextMatch.matchLength = 1
        else:
          s.fizzleMatches(currentMatch, nextMatch)
      else:
        nextMatch.matchStart = 0
        nextMatch.matchLength = 1
      s.strstart = int(currentMatch.strstart)
    else:
      nextMatch.matchLength = 0
    let bflush = s.emitMatch(currentMatch)
    s.strstart += int(currentMatch.matchLength)
    if bflush:
      s.flushBlockOnly(false)
      if s.availOut == 0: return NeedMore
  s.insert = min(s.strstart, stdMinMatch - 1)
  if flush == Finish:
    s.flushBlockOnly(true)
    if s.availOut == 0: return FinishStarted
    return FinishDone
  if s.symFilled != 0:
    s.flushBlockOnly(false)
    if s.availOut == 0: return NeedMore
  BlockDone

# init, reset and deflate

proc newDeflate*(level = 6): Deflate =
  ## `Deflate::new(level, false, 15)`: a raw stream, as flate2 makes it.
  doAssert level in 3 .. 6, "only the levels of deflate_medium are translated"
  result = Deflate(level: level, lastFlush: -2, status: stInit)
  result.window = newSeq[byte](windowSize)
  result.prev = newSeq[uint16](wSize)
  result.head = newSeq[uint16](hashSize)
  result.symBuf = newSeq[byte](litBufsize * 3)
  result.lDesc = TreeDesc(dynTree: newSeq[Value](heapSize), kind: tkLiteral)
  result.dDesc = TreeDesc(dynTree: newSeq[Value](2 * dCodes + 1), kind: tkDistance)
  result.blDesc = TreeDesc(dynTree: newSeq[Value](2 * blCodes + 1), kind: tkBitLength)
  result.initBlock()
  let config = configurationTable[level]
  result.maxLazyMatch = config.maxLazy
  result.goodMatch = config.goodLength
  result.niceMatch = config.niceLength
  result.maxChainLength = config.maxChain

func rankFlush(f: int): int = f * 2 - (if f > 4: 9 else: 0)

proc deflate(s: Deflate, flush: Flush): ReturnCode =
  doAssert not (s.status == stFinish and flush != Finish), "stream error"
  if s.availOut == 0: return BufError
  let oldFlush = s.lastFlush
  s.lastFlush = ord(flush)
  if s.pendingLen != 0:
    s.flushPending()
    if s.availOut == 0:
      s.lastFlush = -1
      return Ok
  elif s.availIn == 0 and rankFlush(ord(flush)) <= rankFlush(oldFlush) and flush != Finish:
    return BufError
  if s.status == stFinish and s.availIn != 0: return BufError
  if s.status == stInit: s.status = stBusy
  if s.availIn != 0 or s.lookahead != 0 or (flush != NoFlush and s.status != stFinish):
    let bstate = s.deflateMedium(flush)
    if bstate in {FinishStarted, FinishDone}: s.status = stFinish
    case bstate
    of NeedMore, FinishStarted:
      if s.availOut == 0: s.lastFlush = -1
      return Ok
    of BlockDone:
      doAssert false, "only NoFlush and Finish are translated"
    of FinishDone:
      discard
  if flush != Finish: return Ok
  s.flushPending()
  if s.pendingLen == 0:
    doAssert s.bitsValid == 0, "bi_buf not flushed"
    return StreamEnd
  Ok

proc compress*(s: Deflate, input: openArray[byte], output: var seq[byte], room: int,
               flush: Flush): ReturnCode =
  ## `Deflate::compress` of zlib-rs's stable API: compresses from `input`,
  ## appending at most `room` bytes to `output`. How much input was taken
  ## and output given shows in `totalIn` and `totalOut`.
  s.availIn = input.len
  s.input = if input.len > 0: cast[ptr UncheckedArray[byte]](unsafeAddr input[0]) else: nil
  s.nextIn = 0
  s.availOut = room
  s.output = addr output
  result = s.deflate(flush)
  s.input = nil
  s.output = nil
  s.availIn = 0
  s.availOut = 0
