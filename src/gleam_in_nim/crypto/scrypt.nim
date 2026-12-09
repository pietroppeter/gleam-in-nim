# SPDX-License-Identifier: Apache-2.0
#
# Not a port of a Gleam file. Upstream's age encryption (the local Hex key,
# compiler-core/src/encryption.rs) derives its key with the crate scrypt 0.11;
# this is scrypt written from the standard that defines it, RFC 7914
# (decision 0018), with Salsa20/8 as its core.

## scrypt (RFC 7914) with p = 1, the only parallelism age asks for.

import hmac

func rotl(x: uint32, n: int): uint32 {.inline.} = (x shl n) or (x shr (32 - n))

proc salsa20_8(b: var array[16, uint32]) =
  ## The Salsa20/8 core (RFC 7914, section 3), in place.
  var x = b
  for _ in 0 ..< 4:
    x[4] = x[4] xor rotl(x[0] + x[12], 7)
    x[8] = x[8] xor rotl(x[4] + x[0], 9)
    x[12] = x[12] xor rotl(x[8] + x[4], 13)
    x[0] = x[0] xor rotl(x[12] + x[8], 18)
    x[9] = x[9] xor rotl(x[5] + x[1], 7)
    x[13] = x[13] xor rotl(x[9] + x[5], 9)
    x[1] = x[1] xor rotl(x[13] + x[9], 13)
    x[5] = x[5] xor rotl(x[1] + x[13], 18)
    x[14] = x[14] xor rotl(x[10] + x[6], 7)
    x[2] = x[2] xor rotl(x[14] + x[10], 9)
    x[6] = x[6] xor rotl(x[2] + x[14], 13)
    x[10] = x[10] xor rotl(x[6] + x[2], 18)
    x[3] = x[3] xor rotl(x[15] + x[11], 7)
    x[7] = x[7] xor rotl(x[3] + x[15], 9)
    x[11] = x[11] xor rotl(x[7] + x[3], 13)
    x[15] = x[15] xor rotl(x[11] + x[7], 18)
    x[1] = x[1] xor rotl(x[0] + x[3], 7)
    x[2] = x[2] xor rotl(x[1] + x[0], 9)
    x[3] = x[3] xor rotl(x[2] + x[1], 13)
    x[0] = x[0] xor rotl(x[3] + x[2], 18)
    x[6] = x[6] xor rotl(x[5] + x[4], 7)
    x[7] = x[7] xor rotl(x[6] + x[5], 9)
    x[4] = x[4] xor rotl(x[7] + x[6], 13)
    x[5] = x[5] xor rotl(x[4] + x[7], 18)
    x[11] = x[11] xor rotl(x[10] + x[9], 7)
    x[8] = x[8] xor rotl(x[11] + x[10], 9)
    x[9] = x[9] xor rotl(x[8] + x[11], 13)
    x[10] = x[10] xor rotl(x[9] + x[8], 18)
    x[12] = x[12] xor rotl(x[15] + x[14], 7)
    x[13] = x[13] xor rotl(x[12] + x[15], 9)
    x[14] = x[14] xor rotl(x[13] + x[12], 13)
    x[15] = x[15] xor rotl(x[14] + x[13], 18)
  for i in 0 ..< 16: b[i] = b[i] + x[i]

proc blockMix(b: var seq[uint32], y: var seq[uint32], r: int) =
  ## scryptBlockMix (RFC 7914, section 4): `b` holds 2r blocks of 16 words;
  ## the even blocks go to the first half of the output, the odd ones after.
  var x: array[16, uint32]
  for k in 0 ..< 16: x[k] = b[(2 * r - 1) * 16 + k]
  for i in 0 ..< 2 * r:
    for k in 0 ..< 16: x[k] = x[k] xor b[i * 16 + k]
    salsa20_8(x)
    let target = (if i mod 2 == 0: i div 2 else: r + i div 2) * 16
    for k in 0 ..< 16: y[target + k] = x[k]
  swap(b, y)

proc roMix(b: var seq[uint32], n: uint64, r: int) =
  ## scryptROMix (RFC 7914, section 5).
  let words = 32 * r
  var v = newSeq[uint32](int(n) * words)
  var y = newSeq[uint32](words)
  for i in 0 ..< int(n):
    for k in 0 ..< words: v[i * words + k] = b[k]
    blockMix(b, y, r)
  for _ in 0 ..< int(n):
    let j = int(uint64(b[(2 * r - 1) * 16]) and (n - 1))
    for k in 0 ..< words: b[k] = b[k] xor v[j * words + k]
    blockMix(b, y, r)

proc scrypt*(password, salt: openArray[byte], logN: int, r: int, length: int): seq[byte] =
  ## scrypt with N = 2^logN, block size `r` and p = 1 (RFC 7914, section 6).
  assert logN > 0 and logN < 64
  let n = 1'u64 shl logN
  let bytes = pbkdf2Sha256(password, salt, 1, 128 * r)
  var b = newSeq[uint32](32 * r)
  for i in 0 ..< b.len:
    b[i] = uint32(bytes[4 * i]) or (uint32(bytes[4 * i + 1]) shl 8) or
           (uint32(bytes[4 * i + 2]) shl 16) or (uint32(bytes[4 * i + 3]) shl 24)
  roMix(b, n, r)
  var mixed = newSeq[byte](128 * r)
  for i in 0 ..< b.len:
    mixed[4 * i] = byte(b[i] and 0xff)
    mixed[4 * i + 1] = byte((b[i] shr 8) and 0xff)
    mixed[4 * i + 2] = byte((b[i] shr 16) and 0xff)
    mixed[4 * i + 3] = byte(b[i] shr 24)
  pbkdf2Sha256(password, mixed, 1, length)
