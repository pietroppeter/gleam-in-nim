# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: The http crate contributors
#
# Not a port of a Gleam file. Ported to Nim from the Rust crate http 1.5.0
# (MIT OR Apache-2.0, used here under Apache-2.0), the version in the lock
# file of the reference compiler: the parsing and printing of `Uri` in
#   src/uri/{mod,scheme,authority,path}.rs
# https://github.com/hyperium/http
#
# What differs from the crate: a `Uri` keeps its parts as strings, not
# `Bytes`. The input is a Nim string the reader got from TOML, so it is
# always UTF-8, and the crate's check that a path is UTF-8 never fails here.
# Only what `Uri::from_str`, `scheme`, `host` and `Display` need is ported.

## URIs as the crate http reads them: `gleam.toml` links and hosts.
import std/[options, strutils]

type
  InvalidUriKind* = enum
    ## The crate's `ErrorKind`, in its order.
    ikInvalidUriChar, ikInvalidScheme, ikInvalidAuthority, ikInvalidPort, ikInvalidFormat,
    ikSchemeMissing, ikAuthorityMissing, ikPathAndQueryMissing, ikPathDoesNotStartWithSlash,
    ikTooLong, ikEmpty, ikSchemeTooLong

  InvalidUri* = object
    kind*: InvalidUriKind

  Uri* = object
    hasScheme: bool
    schemePart: string
    authorityPart: string ## empty: none
    pathAndQuery: string
    query: int            ## position of `?` in `pathAndQuery`, or -1

  UriResult* = object
    case isOk*: bool
    of true: value*: Uri
    of false: error*: InvalidUri

func `$`*(e: InvalidUri): string =
  case e.kind
  of ikInvalidUriChar: "invalid uri character"
  of ikInvalidScheme: "invalid scheme"
  of ikInvalidAuthority: "invalid authority"
  of ikInvalidPort: "invalid port"
  of ikInvalidFormat: "invalid format"
  of ikSchemeMissing: "scheme missing"
  of ikAuthorityMissing: "authority missing"
  of ikPathAndQueryMissing: "path missing"
  of ikPathDoesNotStartWithSlash: "path does not start with slash"
  of ikTooLong: "uri too long"
  of ikEmpty: "empty string"
  of ikSchemeTooLong: "scheme too long"

type UriFailure = object of CatchableError
  kind: InvalidUriKind

proc fail(kind: InvalidUriKind) {.noreturn.} =
  raise (ref UriFailure)(kind: kind)

const
  MaxLen = 65534 # u16::MAX - 1
  MaxSchemeLen = 64
  SchemeChars = {'+', '-', '.', '0' .. '9', ':', 'A' .. 'Z', 'a' .. 'z', '~'}
  UriChars = {'!', '#', '$', '&', '\'', '(', ')', '*', '+', ',', '-', '.', '/', '0' .. '9', ':',
              ';', '=', '?', '@', 'A' .. 'Z', '[', ']', '_', 'a' .. 'z', '~'}
  PathValid = {'\x21', '\x24' .. '\x3B', '\x3D', '\x40' .. '\x5F', '\x61' .. '\x7A', '\x7C',
               '\x7E', '"', '{', '}', '\x80' .. '\xFF'}
  QueryValid = {'\x21', '\x24' .. '\x3B', '\x3D', '\x3F' .. '\x7E', '\x80' .. '\xFF'}

# --- scheme.rs ----------------------------------------------------------------

type SchemeKind = enum
  skNone, skHttp, skHttps, skOther

proc parseScheme(s: string): (SchemeKind, int) =
  ## `Scheme2::parse`: the kind, and for `Other` the length of the name.
  if s.len >= 7 and s[0 ..< 7].toLowerAscii == "http://": return (skHttp, 4)
  if s.len >= 8 and s[0 ..< 8].toLowerAscii == "https://": return (skHttps, 5)
  if s.len > 3:
    for i in 0 ..< s.len:
      let b = s[i]
      if b == ':':
        # Not enough data remaining
        if s.len < i + 3: break
        # Not a scheme
        if s[i + 1 ..< i + 3] != "//": break
        if i > MaxSchemeLen: fail ikSchemeTooLong
        return (skOther, i)
      elif b notin SchemeChars:
        break
  (skNone, 0)

# --- authority.rs -------------------------------------------------------------

type AuthorityError = enum
  aeEmpty, aeInvalidUriChar, aeInvalidAuthority, aeMismatchedBrackets, aeInvalidBracketUsage,
  aeEmptyAfterAt, aeInvalidPercent, aeTooManyColons

proc validateAuthorityBytes(s: string): (bool, AuthorityError, int) =
  ## `validate_authority_bytes`: ok and the end, or the error.
  if s.len == 0: return (false, aeEmpty, 0)
  var colonCount = 0
  var startBracket, endBracket, hasPercent = false
  var stop = s.len
  var atSignPos = s.len
  const MaxColons = 8
  var i = 0
  while i < s.len:
    let b = s[i]
    if b in {'/', '?', '#'}:
      stop = i
      break
    if b notin UriChars:
      if b == '%': hasPercent = true
      else: return (false, aeInvalidUriChar, 0)
    elif b == ':':
      if colonCount >= MaxColons: return (false, aeTooManyColons, 0)
      inc colonCount
    elif b == '[':
      if hasPercent or startBracket: return (false, aeInvalidBracketUsage, 0)
      startBracket = true
    elif b == ']':
      if not startBracket or endBracket: return (false, aeInvalidBracketUsage, 0)
      endBracket = true
      colonCount = 0
      hasPercent = false
    elif b == '@':
      atSignPos = i
      colonCount = 0
      hasPercent = false
    inc i
  if startBracket != endBracket: return (false, aeMismatchedBrackets, 0)
  if colonCount > 1: return (false, aeInvalidAuthority, 0)
  if stop > 0 and atSignPos == stop - 1: return (false, aeEmptyAfterAt, 0)
  if hasPercent: return (false, aeInvalidPercent, 0)
  (true, aeEmpty, stop)

