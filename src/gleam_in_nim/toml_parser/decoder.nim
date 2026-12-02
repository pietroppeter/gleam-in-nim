# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: Individual contributors of toml-rs
#
# Not a port of a Gleam file. Ported to Nim from the Rust crate toml_parser
# 1.1.3+spec-1.1.0 (toml-rs contributors, MIT OR Apache-2.0, used here under
# Apache-2.0), the version in the lock file of the reference compiler:
#   src/decoder/ws.rs, src/decoder/scalar.rs, src/decoder/string.rs,
#   src/source.rs (the `decode_*` methods of `Raw`)
# https://github.com/toml-rs/toml/tree/main/crates/toml_parser
#
# What differs from the crate (see also source.nim): a `&str` that is a
# piece of the raw text is a start index, or a start and an end, into
# `raw.raw`; Rust's `offset_from(raw)` is then that index. Errors are
# reported in the same order, with the same spans.

## Decode raw TOML values: check them, and write their value (unquoted,
## unescaped, without `_`) to an output string.
import std/[options, strutils, unicode]
import source, lexer

type
  IntegerRadix* = enum
    irDec, irHex, irOct, irBin

  ScalarKindKind* = enum
    skString, skBoolean, skDateTime, skFloat, skInteger
  ScalarKind* = object
    ## What a scalar value is, once decoded.
    case kind*: ScalarKindKind
    of skString, skDateTime, skFloat: discard
    of skBoolean: vBoolean*: bool
    of skInteger: vInteger*: IntegerRadix

func `==`*(a, b: ScalarKind): bool =
  if a.kind != b.kind: return false
  case a.kind
  of skBoolean: a.vBoolean == b.vBoolean
  of skInteger: a.vInteger == b.vInteger
  of skString, skDateTime, skFloat: true

func scalarString*(): ScalarKind = ScalarKind(kind: skString)
func scalarBoolean*(b: bool): ScalarKind = ScalarKind(kind: skBoolean, vBoolean: b)
func scalarDateTime*(): ScalarKind = ScalarKind(kind: skDateTime)
func scalarFloat*(): ScalarKind = ScalarKind(kind: skFloat)
func scalarInteger*(radix: IntegerRadix): ScalarKind = ScalarKind(kind: skInteger, vInteger: radix)

func description*(radix: IntegerRadix): string =
  case radix
  of irDec: "integer"
  of irHex: "hexadecimal"
  of irOct: "octal"
  of irBin: "binary"

func value*(radix: IntegerRadix): int =
  case radix
  of irDec: 10
  of irHex: 16
  of irOct: 8
  of irBin: 2

func invalidDescription*(radix: IntegerRadix): string =
  case radix
  of irDec: "invalid integer number"
  of irHex: "invalid hexadecimal number"
  of irOct: "invalid octal number"
  of irBin: "invalid binary number"

func validate(radix: IntegerRadix, c: Rune): bool =
  ## `IntegerRadix::validator`
  let i = c.int32
  case radix
  of irDec: i >= '0'.int32 and i <= '9'.int32
  of irHex: i < 128 and i.char in HexDigits
  of irOct: i >= '0'.int32 and i <= '7'.int32
  of irBin: i >= '0'.int32 and i <= '1'.int32

func description*(kind: ScalarKind): string =
  case kind.kind
  of skString: "string"
  of skBoolean: "boolean"
  of skDateTime: "date-time"
  of skFloat: "float"
  of skInteger: kind.vInteger.description

func invalidDescription*(kind: ScalarKind): string =
  case kind.kind
  of skString: "invalid string"
  of skBoolean: "invalid boolean"
  of skDateTime: "invalid date-time"
  of skFloat: "invalid float"
  of skInteger: kind.vInteger.invalidDescription

# --- decoder/ws.rs ----------------------------------------------------------

const
  NonAscii = {'\x80' .. '\xff'}
  NonEol = {'\x09', '\x20' .. '\x7E'} + NonAscii

proc decodeCommentImpl(raw: Raw, error: ErrorSink) =
  let s = raw.raw
  if s.len == 0 or s[0] != CommentStartSymbol:
    error(newParseError("missing comment start")
      .withContext(newSpan(0, raw.len))
      .withExpected([literal("#")])
      .withUnexpected(newSpan(0, 0)))
  for i, b in s:
    if b notin NonEol:
      error(newParseError("invalid comment character")
        .withContext(newSpan(0, raw.len))
        .withExpected([description("printable characters")])
        .withUnexpected(newSpan(i, i)))

