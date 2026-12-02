# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: Individual contributors of toml-rs
#
# Not a port of a Gleam file. Ported to Nim from the Rust crate toml_parser
# 1.1.3+spec-1.1.0 (toml-rs contributors, MIT OR Apache-2.0, used here under
# Apache-2.0), the version in the lock file of the reference compiler:
#   src/lexer/mod.rs
# https://github.com/toml-rs/toml/tree/main/crates/toml_parser
#
# What differs from the crate: winnow's `LocatingSlice` is an index into the
# input (`pos`), and its `find_slice` and `offset_for` are small loops here.

## Lex TOML into tokens. Every byte of the input is in exactly one token, so
## the tokens can be turned back into the input; the last token is `tkEof`.
import source

const
  Bom = "\xEF\xBB\xBF"
  Wschar* = {' ', '\t'}
  CommentStartSymbol* = '#'
  Apostrophe* = '\''
  QuotationMark* = '"'
  Escape* = '\\'
  MlLiteralStringDelim* = "'''"
  MlBasicStringDelim* = "\"\"\""

type
  Lexer* = object
    ## Lex TOML tokens. Upstream it is an `Iterator<Item = Token>`.
    input: string
    pos: int
    eof: bool

func newLexer*(input: string): Lexer =
  result = Lexer(input: input, pos: 0, eof: false)
  if input.len >= Bom.len and input[0 ..< Bom.len] == Bom:
    result.pos = Bom.len

func lex*(source: Source): Lexer = newLexer(source.input)

func startsWith(s: string, at: int, prefix: string): bool =
  if at + prefix.len > s.len: return false
  for i, c in prefix:
    if s[at + i] != c: return false
  true

func findAny(s: string, at: int, bytes: set[char]): int =
  ## The offset from `at` of the first byte in `bytes`, or -1.
  for i in at ..< s.len:
    if s[i] in bytes: return i - at
  -1

func token(kind: TokenKind, start, stop: int): Token =
  Token(kind: kind, span: newSpan(start, stop))

proc lexAsciiChar(l: var Lexer, kind: TokenKind): Token =
  let start = l.pos
  l.pos += 1 # an ascii character
  token(kind, start, l.pos)

proc lexWhitespace(l: var Lexer): Token =
  let start = l.pos
  while l.pos < l.input.len and l.input[l.pos] in Wschar: inc l.pos
  token(tkWhitespace, start, l.pos)

proc lexComment(l: var Lexer): Token =
  let start = l.pos
  let offset = l.input.findAny(l.pos, {'\r', '\n'})
  l.pos = if offset < 0: l.input.len else: l.pos + offset
  token(tkComment, start, l.pos)

proc lexCrlf(l: var Lexer): Token =
  let start = l.pos
  var offset = 1 # '\r'
  if l.pos + 1 < l.input.len and l.input[l.pos + 1] == '\n':
    offset += 1
  l.pos += offset
  token(tkNewline, start, l.pos)

proc lexLiteralString(l: var Lexer): Token =
  let start = l.pos
  l.pos += 1 # APOSTROPHE
  let found = l.input.findAny(l.pos, {Apostrophe, '\n'})
  if found < 0:
    l.pos = l.input.len
  elif l.input[l.pos + found] == Apostrophe:
    l.pos += found + 1
  else:
    l.pos += found
  token(tkLiteralString, start, l.pos)

proc findSlice(s: string, at: int, needle: string): int =
  for i in at .. s.len - needle.len:
    if s.startsWith(i, needle): return i - at
  -1

proc lexMlLiteralString(l: var Lexer): Token =
  let start = l.pos
  l.pos += MlLiteralStringDelim.len
  let found = l.input.findSlice(l.pos, MlLiteralStringDelim)
  l.pos = if found < 0: l.input.len else: l.pos + found + MlLiteralStringDelim.len
  if l.pos < l.input.len and l.input[l.pos] == Apostrophe:
    l.pos += 1
    if l.pos < l.input.len and l.input[l.pos] == Apostrophe:
      l.pos += 1
  token(tkMlLiteralString, start, l.pos)

