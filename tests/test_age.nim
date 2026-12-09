# SPDX-License-Identifier: Apache-2.0
#
# Not a port of a Gleam file (compiler-core/src/encryption.rs has no tests):
# the published test vectors of the primitives the age format needs
# (decision 0018), a file the age crate wrote, and round trips through
# src/gleam_in_nim/encryption.nim. tests/differential/age compares the port
# with the crate on thousands of files and mutants.
import std/[strutils, unittest]
import ../src/gleam_in_nim/[age, encryption]
import ../src/gleam_in_nim/crypto/[chacha20poly1305, hmac, scrypt]

proc hex(a: openArray[byte]): string =
  for b in a: result.add b.toHex(2).toLowerAscii

proc unhex(s: string): seq[byte] =
  for i in countup(0, s.len - 1, 2): result.add byte(parseHexInt(s[i .. i + 1]))

proc bytes(s: string): seq[byte] = @(s.toOpenArrayByte(0, s.len - 1))

# Written by age 0.12.1 (the crate gleam v1.19.2 locks), work factor 4,
# passphrase "local password".
const fromTheCrate = """-----BEGIN AGE ENCRYPTED FILE-----
YWdlLWVuY3J5cHRpb24ub3JnL3YxCi0+IHNjcnlwdCBPZ3FGcXVTS2ovSi9tZlN5
ZEFSQjJBIDQKOExLUmNJTjdFdTQvRWlxdkptREFUTnZ3Z0llNDY5My93NU5US0ZG
bWd0WQotLS0gVlVkQ1ZFcWtDc0d5ZFAwSGRncUtxSEoxbGlUblpmejhMLzJURER3
Yk5xQQrBTeVzbqYS75uoMXSFwN0cILzhP6B1hpn4uWTtBNkV6zKlazETwxB0DRTh
wDLH31kcfFHGSs2D9Q==
-----END AGE ENCRYPTED FILE-----
"""

suite "the age format with a passphrase":
  test "HMAC-SHA256 (RFC 4231, test case 2)":
    check hex(hmacSha256(bytes"Jefe", bytes"what do ya want for nothing?")) ==
      "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"

  test "HKDF-SHA256 (RFC 5869, test cases 1 and 3)":
    check hex(hkdfSha256(unhex"000102030405060708090a0b0c",
      unhex"0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b", unhex"f0f1f2f3f4f5f6f7f8f9", 42)) ==
      "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865"
    check hex(hkdfSha256(@[], unhex"0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b", @[], 42)) ==
      "8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d9d201395faa4b61a96c8"

  test "PBKDF2-HMAC-SHA256 and scrypt (RFC 7914, sections 11 and 12)":
    check hex(pbkdf2Sha256(bytes"passwd", bytes"salt", 1, 64)) ==
      "55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc" &
      "49ca9cccf179b645991664b39d77ef317c71b845b1e30bd509112041d3a19783"
    check hex(scrypt(@[], @[], 4, 1, 64)) ==
      "77d6576238657b203b19ca42c18a0497f16b4844e3074ae8dfdffa3fede21442" &
      "fcd0069ded0948f8326a753a0fc81f17e8d3e0fb2e0d3628cf35e20c38d18906"
    check hex(scrypt(bytes"pleaseletmein", bytes"SodiumChloride", 14, 8, 64)) ==
      "7023bdcb3afd7348461c06cd81fd38ebfda8fbba904f8e3ea9b543f6545da1f2" &
      "d5432955613f0fcf62d49705242a9af9e61e85dc0d651e40dfcf017b45575887"

  test "Poly1305 and ChaCha20 (RFC 8439, sections 2.5.2 and 2.8.2)":
    check hex(poly1305(unhex"85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b",
      bytes"Cryptographic Forum Research Group")) == "a8061dc1305136c6c22b8baf0c0127a9"
    let key = unhex"808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f"
    let nonce = unhex"070000004041424344454647"
    let plain = bytes"Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it."
    check hex(chacha20Xor(key, 1, nonce, plain)).startsWith(
      "d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d6")
    var opened: seq[byte]
    var sealed = seal(key, nonce, plain)
    check open(key, nonce, sealed, opened) and opened == plain
    sealed[0] = sealed[0] xor 1
    check not open(key, nonce, sealed, opened)

  test "a file written by the age crate decrypts":
    check decryptWithPassphrase(bytes(fromTheCrate), "local password", 10) ==
      "not a real refresh token"

  test "a wrong passphrase is an error":
    expect DecryptError:
      discard decryptWithPassphrase(bytes(fromTheCrate), "local passwor", 10)

  test "a work factor over the maximum is an error":
    try:
      discard decryptWithScryptIdentity(bytes(fromTheCrate), "local password", 3)
      check false
    except AgeDecryptError as e:
      check e.kind == adExcessiveWork

  test "round trips, across a chunk boundary":
    for size in [0, 1, 65535, 65536, 65537]:
      var message = newString(size)
      for i in 0 ..< size: message[i] = char(ord('a') + i mod 26)
      let armored = encryptWithPassphrase(bytes(message), "pässwörd", 2)
      check armored.startsWith("-----BEGIN AGE ENCRYPTED FILE-----\n")
      check armored.endsWith("\n-----END AGE ENCRYPTED FILE-----\n")
      check decryptWithPassphrase(bytes(armored), "pässwörd", 10) == message

  test "a decrypted message that is not UTF-8 is an error":
    let armored = encryptWithPassphrase(@[0xff'u8, 0xfe], "p", 2)
    try:
      discard decryptWithPassphrase(bytes(armored), "p", 10)
      check false
    except DecryptError as e:
      check e.kind == deIo
