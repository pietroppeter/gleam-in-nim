# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: 2015 Andrew Gallant (crate globset)
#
# Not a port of a Gleam file. Ported to Nim from the Rust crate globset
# 0.4.20 (Unlicense OR MIT, used here under MIT, decision 0014; the text is in
# LICENSES/MIT-globset.txt), the version
# in the lock file of the reference compiler: `Glob::new` with the default
# options (the parser and its errors) from src/glob.rs and src/lib.rs.
# https://github.com/BurntSushi/ripgrep/tree/master/crates/globset
#
# What differs from the crate: a glob does not become a regex. `isMatch`
# walks the tokens with backtracking, matching what the regex the crate
# builds would match with the default options (`*` and `?` cross `/`). It
# works on bytes, as the crate's regex does; a character class with
# characters past ASCII compares whole characters, which the crate does not.
# Upstream only matches module names with it (`is_internal_module`).

## Glob patterns, as `internal_modules` in `gleam.toml` writes them.
import std/[options, unicode]

type
  GlobErrorKind* = enum
    gkInvalidRecursive, gkUnclosedClass, gkInvalidRange, gkUnopenedAlternates,
    gkUnclosedAlternates, gkNestedAlternates, gkDanglingEscape

  GlobError* = object
    glob*: string
    kind*: GlobErrorKind
    rangeStart*, rangeEnd*: Rune ## for `gkInvalidRange`

  TokenKind = enum
    tLiteral, tAny, tZeroOrMore, tRecursivePrefix, tRecursiveSuffix, tRecursiveZeroOrMore,
    tClass, tAlternates
  Token = object
    case kind: TokenKind
    of tLiteral: literal: Rune
    of tClass:
      negated: bool
      ranges: seq[(Rune, Rune)]
    of tAlternates: alternates: seq[seq[Token]]
    of tAny, tZeroOrMore, tRecursivePrefix, tRecursiveSuffix, tRecursiveZeroOrMore: discard

  Glob* = object
    glob*: string ## the pattern as written
    tokens: seq[Token]

  GlobResult* = object
    case isOk*: bool
    of true: value*: Glob
    of false: error*: GlobError

func `$`*(e: GlobError): string =
  ## `Display for Error`: always with the glob, which `Glob::new` sets.
  let kind = case e.kind
    of gkInvalidRecursive: "invalid use of **; must be one path component"
    of gkUnclosedClass: "unclosed character class; missing ']'"
    of gkInvalidRange: "invalid range; '" & $e.rangeStart & "' > '" & $e.rangeEnd & "'"
    of gkUnopenedAlternates: "unopened alternate group; missing '{' (maybe escape '}' with '[}]'?)"
    of gkUnclosedAlternates: "unclosed alternate group; missing '}' (maybe escape '{' with '[{]'?)"
    of gkNestedAlternates: "nested alternate groups are not allowed"
    of gkDanglingEscape: "dangling '\\'"
  "error parsing glob '" & e.glob & "': " & kind

type
  GlobFailure = object of CatchableError
    error: GlobError
  Parser = object
    glob: string
    alternatesStack: seq[int]
    branches: seq[seq[Token]]
    chars: seq[Rune]
    pos: int
    prev, cur: Option[Rune]

proc fail(p: Parser, kind: GlobErrorKind) {.noreturn.} =
  raise (ref GlobFailure)(error: GlobError(glob: p.glob, kind: kind))

proc bump(p: var Parser): Option[Rune] =
  p.prev = p.cur
  p.cur = if p.pos < p.chars.len: some(p.chars[p.pos]) else: none(Rune)
  if p.pos < p.chars.len: inc p.pos
  p.cur

func peek(p: Parser): Option[Rune] =
  if p.pos < p.chars.len: some(p.chars[p.pos]) else: none(Rune)

func isSeparator(c: Rune): bool = c == Rune('/')

proc pushToken(p: var Parser, tok: Token) =
  if p.branches.len == 0: p.fail gkUnopenedAlternates
  p.branches[^1].add tok

proc popToken(p: var Parser): Token =
  if p.branches.len == 0: p.fail gkUnopenedAlternates
  p.branches[^1].pop()

proc haveTokens(p: Parser): bool =
  if p.branches.len == 0: p.fail gkUnopenedAlternates
  p.branches[^1].len > 0

proc pushAlternate(p: var Parser) =
  p.alternatesStack.add p.branches.len
  p.branches.add @[]

proc popAlternate(p: var Parser) =
  if p.alternatesStack.len == 0: p.fail gkUnopenedAlternates
  let start = p.alternatesStack.pop()
  let alts = p.branches[start .. ^1]
  p.branches.setLen(start)
  p.pushToken Token(kind: tAlternates, alternates: alts)

proc parseComma(p: var Parser) =
  if p.alternatesStack.len == 0: p.pushToken Token(kind: tLiteral, literal: Rune(','))
  else: p.branches.add @[]

proc parseBackslash(p: var Parser) =
  ## `backslash_escape` is on by default where `\` is not a separator.
  let c = p.bump()
  if c.isNone: p.fail gkDanglingEscape
  p.pushToken Token(kind: tLiteral, literal: c.get)

proc pushTwoStars(p: var Parser) =
  p.pushToken Token(kind: tZeroOrMore)
  p.pushToken Token(kind: tZeroOrMore)

