# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: 2015 Google Inc.
#
# Not a port of a Gleam file. Translated to Nim from the Rust crate
# pulldown-cmark 0.13.4, src/scanners.rs and the two functions of
# src/puncttable.rs and src/entities.rs (MIT, decision 0014;
# LICENSES/MIT-pulldown-cmark.txt). A function that returns `Option<usize>` in
# the crate returns -1 for `None` here, unless it returns more than a number.
# `HtmlScanGuard` is defined here (the crate has it in parse.rs) so the two
# modules do not import each other.

## The scanners of the Markdown parser: small functions that recognise one
## construct at the start of a slice of bytes.

import std/[options, algorithm, unicode, strutils]
import bytes, types, tables as pctables

const htmlTags = [
  "address", "article", "aside", "base", "basefont", "blockquote", "body",
  "caption", "center", "col", "colgroup", "dd", "details", "dialog", "dir",
  "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form",
  "frame", "frameset", "h1", "h2", "h3", "h4", "h5", "h6", "head", "header",
  "hr", "html", "iframe", "legend", "li", "link", "main", "menu", "menuitem",
  "nav", "noframes", "ol", "optgroup", "option", "p", "param", "search",
  "section", "summary", "table", "tbody", "td", "tfoot", "th", "thead",
  "title", "tr", "track", "ul"]

type
  HtmlScanGuard* = object
    cdata*: int
    processing*: int
    declaration*: int
    comment*: int

  NewlineHandler* = proc (b: Bytes): int {.closure.}
    ## How many bytes of container markers to skip after a line break. `nil`
    ## is the crate's `None`: no line breaks allowed.

# --- puncttable.rs ---

