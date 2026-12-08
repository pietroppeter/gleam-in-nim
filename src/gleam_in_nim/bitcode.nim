# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: Cai Bear, Finn Bear and the bitcode contributors
#
# Not a port of a Gleam file. Ported to Nim from the Rust crate bitcode 0.6.9
# (MIT OR Apache-2.0; this file takes Apache-2.0, the licence of the
# repository), the version in the lock file of the reference compiler: the
# parts that its `serde` serializer and deserializer use for the types Gleam
# writes with it (`CacheMetadata`, the `.cache_meta` files): src/pack.rs,
# src/pack_ints.rs, src/length.rs, src/str.rs, src/bool.rs, src/consume.rs and
# the order of buffers of src/serde/ser.rs and src/serde/de.rs.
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
## Gleam serializes one struct with it, so this module gives the buffers
## (`Writer` and `Reader`) and the caller walks its own type in the same order
## bitcode's serde walks it (see `build/package_compiler.nim`). A buffer whose
## place was never reached (the elements of an empty list) is not written.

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

proc packBytes*(w: var Writer, bytes: openArray[uint8]) =
  ## `pack_bytes` for unsigned bytes: when they all are below 16 (or within 16
  ## of the smallest), several share a byte.
  if skipBytePacking(bytes.len):
    w.bytes.add bytes
    return
  var lo = 255'u8
  var hi = 0'u8
  for b in bytes:
    lo = min(lo, b)
    hi = max(hi, b)
  let basic = newBytePacking(hi)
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
  let bytes = r.consumeBytes(size)
  for i in countdown(size - 1, 0): result = result shl 8 or uint64(bytes[i])

func skipIntPacking(bits, n: int): bool =
  bits == 8 or n == 0 or (bits == 16 and n == 1)

proc packInts*(w: var Writer, ints: openArray[uint64], bits: int) =
  ## `pack_ints` for unsigned integers of `bits` bits (`usize` is 64): a
  ## header byte says the size every integer is written in, and whether the
  ## smallest was subtracted first (then the smallest follows the header).
  let none = noPacking(bits)
  var basic = none
  var minMax = false
  var lo, hi: uint64
  if not skipIntPacking(bits, ints.len):
    # A sample of 16 avoids scanning the whole slice when it cannot pack.
    lo = high(uint64)
    hi = 0
    for v in ints[0 ..< min(ints.len, 16)]:
      lo = min(lo, v)
      hi = max(hi, v)
    if newIntPacking(hi - lo) == none:
      none.write(w, bits, false)
    else:
      for v in ints[min(ints.len, 16) .. ^1]:
        lo = min(lo, v)
        hi = max(hi, v)
      basic = newIntPacking(hi)
      minMax = true
  var ints = @ints
  var p = basic
  if minMax:
    let offset = newIntPacking(hi - lo)
    if offset > basic and ints.len > 5:
      for v in ints.mitems: v = v - lo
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
  var lengths: seq[int]
  for s in strs: lengths.add s.len
  w.packLengths(lengths)
  for s in strs:
    for c in s: w.bytes.add uint8(c)

proc unpackStrs*(r: var Reader, n: int): seq[string] =
  let lengths = r.unpackLengths(n)
  var total = 0
  for l in lengths: total += l
  let bytes = r.consumeBytes(total)
  var start = 0
  for l in lengths:
    var s = newString(l)
    for i in 0 ..< l: s[i] = char(bytes[start + i])
    start += l
    result.add s
  # Upstream checks the bytes are UTF-8 and every string starts at a character.
  for s in result:
    if s.len > 0 and (uint8(s[0]) and 0xC0) == 0x80: fail("invalid utf8")
  var all = newString(total)
  for i, b in bytes: all[i] = char(b)
  if validateUtf8(all) != -1: fail("invalid utf8")