proc decodeNewlineImpl(raw: Raw, error: ErrorSink) =
  if raw.raw == "\r":
    error(newParseError("carriage return must be followed by newline")
      .withContext(newSpan(0, raw.len))
      .withExpected([literal("\n")])
      .withUnexpected(newSpan(raw.len, raw.len)))

# --- decoder/scalar.rs ------------------------------------------------------

proc decodeInvalid(raw: Raw, output: var string, error: ErrorSink): ScalarKind
proc decodeSignPrefix(raw: Raw, value: int, output: var string, error: ErrorSink): ScalarKind
proc decodeZeroPrefix(value: int, signed: bool, raw: Raw, output: var string,
                      error: ErrorSink): ScalarKind
proc decodeDatetimeOrFloatOrInteger(value: int, raw: Raw, output: var string,
                                    error: ErrorSink): ScalarKind
proc ensureFloat(value: int, raw: Raw, error: ErrorSink): bool
proc decodeFloatOrInteger(stream: int, raw: Raw, kind: ScalarKind, output: var string,
                          error: ErrorSink): ScalarKind
proc decodeSymbol(raw: Raw, symbol: string, kind: ScalarKind, expected: openArray[Expected],
                  output: var string, error: ErrorSink): ScalarKind
proc decodeAs(raw: Raw, symbol: string, kind: ScalarKind, output: var string,
              error: ErrorSink): ScalarKind
proc decodeAsIs(raw: Raw, kind: ScalarKind, output: var string, error: ErrorSink): ScalarKind

func suffix(raw: Raw, at: int): string = raw.raw[at .. ^1]

proc decodeUnquotedScalar*(raw: Raw, output: var string, error: ErrorSink): ScalarKind =
  let s = raw.raw
  if s.len == 0:
    return decodeInvalid(raw, output, error)
  let first = s[0]
  if first notin Digits and ' ' in s:
    # Only datetimes can have a space
    return decodeInvalid(raw, output, error)
  case first
  of '+', '-':
    # number starts
    decodeSignPrefix(raw, 1, output, error)
  of '_':
    # Report as if they were numbers because its most likely a typo
    decodeDatetimeOrFloatOrInteger(0, raw, output, error)
  of '0':
    # Date/number starts
    decodeZeroPrefix(0, false, raw, output, error)
  of '1' .. '9':
    decodeDatetimeOrFloatOrInteger(0, raw, output, error)
  of '.':
    # Report as if they were numbers because its most likely a typo
    let kind = scalarFloat()
    if ensureFloat(0, raw, error): decodeFloatOrInteger(0, raw, kind, output, error)
    else: kind
  of 't', 'T':
    decodeSymbol(raw, "true", scalarBoolean(true), [literal("true")], output, error)
  of 'f', 'F':
    decodeSymbol(raw, "false", scalarBoolean(false), [literal("false")], output, error)
  of 'i', 'I':
    decodeSymbol(raw, "inf", scalarFloat(), [literal("inf")], output, error)
  of 'n', 'N':
    decodeSymbol(raw, "nan", scalarFloat(), [literal("nan")], output, error)
  else:
    decodeInvalid(raw, output, error)

proc decodeSignPrefix(raw: Raw, value: int, output: var string, error: ErrorSink): ScalarKind =
  let s = raw.raw
  var value = value
  var first: char
  while true:
    if value >= s.len:
      return decodeInvalid(raw, output, error)
    first = s[value]
    if first notin {'+', '-'}:
      break
    let start = value
    let stop = start + 1
    error(newParseError("redundant numeric sign")
      .withContext(newSpan(0, raw.len))
      .withExpected([])
      .withUnexpected(newSpan(start, stop)))
    value += 1
  case first
  of '_':
    decodeDatetimeOrFloatOrInteger(value, raw, output, error)
  of '0':
    decodeZeroPrefix(value, true, raw, output, error)
  of '1' .. '9':
    decodeDatetimeOrFloatOrInteger(value, raw, output, error)
  of '.':
    let kind = scalarFloat()
    if ensureFloat(0, raw, error): decodeFloatOrInteger(0, raw, kind, output, error)
    else: kind
  of 'i', 'I', 'n', 'N':
    let symbol = if first in {'i', 'I'}: "inf" else: "nan"
    let kind = scalarFloat()
    if raw.suffix(value) != symbol:
      let start = value
      let stop = s.len
      error(newParseError(kind.invalidDescription)
        .withContext(newSpan(0, raw.len))
        .withExpected([literal(symbol)])
        .withUnexpected(newSpan(start, stop)))
      decodeAs(raw, symbol, kind, output, error)
    else:
      decodeAsIs(raw, kind, output, error)
  else:
    decodeInvalid(raw, output, error)