func isAsciiPunctuation*(c: char): bool =
  let c = c.uint8
  c < 128 and (punctMasksAscii[c div 16] and (1'u16 shl (c and 15))) != 0

func isPunctuation*(c: Rune): bool =
  let cp = c.int
  if cp < 128:
    return isAsciiPunctuation(chr(cp))
  if cp > 0x1FBCA:
    return false
  let high = uint16(cp div 16)
  let index = punctTab.binarySearch(high)
  index >= 0 and (punctMasks[index] and (1'u16 shl (cp and 15))) != 0

# --- entities.rs ---

func getEntity*(name: Bytes): Option[string] =
  let key = name.toStr
  let i = entities.binarySearch(key, proc (a: (string, string), k: string): int =
    cmp(a[0], k))
  if i >= 0: some(entities[i][1]) else: none(string)

# --- LineStart ---

type
  LineStart* = object
    bytes*: Bytes
    ix*: int
    tabStart: int
    spacesRemaining: int
    minHruleOffset: int

func newLineStart*(b: Bytes): LineStart =
  LineStart(bytes: b)

proc scanSpaceInner(self: var LineStart, nSpace: int): int =
  var nSpace = nSpace
  let nFromRemaining = min(self.spacesRemaining, nSpace)
  self.spacesRemaining -= nFromRemaining
  nSpace -= nFromRemaining
  while nSpace > 0 and self.ix < self.bytes.len:
    case self.bytes[self.ix]
    of ' ':
      self.ix += 1
      nSpace -= 1
    of '\t':
      let spaces = 4 - (self.ix - self.tabStart) mod 4
      self.ix += 1
      self.tabStart = self.ix
      let n = min(spaces, nSpace)
      nSpace -= n
      self.spacesRemaining = spaces - n
    else: break
  nSpace

proc scanSpace*(self: var LineStart, nSpace: int): bool =
  self.scanSpaceInner(nSpace) == 0

proc scanSpaceUpto*(self: var LineStart, nSpace: int): int =
  nSpace - self.scanSpaceInner(nSpace)

proc scanAllSpace*(self: var LineStart) =
  self.spacesRemaining = 0
  while self.ix < self.bytes.len and self.bytes[self.ix] in {' ', '\t'}:
    self.ix += 1

func isAtEol*(self: LineStart): bool =
  if self.ix < self.bytes.len: self.bytes[self.ix] in {'\r', '\n'} else: true

proc scanCh(self: var LineStart, c: char): bool =
  if self.ix < self.bytes.len and self.bytes[self.ix] == c:
    self.ix += 1
    true
  else:
    false

proc scanCaseInsensitive(self: var LineStart, tag: string): bool =
  if self.bytes.len - self.ix < tag.len:
    return false
  for i in 0 ..< tag.len:
    if toLowerAscii(self.bytes[self.ix + i]) != toLowerAscii(tag[i]):
      return false
  self.ix += tag.len
  true

func scanBlankLine*(b: Bytes): int

proc scanBlockquoteTag*(self: var LineStart): Option[BlockQuoteKind] =
  let savedIx = self.ix
  var tag = none(BlockQuoteKind)
  if self.scanCh('[') and self.scanCh('!'):
    var t = none(BlockQuoteKind)
    if self.scanCaseInsensitive("note"): t = some(bqkNote)
    elif self.scanCaseInsensitive("tip"): t = some(bqkTip)
    elif self.scanCaseInsensitive("important"): t = some(bqkImportant)
    elif self.scanCaseInsensitive("warning"): t = some(bqkWarning)
    elif self.scanCaseInsensitive("caution"): t = some(bqkCaution)
    if t.isSome and self.scanCh(']'):
      let nl = scanBlankLine(self.bytes.sub(self.ix))
      if nl >= 0:
        self.ix += nl
        tag = t
  if tag.isNone:
    self.ix = savedIx
  tag

proc scanBlockquoteMarker*(self: var LineStart): bool =
  if self.scanCh('>'):
    discard self.scanSpace(1)
    true
  else:
    false

proc scanDefinitionListDefinitionMarkerWithIndent*(self: var LineStart,
    indent: int): int =
  ## The indent of the definition, or -1.
  let save = self
  if self.scanCh(':'):
    let save = self
    if self.scanSpace(5):
      self = save
      indent + 1 + self.scanSpaceUpto(1)
    else:
      self = save
      indent + 1 + self.scanSpaceUpto(5)
  else:
    self = save
    -1

func scanHrule*(b: Bytes): (bool, int)

proc finishListMarker(self: var LineStart, c: char, start: uint64,
    indent: int): Option[(char, uint64, int)] =
  var indent = indent
  let save = self
  if scanBlankLine(self.bytes.sub(self.ix)) >= 0:
    return some((c, start, indent))
  let postIndent = self.scanSpaceUpto(4)
  if postIndent < 4:
    indent += postIndent
  else:
    self = save
  some((c, start, indent))

proc scanListMarkerWithIndent*(self: var LineStart,
    indent: int): Option[(char, uint64, int)] =
  let save = self
  if self.ix < self.bytes.len:
    let c = self.bytes[self.ix]
    if c in {'-', '+', '*'}:
      if self.ix >= self.minHruleOffset:
        let (ok, v) = scanHrule(self.bytes.sub(self.ix))
        if not ok:
          self.minHruleOffset = v
        else:
          self = save
          return none((char, uint64, int))
      self.ix += 1
      if self.scanSpace(1) or self.isAtEol:
        return self.finishListMarker(c, 0, indent + 2)
    elif c in {'0' .. '9'}:
      let startIx = self.ix
      var ix = self.ix + 1
      var val = uint64(ord(c) - ord('0'))
      while ix < self.bytes.len and ix - startIx < 10:
        let c = self.bytes[ix]
        ix += 1
        if c in {'0' .. '9'}:
          val = val * 10 + uint64(ord(c) - ord('0'))
        elif c == ')' or c == '.':
          self.ix = ix
          if self.scanSpace(1) or self.isAtEol:
            return self.finishListMarker(c, val, indent + 1 + ix - startIx)
          else:
            break
        else:
          break
  self = save
  none((char, uint64, int))

func isAsciiWhitespace*(c: char): bool =
  c in {'\x09' .. '\x0d', ' '}

func isAsciiWhitespaceNoNl*(c: char): bool =
  c in {'\t', '\x0b', '\x0c', ' '}

proc scanTaskListMarker*(self: var LineStart): Option[bool] =
  let save = self
  discard self.scanSpaceUpto(3)
  if not self.scanCh('['):
    self = save
    return none(bool)
  var isChecked: bool
  let c = self.bytes.get(self.ix)
  if c >= 0 and isAsciiWhitespaceNoNl(chr(c)):
    self.ix += 1
    isChecked = false
  elif c == ord('x') or c == ord('X'):
    self.ix += 1
    isChecked = true
  else:
    self = save
    return none(bool)
  if not self.scanCh(']'):
    self = save
    return none(bool)
  let d = self.bytes.get(self.ix)
  if not (d >= 0 and isAsciiWhitespace(chr(d))):
    self = save
    return none(bool)
  some(isChecked)

func bytesScanned*(self: LineStart): int = self.ix

func remainingSpace*(self: LineStart): int = self.spacesRemaining

# --- the free scanners ---

func isAsciiAlpha(c: char): bool = c in {'a' .. 'z', 'A' .. 'Z'}

func isAsciiAlphanumeric*(c: char): bool = c in {'0' .. '9', 'a' .. 'z', 'A' .. 'Z'}

func isAsciiLetterdigitdash(c: char): bool = c == '-' or isAsciiAlphanumeric(c)

func isDigit(c: char): bool = c in {'0' .. '9'}

func isValidUnquotedAttrValueChar(c: char): bool =
  c notin {'\'', '"', ' ', '=', '>', '<', '`', '\n', '\r'}

func scanCh*(data: Bytes, c: char): int =
  if data.len > 0 and data[0] == c: 1 else: 0

template scanWhile*(data: Bytes, f: untyped): int =
  ## How many bytes at the start of `data` satisfy `f` (a func of a char).
  block:
    let d = data
    var n = 0
    while n < d.len and f(d[n]): inc n
    n

template scanRevWhile*(data: Bytes, f: untyped): int =
  block:
    let d = data
    var n = 0
    while n < d.len and f(d[d.len - 1 - n]): inc n
    n

func scanChRepeat*(data: Bytes, c: char): int =
  var n = 0
  while n < data.len and data[n] == c: inc n
  n

func scanWhitespaceNoNl*(data: Bytes): int =
  scanWhile(data, isAsciiWhitespaceNoNl)

func scanAttrValueChars(data: Bytes): int =
  scanWhile(data, isValidUnquotedAttrValueChar)

func scanEol*(b: Bytes): int =
  ## The length of the line break at the start of `b` (0 at the end of the
  ## text), or -1 if `b` does not start with one.
  if b.len == 0: 0
  elif b[0] == '\n': 1
  elif b[0] == '\r':
    if b.len > 1 and b[1] == '\n': 2 else: 1
  else: -1

func scanBlankLine*(b: Bytes): int =
  let i = scanWhitespaceNoNl(b)
  let n = scanEol(b.sub(i))
  if n >= 0: i + n else: -1

func scanNextline*(b: Bytes): int =
  let x = b.find('\n')
  if x < 0: b.len else: x + 1

func scanClosingCodeFence*(b: Bytes, fenceChar: char, nFenceChar: int): int =
  if b.isEmpty:
    return 0
  var i = 0
  let numFenceCharsFound = scanChRepeat(b.sub(i), fenceChar)
  if numFenceCharsFound < nFenceChar:
    return -1
  i += numFenceCharsFound
  let numTrailingSpaces = scanChRepeat(b.sub(i), ' ')
  i += numTrailingSpaces
  if scanEol(b.sub(i)) >= 0: i else: -1

func scanClosingMetadataBlock*(b: Bytes, fenceChar: char): int =
  var i = 0
  var numFenceCharsFound = scanChRepeat(b.sub(i), fenceChar)
  if numFenceCharsFound != 3:
    if fenceChar == '-':
      numFenceCharsFound = scanChRepeat(b.sub(i), '.')
      if numFenceCharsFound != 3:
        return -1
    else:
      return -1
  i += numFenceCharsFound
  let numTrailingSpaces = scanChRepeat(b.sub(i), ' ')
  i += numTrailingSpaces
  if scanEol(b.sub(i)) >= 0: i else: -1

func calcIndent*(text: Bytes, max: int): (int, int) =
  var spaces = 0
  var offset = 0
  for i in 0 ..< text.len:
    offset = i
    case text[i]
    of ' ':
      spaces += 1
      if spaces == max:
        break
    of '\t':
      let newSpaces = spaces + 4 - (spaces and 3)
      if newSpaces > max:
        break
      spaces = newSpaces
    else:
      break
  (offset, spaces)

func scanHrule*(b: Bytes): (bool, int) =
  ## `Ok(n)` is `(true, n)`, `Err(n)` is `(false, n)`.
  if b.len < 3:
    return (false, 0)
  let c = b[0]
  if not (c == '*' or c == '-' or c == '_'):
    return (false, 0)
  var n = 0
  var i = 0
  while i < b.len:
    case b[i]
    of '\n', '\r':
      i += max(scanEol(b.sub(i)), 0)
      break
    of ' ', '\t': discard
    else:
      if b[i] == c:
        n += 1
      else:
        return (false, i)
    i += 1
  if n >= 3: (true, i) else: (false, i)

func scanAtxHeading*(data: Bytes): Option[HeadingLevel] =
  let level = scanChRepeat(data, '#')
  let c = data.get(level)
  if c < 0 or isAsciiWhitespace(chr(c)):
    headingLevel(level)
  else:
    none(HeadingLevel)

func scanSetextHeading*(data: Bytes): Option[(int, HeadingLevel)] =
  if data.isEmpty: return
  let c = data[0]
  let level =
    if c == '=': h1
    elif c == '-': h2
    else: return
  var i = 1 + scanChRepeat(data.sub(1), c)
  let n = scanBlankLine(data.sub(i))
  if n < 0: return
  i += n
  some((i, level))

func scanTableHead*(data: Bytes): (int, seq[Alignment]) =
  var (i, spaces) = calcIndent(data, 4)
  if spaces > 3 or i == data.len:
    return (0, @[])
  var cols: seq[Alignment]
  var activeCol = alNone
  var startCol = true
  var foundPipe = false
  var foundHyphen = false
  var foundHyphenInCol = false
  if data[i] == '|':
    i += 1
    foundPipe = true
  let base = i
  for k in base ..< data.len:
    let c = data[k]
    let n = scanEol(data.sub(i))
    if n >= 0:
      i += n
      break
    case c
    of ' ': discard
    of ':':
      if startCol and activeCol == alNone: activeCol = alLeft
      elif not startCol and activeCol == alLeft: activeCol = alCenter
      elif not startCol and activeCol == alNone: activeCol = alRight
      startCol = false
    of '-':
      startCol = false
      foundHyphen = true
      foundHyphenInCol = true
    of '|':
      startCol = true
      foundPipe = true
      cols.add activeCol
      activeCol = alNone
      if not foundHyphenInCol:
        return (0, @[])
      foundHyphenInCol = false
    else:
      return (0, @[])
    i += 1
  if not startCol:
    cols.add activeCol
  if not foundPipe or not foundHyphen:
    return (0, @[])
  (i, cols)

func scanCodeFence*(data: Bytes): Option[(int, char)] =
  if data.isEmpty: return
  let c = data[0]
  if not (c == '`' or c == '~'):
    return
  let i = 1 + scanChRepeat(data.sub(1), c)
  if i >= 3:
    if c == '`':
      let suffix = data.sub(i)
      let nextLine = i + scanNextline(suffix)
      if suffix.sub(0, nextLine - i).find('`') >= 0:
        return
    some((i, c))
  else:
    none((int, char))

func scanMetadataBlock*(data: Bytes, yamlStyleEnabled,
    plusesStyleEnabled: bool): Option[(int, char)] =
  if yamlStyleEnabled or plusesStyleEnabled:
    if data.isEmpty: return
    let c = data[0]
    if not ((c == '-' and yamlStyleEnabled) or (c == '+' and plusesStyleEnabled)):
      return
    let i = 1 + scanChRepeat(data.sub(1), c)
    let nextLine = scanNextline(data.sub(i))
    for k in i ..< i + nextLine:
      if data[k] notin {' ', '\t', '\n', '\x0c', '\r'}:
        return
    if i == 3:
      var j = i
      var firstLine = true
      while j < data.len:
        j += scanNextline(data.sub(j))
        let closed = scanClosingMetadataBlock(data.sub(j), c) >= 0
        if firstLine:
          if closed or scanBlankLine(data.sub(j)) >= 0:
            return
          firstLine = false
        if closed:
          return some((i, c))
      none((int, char))
    else:
      none((int, char))
  else:
    none((int, char))

func scanBlockquoteStart*(data: Bytes): int =
  if data.first == ord('>'):
    let space = if data.get(1) == ord(' '): 1 else: 0
    1 + space
  else:
    -1

func parseDecimal(b: Bytes, limit: int): (int, int) =
  ## How many digits, and their value; stops before an overflow.
  var count = 0
  var acc = 0
  var i = 0
  while i < b.len and i < limit and isDigit(b[i]):
    let digit = ord(b[i]) - ord('0')
    if acc > (high(int) - digit) div 10:
      return (count, acc)
    acc = acc * 10 + digit
    count += 1
    i += 1
  (count, acc)

func parseHex(b: Bytes, limit: int): (int, int) =
  var count = 0
  var acc = 0
  var i = 0
  while i < b.len and i < limit:
    var c = b[i]
    var digit: int
    if isDigit(c):
      digit = ord(c) - ord('0')
    else:
      c = chr(ord(c) or 0x20)
      if c in {'a' .. 'f'}:
        digit = ord(c) - ord('a') + 10
      else:
        return (count, acc)
    if acc > (high(int) - digit) div 16:
      return (count, acc)
    acc = acc * 16 + digit
    count += 1
    i += 1
  (count, acc)

func scanListitem*(b: Bytes): Option[(int, char, int, int)] =
  if b.isEmpty: return
  var c = b[0]
  var w, start: int
  case c
  of '-', '+', '*':
    w = 1
    start = 0
  of '0' .. '9':
    let (length, st) = parseDecimal(b, 9)
    if length >= b.len: return
    c = b[length]
    if not (c == '.' or c == ')'):
      return
    w = length + 1
    start = st
  else:
    return
  var (postn, postindent) = calcIndent(b.sub(w), 5)
  if postindent == 0:
    if scanEol(b.sub(w)) < 0: return
    postindent += 1
  elif postindent > 4:
    postn = 1
    postindent = 1
  if scanBlankLine(b.sub(w)) >= 0:
    postn = 0
    postindent = 1
  some((w + postn, c, start, w + postindent))

func charFromCodepoint(input: int): Option[Rune] =
  if input <= 0 or input > 0x10FFFF: return
  if input >= 0xD800 and input <= 0xDFFF: return
  some(Rune(input))

func scanEntity*(b: Bytes): (int, Option[string]) =
  var e = 1
  if b.isAt(e, '#'):
    e += 1
    var bytecount, codepoint: int
    if e < b.len and chr(ord(b[e]) or 0x20) == 'x':
      e += 1
      (bytecount, codepoint) = parseHex(b.sub(e), 6)
    else:
      (bytecount, codepoint) = parseDecimal(b.sub(e), 7)
    e += bytecount
    return
      if bytecount == 0 or not b.isAt(e, ';'):
        (0, none(string))
      else:
        let ch = charFromCodepoint(codepoint)
        (e + 1, some(if ch.isSome: $ch.get else: "\u{FFFD}"))
  e += scanWhile(b.sub(e), isAsciiAlphanumeric)
  if b.isAt(e, ';'):
    let value = getEntity(b.sub(1, e))
    if value.isSome:
      return (e + 1, value)
  (0, none(string))

func scanWikilinkPipe*(data: Bytes, startIx, len: int): Option[(int, string)] =
  let endIx = min(startIx + len, data.len)
  var i = startIx
  while i < endIx:
    if data[i] == '|':
      return some((i + 1, data.sub(startIx, i).toStr))
    i += 1
  none((int, string))

func scanLinkDest*(data: Bytes, startIx, maxNext: int): Option[(int, string)] =
  let b = data.sub(startIx)
  var i = scanCh(b, '<')
  if i != 0:
    while i < b.len:
      case b[i]
      of '\n', '\r', '<': return
      of '>': return some((i + 1, data.sub(startIx + 1, startIx + i).toStr))
      of '\\':
        if i + 1 < b.len and isAsciiPunctuation(b[i + 1]):
          i += 1
      else: discard
      i += 1
    none((int, string))
  else:
    var nest = 0
    while i < b.len:
      case b[i]
      of '\x00' .. '\x20':
        break
      of '(':
        if nest > maxNext:
          return
        nest += 1
      of ')':
        if nest == 0:
          break
        nest -= 1
      of '\\':
        if i + 1 < b.len and isAsciiPunctuation(b[i + 1]):
          i += 1
      else: discard
      i += 1
    if nest != 0:
      return
    some((i, data.sub(startIx, startIx + i).toStr))

func isAttributeNameChar(c: char): bool =
  isAsciiAlphanumeric(c) or c == '_' or c == '.' or c == ':' or c == '-'

func scanAttributeName(data: Bytes): int =
  if data.isEmpty: return -1
  let c = data[0]
  if isAsciiAlpha(c) or c == '_' or c == ':':
    1 + scanWhile(data.sub(1), isAttributeNameChar)
  else:
    -1

proc scanWhitespaceWithNewlineHandler(data: Bytes, i: int,
    newlineHandler: NewlineHandler, buffer: var string, bufferIx: var int): int =
  var i = i
  while i < data.len:
    if not isAsciiWhitespace(data[i]):
      return i
    let eolBytes = scanEol(data.sub(i))
    if eolBytes >= 0:
      if newlineHandler == nil: return -1
      i += eolBytes
      let skippedBytes = newlineHandler(data.sub(i))
      if skippedBytes > 0:
        buffer.add data.sub(bufferIx, i).toStr
        bufferIx = i + skippedBytes
      i += skippedBytes
    else:
      i += 1
  i

proc scanWhitespaceWithNewlineHandlerWithoutBuffer(data: Bytes, i: int,
    newlineHandler: NewlineHandler): int =
  var i = i
  while i < data.len:
    if not isAsciiWhitespace(data[i]):
      return i
    let eolBytes = scanEol(data.sub(i))
    if eolBytes >= 0:
      if newlineHandler == nil: return -1
      i += eolBytes
      let skippedBytes = newlineHandler(data.sub(i))
      i += skippedBytes
    else:
      i += 1
  i

proc scanAttributeValue(data: Bytes, i: int, newlineHandler: NewlineHandler,
    buffer: var string, bufferIx: var int): int =
  var i = i
  if i >= data.len: return -1
  let b = data[i]
  case b
  of '"', '\'':
    i += 1
    while i < data.len:
      if data[i] == b:
        return i + 1
      let eolBytes = scanEol(data.sub(i))
      if eolBytes >= 0:
        if newlineHandler == nil: return -1
        i += eolBytes
        let skippedBytes = newlineHandler(data.sub(i))
        if skippedBytes > 0:
          buffer.add data.sub(bufferIx, i).toStr
          bufferIx = i + skippedBytes
        i += skippedBytes
      else:
        i += 1
    return -1
  of ' ', '=', '>', '<', '`', '\n', '\r':
    return -1
  else:
    i += scanAttrValueChars(data.sub(i))
  i

proc scanAttribute(data: Bytes, ix: int, newlineHandler: NewlineHandler,
    buffer: var string, bufferIx: var int): int =
  var ix = ix
  let n = scanAttributeName(data.sub(ix))
  if n < 0: return -1
  ix += n
  let ixAfterAttribute = ix
  ix = scanWhitespaceWithNewlineHandlerWithoutBuffer(data, ix, newlineHandler)
  if ix < 0: return -1
  if data.isAt(ix, '='):
    ix = scanWhitespaceWithNewlineHandler(data, ixAfterAttribute,
      newlineHandler, buffer, bufferIx)
    if ix < 0: return -1
    ix += 1
    ix = scanWhitespaceWithNewlineHandler(data, ix, newlineHandler, buffer, bufferIx)
    if ix < 0: return -1
    ix = scanAttributeValue(data, ix, newlineHandler, buffer, bufferIx)
    ix
  else:
    ixAfterAttribute

proc unescape*(input: string, isInTable: bool): string =
  var res = ""
  var mark = 0
  var i = 0
  let b = input.view
  while i < b.len:
    if isInTable and i + 2 < b.len and b[i] == '\\' and b[i + 1] == '\\' and
        b[i + 2] == '|':
      res.add input[mark ..< i]
      mark = i + 2
      i += 3
    elif b[i] == '\\' and i + 1 < b.len and isAsciiPunctuation(b[i + 1]):
      res.add input[mark ..< i]
      mark = i + 1
      i += 2
    elif b[i] == '&':
      let (n, value) = scanEntity(b.sub(i))
      if value.isSome:
        res.add input[mark ..< i]
        res.add value.get
        i += n
        mark = i
      else:
        i += 1
    elif b[i] == '\r':
      res.add input[mark ..< i]
      i += 1
      mark = i
    else:
      i += 1
  if mark == 0:
    input
  else:
    res.add input[mark .. ^1]
    res

func isHtmlTag(tag: Bytes): bool =
  var lo = 0
  var hi = htmlTags.len
  while lo < hi:
    let mid = (lo + hi) div 2
    let probe = htmlTags[mid]
    var ord = 0
    var k = 0
    while k < probe.len and k < tag.len:
      let a = probe[k]
      let b = chr(ord(tag[k]) or 0x20)
      if a != b:
        ord = (if a < b: -1 else: 1)
        break
      inc k
    if ord == 0:
      ord = cmp(probe.len, tag.len)
    if ord == 0: return true
    if ord < 0: lo = mid + 1 else: hi = mid
  false

func startsHtmlBlockType6*(data: Bytes): bool =
  let i = scanCh(data, '/')
  var tail = data.sub(i)
  let n = scanWhile(tail, isAsciiAlphanumeric)
  if not isHtmlTag(tail.sub(0, n)):
    return false
  tail = tail.sub(n)
  tail.isEmpty or tail[0] in {' ', '\t', '\r', '\n', '>'} or
    (tail.len >= 2 and tail[0] == '/' and tail[1] == '>')

proc scanHtmlBlockInner*(data: Bytes,
    newlineHandler: NewlineHandler): Option[(string, int)] =
  var buffer = ""
  var lastBufIndex = 0
  let closeTagBytes = scanCh(data.sub(1), '/')
  let l = scanWhile(data.sub(1 + closeTagBytes), isAsciiAlpha)
  if l == 0:
    return
  var i = 1 + closeTagBytes + l
  i += scanWhile(data.sub(i), isAsciiLetterdigitdash)
  if closeTagBytes == 0:
    while true:
      let oldI = i
      while true:
        i += scanWhitespaceNoNl(data.sub(i))
        let eolBytes = scanEol(data.sub(i))
        if eolBytes >= 0:
          if eolBytes == 0:
            return
          if newlineHandler == nil: return
          i += eolBytes
          let skippedBytes = newlineHandler(data.sub(i))
          if skippedBytes > 0:
            buffer.add data.sub(lastBufIndex, i).toStr
            i += skippedBytes
            lastBufIndex = i
        else:
          break
      if data.isAt(i, '/') or data.isAt(i, '>'):
        break
      if oldI == i:
        return
      i = scanAttribute(data, i, newlineHandler, buffer, lastBufIndex)
      if i < 0: return
  i += scanWhitespaceNoNl(data.sub(i))
  if closeTagBytes == 0:
    i += scanCh(data.sub(i), '/')
  if not data.isAt(i, '>'):
    none((string, int))
  else:
    i += 1
    if buffer.len > 0:
      buffer.add data.sub(lastBufIndex, i).toStr
    some((buffer, i))

proc scanHtmlType7*(data: Bytes): int =
  let r = scanHtmlBlockInner(data, nil)
  if r.isNone: return -1
  let i = r.get[1]
  if scanBlankLine(data.sub(i)) < 0: return -1
  i

func scanUri(text: Bytes, startIx: int): Option[(int, string)] =
  let b = text.sub(startIx)
  if b.isEmpty or not isAsciiAlpha(b[0]):
    return
  var i = 1
  while i < b.len:
    let c = b[i]
    i += 1
    if isAsciiAlphanumeric(c) or c in {'.', '-', '+'}: discard
    elif c == ':': break
    else: return
  if i notin 3 .. 33:
    return
  while i < b.len:
    case b[i]
    of '>': return some((startIx + i + 1, text.sub(startIx, startIx + i).toStr))
    of '\x00' .. ' ', '<': return
    else: discard
    i += 1
  none((int, string))

func scanEmail(text: Bytes, startIx: int): Option[(int, string)] =
  let b = text.sub(startIx)
  var i = 0
  while i < b.len:
    let c = b[i]
    i += 1
    if isAsciiAlphanumeric(c) or c in {'.', '!', '#', '$', '%', '&', '\'', '*',
        '+', '/', '=', '?', '^', '_', '`', '{', '|', '}', '~', '-'}:
      discard
    elif c == '@' and i > 1:
      break
    else:
      return
  while true:
    let labelStartIx = i
    var freshLabel = true
    while i < b.len:
      let c = b[i]
      if isAsciiAlphanumeric(c): discard
      elif c == '-' and freshLabel: return
      elif c == '-': discard
      else: break
      freshLabel = false
      i += 1
    if i == labelStartIx or i - labelStartIx > 63 or b[i - 1] == '-':
      return
    if not b.isAt(i, '.'):
      break
    i += 1
  if not b.isAt(i, '>'):
    return
  some((startIx + i + 1, text.sub(startIx, startIx + i).toStr))

func scanAutolink*(text: Bytes, startIx: int): Option[(int, string, LinkType)] =
  let u = scanUri(text, startIx)
  if u.isSome:
    return some((u.get[0], u.get[1], linkType(ltAutolink)))
  let e = scanEmail(text, startIx)
  if e.isSome:
    return some((e.get[0], e.get[1], linkType(ltEmail)))

proc scanInlineHtmlComment*(b: Bytes, ix: int,
    scanGuard: var HtmlScanGuard): int =
  var ix = ix
  if ix >= b.len: return -1
  let c = b[ix]
  ix += 1
  if c == '-' and ix > scanGuard.comment:
    if ix >= b.len: return -1
    if b[ix] != '-':
      return -1
    ix -= 1
    while true:
      let x = b.sub(ix).find('-')
      if x < 0: break
      ix += x + 1
      scanGuard.comment = ix
      if b.isAt(ix, '-') and b.isAt(ix + 1, '>'):
        return ix + 2
    -1
  elif c == '[' and b.sub(ix).startsWith("CDATA[") and ix > scanGuard.cdata:
    ix += "CDATA[".len
    let x = b.sub(ix).find(']')
    ix = if x < 0: b.len else: ix + x
    let closeBrackets = scanChRepeat(b.sub(ix), ']')
    ix += closeBrackets
    if closeBrackets == 0 or not b.isAt(ix, '>'):
      scanGuard.cdata = ix
      -1
    else:
      ix + 1
  elif isAsciiAlpha(c) and ix > scanGuard.declaration:
    let x = b.sub(ix).find('>')
    ix = if x < 0: b.len else: ix + x
    if not b.isAt(ix, '>'):
      scanGuard.declaration = ix
      -1
    else:
      ix + 1
  else:
    -1

proc scanInlineHtmlProcessing*(b: Bytes, ix: int,
    scanGuard: var HtmlScanGuard): int =
  var ix = ix
  if ix <= scanGuard.processing:
    return -1
  while true:
    let offset = b.sub(ix).find('?')
    if offset < 0: break
    ix += offset + 1
    if b.isAt(ix, '>'):
      return ix + 1
  scanGuard.processing = ix
  -1