proc lexBasicString(l: var Lexer): Token =
  let start = l.pos
  l.pos += 1 # QUOTATION_MARK
  while true:
    let found = l.input.findAny(l.pos, {QuotationMark, Escape, '\n'})
    if found < 0:
      l.pos = l.input.len
      break
    let c = l.input[l.pos + found]
    if c == QuotationMark:
      l.pos += found + 1
      break
    elif c == Escape:
      l.pos += found + 1
      if l.pos < l.input.len and l.input[l.pos] in {Escape, QuotationMark}:
        l.pos += 1
      continue
    else: # '\n'
      l.pos += found
      break
  token(tkBasicString, start, l.pos)

proc lexMlBasicString(l: var Lexer): Token =
  let start = l.pos
  l.pos += MlBasicStringDelim.len
  while true:
    # winnow's `find_slice((ML_BASIC_STRING_DELIM, "\\"))`: the first place
    # where either starts.
    var found = -1
    for i in l.pos ..< l.input.len:
      if l.input.startsWith(i, MlBasicStringDelim) or l.input[i] == Escape:
        found = i
        break
    if found < 0:
      l.pos = l.input.len
      break
    if l.input[found] == QuotationMark:
      l.pos = found + MlBasicStringDelim.len
      break
    else: # ESCAPE
      l.pos = found + 1
      if l.pos < l.input.len and l.input[l.pos] in {Escape, QuotationMark}:
        l.pos += 1
      continue
  if l.pos < l.input.len and l.input[l.pos] == QuotationMark:
    l.pos += 1
    if l.pos < l.input.len and l.input[l.pos] == QuotationMark:
      l.pos += 1
  token(tkMlBasicString, start, l.pos)

proc lexAtom(l: var Lexer): Token =
  const TokenStart = {'.', '=', ',', '[', ']', '{', '}', ' ', '\t', '#', '\r', '\n'}
  let start = l.pos
  while l.pos < l.input.len and l.input[l.pos] notin TokenStart: inc l.pos
  token(tkAtom, start, l.pos)

proc processToken(l: var Lexer, peekByte: char): Token =
  case peekByte
  of '.': l.lexAsciiChar(tkDot)
  of '=': l.lexAsciiChar(tkEquals)
  of ',': l.lexAsciiChar(tkComma)
  of '[': l.lexAsciiChar(tkLeftSquareBracket)
  of ']': l.lexAsciiChar(tkRightSquareBracket)
  of '{': l.lexAsciiChar(tkLeftCurlyBracket)
  of '}': l.lexAsciiChar(tkRightCurlyBracket)
  of ' ', '\t': l.lexWhitespace()
  of '#': l.lexComment()
  of '\r': l.lexCrlf()
  of '\n': l.lexAsciiChar(tkNewline)
  of '\'':
    if l.input.startsWith(l.pos, MlLiteralStringDelim): l.lexMlLiteralString()
    else: l.lexLiteralString()
  of '"':
    if l.input.startsWith(l.pos, MlBasicStringDelim): l.lexMlBasicString()
    else: l.lexBasicString()
  else: l.lexAtom()

proc next*(l: var Lexer, token: var Token): bool =
  ## `Iterator::next`: false when the lexer is done.
  if l.pos >= l.input.len:
    if l.eof: return false
    l.eof = true
    token = Token(kind: tkEof, span: newSpan(l.pos, l.pos))
    return true
  token = l.processToken(l.input[l.pos])
  true

proc intoVec*(l: sink Lexer): seq[Token] =
  var lexer = l
  var token: Token
  while lexer.next(token): result.add token

proc tokens*(source: Source): seq[Token] =
  ## `source.lex().into_vec()`.
  source.lex().intoVec()