proc ensureRadixedValue(value: int, raw: Raw, radix: IntegerRadix, error: ErrorSink): bool

proc decodeZeroPrefix(value: int, signed: bool, raw: Raw, output: var string,
                      error: ErrorSink): ScalarKind =
  let s = raw.raw
  if s.len - value == 1:
    let kind = scalarInteger(irDec)
    # No extra validation needed
    return decodeFloatOrInteger(0, raw, kind, output, error)
  let radixByte = s[value + 1]
  case radixByte
  of 'x', 'X', 'o', 'O', 'b', 'B', 'd', 'D':
    if ' ' in raw.suffix(value):
      # Only datetimes can have a space
      return decodeInvalid(raw, output, error)
    if signed:
      error(newParseError("integers with a radix cannot be signed")
        .withContext(newSpan(0, raw.len))
        .withExpected([])
        .withUnexpected(newSpan(0, 1)))
    let radix = case radixByte
      of 'x', 'X': irHex
      of 'o', 'O': irOct
      of 'b', 'B': irBin
      else: irDec
    if radix == irDec:
      error(newParseError("redundant integer number prefix")
        .withContext(newSpan(0, raw.len))
        .withExpected([])
        .withUnexpected(newSpan(0, 2)))
    elif radixByte in {'X', 'O', 'B'}:
      let start = value
      let stop = start + 2
      let prefix = case radix
        of irHex: "0x"
        of irOct: "0o"
        of irBin: "0b"
        of irDec: ""
      error(newParseError("radix must be lowercase")
        .withContext(newSpan(0, raw.len))
        .withExpected([literal(prefix)])
        .withUnexpected(newSpan(start, stop)))
    let kind = scalarInteger(radix)
    let stream = value + 2
    if ensureRadixedValue(stream, raw, radix, error):
      decodeFloatOrInteger(stream, raw, kind, output, error)
    else:
      kind
  else:
    decodeDatetimeOrFloatOrInteger(value, raw, output, error)

proc ensureNoLeadingZero(value: int, raw: Raw, error: ErrorSink): bool

func isFloat(s: string, at: int): bool =
  for i in at ..< s.len:
    if s[i] in {'.', 'e', 'E'}: return true
  false

proc decodeDatetimeOrFloatOrInteger(value: int, raw: Raw, output: var string,
                                    error: ErrorSink): ScalarKind =
  let s = raw.raw
  var digitEnd = value
  while digitEnd < s.len and s[digitEnd] in Digits: inc digitEnd
  if digitEnd == s.len:
    let kind = scalarInteger(irDec)
    if ensureNoLeadingZero(value, raw, error):
      return decodeFloatOrInteger(0, raw, kind, output, error)
    else:
      return kind

  let rest = digitEnd
  if s[rest] in {'-', ':'}:
    decodeAsIs(raw, scalarDateTime(), output, error)
  elif ' ' in raw.suffix(rest):
    decodeInvalid(raw, output, error)
  elif s.isFloat(rest):
    let kind = scalarFloat()
    if ensureFloat(value, raw, error):
      decodeFloatOrInteger(0, raw, kind, output, error)
    else:
      kind
  elif s[rest] == '_':
    let kind = scalarInteger(irDec)
    if ensureNoLeadingZero(value, raw, error):
      decodeFloatOrInteger(0, raw, kind, output, error)
    else:
      kind
  else:
    decodeInvalid(raw, output, error)

proc ensureDecUint(value: var int, raw: Raw, zeroPrefix: bool,
                   invalidDescription: string, error: ErrorSink): bool

