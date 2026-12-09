# SPDX-License-Identifier: Apache-2.0
#
# Not a port of a Gleam file. Upstream's age encryption (the local Hex key,
# compiler-core/src/encryption.rs) seals with the crate chacha20poly1305 0.10;
# this is the AEAD written from the standard that defines it, RFC 8439
# (decision 0018). Poly1305 keeps its 130-bit numbers in five 26-bit limbs,
# the way poly1305-donna does.

## ChaCha20-Poly1305 (RFC 8439): seal and open with a 32-byte key and a
## 12-byte nonce, no associated data (age uses none).

import hmac

func rotl(x: uint32, n: int): uint32 {.inline.} = (x shl n) or (x shr (32 - n))

func le32(b: openArray[byte], i: int): uint32 {.inline.} =
  uint32(b[i]) or (uint32(b[i + 1]) shl 8) or (uint32(b[i + 2]) shl 16) or
    (uint32(b[i + 3]) shl 24)

proc putLe32(b: var openArray[byte], i: int, v: uint32) {.inline.} =
  b[i] = byte(v and 0xff)
  b[i + 1] = byte((v shr 8) and 0xff)
  b[i + 2] = byte((v shr 16) and 0xff)
  b[i + 3] = byte(v shr 24)

template quarter(x: var array[16, uint32], a, b, c, d: int) =
  x[a] += x[b]; x[d] = rotl(x[d] xor x[a], 16)
  x[c] += x[d]; x[b] = rotl(x[b] xor x[c], 12)
  x[a] += x[b]; x[d] = rotl(x[d] xor x[a], 8)
  x[c] += x[d]; x[b] = rotl(x[b] xor x[c], 7)

proc chachaBlock(key: openArray[byte], counter: uint32, nonce: openArray[byte]): array[64, byte] =
  ## The ChaCha20 block function (RFC 8439, section 2.3).
  var s: array[16, uint32]
  s[0] = 0x61707865'u32
  s[1] = 0x3320646e'u32
  s[2] = 0x79622d32'u32
  s[3] = 0x6b206574'u32
  for i in 0 ..< 8: s[4 + i] = le32(key, 4 * i)
  s[12] = counter
  for i in 0 ..< 3: s[13 + i] = le32(nonce, 4 * i)
  var x = s
  for _ in 0 ..< 10:
    quarter(x, 0, 4, 8, 12)
    quarter(x, 1, 5, 9, 13)
    quarter(x, 2, 6, 10, 14)
    quarter(x, 3, 7, 11, 15)
    quarter(x, 0, 5, 10, 15)
    quarter(x, 1, 6, 11, 12)
    quarter(x, 2, 7, 8, 13)
    quarter(x, 3, 4, 9, 14)
  for i in 0 ..< 16: putLe32(result, 4 * i, x[i] + s[i])

proc chacha20Xor*(key: openArray[byte], counter: uint32, nonce: openArray[byte],
                  data: openArray[byte]): seq[byte] =
  ## ChaCha20 encryption (RFC 8439, section 2.4): `data` xor the key stream
  ## that starts at block `counter`.
  result = newSeq[byte](data.len)
  var c = counter
  var offset = 0
  while offset < data.len:
    let ks = chachaBlock(key, c, nonce)
    for i in 0 ..< min(64, data.len - offset):
      result[offset + i] = data[offset + i] xor ks[i]
    offset += 64
    inc c

