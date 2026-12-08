# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: The rust-url developers
#
# Not a port of a Gleam file. Ported to Nim from the Rust crate url 2.5.8
# (MIT OR Apache-2.0, used here under Apache-2.0), the version in the lock
# file of the reference compiler: the parts of src/parser.rs, src/host.rs and
# src/lib.rs that `Url::parse` followed by `Url::to_file_path` (on Unix) runs
# for a `file:` URL with no base. That is all the language server does with
# the URLs an editor sends (`path` in language-server/src/lib.rs); it takes
# the path of a URL of any scheme, as long as it has no host.
# https://github.com/servo/rust-url
#
# What differs from the crate: the host of a URL is parsed for ASCII names
# only: a host with a non-ASCII character, an `xn--` label, an IP address or
# brackets raises `UrlNotPorted`. Such a host makes `to_file_path` fail
# anyway, unless a Windows drive letter after it removes it.

## File URLs as the crate url reads them, and the path in them.
import std/[strutils, unicode]

type
  UrlError* = object of CatchableError
    ## The URL does not parse, or is not one of a file on this machine.
  UrlNotPorted* = object of UrlError
    ## A host this port does not parse (see the top of the file).

func c0ControlOrSpace(c: char): bool = c <= ' '
func asciiTabOrNewLine(c: char): bool = c in {'\t', '\n', '\r'}
func asciiAlpha(c: char): bool = c in {'a'..'z', 'A'..'Z'}

func startsWithWindowsDriveLetter(s: string): bool =
  s.len >= 2 and asciiAlpha(s[0]) and s[1] in {':', '|'} and
    (s.len == 2 or s[2] in {'/', '\\', '?', '#'})

func isWindowsDriveLetter(segment: string): bool =
  segment.len == 2 and startsWithWindowsDriveLetter(segment)

func isNormalizedWindowsDriveLetter(segment: string): bool =
  isWindowsDriveLetter(segment) and segment[1] == ':'

func pathStartsWithWindowsDriveLetter(s: string): bool =
  s.len > 0 and s[0] in {'/', '\\', '?', '#'} and startsWithWindowsDriveLetter(s[1 .. ^1])

func startsWithWindowsDriveLetterSegment(input: string, at: int): bool =
  ## The input from `at` starts with a drive letter, then the end or one of
  ## `/ \ ? #` (the input has no tab or newline left, see `parseFileUrl`).
  let rest = input.len - at
  if rest >= 3:
    asciiAlpha(input[at]) and input[at + 1] in {':', '|'} and input[at + 2] in {'/', '\\', '?', '#'}
  elif rest == 2:
    asciiAlpha(input[at]) and input[at + 1] in {':', '|'}
  else:
    false

# --- percent encoding --------------------------------------------------------

const
  controls = {'\x00'..'\x1F', '\x7F'..'\xFF'} # CONTROLS, and every non-ASCII byte
  fragmentSet = controls + {' ', '"', '<', '>', '`'}
  pathSet = fragmentSet + {'#', '?', '{', '}'}

func percentEncode(text: string, set: set[char], into: var string) =
  const hex = "0123456789ABCDEF"
  for c in text:
    if c in set:
      into.add '%'
      into.add hex[ord(c) shr 4]
      into.add hex[ord(c) and 15]
    else:
      into.add c

func percentDecode*(s: string): string =
  ## `percent_encoding::percent_decode`: `%` and two hex digits become a byte,
  ## anything else stays as it is.
  var i = 0
  while i < s.len:
    if s[i] == '%' and i + 2 < s.len and s[i + 1] in HexDigits and s[i + 2] in HexDigits:
      result.add char(parseHexInt(s[i + 1 .. i + 2]))
      i += 3
    else:
      result.add s[i]
      inc i

# --- the parser --------------------------------------------------------------

type Parser = object
  serialization: string
  file: bool ## the scheme is `file`
  special: bool ## a special scheme (`file`, `http`, ...): `\\` separates too

