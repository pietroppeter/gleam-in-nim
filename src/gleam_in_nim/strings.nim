## port-part-of: compiler-core/src/strings.rs
## (escapes, UTF-16 and UTF-32, and the changes of case)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2024 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/strings.rs.

## Helpers for the text of string literals.
##
## Strings here are UTF-8 bytes, as in Rust. "Characters" are Unicode scalar
## values (Rust's `char`), read with `std/unicode`.

import std/[strutils, unicode]
import ./ast

func convertStringEscapeChars*(str: string): string =
  ## Converts any escape sequences from the given string to their correct
  ## bytewise UTF-8 representation and returns the resulting string.
  ##
  ## The escapes are ASCII, so the walk goes byte by byte: a multi-byte
  ## character is copied unchanged, as Rust's walk over `char`s does.
  var i = 0
  while i < str.len:
    let c = str[i]
    inc i
    if c != '\\':
      result.add c
      continue
    if i >= str.len:
      break
    let next = str[i]
    inc i
    case next
    of 'u':
      # Check for Unicode escape sequence, e.g. \u{00012FF}
      if i >= str.len or str[i] != '{':
        # Invalid Unicode escape sequence
        result.add 'u'
        continue
      # Consume the left brace after peeking
      inc i
      var codepointStr = ""
      while i < str.len and str[i] in HexDigits:
        codepointStr.add str[i]
        inc i
      if codepointStr.len == 0 or i >= str.len or str[i] != '}':
        # Invalid Unicode escape sequence
        result.add "u{"
        result.add codepointStr
        continue
      # `u32::from_str_radix` then `char::from_u32`: too many digits, a
      # surrogate or a value past U+10FFFF are not a character.
      var codepoint = -1
      let digits = codepointStr.strip(trailing = false, chars = {'0'})
      if digits.len <= 8:
        let value = if digits.len == 0: 0'i64 else: fromHex[int64](digits)
        if value <= 0x10FFFF and value notin 0xD800'i64 .. 0xDFFF'i64:
          codepoint = int(value)
      if codepoint >= 0:
        # Consume the right brace after peeking
        inc i
        # Consider this codepoint's length instead of
        # that of the Unicode escape sequence itself
        result.add Rune(codepoint).toUTF8
      else:
        # Invalid Unicode escape sequence
        # (codepoint value not in base 16 or too large)
        result.add "u{"
        result.add codepointStr
    of 'n': result.add '\n'
    of 'r': result.add '\r'
    of 'f': result.add '\x0C'
    of 't': result.add '\t'
    of '"': result.add '"'
    of '\\': result.add '\\'
    else: result.add next

func toSnakeCase*(str: string): string =
  var isWordBoundary = true
  for rune in str.runes:
    if rune == Rune('_') or rune == Rune(' '):
      isWordBoundary = true
      continue
    elif rune.isUpper:
      isWordBoundary = true

    if isWordBoundary:
      # We don't want to push an underscore at the start of the string,
      # even if it starts with a capital letter or other delimiter.
      if result.len > 0:
        result.add '_'
      isWordBoundary = false
    # `char::to_ascii_lowercase`: only ASCII letters change.
    let text = $rune
    result.add (if text.len == 1: $text[0].toLowerAscii else: text)

func toUpperCamelCase*(str: string): string =
  var isWordBoundary = true
  for rune in str.runes:
    let text = $rune
    if text == "_":
      isWordBoundary = true
    elif isWordBoundary:
      result.add (if text.len == 1: $text[0].toUpperAscii else: text)
      isWordBoundary = false
    else:
      result.add text

func addUnit(bytes: var seq[byte], unit: uint32, size: int, endianness: ast.Endianness) =
  ## The `size` low bytes of `unit`, in the given order.
  for k in 0 ..< size:
    let shift = if endianness == enBig: 8 * (size - 1 - k) else: 8 * k
    bytes.add byte((unit shr shift) and 0xFF)

func stringToUtf16Bytes*(str: string, endianness: ast.Endianness): seq[byte] =
  for character in str.runes:
    let code = uint32(character)
    if code >= 0x10000:
      let rest = code - 0x10000
      result.addUnit(0xD800'u32 + (rest shr 10), 2, endianness)
      result.addUnit(0xDC00'u32 + (rest and 0x3FF), 2, endianness)
    else:
      result.addUnit(code, 2, endianness)

func stringToUtf32Bytes*(str: string, endianness: ast.Endianness): seq[byte] =
  for character in str.runes:
    result.addUnit(uint32(character), 4, endianness)

func lengthUtf16*(str: string): int =
  for character in str.runes:
    result += (if int32(character) >= 0x10000: 2 else: 1)

func lengthUtf32*(str: string): int =
  str.runeLen