proc ensureFloat(value: int, raw: Raw, error: ErrorSink): bool =
  let s = raw.raw
  var value = value
  var isValid = true

  isValid = ensureDecUint(value, raw, false, "invalid mantissa", error) and isValid

  if value < s.len and s[value] == '.':
    inc value
    isValid = ensureDecUint(value, raw, true, "invalid fraction", error) and isValid

  if value < s.len and s[value] in {'e', 'E'}:
    inc value
    if value < s.len and s[value] in {'+', '-'}:
      inc value
    isValid = ensureDecUint(value, raw, true, "invalid exponent", error) and isValid

  if value < s.len:
    let start = value
    let stop = raw.len
    error(newParseError(scalarFloat().invalidDescription)
      .withContext(newSpan(0, raw.len))
      .withExpected([])
      .withUnexpected(newSpan(start, stop)))
    isValid = false

  isValid

proc ensureDecUint(value: var int, raw: Raw, zeroPrefix: bool,
                   invalidDescription: string, error: ErrorSink): bool =
  let s = raw.raw
  var isValid = true

  let start = value
  var digitCount = 0
  while value < s.len:
    let current = s[value]
    if current in Digits:
      digitCount += 1
    elif current == '_':
      discard
    else:
      break
    inc value

  if digitCount == 0:
    error(newParseError(invalidDescription)
      .withContext(newSpan(0, raw.len))
      .withExpected([description("digits")])
      .withUnexpected(newSpan(start, start)))
    isValid = false
  elif digitCount == 1:
    discard
  elif s[start] == '0' and not zeroPrefix:
    error(newParseError("unexpected leading zero")
      .withContext(newSpan(0, raw.len))
      .withExpected([])
      .withUnexpected(newSpan(start, start + 1)))
    isValid = false

  isValid

proc ensureNoLeadingZero(value: int, raw: Raw, error: ErrorSink): bool =
  result = true
  if value < raw.len and raw.raw[value] == '0':
    error(newParseError("unexpected leading zero")
      .withContext(newSpan(0, raw.len))
      .withExpected([])
      .withUnexpected(newSpan(value, value + 1)))
    result = false

proc ensureRadixedValue(value: int, raw: Raw, radix: IntegerRadix, error: ErrorSink): bool =
  let s = raw.raw
  var isValid = true

  var value = value
  if value < s.len and s[value] in {'+', '-'}:
    let pos = s.find({'+', '-'})
    error(newParseError("unexpected sign")
      .withContext(newSpan(0, raw.len))
      .withExpected([])
      .withUnexpected(newSpan(pos, pos + 1)))
    isValid = false
    inc value

  var index = value
  while index < s.len:
    let c = s.runeAt(index)
    if not radix.validate(c) and c != Rune('_'):
      let pos = index
      error(newParseError(radix.invalidDescription)
        .withContext(newSpan(0, raw.len))
        .withUnexpected(newSpan(pos, pos)))
      isValid = false
    index += s.runeLenAt(index)

  isValid

func isAnyDigit(b: char, kind: ScalarKind): bool =
  if kind == scalarFloat(): b in Digits
  else: b in HexDigits

proc decodeFloatOrInteger(stream: int, raw: Raw, kind: ScalarKind, output: var string,
                          error: ErrorSink): ScalarKind =
  let s = raw.raw
  output.setLen 0

  const underscore = "_"

  var stream = stream
  let streamStart = stream
  while stream < s.len:
    let sepPos = s.find('_', stream)
    let sepStart = if sepPos < 0: s.len - stream else: sepPos - stream

    let partStart = stream
    let partEnd = partStart + sepStart
    stream = partEnd

    if sepPos >= 0:
      stream += underscore.len

      var isInvalidSep = false
      if sepStart >= 1:
        let lastByte = s[partStart + sepStart - 1]
        if not isAnyDigit(lastByte, kind):
          isInvalidSep = true
      elif partStart == streamStart:
        isInvalidSep = true

      if stream < s.len:
        if not isAnyDigit(s[stream], kind):
          isInvalidSep = true
      else:
        isInvalidSep = true

      if isInvalidSep:
        let start = partEnd
        let stop = start + underscore.len
        error(newParseError("`_` may only go between digits")
          .withContext(newSpan(0, raw.len))
          .withExpected([])
          .withUnexpected(newSpan(stop - underscore.len, stop)))

    output.add s[partStart ..< partEnd]

  kind

