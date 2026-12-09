# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: Cai Bear, Finn Bear and the bitcode contributors
#
# Not a port of a Gleam file. Ported to Nim from the Rust crate bitcode 0.6.9
# (MIT OR Apache-2.0; this file takes Apache-2.0, the licence of the
# repository), the version in the lock file of the reference compiler: the
# parts that its `serde` serializer and deserializer use for the types Gleam
# writes with it (`CacheMetadata` in the `.cache_meta` files, `ModuleInterface`
# in the `.cache` files): src/pack.rs, src/pack_ints.rs, src/length.rs,
# src/str.rs, src/bool.rs, src/consume.rs, src/serde/ser.rs, src/serde/de.rs
# and src/serde/variant.rs.
# https://github.com/SoftbearStudios/bitcode

## bitcode, the binary format of Gleam's cache metadata.
##
## bitcode does not write a value field by field. It gives each place in the
## type (each field, the elements of each list) its own buffer, fills the
## buffers while it walks the value, and then writes them one after the other,
## in the order it first met them. Each buffer is packed: integers take the
## fewest bytes their range needs, small bytes share a byte, eight booleans
## make a byte.
##
## This module gives the packings, the buffers (`Writer`, `Reader`) and the
## lazy tree of serde (`Serializer`, `Deserializer`): the walker of a value
## asks for the node of each place as serde would. `CacheMetadata` is walked
## by hand (`build/package_compiler/inputs.nim`), `ModuleInterface` by the
## generic walker of `metadata.nim`. A buffer whose place was never reached
## (the elements of an empty list) is not written.

import std/sequtils
import ./reinterpret
from std/unicode import validateUtf8

type
  BitcodeError* = object of CatchableError
    ## Upstream `bitcode::Error`: the bytes are not a value of the type.

  Writer* = object
    bytes*: seq[uint8]

  Reader* = object
    input: seq[uint8]
    pos: int

  BytePacking = enum
    ## `pack::Packing`: possible states per byte, in descending order. Each
    ## packed byte uses `log2(states)` bits.
    bp256, bp16, bp6, bp4, bp3, bp2

  IntPacking = enum
    ## `pack_ints::Packing`: possible integer sizes, in descending order.
    ip128, ip64, ip32, ip16, ip8

proc fail(msg: string) {.noreturn.} =
  raise newException(BitcodeError, msg)

# --- consume.rs

proc consumeBytes(r: var Reader, n: int): seq[uint8] =
  if n > r.input.len - r.pos: fail("EOF")
  result = r.input[r.pos ..< r.pos + n]
  r.pos += n

proc consumeByte(r: var Reader): uint8 =
  if r.pos >= r.input.len: fail("EOF")
  result = r.input[r.pos]
  inc r.pos

proc initReader*(bytes: openArray[uint8]): Reader =
  Reader(input: @bytes, pos: 0)

proc expectEof*(r: Reader) =
  ## `consume::expect_eof`: every byte must have been read.
  if r.pos != r.input.len: fail("Expected EOF")

# --- pack.rs

func newBytePacking(max: uint8): BytePacking =
  case max
  of 0, 1: bp2
  of 2: bp3
  of 3: bp4
  of 4, 5: bp6
  of 6 .. 15: bp16
  else: bp256

proc write(p: BytePacking, w: var Writer, offsetByMin: bool) =
  # Encoded so that 0 is `_256` and higher numbers are smaller packings; `_256`
  # with an offset cannot be written.
  w.bytes.add uint8(ord(p) * 2 - ord(offsetByMin))

proc readBytePacking(r: var Reader): (BytePacking, bool) =
  let v = r.consumeByte()
  let p = (int(v) + 1) div 2
  if p > ord(BytePacking.high): fail("invalid packing")
  (BytePacking(p), (v and 1) != 0)

func factor(p: BytePacking): int =
  case p
  of bp256: 256
  of bp16: 16
  of bp6: 6
  of bp4: 4
  of bp3: 3
  of bp2: 2

func divisor(factor: int): int =
  ## `factor_to_divisor`: how many bytes below `factor` share one byte.
  case factor
  of 2: 8
  of 3: 5
  of 4: 4
  of 6: 3
  of 16: 2
  else: raiseAssert "no divisor for " & $factor

