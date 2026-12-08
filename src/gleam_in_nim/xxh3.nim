# SPDX-License-Identifier: BSL-1.0
# SPDX-FileCopyrightText: Douman and the xxhash-rust contributors
#
# Not a port of a Gleam file. Ported to Nim from the Rust crate xxhash-rust
# 0.8.18 (Boost Software License 1.0, text in LICENSES/BSL-1.0-xxhash-rust.txt),
# the version in the lock file of the reference compiler: the 64-bit XXH3 of
# src/const_xxh3.rs, src/xxh3_common.rs, src/xxh64_common.rs and
# src/xxh32_common.rs, with the seed 0 and the default secret.
# https://github.com/DoumanAsh/xxhash-rust

## XXH3, 64 bits: the hash Gleam uses to fingerprint a source file
## (`SourceFingerprint`), so a cache can tell when a module changed.

const
  stripeLen = 64
  secretConsumeRate = 8
  accNb = stripeLen div 8
  secretMergeaccsStart = 11
  secretLastaccStart = 7
  midSizeMax = 240
  secretSizeMin = 136

  prime32x1 = 0x9E3779B1'u64
  prime32x2 = 0x85EBCA77'u64
  prime32x3 = 0xC2B2AE3D'u64
  prime64x1 = 0x9E3779B185EBCA87'u64
  prime64x2 = 0xC2B2AE3D27D4EB4F'u64
  prime64x3 = 0x165667B19E3779F9'u64
  prime64x4 = 0x85EBCA77C2B2AE63'u64
  prime64x5 = 0x27D4EB2F165667C5'u64

  defaultSecret: array[192, uint8] = [
    0xb8'u8, 0xfe, 0x6c, 0x39, 0x23, 0xa4, 0x4b, 0xbe, 0x7c, 0x01, 0x81, 0x2c, 0xf7, 0x21, 0xad, 0x1c,
    0xde, 0xd4, 0x6d, 0xe9, 0x83, 0x90, 0x97, 0xdb, 0x72, 0x40, 0xa4, 0xa4, 0xb7, 0xb3, 0x67, 0x1f,
    0xcb, 0x79, 0xe6, 0x4e, 0xcc, 0xc0, 0xe5, 0x78, 0x82, 0x5a, 0xd0, 0x7d, 0xcc, 0xff, 0x72, 0x21,
    0xb8, 0x08, 0x46, 0x74, 0xf7, 0x43, 0x24, 0x8e, 0xe0, 0x35, 0x90, 0xe6, 0x81, 0x3a, 0x26, 0x4c,
    0x3c, 0x28, 0x52, 0xbb, 0x91, 0xc3, 0x00, 0xcb, 0x88, 0xd0, 0x65, 0x8b, 0x1b, 0x53, 0x2e, 0xa3,
    0x71, 0x64, 0x48, 0x97, 0xa2, 0x0d, 0xf9, 0x4e, 0x38, 0x19, 0xef, 0x46, 0xa9, 0xde, 0xac, 0xd8,
    0xa8, 0xfa, 0x76, 0x3f, 0xe3, 0x9c, 0x34, 0x3f, 0xf9, 0xdc, 0xbb, 0xc7, 0xc7, 0x0b, 0x4f, 0x1d,
    0x8a, 0x51, 0xe0, 0x4b, 0xcd, 0xb4, 0x59, 0x31, 0xc8, 0x9f, 0x7e, 0xc9, 0xd9, 0x78, 0x73, 0x64,
    0xea, 0xc5, 0xac, 0x83, 0x34, 0xd3, 0xeb, 0xc3, 0xc5, 0x81, 0xa0, 0xff, 0xfa, 0x13, 0x63, 0xeb,
    0x17, 0x0d, 0xdd, 0x51, 0xb7, 0xf0, 0xda, 0x49, 0xd3, 0x16, 0x55, 0x26, 0x29, 0xd4, 0x68, 0x9e,
    0x2b, 0x16, 0xbe, 0x58, 0x7d, 0x47, 0xa1, 0xfc, 0x8f, 0xf8, 0xb8, 0xd1, 0x7a, 0xd0, 0x31, 0xce,
    0x45, 0xcb, 0x3a, 0x8f, 0x95, 0x16, 0x04, 0x28, 0xaf, 0xd7, 0xfb, 0xca, 0xbb, 0x4b, 0x40, 0x7e]

  initialAcc: array[accNb, uint64] = [prime32x3, prime64x1, prime64x2,
    prime64x3, prime64x4, prime32x2, prime64x5, prime32x1]

# Unsigned arithmetic in Nim wraps, like Rust's `wrapping_*`.

func readU32(input: openArray[uint8], cursor: int): uint64 {.inline.} =
  uint64(input[cursor]) or uint64(input[cursor + 1]) shl 8 or
    uint64(input[cursor + 2]) shl 16 or uint64(input[cursor + 3]) shl 24