proc lastSlashCanBeRemoved(serialization: string, pathStart: int): bool =
  let urlBeforeSegment = serialization[0 ..< serialization.len - 1]
  let segmentBeforeStart = urlBeforeSegment.rfind('/')
  if segmentBeforeStart >= 0:
    segmentBeforeStart >= pathStart and
      not pathStartsWithWindowsDriveLetter(serialization[segmentBeforeStart .. ^1])
  else:
    false

proc popPath(p: var Parser, pathStart: int) =
  if p.serialization.len > pathStart:
    let slashPosition = p.serialization[pathStart .. ^1].rfind('/')
    let segmentStart = pathStart + slashPosition + 1
    if not (p.file and isNormalizedWindowsDriveLetter(p.serialization[segmentStart .. ^1])):
      p.serialization.setLen segmentStart

proc shortenPath(p: var Parser, pathStart: int) =
  if p.serialization.len == pathStart:
    return
  if p.file and isNormalizedWindowsDriveLetter(p.serialization[pathStart .. ^1]):
    return
  p.popPath(pathStart)

proc parsePath(p: var Parser, hasHost: var bool, pathStart: int,
               input: string, at: int): int =
  ## `Parser::parse_path`: returns where the path ends in the input (at a
  ## `?`, a `#` or the end).
  var pos = at
  proc pushPending(p: var Parser, input: string, start, stop: int) =
    if stop > start:
      percentEncode(input[start ..< stop], pathSet, p.serialization)
  while true:
    var segmentStart = p.serialization.len
    var endsWithSlash = false
    var start = pos
    while true:
      if pos >= input.len:
        p.pushPending(input, start, pos)
        break
      let c = input[pos]
      case c
      of '/', '\\':
        if c == '\\' and not p.special:
          inc pos
          continue
        p.pushPending(input, start, pos)
        p.serialization.add '/'
        inc pos
        endsWithSlash = true
        break
      of '?', '#':
        p.pushPending(input, start, pos)
        break
      else:
        if p.file and p.serialization.len > pathStart and
            isNormalizedWindowsDriveLetter(p.serialization[pathStart + 1 .. ^1]):
          p.pushPending(input, start, pos)
          start = pos
          p.serialization.add '/'
          inc segmentStart
        # One UTF-8 character: its bytes go together.
        inc pos
        while pos < input.len and (ord(input[pos]) and 0xC0) == 0x80:
          inc pos
    let segmentBeforeSlash =
      if endsWithSlash: p.serialization[segmentStart ..< p.serialization.len - 1]
      else: p.serialization[segmentStart ..< p.serialization.len]
    case segmentBeforeSlash
    of "..", "%2e%2e", "%2e%2E", "%2E%2e", "%2E%2E", "%2e.", "%2E.", ".%2e", ".%2E":
      p.serialization.setLen segmentStart
      if p.serialization.endsWith('/') and lastSlashCanBeRemoved(p.serialization, pathStart):
        p.serialization.setLen p.serialization.len - 1
      p.shortenPath(pathStart)
      if endsWithSlash and not p.serialization.endsWith('/'):
        p.serialization.add '/'
    of ".", "%2e", "%2E":
      p.serialization.setLen segmentStart
      if not p.serialization.endsWith('/'):
        p.serialization.add '/'
    else:
      if p.file and segmentStart == pathStart + 1 and isWindowsDriveLetter(segmentBeforeSlash):
        let c = segmentBeforeSlash[0]
        p.serialization.setLen segmentStart
        p.serialization.add c
        p.serialization.add ':'
        if endsWithSlash:
          p.serialization.add '/'
        if hasHost:
          hasHost = false
    if not endsWithSlash:
      break
  if not p.file:
    return pos
  # While the path has more than one item and the first is empty, remove it.
  let path = p.serialization[pathStart .. ^1]
  p.serialization.setLen pathStart
  p.serialization.add '/'
  var i = 0
  while i < path.len and path[i] == '/': inc i
  p.serialization.add path[i .. ^1]
  pos