proc parseStar(p: var Parser) =
  let prev = p.prev
  if p.peek != some(Rune('*')):
    p.pushToken Token(kind: tZeroOrMore)
    return
  discard p.bump()
  if not p.haveTokens:
    if p.peek.isSome and not p.peek.get.isSeparator:
      p.pushTwoStars()
    else:
      p.pushToken Token(kind: tRecursivePrefix)
      discard p.bump()
    return
  if not (prev.isSome and prev.get.isSeparator):
    if p.branches.len <= 1 or (prev != some(Rune(',')) and prev != some(Rune('{'))):
      p.pushTwoStars()
      return
  var isSuffix: bool
  let next = p.peek
  if next.isNone:
    discard p.bump()
    isSuffix = true
  elif next.get in [Rune(','), Rune('}')] and p.branches.len >= 2:
    isSuffix = true
  elif next.get.isSeparator:
    discard p.bump()
    isSuffix = false
  else:
    p.pushTwoStars()
    return
  let last = p.popToken()
  case last.kind
  of tRecursivePrefix: p.pushToken Token(kind: tRecursivePrefix)
  of tRecursiveSuffix: p.pushToken Token(kind: tRecursiveSuffix)
  of tLiteral, tAny, tZeroOrMore, tRecursiveZeroOrMore, tClass, tAlternates:
    p.pushToken Token(kind: if isSuffix: tRecursiveSuffix else: tRecursiveZeroOrMore)

proc parseClass(p: var Parser) =
  var ranges: seq[(Rune, Rune)]
  var negated = false
  if p.peek in [some(Rune('!')), some(Rune('^'))]:
    discard p.bump()
    negated = true
  var first = true
  var inRange = false
  proc addToLastRange(p: Parser, ranges: var seq[(Rune, Rune)], add: Rune) =
    ranges[^1][1] = add
    if int(ranges[^1][1]) < int(ranges[^1][0]):
      raise (ref GlobFailure)(error: GlobError(glob: p.glob, kind: gkInvalidRange,
        rangeStart: ranges[^1][0], rangeEnd: ranges[^1][1]))
  while true:
    let c = p.bump()
    if c.isNone: p.fail gkUnclosedClass
    let ch = c.get
    if ch == Rune(']'):
      if first: ranges.add (ch, ch)
      else: break
    elif ch == Rune('-'):
      if first: ranges.add (ch, ch)
      elif inRange:
        addToLastRange(p, ranges, ch)
        inRange = false
      else:
        inRange = true
    else:
      if inRange: addToLastRange(p, ranges, ch)
      else: ranges.add (ch, ch)
      inRange = false
    first = false
  if inRange: ranges.add (Rune('-'), Rune('-'))
  p.pushToken Token(kind: tClass, negated: negated, ranges: ranges)

proc parse(p: var Parser) =
  while true:
    let c = p.bump()
    if c.isNone: break
    case $c.get
    of "?": p.pushToken Token(kind: tAny)
    of "*": p.parseStar()
    of "[": p.parseClass()
    of "{": p.pushAlternate()
    of "}": p.popAlternate()
    of ",": p.parseComma()
    of "\\": p.parseBackslash()
    else: p.pushToken Token(kind: tLiteral, literal: c.get)

proc newGlob*(glob: string): GlobResult =
  ## `Glob::new`
  var p = Parser(glob: glob, branches: @[newSeq[Token]()], chars: glob.toRunes)
  try:
    p.parse()
    if p.branches.len > 1:
      p.fail gkUnclosedAlternates
    GlobResult(isOk: true, value: Glob(glob: glob, tokens: p.branches[0]))
  except GlobFailure as e:
    GlobResult(isOk: false, error: e.error)

# --- matching -----------------------------------------------------------------

proc matchAt(tokens: openArray[Token], i: int, s: string, at: int,
             then: proc (at: int): bool): bool =
  ## Whether `tokens[i..]` matches `s` from `at` such that `then` accepts
  ## where it stops.
  if i == tokens.len: return then(at)
  let tok = tokens[i]
  template rest(next: int): bool = matchAt(tokens, i + 1, s, next, then)
  case tok.kind
  of tLiteral:
    let lit = $tok.literal
    s.len - at >= lit.len and s[at ..< at + lit.len] == lit and rest(at + lit.len)
  of tAny:
    at < s.len and rest(at + 1)
  of tZeroOrMore:
    for j in countdown(s.len, at):
      if rest(j): return true
    false
  of tRecursivePrefix: # (?:/?|.*/)
    if rest(at): return true
    if at < s.len and s[at] == '/' and rest(at + 1): return true
    for j in countdown(s.len - 1, at):
      if s[j] == '/' and rest(j + 1): return true
    false
  of tRecursiveSuffix: # /.*
    if at >= s.len or s[at] != '/': return false
    for j in countdown(s.len, at + 1):
      if rest(j): return true
    false
  of tRecursiveZeroOrMore: # (?:/|/.*/)
    if at >= s.len or s[at] != '/': return false
    for j in countdown(s.len - 1, at):
      if s[j] == '/' and rest(j + 1): return true
    false
  of tClass:
    if at >= s.len: return false
    let r = s.runeAt(at)
    var inside = false
    for (a, b) in tok.ranges:
      if int(r) >= int(a) and int(r) <= int(b): inside = true
    inside != tok.negated and rest(at + r.size)
  of tAlternates:
    for alt in tok.alternates:
      if matchAt(alt, 0, s, at, proc (next: int): bool = rest(next)): return true
    false

proc isMatch*(g: Glob, s: string): bool =
  ## `GlobMatcher::is_match`: the whole of `s`.
  matchAt(g.tokens, 0, s, 0, proc (at: int): bool = at == s.len)
