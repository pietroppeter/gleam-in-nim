# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: Individual contributors of toml-rs
#
# Not a port of a Gleam file. Ported to Nim from the Rust crate toml_datetime
# 1.1.1+spec-1.1.0 (toml-rs contributors, MIT OR Apache-2.0, used here under
# Apache-2.0), the version in the lock file of the reference compiler:
#   src/datetime.rs (the types, `Display`, `FromStr` and its error)
# https://github.com/toml-rs/toml/tree/main/crates/toml_datetime
#
# What differs from the crate (decision 0015): `FromStr` is `parseDatetime`,
# which returns the error instead of a `Result`; the serde parts are not
# ported. The crate's `?` on an error is an early `return` here.

## A parsed TOML datetime value: a date, a time, an offset, or some of them.
import std/[options, strutils]

type
  Date* = object
    ## A parsed TOML date value
    year*: uint16
    month*: uint8
    day*: uint8

  Time* = object
    ## A parsed TOML time value
    hour*: uint8
    minute*: uint8
    second*: Option[uint8]
    nanosecond*: Option[uint32]

  OffsetKind* = enum
    okZ, okCustom
  OffsetCustom* = object
    minutes*: int16
  Offset* = object
    ## A parsed TOML time offset
    case kind*: OffsetKind
    of okZ: discard
    of okCustom: vCustom*: OffsetCustom

  Datetime* = object
    ## A parsed TOML datetime value
    date*: Option[Date]
    time*: Option[Time]
    offset*: Option[Offset]

  DatetimeParseError* = object
    ## Error returned from parsing a `Datetime` in the `FromStr` implementation.
    what: Option[string]
    expected: Option[string]

func `$`*(d: Date): string =
  align($d.year, 4, '0') & "-" & align($d.month, 2, '0') & "-" & align($d.day, 2, '0')

