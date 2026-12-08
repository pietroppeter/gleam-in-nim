## The crate base16 0.2.1's `decode` and `encode_upper`, which Gleam and
## the hexpm crate use for checksums.
# SPDX-License-Identifier: Apache-2.0
# base16 0.2.1 is MIT OR Apache-2.0, used here under Apache-2.0; ported to
# Nim, with its `DecodeError`'s Display.
import std/unicode
import rust_debug

func decodeByte(c: char): int =
  case c
  of '0' .. '9': ord(c) - ord('0')
  of 'a' .. 'f': ord(c) - ord('a') + 10
  of 'A' .. 'F': ord(c) - ord('A') + 10
  else: -1

func base16Decode*(src: string, error: var string): seq[uint8] =
  ## `base16::decode`; `error` is the Display of its `DecodeError`.
  if (src.len and 1) != 0:
    error = "Base16 data cannot have length " & $src.len & " (must be even)"
    return
  var i = 0
  while i < src.len:
    let r0 = decodeByte(src[i])
    let r1 = decodeByte(src[i + 1])
    if r0 < 0 or r1 < 0:
      let index = if r0 < 0: i else: i + 1
      # `byte as char`: a byte is a code point below 256
      error = "Invalid byte `b" & rustChar(Rune(ord(src[index]))) & "`, at index " & $index & "."
      return
    result.add uint8(r0 shl 4 or r1)
    i += 2

func encodeUpper*(bytes: seq[uint8]): string =
  const digits = "0123456789ABCDEF"
  for b in bytes:
    result.add digits[int(b shr 4)]
    result.add digits[int(b and 15)]