proc parseAuthority(s: string): int =
  ## `Authority::parse`
  let (ok, error, stop) = validateAuthorityBytes(s)
  if ok: return stop
  case error
  of aeEmpty: fail ikEmpty
  of aeInvalidUriChar: fail ikInvalidUriChar
  of aeInvalidAuthority, aeMismatchedBrackets, aeInvalidBracketUsage, aeEmptyAfterAt,
     aeInvalidPercent, aeTooManyColons: fail ikInvalidAuthority

proc authorityFromShared(s: string): string =
  ## `Authority::from_shared` (`create_authority` over `parse_non_empty`)
  if s.len == 0: fail ikEmpty
  if parseAuthority(s) != s.len: fail ikInvalidUriChar
  s

func hostOf(auth: string): string =
  ## `host` of authority.rs
  let at = auth.rfind('@')
  let hostPort = if at >= 0: auth[at + 1 .. ^1] else: auth
  if hostPort.len > 0 and hostPort[0] == '[':
    hostPort[0 .. hostPort.find(']')]
  else:
    hostPort.split(':')[0]

# --- path.rs ------------------------------------------------------------------

proc pathAndQueryFromShared(src: string): (string, int) =
  ## `PathAndQuery::from_shared` over `scan_path_and_query`: the data,
  ## without a fragment, and where the query starts.
  if src.len == 0: fail ikEmpty
  if src.len > MaxLen: fail ikTooLong
  if src == "*": return (src, -1)
  if src[0] notin {'/', '?', '#'}: fail ikPathDoesNotStartWithSlash
  var query = -1
  var fragment = -1
  var i = 0
  while i < src.len:
    let b = src[i]
    if b == '?':
      query = i
      inc i
      break
    elif b == '#':
      fragment = i
      break
    elif b notin PathValid:
      fail ikInvalidUriChar
    inc i
  if query >= 0:
    while i < src.len:
      let b = src[i]
      if b == '#':
        fragment = i
        break
      elif b notin QueryValid:
        fail ikInvalidUriChar
      inc i
  ((if fragment >= 0: src[0 ..< fragment] else: src), query)

# --- mod.rs -------------------------------------------------------------------

proc parseFull(input: string): Uri =
  var s = input
  let (kind, n) = parseScheme(s)
  var scheme = ""
  case kind
  of skNone: discard
  of skHttp, skHttps:
    scheme = if kind == skHttp: "http" else: "https"
    s = s[n + 3 .. ^1]
  of skOther:
    scheme = s[0 ..< n]
    s = s[n + 3 .. ^1]
  let authorityEnd = parseAuthority(s)
  if kind == skNone:
    if authorityEnd != s.len: fail ikInvalidFormat
    return Uri(authorityPart: s, query: -1)
  # Authority is required when absolute
  if authorityEnd == 0: fail ikInvalidFormat
  let authority = s[0 ..< authorityEnd]
  let rest = s[authorityEnd .. ^1]
  # When absolute, path is coerced to / if empty.
  let (data, query) = if rest.len == 0: ("/", -1) else: pathAndQueryFromShared(rest)
  Uri(hasScheme: true, schemePart: scheme, authorityPart: authority, pathAndQuery: data,
      query: query)

proc fromShared(s: string): Uri =
  if s.len > MaxLen: fail ikTooLong
  case s.len
  of 0: fail ikEmpty
  of 1:
    case s[0]
    of '/': return Uri(pathAndQuery: "/", query: -1)
    of '*': return Uri(pathAndQuery: "*", query: -1)
    else: return Uri(authorityPart: authorityFromShared(s), query: -1)
  else: discard
  if s[0] == '/':
    let (data, query) = pathAndQueryFromShared(s)
    return Uri(pathAndQuery: data, query: query)
  parseFull(s)

proc parseUri*(s: string): UriResult =
  ## `Uri::from_str`
  try:
    UriResult(isOk: true, value: fromShared(s))
  except UriFailure as e:
    UriResult(isOk: false, error: InvalidUri(kind: e.kind))

func scheme*(u: Uri): Option[string] =
  if u.hasScheme: some(u.schemePart) else: none(string)

func authority*(u: Uri): Option[string] =
  if u.authorityPart.len == 0: none(string) else: some(u.authorityPart)

func host*(u: Uri): Option[string] =
  if u.authorityPart.len == 0: none(string) else: some(hostOf(u.authorityPart))

func hasPath(u: Uri): bool = u.pathAndQuery.len > 0 or u.hasScheme

func path*(u: Uri): string =
  if not u.hasPath: return ""
  result = if u.query < 0: u.pathAndQuery else: u.pathAndQuery[0 ..< u.query]
  if result.len == 0: result = "/"

func query*(u: Uri): Option[string] =
  if u.query < 0: none(string) else: some(u.pathAndQuery[u.query + 1 .. ^1])

func `$`*(u: Uri): string =
  ## `Display`
  if u.hasScheme: result.add u.schemePart & "://"
  result.add u.authorityPart
  result.add u.path
  if u.query >= 0: result.add "?" & u.pathAndQuery[u.query + 1 .. ^1]

func `==`*(a, b: Uri): bool = $a == $b