proc decodeAsIs(raw: Raw, kind: ScalarKind, output: var string, error: ErrorSink): ScalarKind =
  decodeAs(raw, raw.raw, kind, output, error)

proc decodeAs(raw: Raw, symbol: string, kind: ScalarKind, output: var string,
              error: ErrorSink): ScalarKind =
  output.setLen 0
  output.add symbol
  kind

proc decodeSymbol(raw: Raw, symbol: string, kind: ScalarKind, expected: openArray[Expected],
                  output: var string, error: ErrorSink): ScalarKind =
  if raw.raw != symbol:
    if ' ' in raw.raw:
      return decodeInvalid(raw, output, error)
    else:
      error(newParseError(kind.invalidDescription)
        .withContext(newSpan(0, raw.len))
        .withExpected(expected)
        .withUnexpected(newSpan(0, raw.len)))
  decodeAs(raw, symbol, kind, output, error)

proc decodeInvalid(raw: Raw, output: var string, error: ErrorSink): ScalarKind =
  let s = raw.raw
  if s.endsWith("'''"):
    error(newParseError("missing opening quote")
      .withContext(newSpan(0, raw.len))
      .withExpected([literal("'''")])
      .withUnexpected(newSpan(0, 0)))
  elif s.endsWith("\"\"\""):
    # upstream calls `with_expected` twice: the second wins
    error(newParseError("missing opening quote")
      .withContext(newSpan(0, raw.len))
      .withExpected([description("multi-line basic string")])
      .withExpected([literal("\"\"\"")])
      .withUnexpected(newSpan(0, 0)))
  elif s.endsWith("'"):
    error(newParseError("missing opening quote")
      .withContext(newSpan(0, raw.len))
      .withExpected([literal("'")])
      .withUnexpected(newSpan(0, 0)))
  elif s.endsWith("\""):
    error(newParseError("missing opening quote")
      .withContext(newSpan(0, raw.len))
      .withExpected([literal("\"")])
      .withUnexpected(newSpan(0, 0)))
  else:
    error(newParseError("string values must be quoted")
      .withContext(newSpan(0, raw.len))
      .withExpected([description("literal string")])
      .withUnexpected(newSpan(0, raw.len)))

  output.setLen 0
  output.add s
  scalarString()

# --- decoder/string.rs ------------------------------------------------------

const
  LiteralChar = {'\x09', '\x20' .. '\x26', '\x28' .. '\x7E'} + NonAscii
  BasicUnescaped = Wschar + {'\x21', '\x23' .. '\x5B', '\x5D' .. '\x7E'} + NonAscii
  HexDig = {'0' .. '9', 'A' .. 'F', 'a' .. 'f'}
  ReplacementChar = Rune(0xFFFD)
  ExpectedUnquoted = [description("letters"), description("numbers"), literal("-"), literal("_")]
  UnquotedChar = {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '-', '_'}

proc decodeLiteralString*(raw: Raw, output: var string, error: ErrorSink) =
  const InvalidString = "invalid literal string"
  output.setLen 0

  let s = raw.raw
  var a = 0
  var b = s.len
  if a < b and s[a] == Apostrophe:
    inc a
  else:
    error(newParseError(InvalidString)
      .withContext(newSpan(0, raw.len))
      .withExpected([literal("'")])
      .withUnexpected(newSpan(0, 0)))
  if a < b and s[b - 1] == Apostrophe:
    dec b
  else:
    error(newParseError(InvalidString)
      .withContext(newSpan(0, raw.len))
      .withExpected([literal("'")])
      .withUnexpected(newSpan(raw.len, raw.len)))

  for i in a ..< b:
    if s[i] notin LiteralChar:
      error(newParseError(InvalidString)
        .withContext(newSpan(0, raw.len))
        .withExpected([description("non-single-quote visible characters")])
        .withUnexpected(newSpan(i, i)))

  output.add s[a ..< b]

func stripStartNewline(s: string, a: int): int =
  if a < s.len and s[a] == '\n': a + 1
  elif a + 1 < s.len and s[a] == '\r' and s[a + 1] == '\n': a + 2
  else: a

func hasSuffixAt(s: string, a, b: int, suffix: string): bool =
  ## Whether `s[a ..< b]` ends with `suffix`.
  b - a >= suffix.len and s[b - suffix.len ..< b] == suffix