func readU64(input: openArray[uint8], cursor: int): uint64 {.inline.} =
  for i in countdown(7, 0):
    result = result shl 8 or uint64(input[cursor + i])

func rotl(x: uint64, r: int): uint64 {.inline.} = (x shl r) or (x shr (64 - r))

func swapBytes64(x: uint64): uint64 =
  for i in 0 ..< 8:
    result = result shl 8 or ((x shr (8 * i)) and 0xFF)

func swapBytes32(x: uint64): uint64 =
  for i in 0 ..< 4:
    result = result shl 8 or ((x shr (8 * i)) and 0xFF)

func xorshift64(value: uint64, shift: int): uint64 {.inline.} = value xor (value shr shift)

func avalanche(value: uint64): uint64 =
  var value = xorshift64(value, 37)
  value = value * 0x165667919E3779F9'u64
  xorshift64(value, 32)

func xxh64Avalanche(input: uint64): uint64 =
  var input = input
  input = input xor (input shr 33)
  input = input * prime64x2
  input = input xor (input shr 29)
  input = input * prime64x3
  input xor (input shr 32)

func strongAvalanche(value: uint64, len: uint64): uint64 =
  var value = value
  value = value xor (rotl(value, 49) xor rotl(value, 24))
  value = value * 0x9FB21C651E98DF25'u64
  value = value xor ((value shr 35) + len)
  value = value * 0x9FB21C651E98DF25'u64
  xorshift64(value, 28)