proc packArithmetic(bytes: openArray[uint8], factor: int, w: var Writer) =
  ## Packs several bytes, each below `factor`, into one: the first byte is the
  ## lowest digit in base `factor`. (Upstream packs factor 2 with a
  ## multiplication; the digits are the same.)
  let d = divisor(factor)
  let floor = bytes.len div d
  for i in 0 ..< floor:
    var acc = 0
    var weight = 1
    for j in 0 ..< d:
      acc += int(bytes[i * d + j]) * weight
      weight *= factor
    w.bytes.add uint8(acc)
  if floor * d < bytes.len:
    var acc = 0
    for k in countdown(bytes.high, floor * d):
      acc = acc * factor + int(bytes[k])
    w.bytes.add uint8(acc)

proc unpackArithmetic(r: var Reader, n, factor: int): seq[uint8] =
  let d = divisor(factor)
  let packed = r.consumeBytes((n + d - 1) div d)
  result = newSeq[uint8](n)
  for i, b in packed:
    var v = int(b)
    for j in 0 ..< d:
      let k = i * d + j
      if k >= n: break
      result[k] = uint8(v mod factor)
      v = v div factor

func skipBytePacking(n: int): bool = n <= 2
  ## Packing takes at least 2 bytes, so it can only expand 2 bytes or fewer.

proc packBools*(w: var Writer, bools: openArray[bool]) =
  ## `pack_bools`: eight booleans in a byte, no header.
  var bytes = newSeq[uint8](bools.len)
  for i, b in bools: bytes[i] = uint8(ord(b))
  packArithmetic(bytes, 2, w)

proc unpackBools*(r: var Reader, n: int): seq[bool] =
  for b in r.unpackArithmetic(n, 2): result.add b != 0

proc packBytes*(w: var Writer, bytes: openArray[uint8], signed = false) =
  ## `pack_bytes` for bytes (`signed` for `i8`): when they all are below 16
  ## (or within 16 of the smallest), several share a byte.
  if skipBytePacking(bytes.len):
    w.bytes.add bytes
    return
  var lo, hi: uint8
  if signed:
    var slo = 127'i8
    var shi = -128'i8
    for b in bytes:
      slo = min(slo, cast[int8](b))
      shi = max(shi, cast[int8](b))
    (lo, hi) = (cast[uint8](slo), cast[uint8](shi))
  else:
    lo = 255'u8
    hi = 0'u8
    for b in bytes:
      lo = min(lo, b)
      hi = max(hi, b)
  # i8 packs as u8 if positive; a negative cannot without the offset.
  let basic = if signed and lo >= 128'u8: bp256 else: newBytePacking(hi)
  # If subtracting the smallest makes a better packing, do it.
  let offset = newBytePacking(hi - lo)
  var bytes = @bytes
  var p = basic
  if offset > basic and bytes.len > 5:
    for b in bytes.mitems: b = b - lo
    offset.write(w, true)
    w.bytes.add lo
    p = offset
  else:
    basic.write(w, false)
  if p == bp256: w.bytes.add bytes
  else: packArithmetic(bytes, factor(p), w)

proc unpackBytes*(r: var Reader, n: int): seq[uint8] =
  if skipBytePacking(n):
    return r.consumeBytes(n)
  let (p, offsetByMin) = r.readBytePacking()
  if p == bp256:
    if offsetByMin: fail("invalid packing")
    return r.consumeBytes(n)
  let lo = if offsetByMin: r.consumeByte() else: 0'u8
  result = r.unpackArithmetic(n, factor(p))
  if offsetByMin:
    for b in result.mitems: b = b + lo

# --- pack_ints.rs

func newIntPacking(max: uint64): IntPacking =
  if max <= 0xFF'u64: ip8
  elif max <= 0xFFFF'u64: ip16
  elif max <= 0xFFFF_FFFF'u64: ip32
  else: ip64