func endsInANumber(domain: string): bool =
  var parts = domain.split('.')
  var last = parts.pop()
  if last.len == 0:
    if parts.len == 0: return false
    last = parts.pop()
  if last.len > 0 and last.allCharsInSet(Digits):
    return true
  # `parse_ipv4number(last).is_ok()`: hexadecimal `0x...` too.
  let lower = last.toLowerAscii
  if lower.startsWith("0x"):
    return lower[2 .. ^1].allCharsInSet(HexDigits)
  false

const forbiddenDomain = {'\x00'..'\x20', '#', '%', '/', ':', '<', '>', '?', '@', '[', '\\',
                         ']', '^', '|', '\x7F'}

proc parseHost(host: string): string =
  ## `Host::parse` for the ASCII names this port reads; returns the domain.
  if host.startsWith('['):
    raise newException(UrlNotPorted, "IPv6 hosts are not ported: " & host)
  let decoded = percentDecode(host)
  for c in decoded:
    if ord(c) >= 0x80:
      raise newException(UrlNotPorted, "non-ASCII hosts are not ported: " & host)
  let domain = decoded.toLowerAscii
  for label in domain.split('.'):
    if label.startsWith("xn--"):
      raise newException(UrlNotPorted, "punycode hosts are not ported: " & host)
  for c in domain:
    if c in forbiddenDomain:
      raise newException(UrlError, "invalid domain character")
  if domain.len == 0:
    raise newException(UrlError, "empty host")
  if endsInANumber(domain):
    raise newException(UrlNotPorted, "IPv4 hosts are not ported: " & host)
  domain

proc parseFileUrl(input: string): tuple[serialization: string, pathStart, pathEnd: int,
                                        hasHost: bool] =
  ## `Url::parse` of a URL whose scheme is `file` (after `file:`), with no
  ## base: the serialization, where its path is, and whether it has a host.
  var p = Parser(file: true, special: true)
  var at = 0
  if at < input.len and input[at] in {'/', '\\'}:
    if at + 1 < input.len and input[at + 1] in {'/', '\\'}:
      # file host state
      p.serialization = "file://"
      let hostStart = p.serialization.len
      var stop = at + 2
      while stop < input.len and input[stop] notin {'/', '\\', '?', '#'}: inc stop
      let hostStr = input[at + 2 ..< stop]
      var hasHost: bool
      var remaining: int
      if isWindowsDriveLetter(hostStr):
        hasHost = false
        remaining = at + 2
      elif hostStr.len == 0:
        hasHost = false
        remaining = stop
      else:
        let domain = parseHost(hostStr)
        remaining = stop
        if domain == "localhost":
          hasHost = false
        else:
          p.serialization.add domain
          hasHost = true
      let hostEnd = p.serialization.len
      var pathEnd: int
      if hasHost:
        # parse_path_start: a special URL always has a non-empty path.
        let pathStart = p.serialization.len
        if not p.serialization.endsWith('/'):
          p.serialization.add '/'
          if remaining < input.len and input[remaining] in {'/', '\\'}:
            pathEnd = p.parsePath(hasHost, pathStart, input, remaining + 1)
          else:
            pathEnd = p.parsePath(hasHost, pathStart, input, remaining)
        else:
          pathEnd = p.parsePath(hasHost, pathStart, input, remaining)
      else:
        let pathStart = p.serialization.len
        p.serialization.add '/'
        pathEnd = p.parsePath(hasHost, pathStart, input, remaining)
      var pathStart = hostEnd
      if not hasHost:
        p.serialization.delete(hostStart ..< hostEnd)
        pathStart = hostStart
      return (p.serialization, pathStart, pathEnd, hasHost)
    else:
      p.serialization = "file://"
      let hostEnd = p.serialization.len
      var hasHost = false
      let pathEnd = p.parsePath(hasHost, hostEnd, input, at)
      return (p.serialization, hostEnd, pathEnd, false)
  # No base: `file:` then a path that does not start with a slash.
  p.serialization = "file:///"
  let pathStart = "file://".len
  var hasHost = false
  let pathEnd = p.parsePath(hasHost, pathStart, input, at)
  (p.serialization, pathStart, pathEnd, false)

const invalidOpaqueHost = {'\x00', '\t', '\n', '\r', ' ', '#', '/', ':', '<', '>', '?', '@', '[',
                           '\\', ']', '^', '|'}