func `$`*(t: Time): string =
  result = align($t.hour, 2, '0') & ":" & align($t.minute, 2, '0')
  var second = t.second
  if second.isNone and t.nanosecond.isSome: second = some(0'u8)
  if second.isSome:
    result.add ":" & align($second.get, 2, '0')
  if t.nanosecond.isSome:
    var s = align($t.nanosecond.get, 9, '0')
    s = s.strip(leading = false, trailing = true, chars = {'0'})
    if s.len == 0: s = "0"
    result.add "." & s

func `$`*(o: Offset): string =
  case o.kind
  of okZ: "Z"
  of okCustom:
    var minutes = o.vCustom.minutes.int
    var sign = '+'
    if minutes < 0:
      minutes = -minutes
      sign = '-'
    let hours = minutes div 60
    let mins = minutes mod 60
    sign & align($hours, 2, '0') & ":" & align($mins, 2, '0')

func `$`*(d: Datetime): string =
  if d.date.isSome: result.add $d.date.get
  if d.time.isSome:
    if d.date.isSome: result.add "T"
    result.add $d.time.get
  if d.offset.isSome: result.add $d.offset.get

func `$`*(e: DatetimeParseError): string =
  if e.what.isSome: result = "invalid " & e.what.get
  else: result = "invalid datetime"
  if e.expected.isSome: result.add ", expected " & e.expected.get

func newError(): DatetimeParseError = DatetimeParseError()
func what(e: DatetimeParseError, what: string): DatetimeParseError =
  result = e
  result.what = some(what)
func expected(e: DatetimeParseError, expected: string): DatetimeParseError =
  result = e
  result.expected = some(expected)

type
  TokenKind = enum
    tkDigits, tkDash, tkColon, tkDot, tkT, tkSpace, tkZ, tkPlus, tkUnknown
  Token = object
    kind: TokenKind
    raw: string
  Lexer = object
    stream: string
    pos: int

proc next(l: var Lexer, token: var Token): bool =
  if l.pos >= l.stream.len: return false
  var kind: TokenKind
  var stop = l.pos + 1
  case l.stream[l.pos]
  of '0' .. '9':
    kind = tkDigits
    while stop < l.stream.len and l.stream[stop] in Digits: inc stop
  of '-': kind = tkDash
  of ':': kind = tkColon
  of 'T', 't': kind = tkT
  of ' ': kind = tkSpace
  of 'Z', 'z': kind = tkZ
  of '+': kind = tkPlus
  of '.': kind = tkDot
  else:
    kind = tkUnknown
    stop = l.stream.len
  token = Token(kind: kind, raw: l.stream[l.pos ..< stop])
  l.pos = stop
  true

proc peekKind(l: Lexer): Option[TokenKind] =
  ## `lexer.clone().next().map(|t| t.kind)`
  var copy = l
  var t: Token
  if copy.next(t): some(t.kind) else: none(TokenKind)

proc unknown(l: var Lexer): bool =
  ## Whether input is left.
  result = l.pos < l.stream.len
  l.pos = l.stream.len

func sToNanoseconds(input: string): uint32 =
  for i, b in input:
    doAssert b in Digits, "invalid nanoseconds " & input
    if i < 9:
      var p = 1'u32
      for _ in 0 ..< 8 - i: p *= 10
      result += p * uint32(ord(b) - ord('0'))

proc parseDatetime*(date: string, error: var Option[DatetimeParseError]): Datetime =
  ## `Datetime::from_str`: `error` is set when `date` is not a datetime.
  template fail(e: DatetimeParseError) =
    error = some(e)
    return

  var lexer = Lexer(stream: date)
  var digits, sep: Token
  if not lexer.next(digits): fail newError().expected("year or hour")
  if digits.kind != tkDigits: fail newError().expected("year or hour")
  if not lexer.next(sep): fail newError().expected("`-` (YYYY-MM) or `:` (HH:MM)")
  case sep.kind
  of tkDash:
    let year = digits
    var month, day: Token
    if not lexer.next(month): fail newError().what("date").expected("month")
    if month.kind != tkDigits: fail newError().what("date").expected("month")
    if not lexer.next(sep): fail newError().what("date").expected("`-` (MM-DD)")
    if sep.kind != tkDash: fail newError().what("date").expected("`-` (MM-DD)")
    if not lexer.next(day): fail newError().what("date").expected("day")
    if day.kind != tkDigits: fail newError().what("date").expected("day")

    if year.raw.len != 4: fail newError().what("date").expected("a four-digit year (YYYY)")
    if month.raw.len != 2: fail newError().what("date").expected("a two-digit month (MM)")
    if day.raw.len != 2: fail newError().what("date").expected("a two-digit day (DD)")
    let d = Date(year: uint16(parseInt(year.raw)), month: uint8(parseInt(month.raw)),
                 day: uint8(parseInt(day.raw)))
    if d.month < 1 or d.month > 12:
      fail newError().what("date").expected("month between 01 and 12")
    let isLeapYear = (d.year mod 4 == 0) and ((d.year mod 100 != 0) or (d.year mod 400 == 0))
    var maxDays: uint8
    var expectedDay: string
    if d.month == 2 and isLeapYear: (maxDays, expectedDay) = (29'u8, "day between 01 and 29")
    elif d.month == 2: (maxDays, expectedDay) = (28'u8, "day between 01 and 28")
    elif d.month in {4'u8, 6, 9, 11}: (maxDays, expectedDay) = (30'u8, "day between 01 and 30")
    else: (maxDays, expectedDay) = (31'u8, "day between 01 and 31")
    if d.day < 1 or d.day > maxDays:
      fail newError().what("date").expected(expectedDay)
    result.date = some(d)
  of tkColon:
    lexer = Lexer(stream: date)
  of tkDigits, tkDot, tkT, tkSpace, tkZ, tkPlus, tkUnknown:
    fail newError().expected("`-` (YYYY-MM) or `:` (HH:MM)")

  # Next parse the "partial-time" if available
  var partialTime: bool
  if result.date.isSome:
    var t: Token
    if lexer.next(t):
      if t.kind in {tkT, tkSpace}: partialTime = true
      else: fail newError().what("date-time").expected("`T` between date and time")
    else:
      partialTime = false
  else:
    partialTime = result.date.isNone

  if partialTime:
    var hour, minute: Token
    if not lexer.next(hour): fail newError().what("time").expected("hour")
    if hour.kind != tkDigits: fail newError().what("time").expected("hour")
    if not lexer.next(sep): fail newError().what("time").expected("`:` (HH:MM)")
    if sep.kind != tkColon: fail newError().what("time").expected("`:` (HH:MM)")
    if not lexer.next(minute): fail newError().what("time").expected("minute")
    if minute.kind != tkDigits: fail newError().what("time").expected("minute")
    var second = none(Token)
    if lexer.peekKind == some(tkColon):
      discard lexer.next(sep)
      var s: Token
      if not lexer.next(s): fail newError().what("time").expected("second")
      if s.kind != tkDigits: fail newError().what("time").expected("second")
      second = some(s)
    var nanosecond = none(Token)
    if second.isSome and lexer.peekKind == some(tkDot):
      discard lexer.next(sep)
      var n: Token
      if not lexer.next(n): fail newError().what("time").expected("nanosecond")
      if n.kind != tkDigits: fail newError().what("time").expected("nanosecond")
      nanosecond = some(n)

    if hour.raw.len != 2: fail newError().what("time").expected("a two-digit hour (HH)")
    if minute.raw.len != 2: fail newError().what("time").expected("a two-digit minute (MM)")
    if second.isSome and second.get.raw.len != 2:
      fail newError().what("time").expected("a two-digit second (SS)")

    var time = Time(hour: uint8(parseInt(hour.raw)), minute: uint8(parseInt(minute.raw)))
    if second.isSome: time.second = some(uint8(parseInt(second.get.raw)))
    if nanosecond.isSome: time.nanosecond = some(sToNanoseconds(nanosecond.get.raw))

    if time.hour > 23: fail newError().what("time").expected("hour between 00 and 23")
    if time.minute > 59: fail newError().what("time").expected("minute between 00 and 59")
    # 00-58, 00-59, 00-60 based on leap second rules
    if time.second.get(0) > 60: fail newError().what("time").expected("second between 00 and 60")
    if time.nanosecond.get(0) > 999_999_999'u32:
      fail newError().what("time").expected("nanoseconds overflowed")
    result.time = some(time)

  # And finally, parse the offset
  if result.date.isSome and result.time.isSome:
    var t: Token
    if lexer.next(t):
      if t.kind == tkZ:
        result.offset = some(Offset(kind: okZ))
      elif t.kind in {tkPlus, tkDash}:
        let sign = if t.kind == tkPlus: 1 else: -1
        var hours, minutes: Token
        if not lexer.next(hours): fail newError().what("offset").expected("hour")
        if hours.kind != tkDigits: fail newError().what("offset").expected("hour")
        if not lexer.next(sep): fail newError().what("offset").expected("`:` (HH:MM)")
        if sep.kind != tkColon: fail newError().what("offset").expected("`:` (HH:MM)")
        if not lexer.next(minutes): fail newError().what("offset").expected("minute")
        if minutes.kind != tkDigits: fail newError().what("offset").expected("minute")
        if hours.raw.len != 2: fail newError().what("offset").expected("a two-digit hour (HH)")
        if minutes.raw.len != 2: fail newError().what("offset").expected("a two-digit minute (MM)")
        let h = parseInt(hours.raw)
        let m = parseInt(minutes.raw)
        if h > 23: fail newError().what("offset").expected("hours between 00 and 23")
        if m > 59: fail newError().what("offset").expected("minutes between 00 and 59")
        let totalMinutes = sign * (h * 60 + m)
        if totalMinutes < -24 * 60 or totalMinutes > 24 * 60:
          fail newError().what("offset")
        result.offset = some(Offset(kind: okCustom, vCustom: OffsetCustom(minutes: int16(totalMinutes))))
      else:
        fail newError().what("offset").expected("`Z`, +OFFSET, -OFFSET")

  # Return an error if we didn't hit eof, otherwise return our parsed date
  if lexer.unknown():
    fail newError()