func mul64to128(left, right: uint64): (uint64, uint64) =
  ## The low and high halves of the 128-bit product (Rust has `u128`; Nim
  ## multiplies the 32-bit halves).
  let
    lo1 = left and 0xFFFFFFFF'u64
    hi1 = left shr 32
    lo2 = right and 0xFFFFFFFF'u64
    hi2 = right shr 32
    loLo = lo1 * lo2
    hiLo = hi1 * lo2
    loHi = lo1 * hi2
    hiHi = hi1 * hi2
    cross = (loLo shr 32) + (hiLo and 0xFFFFFFFF'u64) + loHi
    upper = (hiLo shr 32) + (cross shr 32) + hiHi
    lower = (cross shl 32) or (loLo and 0xFFFFFFFF'u64)
  (lower, upper)

func mul128Fold64(left, right: uint64): uint64 =
  let (low, high) = mul64to128(left, right)
  low xor high

func mix16B(input: openArray[uint8], inputOffset: int, secret: openArray[uint8],
            secretOffset: int, seed: uint64): uint64 =
  var inputLo = readU64(input, inputOffset)
  var inputHi = readU64(input, inputOffset + 8)
  inputLo = inputLo xor (readU64(secret, secretOffset) + seed)
  inputHi = inputHi xor (readU64(secret, secretOffset + 8) - seed)
  mul128Fold64(inputLo, inputHi)

func xxh3x64of9to16(input: openArray[uint8], seed: uint64, secret: openArray[uint8]): uint64 =
  let flip1 = (readU64(secret, 24) xor readU64(secret, 32)) + seed
  let flip2 = (readU64(secret, 40) xor readU64(secret, 48)) - seed
  let inputLo = readU64(input, 0) xor flip1
  let inputHi = readU64(input, input.len - 8) xor flip2
  let acc = uint64(input.len) + swapBytes64(inputLo) + inputHi + mul128Fold64(inputLo, inputHi)
  avalanche(acc)

func xxh3x64of4to8(input: openArray[uint8], seed: uint64, secret: openArray[uint8]): uint64 =
  let seed = seed xor (swapBytes32(seed and 0xFFFFFFFF'u64) shl 32)
  let input1 = readU32(input, 0)
  let input2 = readU32(input, input.len - 4)
  let flip = (readU64(secret, 8) xor readU64(secret, 16)) - seed
  let input64 = input2 + (input1 shl 32)
  strongAvalanche(input64 xor flip, uint64(input.len))

func xxh3x64of1to3(input: openArray[uint8], seed: uint64, secret: openArray[uint8]): uint64 =
  let combo = (uint64(input[0]) shl 16) or (uint64(input[input.len shr 1]) shl 24) or
    uint64(input[input.len - 1]) or (uint64(input.len) shl 8)
  let flip = (readU32(secret, 0) xor readU32(secret, 4)) + seed
  xxh64Avalanche(combo xor flip)

func xxh3x64of0to16(input: openArray[uint8], seed: uint64, secret: openArray[uint8]): uint64 =
  if input.len > 8: xxh3x64of9to16(input, seed, secret)
  elif input.len >= 4: xxh3x64of4to8(input, seed, secret)
  elif input.len > 0: xxh3x64of1to3(input, seed, secret)
  else: xxh64Avalanche(seed xor readU64(secret, 56) xor readU64(secret, 64))

func xxh3x64of7to128(input: openArray[uint8], seed: uint64, secret: openArray[uint8]): uint64 =
  var acc = uint64(input.len) * prime64x1
  if input.len > 32:
    if input.len > 64:
      if input.len > 96:
        acc += mix16B(input, 48, secret, 96, seed)
        acc += mix16B(input, input.len - 64, secret, 112, seed)
      acc += mix16B(input, 32, secret, 64, seed)
      acc += mix16B(input, input.len - 48, secret, 80, seed)
    acc += mix16B(input, 16, secret, 32, seed)
    acc += mix16B(input, input.len - 32, secret, 48, seed)
  acc += mix16B(input, 0, secret, 0, seed)
  acc += mix16B(input, input.len - 16, secret, 16, seed)
  avalanche(acc)

func xxh3x64of129to240(input: openArray[uint8], seed: uint64, secret: openArray[uint8]): uint64 =
  const startOffset = 3
  const lastOffset = 17
  var acc = uint64(input.len) * prime64x1
  let nbRounds = input.len div 16
  var idx = 0
  while idx < 8:
    acc += mix16B(input, 16 * idx, secret, 16 * idx, seed)
    inc idx
  acc = avalanche(acc)
  while idx < nbRounds:
    acc += mix16B(input, 16 * idx, secret, 16 * (idx - 8) + startOffset, seed)
    inc idx
  acc += mix16B(input, input.len - 16, secret, secretSizeMin - lastOffset, seed)
  avalanche(acc)

func mixTwoAccs(acc: openArray[uint64], accOffset: int, secret: openArray[uint8],
                secretOffset: int): uint64 =
  mul128Fold64(acc[accOffset] xor readU64(secret, secretOffset),
               acc[accOffset + 1] xor readU64(secret, secretOffset + 8))

func mergeAccs(acc: openArray[uint64], secret: openArray[uint8], secretOffset: int,
               start: uint64): uint64 =
  var result0 = start
  for idx in 0 ..< 4:
    result0 += mixTwoAccs(acc, idx * 2, secret, secretOffset + idx * 16)
  avalanche(result0)

proc scrambleAcc(acc: var array[accNb, uint64], secret: openArray[uint8], secretOffset: int) =
  for idx in 0 ..< accNb:
    let key = readU64(secret, secretOffset + 8 * idx)
    var accVal = xorshift64(acc[idx], 47)
    accVal = accVal xor key
    acc[idx] = accVal * prime32x1

proc accumulate512(acc: var array[accNb, uint64], input: openArray[uint8], inputOffset: int,
                   secret: openArray[uint8], secretOffset: int) =
  for idx in 0 ..< accNb:
    let dataVal = readU64(input, inputOffset + 8 * idx)
    let dataKey = dataVal xor readU64(secret, secretOffset + 8 * idx)
    acc[idx xor 1] += dataVal
    acc[idx] += (dataKey and 0xFFFFFFFF'u64) * (dataKey shr 32)

proc accumulateLoop(acc: var array[accNb, uint64], input: openArray[uint8], inputOffset: int,
                    secret: openArray[uint8], secretOffset: int, nbStripes: int) =
  for idx in 0 ..< nbStripes:
    accumulate512(acc, input, inputOffset + idx * stripeLen, secret,
                  secretOffset + idx * secretConsumeRate)

func xxh3x64Long(input: openArray[uint8], secret: openArray[uint8]): uint64 =
  var acc = initialAcc
  let nbStripesPerBlock = (secret.len - stripeLen) div secretConsumeRate
  let blockLen = stripeLen * nbStripesPerBlock
  let nbBlocks = (input.len - 1) div blockLen
  for idx in 0 ..< nbBlocks:
    accumulateLoop(acc, input, idx * blockLen, secret, 0, nbStripesPerBlock)
    scrambleAcc(acc, secret, secret.len - stripeLen)
  let nbStripes = ((input.len - 1) - (blockLen * nbBlocks)) div stripeLen
  accumulateLoop(acc, input, nbBlocks * blockLen, secret, 0, nbStripes)
  accumulate512(acc, input, input.len - stripeLen, secret,
                secret.len - stripeLen - secretLastaccStart)
  mergeAccs(acc, secret, secretMergeaccsStart, uint64(input.len) * prime64x1)

func xxh3x64*(input: openArray[uint8]): uint64 =
  ## `xxh3_64`: the hash with seed 0.
  if input.len <= 16: xxh3x64of0to16(input, 0, defaultSecret)
  elif input.len <= 128: xxh3x64of7to128(input, 0, defaultSecret)
  elif input.len <= midSizeMax: xxh3x64of129to240(input, 0, defaultSecret)
  else: xxh3x64Long(input, defaultSecret)

func xxh3x64*(input: string): uint64 =
  xxh3x64(input.toOpenArrayByte(0, input.high))