proc parseNonSpecial(input: string): tuple[path: string, hostIsLocal: bool] =
  ## `Parser::parse_non_special` (a scheme that is not special), then where
  ## the path is and whether the host is none or `localhost`.
  var p = Parser(file: false, special: false)
  var at = 0
  var host = ""
  if input.startsWith("//"):
    # after_double_slash: the user info, then the host and the port.
    at = 2
    var stop = at
    var lastAt = -1
    while stop < input.len and input[stop] notin {'/', '?', '#'}:
      if input[stop] == '@': lastAt = stop
      inc stop
    var hasAuthority = false
    if lastAt == at:
      if lastAt + 1 < input.len and input[lastAt + 1] in {'/', '?', '#'}:
        raise newException(UrlError, "empty host")
      at = lastAt + 1
    elif lastAt > at:
      let userinfo = input[at ..< lastAt]
      let colon = userinfo.find(':')
      # Something is written unless the user info is a lone `:`.
      hasAuthority = not (colon == 0 and userinfo.len == 1)
      at = lastAt + 1
    var hostEnd = at
    var inBrackets = false
    while hostEnd < input.len:
      let c = input[hostEnd]
      if c == ':' and not inBrackets: break
      if c in {'/', '?', '#'}: break
      if c == '[': inBrackets = true
      elif c == ']': inBrackets = false
      inc hostEnd
    let hostStr = input[at ..< hostEnd]
    if hostStr.startsWith('['):
      raise newException(UrlNotPorted, "IPv6 hosts are not ported: " & hostStr)
    for c in hostStr:
      if c in invalidOpaqueHost:
        raise newException(UrlError, "invalid domain character")
    percentEncode(hostStr, controls, host)
    at = hostEnd
    if at < input.len and input[at] == ':':
      if host.len == 0:
        raise newException(UrlError, "empty host")
      inc at
      var port = 0
      while at < input.len and input[at] notin {'/', '\\', '?', '#'}:
        if input[at] notin Digits:
          raise newException(UrlError, "invalid port number")
        port = port * 10 + (ord(input[at]) - ord('0'))
        if port > 65535:
          raise newException(UrlError, "invalid port number")
        inc at
    if host.len == 0 and hasAuthority:
      raise newException(UrlError, "empty host")
    # parse_path_start
    p.serialization = "//" & host
    let pathStart = p.serialization.len
    if at < input.len and input[at] in {'?', '#'}:
      return ("", host.len == 0 or host == "localhost")
    if at < input.len and input[at] != '/':
      p.serialization.add '/'
    var hasHost = true
    discard p.parsePath(hasHost, pathStart, input, at)
    return (p.serialization[pathStart .. ^1], host.len == 0 or host == "localhost")
  if input.startsWith("/"):
    p.serialization = "/"
    var hasHost = false
    discard p.parsePath(hasHost, 0, input, 1)
    return (p.serialization, true)
  # A cannot-be-a-base URL: its path does not start with a slash.
  ("", true)

proc parseSpecialNotFile(input: string): tuple[path: string, hostIsLocal: bool] =
  ## `http`, `https`, `ws`, `wss` and `ftp`: any slashes, the user info, the
  ## host (it must have one) and the port, then the path.
  var p = Parser(file: false, special: true)
  var at = 0
  while at < input.len and input[at] in {'/', '\\'}: inc at
  var stop = at
  var lastAt = -1
  while stop < input.len and input[stop] notin {'/', '\\', '?', '#'}:
    if input[stop] == '@': lastAt = stop
    inc stop
  if lastAt == at:
    if lastAt + 1 >= input.len or input[lastAt + 1] in {'/', '\\', '?', '#'}:
      raise newException(UrlError, "empty host")
    at = lastAt + 1
  elif lastAt > at:
    at = lastAt + 1
  var hostEnd = at
  var inBrackets = false
  while hostEnd < input.len:
    let c = input[hostEnd]
    if c == ':' and not inBrackets: break
    if c in {'/', '\\', '?', '#'}: break
    if c == '[': inBrackets = true
    elif c == ']': inBrackets = false
    inc hostEnd
  let hostStr = input[at ..< hostEnd]
  if hostStr.len == 0:
    raise newException(UrlError, "empty host")
  let host = parseHost(hostStr)
  at = hostEnd
  if at < input.len and input[at] == ':':
    inc at
    var port = 0
    while at < input.len and input[at] notin {'/', '\\', '?', '#'}:
      if input[at] notin Digits:
        raise newException(UrlError, "invalid port number")
      port = port * 10 + (ord(input[at]) - ord('0'))
      if port > 65535:
        raise newException(UrlError, "invalid port number")
      inc at
  p.serialization = "//" & host
  let pathStart = p.serialization.len
  p.serialization.add '/'
  if at < input.len and input[at] in {'/', '\\'}: inc at
  var hasHost = true
  discard p.parsePath(hasHost, pathStart, input, at)
  (p.serialization[pathStart .. ^1], host == "localhost")

