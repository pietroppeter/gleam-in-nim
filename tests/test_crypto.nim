# SPDX-License-Identifier: Apache-2.0
#
# Not a port of a Gleam file: tests of the primitives the Hex client uses
# (decision 0018). The differential test in tests/differential/hexpm checks
# them on real registry data; these are the published test vectors and two
# small gzip files made by Python's gzip module.
import std/[strutils, unittest]
import ../src/gleam_in_nim/flate
import ../src/gleam_in_nim/crypto/sha2

proc hex(a: openArray[byte]): string =
  for b in a: result.add b.toHex(2).toLowerAscii

suite "crypto and flate":
  test "SHA-256 and SHA-512 of abc (FIPS 180-2, appendix B and C)":
    check hex(sha256(cast[seq[byte]]("abc"))) ==
      "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    check hex(sha512(cast[seq[byte]]("abc"))) ==
      "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a" &
      "2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"

  test "SHA-256 of the empty message":
    check hex(sha256(newSeq[byte]())) ==
      "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

  test "gzip with a stored block and with fixed codes":
    let stored = @[31'u8, 139, 8, 0, 0, 0, 0, 0, 4, 255, 1, 24, 0, 231, 255, 103, 108, 101, 97,
      109, 32, 103, 108, 101, 97, 109, 32, 103, 108, 101, 97, 109, 32, 103, 108, 101, 97, 109, 33,
      69, 245, 154, 185, 24, 0, 0, 0]
    let fixed = @[31'u8, 139, 8, 0, 0, 0, 0, 0, 2, 255, 75, 207, 73, 77, 204, 85, 72, 71, 39, 21,
      1, 69, 245, 154, 185, 24, 0, 0, 0]
    check cast[string](gunzip(stored)) == "gleam gleam gleam gleam!"
    check cast[string](gunzip(fixed)) == "gleam gleam gleam gleam!"

  test "a wrong CRC-32 is an error":
    var fixed = @[31'u8, 139, 8, 0, 0, 0, 0, 0, 2, 255, 75, 207, 73, 77, 204, 85, 72, 71, 39, 21,
      1, 69, 245, 154, 185, 24, 0, 0, 0]
    fixed[^8] = 0
    expect FlateError: discard gunzip(fixed)