func maxOf(bits: int): uint64 =
  if bits == 64: high(uint64) else: (1'u64 shl bits) - 1

func noPacking(bits: int): IntPacking = newIntPacking(maxOf(bits))

proc write(p: IntPacking, w: var Writer, bits: int, offsetByMin: bool) =
  # 0 is no packing and higher numbers are smaller packings.
  w.bytes.add uint8((ord(p) - ord(noPacking(bits))) * 2 - ord(offsetByMin))

proc readIntPacking(r: var Reader, bits: int): (IntPacking, bool) =
  let v = r.consumeByte()
  let p = (int(v) + 1) div 2 + ord(noPacking(bits))
  if p > ord(IntPacking.high): fail("invalid packing")
  (IntPacking(p), (v and 1) != 0)

func size(p: IntPacking): int =
  case p
  of ip128: 16
  of ip64: 8
  of ip32: 4
  of ip16: 2
  of ip8: 1

proc writeLe(w: var Writer, v: uint64, size: int) =
  for i in 0 ..< size: w.bytes.add uint8((v shr (8 * i)) and 0xFF)

proc readLe(r: var Reader, size: int): uint64 =
  # Reads in place: a `consumeBytes` here allocated a seq for every integer.
  if size > r.input.len - r.pos: fail("EOF")
  for i in countdown(size - 1, 0): result = result shl 8 or uint64(r.input[r.pos + i])
  r.pos += size

func skipIntPacking(bits, n: int): bool =
  bits == 8 or n == 0 or (bits == 16 and n == 1)

func signExtend(v: uint64, bits: int): int64 =
  if bits == 64: cast[int64](v)
  else:
    let shift = 64 - bits
    ashr(cast[int64](v shl shift), shift)

proc packInts*(w: var Writer, ints: openArray[uint64], bits: int, signed = false) =
  ## `pack_ints` for integers of `bits` bits (`usize` is 64; `signed` for
  ## `i16` to `i64`, given as their bits): a header byte says the size every
  ## integer is written in, and whether the smallest was subtracted first
  ## (then the smallest follows the header).
  if signed and bits == 8:
    w.packBytes(toOpenArray(ints.mapIt(uint8(it)), 0, ints.len - 1), signed = true)
    return
  let none = noPacking(bits)
  let mask = maxOf(bits)
  var basic = none
  var minMax = false
  var lo, hi: uint64
  if not skipIntPacking(bits, ints.len):
    # A sample of 16 avoids scanning the whole slice when it cannot pack.
    var slo = high(int64)
    var shi = low(int64)
    template scan(vs: untyped) =
      for v in vs:
        if signed:
          slo = min(slo, signExtend(v, bits))
          shi = max(shi, signExtend(v, bits))
        else:
          lo = min(lo, v)
          hi = max(hi, v)
    lo = high(uint64)
    hi = 0
    scan(ints[0 ..< min(ints.len, 16)])
    if signed: (lo, hi) = (cast[uint64](slo) and mask, cast[uint64](shi) and mask)
    if newIntPacking((hi - lo) and mask) == none:
      none.write(w, bits, false)
    else:
      scan(ints[min(ints.len, 16) .. ^1])
      if signed:
        (lo, hi) = (cast[uint64](slo) and mask, cast[uint64](shi) and mask)
        # Signed ints pack as unsigned ints if positive.
        basic = if slo >= 0: newIntPacking(hi) else: none
      else:
        basic = newIntPacking(hi)
      minMax = true
  var ints = @ints
  var p = basic
  if minMax:
    let offset = newIntPacking((hi - lo) and mask)
    if offset > basic and ints.len > 5:
      for v in ints.mitems: v = (v - lo) and mask
      offset.write(w, bits, true)
      w.writeLe(lo, bits div 8)
      p = offset
    else:
      basic.write(w, bits, false)
  if p == ip8:
    var bytes = newSeq[uint8](ints.len)
    for i, v in ints: bytes[i] = uint8(v)
    w.packBytes(bytes)
  else:
    for v in ints: w.writeLe(v, size(p))

proc unpackInts*(r: var Reader, n, bits: int): seq[uint64] =
  var p = noPacking(bits)
  var offsetByMin = false
  var lo = 0'u64
  if not skipIntPacking(bits, n):
    (p, offsetByMin) = r.readIntPacking(bits)
    if offsetByMin: lo = r.readLe(bits div 8)
  if p == ip8:
    for b in r.unpackBytes(n): result.add uint64(b)
  else:
    if n > (r.input.len - r.pos) div size(p): fail("EOF")
    for i in 0 ..< n: result.add r.readLe(size(p))
  if offsetByMin:
    for v in result.mitems: v = (v + lo) and maxOf(bits)

# --- length.rs: lengths below 255 are a byte; the rest are 255 and a `usize`.

proc packLengths*(w: var Writer, lengths: openArray[int]) =
  var small = newSeq[uint8](lengths.len)
  var large: seq[uint64]
  for i, n in lengths:
    if n < 255: small[i] = uint8(n)
    else:
      small[i] = 255
      large.add uint64(n)
  w.packBytes(small)
  w.packInts(large, 64)

const hugeLen = 0x7FFFFFFF_FFFFFFFF'u64 div 4096

proc unpackLengths*(r: var Reader, n: int): seq[int] =
  let small = r.unpackBytes(n)
  var sum = 0'u64
  var largeCount = 0
  for b in small:
    sum += uint64(b)
    if b == 255: inc largeCount
  if sum < 255:
    for b in small: result.add int(b)
    return
  let large = r.unpackInts(largeCount, 64)
  sum -= uint64(largeCount) * 255
  var next = 0
  for b in small:
    if b == 255:
      if large[next] > hugeLen or sum + large[next] >= hugeLen: fail("huge length")
      sum += large[next]
      result.add int(large[next])
      inc next
    else:
      result.add int(b)

# --- str.rs: the lengths, then the bytes of every string.

proc packStrs*(w: var Writer, strs: openArray[string]) =
  var lengths = newSeqOfCap[int](strs.len)
  var total = 0
  for s in strs:
    lengths.add s.len
    total += s.len
  w.packLengths(lengths)
  var at = w.bytes.len
  w.bytes.setLen at + total
  for s in strs:
    when defined(js):
      for c in s: w.bytes[at] = uint8(c); inc at
    else:
      if s.len > 0: copyMem(addr w.bytes[at], unsafeAddr s[0], s.len)
      at += s.len

proc unpackStrs*(r: var Reader, n: int): seq[string] =
  let lengths = r.unpackLengths(n)
  var total = 0
  for l in lengths: total += l
  if total > r.input.len - r.pos: fail("EOF")
  let all = asString(r.input.toOpenArray(r.pos, r.pos + total - 1))
  r.pos += total
  # Upstream checks the bytes are UTF-8 and every string starts at a character.
  if validateUtf8(all) != -1: fail("invalid utf8")
  result = newSeqOfCap[string](lengths.len)
  var start = 0
  for l in lengths:
    if l > 0 and (uint8(all[start]) and 0xC0) == 0x80: fail("invalid utf8")
    result.add all.substr(start, start + l - 1)
    start += l

# --- serde/ser.rs, serde/de.rs, serde/variant.rs: the lazy tree of buffers.
#
# A walker of a value (see `metadata.nim`) calls these procs with the node of
# the place it is at. A node becomes a buffer of one kind the first time a
# value reaches it, and takes the next index: the bytes are the buffers in
# index order. A struct or tuple has no buffer, only one node per field; an
# enum has the buffer of its variant indexes and one node per variant.

type
  IntKind* = enum
    ## The integer types of serde, with their width and sign. `f64` is `u64`,
    ## `char` is `u32`, `usize` is `u64`.
    ikU8, ikU16, ikU32, ikU64, ikI8, ikI16, ikI32, ikI64

  NodeKind = enum
    nkUnspecified, nkBool, nkInt, nkStr, nkSeq, nkMap, nkTuple, nkEnum

  EncoderNode* {.acyclic.} = ref object
    ## `LazyEncoder`.
    kind: NodeKind
    index: int
    intKind: IntKind
    bools: seq[bool]
    ints: seq[uint64]
    strs: seq[string]
    lengths: seq[int]
    children: seq[EncoderNode]
      ## seq: the elements; map: keys and values; tuple: the fields; enum:
      ## one per variant index met.
    variants: seq[uint8]

  Serializer* = object
    root*: EncoderNode
    indexAlloc: int

func bits*(k: IntKind): int =
  case k
  of ikU8, ikI8: 8
  of ikU16, ikI16: 16
  of ikU32, ikI32: 32
  of ikU64, ikI64: 64

func signed*(k: IntKind): bool = k >= ikI8

proc typeChanged() {.noreturn.} =
  raise newException(BitcodeError, "type changed")

func initSerializer*(): Serializer =
  Serializer(root: EncoderNode())

proc specify(s: var Serializer, n: EncoderNode, kind: NodeKind) =
  if n.kind == kind: return
  if n.kind != nkUnspecified: typeChanged()
  n.kind = kind
  if kind != nkTuple:
    n.index = s.indexAlloc
    inc s.indexAlloc

proc encBool*(s: var Serializer, n: EncoderNode, v: bool) =
  s.specify(n, nkBool)
  n.bools.add v

proc encInt*(s: var Serializer, n: EncoderNode, k: IntKind, v: uint64) =
  ## `v` holds the bits of the integer (a negative one is two's complement).
  if n.kind == nkInt and n.intKind != k: typeChanged()
  s.specify(n, nkInt)
  n.intKind = k
  n.ints.add(if k.bits == 64: v else: v and ((1'u64 shl k.bits) - 1))

proc encStr*(s: var Serializer, n: EncoderNode, v: string) =
  s.specify(n, nkStr)
  n.strs.add v

proc encSeq*(s: var Serializer, n: EncoderNode, len: int): EncoderNode =
  ## The node of the elements.
  s.specify(n, nkSeq)
  n.lengths.add len
  if n.children.len == 0: n.children = @[EncoderNode()]
  n.children[0]

proc encMap*(s: var Serializer, n: EncoderNode, len: int): (EncoderNode, EncoderNode) =
  ## The nodes of the keys and of the values.
  s.specify(n, nkMap)
  n.lengths.add len
  if n.children.len == 0: n.children = @[EncoderNode(), EncoderNode()]
  (n.children[0], n.children[1])

type
  Fields*[N] = object
    ## The nodes of the fields of a tuple or struct, read with `[]`: one
    ## field is the node itself. Not a `seq`, so that a struct costs no copy.
    node: N
    one: bool

func `[]`*[N](f: Fields[N], i: int): N {.inline.} =
  if f.one: f.node else: f.node.children[i]

proc encTuple*(s: var Serializer, n: EncoderNode, len: int): Fields[EncoderNode] =
  if len == 1: return Fields[EncoderNode](node: n, one: true)
  if n.kind != nkTuple:
    s.specify(n, nkTuple)
    for i in 0 ..< len: n.children.add EncoderNode()
  elif n.children.len != len: typeChanged()
  Fields[EncoderNode](node: n)

proc encUnitVariant*(s: var Serializer, n: EncoderNode, index: int) =
  if index > 255: raise newException(BitcodeError,
    "enums with more than 256 variants are unsupported")
  s.specify(n, nkEnum)
  n.variants.add uint8(index)

proc encVariant*(s: var Serializer, n: EncoderNode, index: int): EncoderNode =
  ## A variant with content: the node of its content.
  s.encUnitVariant(n, index)
  while n.children.len <= index: n.children.add EncoderNode()
  n.children[index]

proc encNone*(s: var Serializer, n: EncoderNode) = s.encUnitVariant(n, 0)
proc encSome*(s: var Serializer, n: EncoderNode): EncoderNode = s.encVariant(n, 1)

proc collect(n: EncoderNode, buffers: var seq[EncoderNode]) =
  case n.kind
  of nkUnspecified: discard
  of nkTuple:
    for c in n.children: c.collect(buffers)
  else:
    buffers[n.index] = n
    for c in n.children: c.collect(buffers)

proc finish*(s: Serializer): seq[uint8] =
  ## `LazyEncoder::collect`: the buffers in the order the walk met them.
  var buffers = newSeq[EncoderNode](s.indexAlloc)
  s.root.collect(buffers)
  var w: Writer
  for n in buffers:
    if n == nil: continue
    case n.kind
    of nkBool: w.packBools(n.bools)
    of nkInt: w.packInts(n.ints, n.intKind.bits, n.intKind.signed)
    of nkStr: w.packStrs(n.strs)
    of nkSeq, nkMap: w.packLengths(n.lengths)
    of nkEnum: w.packBytes(n.variants)
    of nkUnspecified, nkTuple: discard
  w.bytes

type
  DecoderNode* {.acyclic.} = ref object
    ## `SerdeDecoder`: populated (its buffer read) when first specified.
    kind: NodeKind
    populated: bool
    length: int ## While unspecified: how many values it will hold.
    intKind: IntKind
    pos: int
    bools: seq[bool]
    ints: seq[uint64]
    strs: seq[string]
    lengths: seq[int]
    children: seq[DecoderNode]
    variants: seq[uint8]

  Deserializer* = object
    root*: DecoderNode
    r: Reader

func initDeserializer*(bytes: openArray[uint8]): Deserializer =
  Deserializer(root: DecoderNode(populated: true, length: 1), r: initReader(bytes))

proc populate(d: var Deserializer, n: DecoderNode, length: int) =
  ## `View::populate`: reads the buffer of a node now that its kind is known;
  ## the nodes under it get their lengths, but read nothing yet.
  n.populated = true
  case n.kind
  of nkUnspecified: n.length = length
  of nkBool: n.bools = d.r.unpackBools(length)
  of nkInt:
    if n.intKind.bits == 8:
      for b in d.r.unpackBytes(length): n.ints.add uint64(b)
    else:
      n.ints = d.r.unpackInts(length, n.intKind.bits)
  of nkStr: n.strs = d.r.unpackStrs(length)
  of nkSeq, nkMap:
    n.lengths = d.r.unpackLengths(length)
    var sum = 0
    for l in n.lengths: sum += l
    for c in n.children: d.populate(c, sum)
  of nkTuple:
    for c in n.children: d.populate(c, length)
  of nkEnum:
    n.variants = d.r.unpackBytes(length)
    var histogram: seq[int]
    for v in n.variants:
      while histogram.len <= int(v): histogram.add 0
      inc histogram[int(v)]
    n.children.setLen 0
    for count in histogram:
      let c = DecoderNode()
      d.populate(c, count)
      n.children.add c

proc specify(d: var Deserializer, n: DecoderNode, kind: NodeKind,
             children = 0, intKind = ikU8) =
  if n.kind == kind:
    if kind == nkInt and n.intKind.bits != intKind.bits: typeChanged()
    if kind == nkTuple and n.children.len != children: typeChanged()
    return
  if n.kind != nkUnspecified: typeChanged()
  n.kind = kind
  n.intKind = intKind
  for i in 0 ..< children: n.children.add DecoderNode()
  d.populate(n, n.length)

proc next[T](n: DecoderNode, s: seq[T]): T =
  if n.pos >= s.len: raise newException(BitcodeError, "length mismatch")
  result = s[n.pos]
  inc n.pos

proc decBool*(d: var Deserializer, n: DecoderNode): bool =
  d.specify(n, nkBool)
  n.next(n.bools)

proc decInt*(d: var Deserializer, n: DecoderNode, k: IntKind): uint64 =
  ## The bits of the integer; `signedValue` reads a signed one.
  d.specify(n, nkInt, intKind = k)
  n.next(n.ints)

func signedValue*(v: uint64, k: IntKind): int64 = signExtend(v, k.bits)

proc decStr*(d: var Deserializer, n: DecoderNode): string =
  d.specify(n, nkStr)
  if n.pos >= n.strs.len: raise newException(BitcodeError, "length mismatch")
  result = moveOut(n.strs[n.pos]) # each string is read once
  inc n.pos

proc decSeq*(d: var Deserializer, n: DecoderNode): (int, DecoderNode) =
  ## The length and the node of the elements.
  d.specify(n, nkSeq, children = 1)
  (n.next(n.lengths), n.children[0])

proc decMap*(d: var Deserializer, n: DecoderNode): (int, DecoderNode, DecoderNode) =
  d.specify(n, nkMap, children = 2)
  (n.next(n.lengths), n.children[0], n.children[1])

proc decTuple*(d: var Deserializer, n: DecoderNode, len: int): Fields[DecoderNode] =
  if len == 1: return Fields[DecoderNode](node: n, one: true)
  d.specify(n, nkTuple, children = len)
  Fields[DecoderNode](node: n)

proc decVariant*(d: var Deserializer, n: DecoderNode): (int, DecoderNode) =
  ## The variant index and the node of its content.
  d.specify(n, nkEnum)
  let v = int(n.next(n.variants))
  (v, n.children[v])

proc decOption*(d: var Deserializer, n: DecoderNode): (bool, DecoderNode) =
  ## Whether it is `Some`, and the node of its content.
  let (v, c) = d.decVariant(n)
  if v > 1: raise newException(BitcodeError, "invalid option")
  (v == 1, c)

proc finish*(d: Deserializer) = d.r.expectEof()