proc schemeAndRest(url: string): (string, string) =
  ## Leading and trailing C0 controls and spaces go, then every tab and
  ## newline; then the scheme, lower case, and what follows its `:`.
  var first = 0
  var last = url.len - 1
  while first <= last and c0ControlOrSpace(url[first]): inc first
  while last >= first and c0ControlOrSpace(url[last]): dec last
  var input = newStringOfCap(max(0, last - first + 1))
  for i in first .. last:
    if not asciiTabOrNewLine(url[i]): input.add url[i]
  if input.len == 0 or not asciiAlpha(input[0]):
    raise newException(UrlError, "relative URL without a base")
  var scheme = ""
  var at = 0
  while true:
    if at >= input.len:
      raise newException(UrlError, "relative URL without a base")
    let c = input[at]
    inc at
    case c
    of 'a'..'z', '0'..'9', '+', '-', '.': scheme.add c
    of 'A'..'Z': scheme.add toLowerAscii(c)
    of ':': break
    else: raise newException(UrlError, "relative URL without a base")
  (scheme, input[at .. ^1])

proc checkParses*(url: string) =
  ## Raises `UrlError` where `Url::parse(url)` fails (as when serde reads a
  ## `Uri`).
  let (scheme, rest) = schemeAndRest(url)
  if scheme == "file":
    discard parseFileUrl(rest)
  elif scheme notin ["http", "https", "ws", "wss", "ftp"]:
    discard parseNonSpecial(rest)
  else:
    discard parseSpecialNotFile(rest)


proc fileUrlToPath*(url: string): string =
  ## `Url::parse(url)?.to_file_path()` on Unix, then `Utf8PathBuf::from_path_buf`:
  ## the path of a URL with no host (in practice a `file:` URL), or `UrlError`.
  let (scheme, rest) = schemeAndRest(url)
  var path: string
  if scheme == "file":
    let parsed = parseFileUrl(rest)
    if parsed.hasHost:
      raise newException(UrlError, "a file URL with a host")
    # The parser stops before a query or a fragment, so the serialization
    # ends with the path.
    path = parsed.serialization[parsed.pathStart ..< parsed.serialization.len]
  else:
    let parsed =
      if scheme in ["http", "https", "ws", "wss", "ftp"]: parseSpecialNotFile(rest)
      else: parseNonSpecial(rest)
    if not parsed.hostIsLocal:
      raise newException(UrlError, "a URL with a host")
    path = parsed.path
  # `path_segments`: none for a path that does not start with a slash.
  if not path.startsWith('/'):
    raise newException(UrlError, "a URL that cannot be a base")
  # `file_url_segments_to_pathbuf`
  var bytes = ""
  for segment in path[1 .. ^1].split('/'):
    bytes.add '/'
    bytes.add percentDecode(segment)
  if bytes.len > 2 and bytes[^2] in {'a'..'z', 'A'..'Z'} and bytes[^1] in {':', '|'}:
    bytes.add '/'
  if validateUtf8(bytes) >= 0:
    raise newException(UrlError, "Non Utf8 Path")
  bytes