proc decodeMlLiteralString*(raw: Raw, output: var string, error: ErrorSink) =
  const InvalidString = "invalid multi-line literal string"
  output.setLen 0

  let s = raw.raw
  var a = 0
  var b = s.len
  if s.hasSuffixAt(0, MlLiteralStringDelim.len.min(s.len), MlLiteralStringDelim):
    a = MlLiteralStringDelim.len
  else:
    error(newParseError(InvalidString)
      .withContext(newSpan(0, raw.len))
      .withExpected([literal("'")])
      .withUnexpected(newSpan(0, 0)))
  a = s.stripStartNewline(a)
  if s.hasSuffixAt(a, b, MlLiteralStringDelim):
    b -= MlLiteralStringDelim.len
  else:
    error(newParseError(InvalidString)
      .withContext(newSpan(0, raw.len))
      .withExpected([literal("'")])
      .withUnexpected(newSpan(raw.len, raw.len)))
    while b > a and s[b - 1] == '\'': dec b

  for i in a ..< b:
    let c = s[i]
    if c == '\'' or c == '\n':
      discard
    elif c == '\r':
      if not (i + 1 < b and s[i + 1] == '\n'):
        let offset = i + 1
        error(newParseError("carriage return must be followed by newline")
          .withContext(newSpan(0, raw.len))
          .withExpected([literal("\n")])
          .withUnexpected(newSpan(offset, offset)))
    elif c notin LiteralChar:
      error(newParseError(InvalidString)
        .withContext(newSpan(0, raw.len))
        .withExpected([description("non-single-quote characters")])
        .withUnexpected(newSpan(i, i)))

  output.add s[a ..< b]

proc basicUnescaped(s: string, pos: var int, stop: int, chars: set[char]): (int, int) =
  ## Advance `pos` over the bytes in `chars`, up to `stop`; the span read.
  let start = pos
  while pos < stop and s[pos] in chars: inc pos
  (start, pos)

proc basicInvalid(s: string, pos: var int, stop: int, chars: set[char]): (int, int) =
  ## Advance `pos` up to the first byte in `chars`.
  let start = pos
  while pos < stop and s[pos] notin chars: inc pos
  (start, pos)

proc hexescape(s: string, pos: var int, stop: int, numDigits: int, raw: Raw,
               error: ErrorSink): Rune =
  var offset = 0
  while pos + offset < stop and s[pos + offset] in HexDig: inc offset
  offset = min(offset, numDigits)
  let valueStart = pos
  pos += offset

  if offset != numDigits:
    error(newParseError("too few unicode value digits")
      .withContext(newSpan(0, raw.len))
      .withExpected([description("unicode hexadecimal value")])
      .withUnexpected(newSpan(pos, pos)))
    return ReplacementChar

  let value = parseHexInt(s[valueStart ..< pos])
  # `char::from_u32`: not a surrogate, not past the last code point
  if value > 0x10FFFF or (value >= 0xD800 and value <= 0xDFFF):
    error(newParseError("invalid value")
      .withContext(newSpan(0, raw.len))
      .withExpected([description("unicode hexadecimal value")])
      .withUnexpected(newSpan(valueStart, valueStart)))
    return ReplacementChar

  Rune(value)

proc escapeSeqChar(s: string, pos: var int, stop: int, raw: Raw, error: ErrorSink): Rune =
  const ExpectedEscapes = [
    literal("b"), literal("e"), literal("f"), literal("n"), literal("r"),
    literal("\\"), literal("\""), literal("x"), literal("u"), literal("U")]

  let start = pos
  if pos >= stop:
    error(newParseError("missing escaped value")
      .withContext(newSpan(0, raw.len))
      .withExpected(ExpectedEscapes)
      .withUnexpected(newSpan(pos, pos)))
    return Rune('\\')
  let id = s[pos]
  pos += s.runeLenAt(pos)
  case id
  of 'b': Rune(0x8)
  of 'e': Rune(0x1b)
  of 'f': Rune(0xc)
  of 'n': Rune('\n')
  of 'r': Rune('\r')
  of 't': Rune('\t')
  of 'x': hexescape(s, pos, stop, 2, raw, error)
  of 'u': hexescape(s, pos, stop, 4, raw, error)
  of 'U': hexescape(s, pos, stop, 8, raw, error)
  of '\\': Rune('\\')
  of '"': Rune('"')
  else:
    pos = start
    error(newParseError("missing escaped value")
      .withContext(newSpan(0, raw.len))
      .withExpected(ExpectedEscapes)
      .withUnexpected(newSpan(pos, pos)))
    Rune('\\')

