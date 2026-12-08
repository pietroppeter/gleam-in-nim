# SPDX-License-Identifier: Apache-2.0
#
# Not a port of a Gleam file. Upstream reads the PEM key with the crate
# x509-parser and checks the signature with ring's RSA_PKCS1_2048_8192_SHA512;
# this is the same check written from RFC 8017 (RSASSA-PKCS1-v1_5), with the
# key read from its DER encoding (X.690) by hand (decision 0018). The numbers
# are `bigints`.

## Checking an RSA signature over SHA-512, the way Hex signs its registry.
import std/[base64, strutils]
import pkg/bigints
import ./sha2

type
  RsaPublicKey* = object
    n*, e*: BigInt
    size*: int    ## bytes of the modulus

  RsaError* = object of CatchableError

proc fail(message: string) {.noreturn.} =
  raise newException(RsaError, message)

proc pemContents*(pem: string): seq[byte] =
  ## The bytes between the first `-----BEGIN ...-----` and its `-----END`.
  var inside = false
  var text = ""
  for line in pem.splitLines:
    let line = line.strip
    if line.startsWith("-----BEGIN "): inside = true
    elif line.startsWith("-----END "):
      if not inside: fail("a PEM end with no begin")
      let decoded = try: decode(text) except ValueError: fail("invalid base64")
      return cast[seq[byte]](decoded)
    elif inside: text.add line
  fail("no PEM block")

# --- DER --------------------------------------------------------------------------

type Der = object
  data: seq[byte]
  pos: int

proc element(d: var Der, tag: byte): seq[byte] =
  ## The contents of the next element, which must have this tag.
  if d.pos + 2 > d.data.len: fail("truncated DER")
  if d.data[d.pos] != tag: fail("unexpected DER tag")
  var length = int(d.data[d.pos + 1])
  d.pos += 2
  if length >= 0x80:
    let count = length and 0x7f
    if count == 0 or count > 4 or d.pos + count > d.data.len: fail("bad DER length")
    length = 0
    for i in 0 ..< count: length = (length shl 8) or int(d.data[d.pos + i])
    d.pos += count
  if d.pos + length > d.data.len: fail("truncated DER")
  result = d.data[d.pos ..< d.pos + length]
  d.pos += length

proc unsignedInteger(bytes: seq[byte]): BigInt =
  ## A DER INTEGER that must be positive, as ring requires of n and e.
  if bytes.len == 0 or (bytes[0] and 0x80) != 0: fail("not a positive integer")
  if bytes.len > 1 and bytes[0] == 0 and (bytes[1] and 0x80) == 0: fail("not a minimal integer")
  result = initBigInt(0)
  for b in bytes: result = result * initBigInt(256) + initBigInt(int(b))

const rsaEncryption = @[0x2a'u8, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01]

proc rsaPublicKeyFromSpki*(der: seq[byte]): RsaPublicKey =
  ## SubjectPublicKeyInfo ::= SEQUENCE { algorithm AlgorithmIdentifier,
  ## subjectPublicKey BIT STRING } where the bit string holds
  ## RSAPublicKey ::= SEQUENCE { modulus INTEGER, publicExponent INTEGER }.
  var outer = Der(data: der)
  var spki = Der(data: outer.element(0x30))
  var algorithm = Der(data: spki.element(0x30))
  if algorithm.element(0x06) != rsaEncryption: fail("not an RSA key")
  let bits = spki.element(0x03)
  if bits.len < 1 or bits[0] != 0: fail("a bit string with unused bits")
  var key = Der(data: bits[1 .. ^1])
  var sequence = Der(data: key.element(0x30))
  let modulus = sequence.element(0x02)
  result.n = unsignedInteger(modulus)
  result.e = unsignedInteger(sequence.element(0x02))
  result.size = modulus.len - (if modulus[0] == 0: 1 else: 0)

# --- RSASSA-PKCS1-v1_5 with SHA-512 ------------------------------------------------------

const sha512DigestInfo = [0x30'u8, 0x51, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65,
                          0x03, 0x04, 0x02, 0x03, 0x05, 0x00, 0x04, 0x40]

proc bitLength(x: BigInt): int =
  var x = x
  while x > initBigInt(0):
    x = x shr 1
    inc result

proc verifySha512*(key: RsaPublicKey, message, signature: openArray[byte]): bool =
  ## RSA_PKCS1_2048_8192_SHA512: a modulus of 2048 to 8192 bits, an odd
  ## exponent of at least 3 and at most 33 bits, a signature as long as the
  ## modulus, and `signature ^ e mod n` equal to the padded digest.
  let bits = bitLength(key.n)
  if bits < 2048 or bits > 8192: return false
  if key.e < initBigInt(3) or bitLength(key.e) > 33 or (key.e and initBigInt(1)) == initBigInt(0):
    return false
  if signature.len != key.size: return false
  var s = initBigInt(0)
  for b in signature: s = s * initBigInt(256) + initBigInt(int(b))
  if s >= key.n: return false
  var m = powmod(s, key.e, key.n)
  # The expected encoding: 00 01 FF..FF 00 DigestInfo digest.
  var expected = newSeq[byte](key.size)
  let digest = sha512(message)
  let tail = sha512DigestInfo.len + digest.len
  if key.size < tail + 11: return false
  expected[0] = 0; expected[1] = 1
  for i in 2 ..< key.size - tail - 1: expected[i] = 0xff
  expected[key.size - tail - 1] = 0
  for i, b in sha512DigestInfo: expected[key.size - tail + i] = b
  for i, b in digest: expected[key.size - digest.len + i] = b
  for i in countdown(key.size - 1, 0):
    let low = m and initBigInt(255)
    if expected[i] != byte(parseInt($low)): return false
    m = m shr 8
  m == initBigInt(0)