proc poly1305*(key: openArray[byte], message: openArray[byte]): array[16, byte] =
  ## Poly1305 (RFC 8439, section 2.5) with a one-time 32-byte key.
  const mask26 = 0x3ffffff'u32
  let
    r0 = le32(key, 0) and 0x3ffffff'u32
    r1 = (le32(key, 3) shr 2) and 0x3ffff03'u32
    r2 = (le32(key, 6) shr 4) and 0x3ffc0ff'u32
    r3 = (le32(key, 9) shr 6) and 0x3f03fff'u32
    r4 = (le32(key, 12) shr 8) and 0x00fffff'u32
    s1 = r1 * 5
    s2 = r2 * 5
    s3 = r3 * 5
    s4 = r4 * 5
  var h0, h1, h2, h3, h4: uint32
  var offset = 0
  while offset < message.len:
    var m: array[17, byte]
    let take = min(16, message.len - offset)
    for i in 0 ..< take: m[i] = message[offset + i]
    var hibit = 1'u32 shl 24
    if take < 16:
      m[take] = 1
      hibit = 0
    h0 += le32(m, 0) and mask26
    h1 += (le32(m, 3) shr 2) and mask26
    h2 += (le32(m, 6) shr 4) and mask26
    h3 += (le32(m, 9) shr 6) and mask26
    h4 += (le32(m, 12) shr 8) or hibit
    let
      d0 = uint64(h0) * r0 + uint64(h1) * s4 + uint64(h2) * s3 + uint64(h3) * s2 + uint64(h4) * s1
      d1 = uint64(h0) * r1 + uint64(h1) * r0 + uint64(h2) * s4 + uint64(h3) * s3 + uint64(h4) * s2
      d2 = uint64(h0) * r2 + uint64(h1) * r1 + uint64(h2) * r0 + uint64(h3) * s4 + uint64(h4) * s3
      d3 = uint64(h0) * r3 + uint64(h1) * r2 + uint64(h2) * r1 + uint64(h3) * r0 + uint64(h4) * s4
      d4 = uint64(h0) * r4 + uint64(h1) * r3 + uint64(h2) * r2 + uint64(h3) * r1 + uint64(h4) * r0
    var c: uint64
    var e1, e2, e3, e4: uint64
    c = d0 shr 26; h0 = uint32(d0) and mask26
    e1 = d1 + c; c = e1 shr 26; h1 = uint32(e1) and mask26
    e2 = d2 + c; c = e2 shr 26; h2 = uint32(e2) and mask26
    e3 = d3 + c; c = e3 shr 26; h3 = uint32(e3) and mask26
    e4 = d4 + c; c = e4 shr 26; h4 = uint32(e4) and mask26
    h0 += uint32(c) * 5
    let c2 = h0 shr 26
    h0 = h0 and mask26
    h1 += c2
    offset += 16
  # Full carry, then h - p, and keep whichever is in range.
  var c: uint32
  c = h1 shr 26; h1 = h1 and mask26
  h2 += c; c = h2 shr 26; h2 = h2 and mask26
  h3 += c; c = h3 shr 26; h3 = h3 and mask26
  h4 += c; c = h4 shr 26; h4 = h4 and mask26
  h0 += c * 5; c = h0 shr 26; h0 = h0 and mask26
  h1 += c
  var g0 = h0 + 5
  c = g0 shr 26; g0 = g0 and mask26
  var g1 = h1 + c
  c = g1 shr 26; g1 = g1 and mask26
  var g2 = h2 + c
  c = g2 shr 26; g2 = g2 and mask26
  var g3 = h3 + c
  c = g3 shr 26; g3 = g3 and mask26
  var g4 = h4 + c - (1'u32 shl 26)
  var sel = (g4 shr 31) - 1   # all ones when h >= p, so h - p is taken
  g0 = g0 and sel; g1 = g1 and sel; g2 = g2 and sel; g3 = g3 and sel; g4 = g4 and sel
  sel = not sel
  h0 = (h0 and sel) or g0
  h1 = (h1 and sel) or g1
  h2 = (h2 and sel) or g2
  h3 = (h3 and sel) or g3
  h4 = (h4 and sel) or g4
  let
    w0 = (h0 or (h1 shl 26))
    w1 = ((h1 shr 6) or (h2 shl 20))
    w2 = ((h2 shr 12) or (h3 shl 14))
    w3 = ((h3 shr 18) or (h4 shl 8))
  var f: uint64
  f = uint64(w0) + le32(key, 16); putLe32(result, 0, uint32(f and 0xffffffff'u64))
  f = uint64(w1) + le32(key, 20) + (f shr 32); putLe32(result, 4, uint32(f and 0xffffffff'u64))
  f = uint64(w2) + le32(key, 24) + (f shr 32); putLe32(result, 8, uint32(f and 0xffffffff'u64))
  f = uint64(w3) + le32(key, 28) + (f shr 32); putLe32(result, 12, uint32(f and 0xffffffff'u64))

proc tag(key, nonce, ciphertext: openArray[byte]): array[16, byte] =
  let block0 = chachaBlock(key, 0, nonce)
  var macData = @ciphertext
  while macData.len mod 16 != 0: macData.add 0
  var lengths: array[16, byte]
  var n = uint64(ciphertext.len)
  for i in 0 ..< 8:
    lengths[8 + i] = byte(n and 0xff)
    n = n shr 8
  macData.add lengths
  poly1305(block0.toOpenArray(0, 31), macData)

proc seal*(key, nonce, plaintext: openArray[byte]): seq[byte] =
  ## Encrypts and appends the 16-byte tag (RFC 8439, section 2.8).
  result = chacha20Xor(key, 1, nonce, plaintext)
  result.add tag(key, nonce, result)

proc open*(key, nonce, sealed: openArray[byte], plaintext: var seq[byte]): bool =
  ## Checks the tag and decrypts; false when the tag is wrong.
  if sealed.len < 16: return false
  let bodyLen = sealed.len - 16
  let expected = tag(key, nonce, sealed.toOpenArray(0, bodyLen - 1))
  if not constantTimeEqual(expected, sealed.toOpenArray(bodyLen, sealed.len - 1)):
    return false
  plaintext = chacha20Xor(key, 1, nonce, sealed.toOpenArray(0, bodyLen - 1))
  true