proc decodeBasicString*(raw: Raw, output: var string, error: ErrorSink) =
  const InvalidString = "invalid basic string"
  output.setLen 0

  let s = raw.raw
  var a = 0
  var b = s.len
  if a < b and s[a] == QuotationMark:
    inc a
  else:
    error(newParseError(InvalidString)
      .withContext(newSpan(0, raw.len))
      .withExpected([literal("\"")])
      .withUnexpected(newSpan(0, 0)))
  if a < b and s[b - 1] == QuotationMark:
    dec b
  else:
    error(newParseError(InvalidString)
      .withContext(newSpan(0, raw.len))
      .withExpected([literal("\"")])
      .withUnexpected(newSpan(raw.len, raw.len)))

  var pos = a
  var (x, y) = basicUnescaped(s, pos, b, BasicUnescaped)
  output.add s[x ..< y]
  while pos < b:
    if s[pos] == '\\':
      inc pos
      output.add escapeSeqChar(s, pos, b, raw, error)
    else:
      let (start, stop) = basicInvalid(s, pos, b, BasicUnescaped + {Escape})
      error(newParseError(InvalidString)
        .withContext(newSpan(0, raw.len))
        .withExpected([description("non-double-quote visible characters"), literal("\\")])
        .withUnexpected(newSpan(start, stop)))
      output.add s[start ..< stop]

    (x, y) = basicUnescaped(s, pos, b, BasicUnescaped)
    output.add s[x ..< y]

proc mlbEscapedNl(s: string, pos: var int, stop: int, raw: Raw, error: ErrorSink) =
  const InvalidString = "invalid multi-line basic string"
  while pos < stop and s[pos] in Wschar: inc pos

  let start = pos
  let next = if pos < stop: s[pos] else: '\0'
  if pos < stop and next == '\n':
    inc pos
  elif pos < stop and next == '\r':
    inc pos
    if pos < stop and s[pos] == '\n':
      inc pos
    else:
      error(newParseError("carriage return must be followed by newline")
        .withContext(newSpan(0, raw.len))
        .withExpected([literal("\n")])
        .withUnexpected(newSpan(pos, pos)))
  else:
    pos = start
    error(newParseError(InvalidString)
      .withContext(newSpan(0, raw.len))
      .withExpected([literal("\n")])
      .withUnexpected(newSpan(pos, pos)))

  while true:
    let startOffset = pos
    while pos < stop and s[pos] in Wschar + {'\n'}: inc pos
    if pos < stop and s[pos] == '\r':
      var offset: int
      if pos + 1 < stop and s[pos + 1] == '\n':
        offset = 2
      else:
        let start = pos + 1
        error(newParseError("carriage return must be followed by newline")
          .withContext(newSpan(0, raw.len))
          .withExpected([literal("\n")])
          .withUnexpected(newSpan(start, start)))
        offset = 1
      pos += offset
    if startOffset == pos:
      break

