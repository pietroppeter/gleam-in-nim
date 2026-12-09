# SPDX-License-Identifier: Apache-2.0
#
# Not a port of a Gleam file. Upstream's age encryption (the local Hex key,
# compiler-core/src/encryption.rs) uses the crates hmac 0.12, hkdf 0.12 and
# pbkdf2 0.12; these are the three written from the standards that define
# them (decision 0018): HMAC (RFC 2104), HKDF (RFC 5869) and PBKDF2 (RFC 8018),
# all three over SHA-256.

## HMAC-SHA256, HKDF-SHA256 and PBKDF2-HMAC-SHA256.

import sha2

const blockSize = 64

func hmacKeyBlock(key: openArray[byte]): array[blockSize, byte] =
  if key.len > blockSize:
    let digest = sha256(key)
    for i in 0 ..< digest.len: result[i] = digest[i]
  else:
    for i in 0 ..< key.len: result[i] = key[i]

func hmacSha256*(key, message: openArray[byte]): array[32, byte] =
  ## HMAC-SHA256 of `message` under `key` (RFC 2104).
  let k = hmacKeyBlock(key)
  var inner = newSeq[byte](blockSize + message.len)
  for i in 0 ..< blockSize: inner[i] = k[i] xor 0x36
  for i in 0 ..< message.len: inner[blockSize + i] = message[i]
  let innerDigest = sha256(inner)
  var outer = newSeq[byte](blockSize + innerDigest.len)
  for i in 0 ..< blockSize: outer[i] = k[i] xor 0x5c
  for i in 0 ..< innerDigest.len: outer[blockSize + i] = innerDigest[i]
  sha256(outer)

func constantTimeEqual*(a, b: openArray[byte]): bool =
  ## Compares two byte strings without stopping at the first difference.
  if a.len != b.len: return false
  var diff: byte = 0
  for i in 0 ..< a.len: diff = diff or (a[i] xor b[i])
  diff == 0

func hkdfSha256*(salt, ikm, info: openArray[byte], length: int): seq[byte] =
  ## HKDF-SHA256 (RFC 5869): extract with `salt`, expand with `info`.
  ## An empty salt stands for 32 zero bytes, as the RFC says.
  assert length <= 255 * 32
  var zeroSalt: array[32, byte]
  let prk =
    if salt.len == 0: hmacSha256(zeroSalt, ikm)
    else: hmacSha256(salt, ikm)
  var previous: seq[byte]
  var counter = 1'u8
  while result.len < length:
    var message = previous
    message.add info
    message.add counter
    let t = hmacSha256(prk, message)
    previous = @t
    for b in t:
      if result.len < length: result.add b
    inc counter

func pbkdf2Sha256*(password, salt: openArray[byte], rounds, length: int): seq[byte] =
  ## PBKDF2 with HMAC-SHA256 (RFC 8018, section 5.2).
  result = newSeq[byte](length)
  var blockIndex = 1'u32
  var offset = 0
  while offset < length:
    var message = @salt
    message.add [byte(blockIndex shr 24), byte(blockIndex shr 16),
                 byte(blockIndex shr 8), byte(blockIndex)]
    var u = hmacSha256(password, message)
    var t = u
    for _ in 1 ..< rounds:
      u = hmacSha256(password, u)
      for i in 0 ..< t.len: t[i] = t[i] xor u[i]
    for i in 0 ..< t.len:
      if offset + i < length: result[offset + i] = t[i]
    offset += t.len
    inc blockIndex