proc decodeMlBasicString*(raw: Raw, output: var string, error: ErrorSink) =
  ## Upstream does not clear the output first, unlike the other decoders.
  const InvalidString = "invalid multi-line basic string"

  let s = raw.raw
  var a = 0
  var b = s.len
  if s.hasSuffixAt(0, MlBasicStringDelim.len.min(s.len), MlBasicStringDelim):
    a = MlBasicStringDelim.len
  else:
    error(newParseError(InvalidString)
      .withContext(newSpan(0, raw.len))
      .withExpected([literal("\"")])
      .withUnexpected(newSpan(0, 0)))
  a = s.stripStartNewline(a)
  if s.hasSuffixAt(a, b, MlBasicStringDelim):
    b -= MlBasicStringDelim.len
  else:
    error(newParseError(InvalidString)
      .withContext(newSpan(0, raw.len))
      .withExpected([literal("\"")])
      .withUnexpected(newSpan(raw.len, raw.len)))

  const MlbUnescaped = BasicUnescaped + {'"', '\n'}
  var pos = a
  var (x, y) = basicUnescaped(s, pos, b, MlbUnescaped)
  output.add s[x ..< y]
  while pos < b:
    if s[pos] == '\\':
      inc pos
      if pos < b and s[pos] in Wschar + {'\r', '\n'}:
        mlbEscapedNl(s, pos, b, raw, error)
      else:
        output.add escapeSeqChar(s, pos, b, raw, error)
    elif s[pos] == '\r':
      var offset: int
      if pos + 1 < b and s[pos + 1] == '\n':
        offset = 2
      else:
        let start = pos + 1
        error(newParseError("carriage return must be followed by newline")
          .withContext(newSpan(0, raw.len))
          .withExpected([literal("\n")])
          .withUnexpected(newSpan(start, start)))
        offset = 1
      output.add s[pos ..< pos + offset]
      pos += offset
    else:
      let (start, stop) = basicInvalid(s, pos, b, MlbUnescaped + {Escape, '\r'})
      error(newParseError(InvalidString)
        .withContext(newSpan(0, raw.len))
        .withExpected([literal("\\"), description("characters")])
        .withUnexpected(newSpan(start, stop)))
      output.add s[start ..< stop]

    (x, y) = basicUnescaped(s, pos, b, MlbUnescaped)
    output.add s[x ..< y]

proc decodeUnquotedKey*(raw: Raw, output: var string, error: ErrorSink) =
  let s = raw.raw

  if s.len == 0:
    error(newParseError("unquoted keys cannot be empty")
      .withContext(newSpan(0, s.len))
      .withExpected(ExpectedUnquoted)
      .withUnexpected(newSpan(0, s.len)))

  var span = none((int, int))
  for i, b in s:
    if b in UnquotedChar: continue
    if span.isSome:
      let (start, stop) = span.get
      if i == stop:
        span = some((start, i + 1))
      else:
        error(newParseError("invalid unquoted key")
          .withContext(newSpan(0, s.len))
          .withExpected(ExpectedUnquoted)
          .withUnexpected(newSpan(start, stop)))
        span = some((i, i + 1))
    else:
      span = some((i, i + 1))
  if span.isSome:
    let (start, stop) = span.get
    error(newParseError("invalid unquoted key")
      .withContext(newSpan(0, s.len))
      .withExpected(ExpectedUnquoted)
      .withUnexpected(newSpan(start, stop)))

  output.add s

# --- source.rs: the decoders of Raw -----------------------------------------

proc decodeKey*(raw: Raw, output: var string, error: ErrorSink) =
  ## Process an unquoted or quoted key: check it, and write its value.
  let error = error.rebased(raw.span.start)
  if raw.encoding.isNone:
    decodeUnquotedKey(raw, output, error)
    return
  case raw.encoding.get
  of enLiteralString:
    decodeLiteralString(raw, output, error)
  of enBasicString:
    decodeBasicString(raw, output, error)
  of enMlLiteralString:
    error(newParseError("keys cannot be multi-line literal strings")
      .withExpected([description("basic string"), description("literal string")])
      .withUnexpected(newSpan(0, raw.len)))
    decodeMlLiteralString(raw, output, error)
  of enMlBasicString:
    error(newParseError("keys cannot be multi-line basic strings")
      .withExpected([description("basic string"), description("literal string")])
      .withUnexpected(newSpan(0, raw.len)))
    decodeMlBasicString(raw, output, error)

proc decodeScalar*(raw: Raw, output: var string, error: ErrorSink): ScalarKind =
  ## Process a scalar value: check it, write its value, and say what it is.
  let error = error.rebased(raw.span.start)
  if raw.encoding.isNone:
    return decodeUnquotedScalar(raw, output, error)
  case raw.encoding.get
  of enLiteralString: decodeLiteralString(raw, output, error)
  of enBasicString: decodeBasicString(raw, output, error)
  of enMlLiteralString: decodeMlLiteralString(raw, output, error)
  of enMlBasicString: decodeMlBasicString(raw, output, error)
  scalarString()

proc decodeWhitespace*(raw: Raw, error: ErrorSink) =
  ## whitespace is always valid
  discard

proc decodeComment*(raw: Raw, error: ErrorSink) =
  decodeCommentImpl(raw, error.rebased(raw.span.start))

proc decodeNewline*(raw: Raw, error: ErrorSink) =
  decodeNewlineImpl(raw, error.rebased(raw.span.start))
