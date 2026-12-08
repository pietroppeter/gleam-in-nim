# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: 2015 Google Inc.
#
# Not a port of a Gleam file. Translated to Nim from the Rust crate
# pulldown-cmark 0.13.4, src/firstpass.rs, with `scan_containers` and
# `skip_container_prefixes` of src/parse.rs (MIT, decision 0014;
# LICENSES/MIT-pulldown-cmark.txt). The crate's `iterate_special_bytes` takes
# a closure; here `parseLine` is the loop with the closure's body in it. Gleam
# builds the crate without its `simd` feature, so the scalar loop is the one.

## The first pass of the Markdown parser: the blocks of the document
## (paragraphs, lists, quotes, code, tables, headings), with the inline
## markers of each line left as "maybe" items for the second pass.

import std/[options, unicode, strutils, tables]
import bytes, scanners, types, tree

const
  linkMaxNestedParens* = 32
  mathBraceContextMaxNesting = 25

# --- parse.rs: containers ---

proc scanContainers*(tree: Tree, lineStart: var LineStart, options: Options): int =
  var i = 0
  for nodeIx in tree.spine:
    let body = tree.nodes[nodeIx].item.body
    case body.kind
    of ibBlockQuote:
      let save = lineStart
      discard lineStart.scanSpace(3)
      if not lineStart.scanBlockquoteMarker():
        lineStart = save
        break
    of ibListItem, ibDefinitionListDefinition:
      let save = lineStart
      if not lineStart.scanSpace(body.n) and not lineStart.isAtEol:
        lineStart = save
        break
    of ibFootnoteDefinition:
      if options.hasGfmFootnotes:
        let save = lineStart
        if not lineStart.scanSpace(4) and not lineStart.isAtEol:
          lineStart = save
          break
    else: discard
    i += 1
  i

proc skipContainerPrefixes*(tree: Tree, b: Bytes, options: Options): int =
  var lineStart = newLineStart(b)
  discard scanContainers(tree, lineStart, options)
  lineStart.bytesScanned

# --- Unicode helpers for the delimiter runs ---

func isRustWhitespace*(r: Rune): bool =
  ## Rust's `char::is_whitespace`: the White_Space property.
  case r.int
  of 0x09 .. 0x0D, 0x20, 0x85, 0xA0, 0x1680, 0x2000 .. 0x200A, 0x2028, 0x2029,
      0x202F, 0x205F, 0x3000: true
  else: false

func runeBefore*(s: string, ix: int): Rune =
  ## The last char of `s[..ix]`.
  var a = ix - 1
  while a > 0 and (s[a].uint8 and 0xC0) == 0x80: dec a
  s.runeAt(a)

type
  TableParseMode = enum tpmScan, tpmActive, tpmDisabled

  FirstPass = object
    text: string
    bytes: Bytes
    tree: Tree
    beginListItem: int ## -1 for `None`
    lastLineBlank: bool
    allocs: Allocations
    options: Options
    lookupTable: array[256, bool]
    braceContextStack: seq[uint8]
    braceContextNext: int

func delimRunCanOpen(text: string, start: int, ix: int, runLen: int,
    mode: TableParseMode): bool =
  ## `s` is `text[start..]`, `suffix` is `text[ix..]`.
  if ix + runLen >= text.len:
    return false
  let nextChar = text.runeAt(ix + runLen)
  if nextChar.isRustWhitespace:
    return false
  if ix == start:
    return true
  if mode == tpmActive:
    if text[ix - 1] == '|' and not (ix - 2 >= start and text[ix - 2] == '\\'):
      return true
    if nextChar == Rune('|'):
      return false
  let delim = text[ix]
  if delim == '*' and not isPunctuation(nextChar):
    return true
  if delim == '~' and runLen > 1:
    return true
  let prevChar = runeBefore(text, ix)
  if delim == '~' and prevChar == Rune('~') and not isPunctuation(nextChar):
    return true
  prevChar.isRustWhitespace or
    (isPunctuation(prevChar) and
      (delim != '\'' or not (prevChar == Rune(']') or prevChar == Rune(')'))))

func delimRunCanClose(text: string, start: int, ix: int, runLen: int,
    mode: TableParseMode): bool =
  if ix == start:
    return false
  let prevChar = runeBefore(text, ix)
  if prevChar.isRustWhitespace:
    return false
  if ix + runLen >= text.len:
    return true
  let nextChar = text.runeAt(ix + runLen)
  if mode == tpmActive:
    if text[ix - 1] == '|' and not (ix - 2 >= start and text[ix - 2] == '\\'):
      return false
    if nextChar == Rune('|'):
      return true
  let delim = text[ix]
  if (delim == '*' or (delim == '~' and runLen > 1)) and not isPunctuation(prevChar):
    return true
  if delim == '~' and prevChar == Rune('~'):
    return true
  nextChar.isRustWhitespace or isPunctuation(nextChar)

func specialBytes(options: Options): array[256, bool] =
  for b in ['\n', '\r', '*', '_', '&', '\\', '[', ']', '<', '!', '`']:
    result[b.ord] = true
  if enableTables in options:
    result['|'.ord] = true
  if enableStrikethrough in options or enableSubscript in options:
    result['~'.ord] = true
  if enableSuperscript in options:
    result['^'.ord] = true
  if enableMath in options:
    result['$'.ord] = true
    result['{'.ord] = true
    result['}'.ord] = true
  if enableSmartPunctuation in options:
    for b in ['.', '-', '"', '\'']:
      result[b.ord] = true

func countHeaderCols(b: Bytes, pipes: int, start: int, lastPipeIx: int): int =
  var pipes = pipes
  var start = start
  start += scanWhitespaceNoNl(b.sub(start))
  if b[start] == '|':
    pipes -= 1
  if scanBlankLine(b.sub(lastPipeIx + 1)) >= 0: pipes else: pipes + 1

func getHtmlEndTag(t: Bytes): string =
  ## "" for `None`.
  const beginTags = ["pre", "style", "script", "textarea"]
  const endTags = ["</pre>", "</style>", "</script>", "</textarea>"]
  for k, begTag in beginTags:
    let tagLen = begTag.len
    if t.len < tagLen:
      break
    var eq = true
    for i in 0 ..< tagLen:
      if toLowerAscii(t[i]) != begTag[i]:
        eq = false
        break
    if not eq:
      continue
    if t.len == tagLen:
      return endTags[k]
    let s = t[tagLen]
    if isAsciiWhitespace(s) or s == '>':
      return endTags[k]
  const stBeginTags = ["!--", "?", "![CDATA["]
  const stEndTags = ["-->", "?>", "]]>"]
  for k, begTag in stBeginTags:
    if t.startsWith(begTag):
      return stEndTags[k]
  if t.len > 1 and t[0] == '!' and t[1] in {'a' .. 'z', 'A' .. 'Z'}:
    ">"
  else:
    ""

proc scanParagraphInterruptNoTable(b: Bytes, currentContainer: bool,
    hasFootnote: bool, definitionList: bool, tree: Tree,
    treePosition: int): bool =
  if scanEol(b) >= 0: return true
  if scanHrule(b)[0]: return true
  if scanAtxHeading(b).isSome: return true
  if scanCodeFence(b).isSome: return true
  if scanBlockquoteStart(b) >= 0: return true
  let li = scanListitem(b)
  if li.isSome:
    let (ix, delim, index, _) = li.get
    if not currentContainer or tree.isInTable or
        ((delim == '*' or delim == '-' or delim == '+' or index == 1) and
          scanBlankLine(b.sub(ix)) < 0):
      return true
  if b.startsWith("<") and
      (getHtmlEndTag(b.sub(1)) != "" or startsHtmlBlockType6(b.sub(1))):
    return true
  if definitionList:
    var cond = false
    if currentContainer:
      let cur = tree.peekUp
      if cur != 0 and tree.nodes[cur].item.body.kind in
          {ibParagraph, ibTightParagraph, ibMaybeDefinitionListTitle}:
        cond = true
    if not cond and treePosition < tree.spine.len:
      if tree.nodes[tree.spine[treePosition]].item.body.kind ==
          ibDefinitionListDefinition:
        cond = true
    if cond and b.startsWith(":"):
      return true
  if hasFootnote and b.startsWith("[^"):
    let r = scanLinkLabelRest(b.sub(2), proc (x: Bytes): int = -1, tree.isInTable)
    if r.isSome and b.isAt(2 + r.get[0], ':'):
      return true
  false

proc surgerizeTightList(tree: var Tree, listIx: TreeIndex) =
  var listItem = tree.nodes[listIx].child
  while listItem != 0:
    var nodeIx = tree.nodes[listItem].child
    while nodeIx != 0:
      if tree.nodes[nodeIx].item.body.kind == ibParagraph:
        tree.nodes[nodeIx].item.body = ib(ibTightParagraph)
      nodeIx = tree.nodes[nodeIx].next
    listItem = tree.nodes[listItem].next

proc fixupEndOfDefinitionList(tree: var Tree, listIx: TreeIndex) =
  var listItem = tree.nodes[listIx].child
  var previousListItem = 0
  while listItem != 0:
    case tree.nodes[listItem].item.body.kind
    of ibDefinitionListTitle, ibDefinitionListDefinition:
      previousListItem = listItem
      listItem = tree.nodes[listItem].next
    of ibMaybeDefinitionListTitle:
      tree.nodes[listItem].item.body = ib(ibParagraph)
      break
    else:
      break
  if previousListItem != 0:
    tree.truncateToParent(previousListItem)

func extractAttributeBlockContentFromHeaderText(heading: Bytes):
    (int, Option[Slice[int]]) =
  let headingLen = heading.len
  var ix = headingLen
  ix -= scanRevWhile(heading, proc (b: char): bool = b in {'\n', '\r', ' ', '\t'})
  if ix == 0:
    return (headingLen, none(Slice[int]))
  let attrBlockClose = ix - 1
  if not heading.isAt(attrBlockClose, '}'):
    return (headingLen, none(Slice[int]))
  ix -= 1
  ix -= scanRevWhile(heading.sub(0, ix), proc (b: char): bool =
    b notin {'{', '}', '<', '>', '\\', '\n', '\r'})
  if ix == 0:
    return (headingLen, none(Slice[int]))
  let attrBlockOpen = ix - 1
  if heading[attrBlockOpen] != '{':
    return (headingLen, none(Slice[int]))
  (attrBlockOpen, some(ix .. attrBlockClose - 1))

proc splitAsciiWhitespace(s: string): seq[string] =
  ## Rust's `str::split_ascii_whitespace`.
  var cur = ""
  for c in s:
    if c in {' ', '\t', '\n', '\x0c', '\r'}:
      if cur.len > 0:
        result.add cur
        cur = ""
    else:
      cur.add c
  if cur.len > 0:
    result.add cur

# --- FirstPass ---

proc pop(self: var FirstPass, ix: int) =
  let curIx = self.tree.pop()
  assert curIx != 0
  self.tree.nodes[curIx].item.`end` = ix
  if self.tree.nodes[curIx].item.body.kind == ibDefinitionList:
    fixupEndOfDefinitionList(self.tree, curIx)
    self.beginListItem = -1
  let body = self.tree.nodes[curIx].item.body
  if (body.kind == ibList and body.b1) or (body.kind == ibDefinitionList and body.b1):
    surgerizeTightList(self.tree, curIx)
    self.beginListItem = -1

proc finishEmptyListItem(self: var FirstPass) =
  if self.beginListItem >= 0:
    if self.lastLineBlank:
      let nodeIx = self.tree.peekUp
      if nodeIx != 0:
        if self.tree.nodes[nodeIx].item.body.kind in {ibListItem, ibDefinitionListDefinition}:
          self.pop(self.beginListItem)
  self.beginListItem = -1

proc finishList(self: var FirstPass, ix: int) =
  self.finishEmptyListItem()
  let nodeIx = self.tree.peekUp
  if nodeIx != 0:
    if self.tree.nodes[nodeIx].item.body.kind in {ibList, ibDefinitionList}:
      self.pop(ix)
  if self.lastLineBlank:
    let g = self.tree.peekGrandparent
    if g != 0:
      if self.tree.nodes[g].item.body.kind in {ibList, ibDefinitionList}:
        self.tree.nodes[g].item.body.b1 = false
    self.lastLineBlank = false

proc continueList(self: var FirstPass, start: int, ch: char, index: uint64) =
  self.finishEmptyListItem()
  let nodeIx = self.tree.peekUp
  if nodeIx != 0:
    let body = self.tree.nodes[nodeIx].item.body
    if body.kind == ibList:
      if body.c == ch:
        if self.lastLineBlank:
          self.tree.nodes[nodeIx].item.body.b1 = false
          self.lastLineBlank = false
        return
    self.finishList(start)
  var b = ibB(ibList, true)
  b.c = ch
  b.start = index
  self.tree.append(Item(start: start, `end`: 0, body: b))
  self.tree.push()
  self.lastLineBlank = false

proc scanParagraphInterrupt(self: FirstPass, b: Bytes, currentContainer: bool,
    treePosition: int): bool =
  if scanParagraphInterruptNoTable(b, currentContainer,
      enableFootnotes in self.options, enableDefinitionList in self.options,
      self.tree, treePosition):
    return true
  if enableTables notin self.options or not b.startsWith("|"):
    return false
  var pipes = 0
  var nextLineIx = 0
  var bsesc = false
  var lastPipeIx = 0
  for i in 0 ..< b.len:
    let byte = b[i]
    if byte == '\\':
      bsesc = true
      continue
    elif byte == '|' and not bsesc:
      pipes += 1
      lastPipeIx = i
    elif byte in {'\r', '\n'}:
      nextLineIx = i + scanEol(b.sub(i))
      break
    bsesc = false
  if nextLineIx == 0:
    return false
  var lineStart = newLineStart(b.sub(nextLineIx))
  if scanContainers(self.tree, lineStart, self.options) != self.tree.spineLen:
    return false
  let tableHeadIx = nextLineIx + lineStart.bytesScanned
  let (tableHeadBytes, alignment) = scanTableHead(b.sub(tableHeadIx))
  if tableHeadBytes == 0:
    return false
  let headerCount = countHeaderCols(b, pipes, 0, lastPipeIx)
  alignment.len == headerCount

proc scanNextLineOrLazyContinuation(self: FirstPass, b: Bytes): Option[LineStart] =
  var lineStart = newLineStart(b)
  let treePosition = scanContainers(self.tree, lineStart, self.options)
  let currentContainer = treePosition == self.tree.spineLen
  if not lineStart.scanSpace(4) and
      self.scanParagraphInterrupt(b.sub(lineStart.bytesScanned),
        currentContainer, treePosition):
    none(LineStart)
  else:
    lineStart.scanAllSpace()
    some(lineStart)

proc appendCodeText(self: var FirstPass, remainingSpace, start, `end`: int) =
  if remainingSpace > 0:
    let cowIx = self.allocs.allocateCow("   "[0 ..< remainingSpace])
    self.tree.append(Item(start: start, `end`: start, body: ibN(ibSynthesizeText, cowIx)))
  if self.text[`end` - 2] == '\r':
    self.tree.appendText(start, `end` - 2, false)
    self.tree.appendText(`end` - 1, `end`, false)
  else:
    self.tree.appendText(start, `end`, false)

proc appendHtmlLine(self: var FirstPass, remainingSpace, start, `end`: int) =
  if remainingSpace > 0:
    let cowIx = self.allocs.allocateCow("   "[0 ..< remainingSpace])
    self.tree.append(Item(start: start, `end`: start, body: ibN(ibSynthesizeText, cowIx)))
  if self.text[`end` - 2] == '\r':
    self.tree.append(Item(start: start, `end`: `end` - 2, body: ib(ibHtml)))
    self.tree.append(Item(start: `end` - 1, `end`: `end`, body: ib(ibHtml)))
  else:
    self.tree.append(Item(start: start, `end`: `end`, body: ib(ibHtml)))

proc extractAndParseHeadingAttributeBlock(self: var FirstPass, headerStart,
    headerEnd: int): (int, Option[HeadingAttributes]) =
  if enableHeadingAttributes notin self.options:
    return (headerEnd, none(HeadingAttributes))
  let headerBytes = self.bytes.sub(headerStart, headerEnd)
  let (contentLen, attrBlockRangeRel) =
    extractAttributeBlockContentFromHeaderText(headerBytes)
  let contentEnd = headerStart + contentLen
  var attrs = none(HeadingAttributes)
  if attrBlockRangeRel.isSome:
    let r = attrBlockRangeRel.get
    var inside = HeadingAttributes()
    for attr in splitAsciiWhitespace(self.text[headerStart + r.a .. headerStart + r.b]):
      if attr.len > 1:
        let firstByte = attr[0]
        if firstByte == '#':
          inside.id = some(attr[1 .. ^1])
        elif firstByte == '.':
          inside.classes.add attr[1 .. ^1]
        else:
          let eq = attr.find('=')
          if eq >= 0:
            inside.attrs.add (attr[0 ..< eq], some(attr[eq + 1 .. ^1]))
          else:
            inside.attrs.add (attr, none(string))
    attrs = some(inside)
  (contentEnd, attrs)

proc parseLine(self: var FirstPass, start: int, endOpt: int,
    mode: TableParseMode): (int, Option[Item]) =
  ## `endOpt` < 0 is `None`.
  let b = if endOpt >= 0: self.bytes.sub(0, endOpt) else: self.bytes
  let bytesLen = b.len
  var pipes = 0
  var lastPipeIx = start
  var beginText = start
  var backslashEscaped = false
  var ix = start
  var finalIx = -1
  var brk = none(Item)
  block loop:
    while ix < b.len:
      let byte = b[ix]
      if self.lookupTable[byte.ord]:
        var skip = 0
        template breakAtWith(at: int, val: Option[Item]) =
          finalIx = at
          brk = val
          break loop
        case byte
        of '\n', '\r':
          if mode == tpmActive:
            breakAtWith(ix, none(Item))
          var i = ix
          let eolBytes = scanEol(b.sub(ix))
          let endIx = ix + eolBytes
          let trailingBackslashes = scanRevWhile(b.sub(0, ix), proc (c: char): bool = c == '\\')
          if trailingBackslashes mod 2 == 1 and endIx < bytesLen:
            i -= 1
            self.tree.appendText(beginText, i, backslashEscaped)
            backslashEscaped = false
            breakAtWith(endIx, some(Item(start: i, `end`: endIx, body: ibB(ibHardBreak, true))))
          if mode == tpmScan and pipes > 0:
            let nextLineIx = ix + eolBytes
            var lineStart = newLineStart(b.sub(nextLineIx))
            if scanContainers(self.tree, lineStart, self.options) == self.tree.spineLen:
              let tableHeadIx = nextLineIx + lineStart.bytesScanned
              let (tableHeadBytes, alignment) = scanTableHead(b.sub(tableHeadIx))
              if tableHeadBytes > 0:
                let headerCount = countHeaderCols(b, pipes, start, lastPipeIx)
                if alignment.len == headerCount:
                  let alignmentIx = self.allocs.allocateAlignment(alignment)
                  let endIx = tableHeadIx + tableHeadBytes
                  breakAtWith(endIx, some(Item(start: i, `end`: endIx,
                    body: ibN(ibTable, alignmentIx))))
          let trailingWhitespace = scanRevWhile(b.sub(0, ix), isAsciiWhitespaceNoNl)
          if trailingWhitespace >= 2:
            i -= trailingWhitespace
            self.tree.appendText(beginText, i, backslashEscaped)
            backslashEscaped = false
            breakAtWith(endIx, some(Item(start: i, `end`: endIx, body: ibB(ibHardBreak, false))))
          self.tree.appendText(beginText, ix - trailingWhitespace, backslashEscaped)
          backslashEscaped = false
          breakAtWith(endIx, some(Item(start: i, `end`: endIx, body: ib(ibSoftBreak))))
        of '\\':
          if ix + 1 < bytesLen and isAsciiPunctuation(b[ix + 1]):
            self.tree.appendText(beginText, ix, backslashEscaped)
            if b[ix + 1] == '`':
              let count = 1 + scanChRepeat(b.sub(ix + 2), '`')
              var body = ibN(ibMaybeCode, count)
              body.b1 = true
              self.tree.append(Item(start: ix + 1, `end`: ix + count + 1, body: body))
              beginText = ix + 1 + count
              backslashEscaped = false
              skip = count
            elif b[ix + 1] == '|' and mode == tpmActive:
              beginText = ix + 1
              backslashEscaped = false
              skip = 1
            elif ix + 2 < bytesLen and b[ix + 1] == '\\' and b[ix + 2] == '|' and
                mode == tpmActive:
              beginText = ix + 2
              backslashEscaped = true
              skip = 2
            else:
              beginText = ix + 1
              backslashEscaped = true
              skip = 1
        of '*', '_', '~', '^':
          let c = byte
          let count = 1 + scanChRepeat(self.bytes.sub(ix + 1), c)
          let canOpen = delimRunCanOpen(self.text, start, ix, count, mode)
          let canClose = delimRunCanClose(self.text, start, ix, count, mode)
          let isValidSeq = (c != '~' or count <= 2) or (c == '~' and count == 2)
          if (canOpen or canClose) and isValidSeq:
            self.tree.appendText(beginText, ix, backslashEscaped)
            backslashEscaped = false
            for i in 0 ..< count:
              var body = ibN(ibMaybeEmphasis, count - i)
              body.b1 = canOpen
              body.b2 = canClose
              self.tree.append(Item(start: ix + i, `end`: ix + i + 1, body: body))
            beginText = ix + count
          skip = count - 1
        of '$':
          let nb = b.get(ix + 1)
          let canOpen = not (nb < 0 or isAsciiWhitespace(chr(nb)))
          let canClose = ix > start and not isAsciiWhitespace(b[ix - 1])
          var braceContext: uint8
          if self.braceContextStack.len > mathBraceContextMaxNesting:
            braceContext = uint8(self.braceContextNext and 0xff)
          elif self.braceContextStack.len > 0:
            braceContext = self.braceContextStack[^1]
          else:
            self.braceContextStack.add 0xff'u8
            braceContext = 0xff'u8
          self.tree.appendText(beginText, ix, backslashEscaped)
          var body = ibB(ibMaybeMath, canOpen)
          body.b2 = canClose
          body.c = chr(braceContext)
          self.tree.append(Item(start: ix, `end`: ix + 1, body: body))
          beginText = ix + 1
        of '{':
          if self.braceContextStack.len == mathBraceContextMaxNesting:
            self.braceContextStack.add uint8(self.braceContextNext and 0xff)
            self.braceContextNext = mathBraceContextMaxNesting
          elif self.braceContextStack.len > mathBraceContextMaxNesting:
            self.braceContextNext += 1
          elif self.braceContextStack.len > 0:
            self.braceContextStack.add uint8(self.braceContextNext and 0xff)
            self.braceContextNext += 1
        of '}':
          if self.braceContextStack.len == 1:
            self.braceContextStack[0] = self.braceContextStack[0] - 1 # wrapping
          elif self.braceContextStack.len > mathBraceContextMaxNesting:
            if self.braceContextNext <= mathBraceContextMaxNesting:
              discard self.braceContextStack.pop()
            else:
              self.braceContextNext -= 1
          else:
            if self.braceContextStack.len > 0:
              discard self.braceContextStack.pop()
        of '`':
          self.tree.appendText(beginText, ix, backslashEscaped)
          backslashEscaped = false
          let count = 1 + scanChRepeat(b.sub(ix + 1), '`')
          self.tree.append(Item(start: ix, `end`: ix + count, body: ibN(ibMaybeCode, count)))
          beginText = ix + count
          skip = count - 1
        of '<':
          if not b.isAt(ix + 1, '\\'):
            self.tree.appendText(beginText, ix, backslashEscaped)
            backslashEscaped = false
            self.tree.append(Item(start: ix, `end`: ix + 1, body: ib(ibMaybeHtml)))
            beginText = ix + 1
        of '!':
          if ix + 1 < bytesLen and b[ix + 1] == '[':
            self.tree.appendText(beginText, ix, backslashEscaped)
            backslashEscaped = false
            self.tree.append(Item(start: ix, `end`: ix + 2, body: ib(ibMaybeImage)))
            beginText = ix + 2
            skip = 1
        of '[':
          self.tree.appendText(beginText, ix, backslashEscaped)
          backslashEscaped = false
          self.tree.append(Item(start: ix, `end`: ix + 1, body: ib(ibMaybeLinkOpen)))
          beginText = ix + 1
        of ']':
          self.tree.appendText(beginText, ix, backslashEscaped)
          backslashEscaped = false
          self.tree.append(Item(start: ix, `end`: ix + 1, body: ibB(ibMaybeLinkClose, true)))
          beginText = ix + 1
        of '&':
          let (n, value) = scanEntity(b.sub(ix))
          if value.isSome:
            self.tree.appendText(beginText, ix, backslashEscaped)
            backslashEscaped = false
            let cow = self.allocs.allocateCow(value.get)
            self.tree.append(Item(start: ix, `end`: ix + n, body: ibN(ibSynthesizeText, cow)))
            beginText = ix + n
            skip = n - 1
        of '|':
          if ix != 0 and b[ix - 1] == '\\':
            discard
          elif mode == tpmActive:
            breakAtWith(ix, none(Item))
          else:
            lastPipeIx = ix
            pipes += 1
        of '.':
          if ix + 2 < b.len and b[ix + 1] == '.' and b[ix + 2] == '.':
            self.tree.appendText(beginText, ix, backslashEscaped)
            backslashEscaped = false
            var body = ib(ibSynthesizeChar)
            body.rune = Rune(0x2026)
            self.tree.append(Item(start: ix, `end`: ix + 3, body: body))
            beginText = ix + 3
            skip = 2
        of '-':
          let count = 1 + scanChRepeat(b.sub(ix + 1), '-')
          if count != 1:
            var itembody: ItemBody
            if count == 2:
              itembody = ib(ibSynthesizeChar)
              itembody.rune = Rune(0x2013)
            elif count == 3:
              itembody = ib(ibSynthesizeChar)
              itembody.rune = Rune(0x2014)
            else:
              var ems, ens: int
              case count mod 6
              of 0, 3: (ems, ens) = (count div 3, 0)
              of 2, 4: (ems, ens) = (0, count div 2)
              of 1: (ems, ens) = (count div 3 - 1, 2)
              else: (ems, ens) = (count div 3, 1)
              var buf = ""
              for _ in 0 ..< ems: buf.add "—"
              for _ in 0 ..< ens: buf.add "–"
              itembody = ibN(ibSynthesizeText, self.allocs.allocateCow(buf))
            self.tree.appendText(beginText, ix, backslashEscaped)
            backslashEscaped = false
            self.tree.append(Item(start: ix, `end`: ix + count, body: itembody))
            beginText = ix + count
            skip = count - 1
        of '\'', '"':
          let c = byte
          let canOpen = delimRunCanOpen(self.text, start, ix, 1, mode)
          let canClose = delimRunCanClose(self.text, start, ix, 1, mode)
          self.tree.appendText(beginText, ix, backslashEscaped)
          backslashEscaped = false
          var body = ibB(ibMaybeSmartQuote, canOpen)
          body.b2 = canClose
          body.c = c
          self.tree.append(Item(start: ix, `end`: ix + 1, body: body))
          beginText = ix + 1
        else: discard
        ix += skip
      ix += 1
    finalIx = ix
  if brk.isNone:
    let trailingWhitespace = scanRevWhile(b.sub(beginText, finalIx), isAsciiWhitespaceNoNl)
    self.tree.appendText(beginText, finalIx - trailingWhitespace, backslashEscaped)
  (finalIx, brk)

proc parseTableRowInner(self: var FirstPass, ix: int, rowCells: int,
    missingEmptyCells: var int): Option[(int, TreeIndex)] =
  const maxAutocompletedCells = 1 shl 18
  var ix = ix
  var cells = 0
  var finalCellIx = 0
  let oldCur = self.tree.cur
  let rowIx = self.tree.append(Item(start: ix, `end`: 0, body: ib(ibTableRow)))
  self.tree.push()
  while true:
    ix += scanCh(self.bytes.sub(ix), '|')
    let startIx = ix
    ix += scanWhitespaceNoNl(self.bytes.sub(ix))
    let eolBytes = scanEol(self.bytes.sub(ix))
    if eolBytes >= 0:
      ix += eolBytes
      break
    let cellIx = self.tree.append(Item(start: startIx, `end`: ix, body: ib(ibTableCell)))
    self.tree.push()
    let (nextIx, _) = self.parseLine(ix, -1, tpmActive)
    self.tree.nodes[cellIx].item.`end` = nextIx
    self.tree.pop()
    ix = nextIx
    cells += 1
    if cells == rowCells:
      finalCellIx = cellIx
  if oldCur != 0 and cells == 0:
    self.pop(ix)
    self.tree.nodes[oldCur].next = 0
    return
  for _ in cells ..< rowCells:
    if missingEmptyCells >= maxAutocompletedCells:
      return
    missingEmptyCells += 1
    self.tree.append(Item(start: ix, `end`: ix, body: ib(ibTableCell)))
  if finalCellIx != 0:
    self.tree.nodes[finalCellIx].next = 0
  self.pop(ix)
  some((ix, rowIx))

proc parseTableRow(self: var FirstPass, ix: int, rowCells: int,
    missingEmptyCells: var int): Option[(int, TreeIndex)] =
  var ix = ix
  var lineStart = newLineStart(self.bytes.sub(ix))
  let treePosition = scanContainers(self.tree, lineStart, self.options)
  let currentContainer = treePosition == self.tree.spineLen
  if not currentContainer:
    return
  lineStart.scanAllSpace()
  ix += lineStart.bytesScanned
  if scanParagraphInterruptNoTable(self.bytes.sub(ix), currentContainer,
      enableFootnotes in self.options, enableDefinitionList in self.options,
      self.tree, treePosition):
    return
  self.parseTableRowInner(ix, rowCells, missingEmptyCells)

proc parseTable(self: var FirstPass, tableCols, headStart, bodyStart: int): Option[int] =
  var missingEmptyCells = 0
  let head = self.parseTableRowInner(headStart, tableCols, missingEmptyCells)
  if head.isNone: return
  let theadIx = head.get[1]
  self.tree.nodes[theadIx].item.body = ib(ibTableHead)
  var ix = bodyStart
  while true:
    let r = self.parseTableRow(ix, tableCols, missingEmptyCells)
    if r.isNone: break
    ix = r.get[0]
  self.pop(ix)
  some(ix)

proc parseSetextHeading(self: var FirstPass, ix: int, nodeIx: TreeIndex,
    hasTrailingContent: bool): int =
  ## -1 for `None`.
  let s = scanSetextHeading(self.bytes.sub(ix))
  if s.isNone: return -1
  let (n, level) = s.get
  var attrs = none(HeadingAttributes)
  if self.tree.cur != 0:
    let curIx = self.tree.cur
    let parentIx = self.tree.peekUp
    let headerStart = self.tree.nodes[parentIx].item.start
    let headerEnd = self.tree.nodes[curIx].item.`end`
    let (contentEnd, attrs2) =
      self.extractAndParseHeadingAttributeBlock(headerStart, headerEnd)
    attrs = attrs2
    let newEnd =
      if hasTrailingContent:
        contentEnd
      else:
        var lastLineStart = headerStart
        if attrs.isSome:
          while true:
            let nextLineStart =
              lastLineStart + scanNextline(self.bytes.sub(lastLineStart, contentEnd))
            if nextLineStart >= contentEnd:
              break
            var lineStart = newLineStart(self.bytes.sub(nextLineStart, contentEnd))
            if scanContainers(self.tree, lineStart, self.options) != self.tree.spineLen:
              break
            lastLineStart = nextLineStart + lineStart.bytesScanned
        let trailingWs = scanRevWhile(self.bytes.sub(lastLineStart, contentEnd),
          isAsciiWhitespaceNoNl)
        contentEnd - trailingWs
    if attrs.isSome:
      self.tree.truncateSiblings(newEnd)
    if self.tree.cur != 0:
      self.tree.nodes[self.tree.cur].item.`end` = newEnd
  var body = ib(ibHeading)
  body.level = level
  if attrs.isSome:
    body.n = self.allocs.allocateHeading(attrs.get)
  self.tree.nodes[nodeIx].item.body = body
  ix + n

proc parseParagraph(self: var FirstPass, startIx: int, tasklistMarker: Option[Item]): int =
  let up = self.tree.peekUp
  var body: ItemBody
  if up != 0 and self.tree.nodes[up].item.body.kind == ibDefinitionList:
    if self.tree.cur == 0 or
        self.tree.nodes[self.tree.cur].item.body.kind == ibDefinitionListDefinition:
      self.lastLineBlank = false
      body = ib(ibMaybeDefinitionListTitle)
    else:
      self.finishList(startIx)
      body = ib(ibParagraph)
  else:
    self.finishList(startIx)
    body = ib(ibParagraph)
  let nodeIx = self.tree.append(Item(start: startIx, `end`: 0, body: body))
  self.tree.push()
  if tasklistMarker.isSome:
    self.tree.append(tasklistMarker.get)
  var ix = startIx
  while true:
    let scanMode =
      if enableTables in self.options and ix == startIx: tpmScan else: tpmDisabled
    let (nextIx, brk) = self.parseLine(ix, -1, scanMode)
    if brk.isSome and brk.get.body.kind == ibTable:
      let alignmentIx = brk.get.body.n
      let tableCols = self.allocs.alignments[alignmentIx].len
      self.tree.nodes[nodeIx].item.body = ibN(ibTable, alignmentIx)
      self.tree.nodes[nodeIx].child = 0
      self.tree.pop()
      if body.kind == ibMaybeDefinitionListTitle:
        self.finishList(ix)
      self.tree.push()
      let r = self.parseTable(tableCols, ix, nextIx)
      if r.isSome:
        return r.get
    ix = nextIx
    var lineStart = newLineStart(self.bytes.sub(ix))
    let treePosition = scanContainers(self.tree, lineStart, self.options)
    let currentContainer = treePosition == self.tree.spineLen
    var trailingBackslashPos = -1
    if brk.isSome and brk.get.body.kind == ibHardBreak and brk.get.body.b1 and
        self.text[brk.get.start] == '\\':
      trailingBackslashPos = brk.get.start
    if not lineStart.scanSpace(4):
      let ixNew = ix + lineStart.bytesScanned
      if currentContainer:
        let ixSetext = self.parseSetextHeading(ixNew, nodeIx, trailingBackslashPos >= 0)
        if ixSetext >= 0:
          if trailingBackslashPos >= 0:
            self.tree.appendText(trailingBackslashPos, trailingBackslashPos + 1, false)
          self.pop(ixSetext)
          if body.kind == ibMaybeDefinitionListTitle:
            self.finishList(ix)
          return ixSetext
      let suffix = self.bytes.sub(ixNew)
      if self.scanParagraphInterrupt(suffix, currentContainer, treePosition):
        if trailingBackslashPos >= 0:
          self.tree.appendText(trailingBackslashPos, trailingBackslashPos + 1, false)
        break
    lineStart.scanAllSpace()
    if lineStart.isAtEol:
      if trailingBackslashPos >= 0:
        self.tree.appendText(trailingBackslashPos, trailingBackslashPos + 1, false)
      break
    ix = nextIx + lineStart.bytesScanned
    if brk.isSome:
      self.tree.append(brk.get)
  self.pop(ix)
  ix

proc parseHtmlBlockType1To5(self: var FirstPass, startIx: int, htmlEndTag: string,
    remainingSpace, indent: int): int =
  var remainingSpace = remainingSpace
  var indent = indent
  self.tree.append(Item(start: startIx, `end`: 0, body: ib(ibHtmlBlock)))
  self.tree.push()
  var ix = startIx
  var endIx: int
  while true:
    let lineStartIx = ix
    ix += scanNextline(self.bytes.sub(ix))
    self.appendHtmlLine(max(remainingSpace, indent), lineStartIx, ix)
    var lineStart = newLineStart(self.bytes.sub(ix))
    let nContainers = scanContainers(self.tree, lineStart, self.options)
    if nContainers < self.tree.spineLen:
      endIx = ix
      break
    if htmlEndTag in self.text[lineStartIx ..< ix]:
      endIx = ix
      break
    let nextLineIx = ix + lineStart.bytesScanned
    if nextLineIx == self.text.len:
      endIx = nextLineIx
      break
    ix = nextLineIx
    remainingSpace = lineStart.remainingSpace
    indent = 0
  self.pop(endIx)
  ix

proc parseHtmlBlockType6Or7(self: var FirstPass, startIx: int,
    remainingSpace, indent: int): int =
  var remainingSpace = remainingSpace
  var indent = indent
  self.tree.append(Item(start: startIx, `end`: 0, body: ib(ibHtmlBlock)))
  self.tree.push()
  var ix = startIx
  var endIx: int
  while true:
    let lineStartIx = ix
    ix += scanNextline(self.bytes.sub(ix))
    self.appendHtmlLine(max(remainingSpace, indent), lineStartIx, ix)
    var lineStart = newLineStart(self.bytes.sub(ix))
    let nContainers = scanContainers(self.tree, lineStart, self.options)
    if nContainers < self.tree.spineLen or lineStart.isAtEol:
      endIx = ix
      break
    let nextLineIx = ix + lineStart.bytesScanned
    if nextLineIx == self.text.len or scanBlankLine(self.bytes.sub(nextLineIx)) >= 0:
      endIx = nextLineIx
      break
    ix = nextLineIx
    remainingSpace = lineStart.remainingSpace
    indent = 0
  self.pop(endIx)
  ix

proc parseIndentedCodeBlock(self: var FirstPass, startIx: int, remainingSpace: int): int =
  var remainingSpace = remainingSpace
  self.tree.append(Item(start: startIx, `end`: 0, body: ib(ibIndentCodeBlock)))
  self.tree.push()
  var lastNonblankChild = 0
  var lastNonblankIx = 0
  var endIx = 0
  self.lastLineBlank = false
  var ix = startIx
  while true:
    let lineStartIx = ix
    ix += scanNextline(self.bytes.sub(ix))
    self.appendCodeText(remainingSpace, lineStartIx, ix)
    if not self.lastLineBlank:
      lastNonblankChild = self.tree.cur
      lastNonblankIx = ix
      endIx = ix
    var lineStart = newLineStart(self.bytes.sub(ix))
    let nContainers = scanContainers(self.tree, lineStart, self.options)
    if nContainers < self.tree.spineLen or
        not (lineStart.scanSpace(4) or lineStart.isAtEol):
      break
    let nextLineIx = ix + lineStart.bytesScanned
    if nextLineIx == self.text.len:
      break
    ix = nextLineIx
    remainingSpace = lineStart.remainingSpace
    self.lastLineBlank = scanBlankLine(self.bytes.sub(ix)) >= 0
  if lastNonblankChild != 0:
    self.tree.nodes[lastNonblankChild].next = 0
    self.tree.nodes[lastNonblankChild].item.`end` = lastNonblankIx
  self.pop(endIx)
  ix

proc parseFencedCodeBlock(self: var FirstPass, startIx, indent: int, fenceCh: char,
    nFenceChar: int): int =
  var infoStart = startIx + nFenceChar
  infoStart += scanWhitespaceNoNl(self.bytes.sub(infoStart))
  var ix = infoStart + scanNextline(self.bytes.sub(infoStart))
  let infoEnd = ix - scanRevWhile(self.bytes.sub(infoStart, ix), isAsciiWhitespace)
  let infoString = unescape(self.text[infoStart ..< infoEnd], self.tree.isInTable)
  self.tree.append(Item(start: startIx, `end`: 0,
    body: ibN(ibFencedCodeBlock, self.allocs.allocateCow(infoString))))
  self.tree.push()
  while true:
    var lineStart = newLineStart(self.bytes.sub(ix))
    let nContainers = scanContainers(self.tree, lineStart, self.options)
    if nContainers < self.tree.spineLen:
      self.pop(ix)
      return ix
    discard lineStart.scanSpace(indent)
    var closeLineStart = lineStart
    if not closeLineStart.scanSpace(4 - indent):
      let closeIx = ix + closeLineStart.bytesScanned
      let n = scanClosingCodeFence(self.bytes.sub(closeIx), fenceCh, nFenceChar)
      if n >= 0:
        ix = closeIx + n
        self.pop(ix)
        return ix + max(scanBlankLine(self.bytes.sub(ix)), 0)
    let remainingSpace = lineStart.remainingSpace
    ix += lineStart.bytesScanned
    let nextIx = ix + scanNextline(self.bytes.sub(ix))
    self.appendCodeText(remainingSpace, ix, nextIx)
    ix = nextIx

proc parseMetadataBlock(self: var FirstPass, startIx: int, metadataBlockCh: char): int =
  let kind =
    case metadataBlockCh
    of '-': mbkYamlStyle
    of '+': mbkPlusesStyle
    else: raiseAssert "Erroneous metadata block character when parsing metadata block"
  var ix = startIx + 3 + scanNextline(self.bytes.sub(startIx + 3))
  var body = ib(ibMetadataBlock)
  body.metadata = kind
  self.tree.append(Item(start: startIx, `end`: 0, body: body))
  self.tree.push()
  while true:
    var lineStart = newLineStart(self.bytes.sub(ix))
    let nContainers = scanContainers(self.tree, lineStart, self.options)
    if nContainers < self.tree.spineLen:
      break
    if calcIndent(self.bytes.sub(ix), 4)[1] == 0:
      let n = scanClosingMetadataBlock(self.bytes.sub(ix), metadataBlockCh)
      if n >= 0:
        ix += n
        break
    let remainingSpace = lineStart.remainingSpace
    ix += lineStart.bytesScanned
    let nextIx = ix + scanNextline(self.bytes.sub(ix))
    self.appendCodeText(remainingSpace, ix, nextIx)
    ix = nextIx
  self.pop(ix)
  ix + max(scanBlankLine(self.bytes.sub(ix)), 0)

proc parseHrule(self: var FirstPass, hruleSize, ix: int): int =
  self.tree.append(Item(start: ix, `end`: ix + hruleSize, body: ib(ibRule)))
  ix + hruleSize

proc parseAtxHeading(self: var FirstPass, start: int, atxLevel: HeadingLevel): int =
  var ix = start
  let headingIx = self.tree.append(Item(start: start, `end`: 0, body: ib(ibRoot)))
  ix += ord(atxLevel)
  let eolBytes = scanEol(self.bytes.sub(ix))
  if eolBytes >= 0:
    self.tree.nodes[headingIx].item.`end` = ix + eolBytes
    var body = ib(ibHeading)
    body.level = atxLevel
    self.tree.nodes[headingIx].item.body = body
    return ix + eolBytes
  let skipSpaces = scanWhitespaceNoNl(self.bytes.sub(ix))
  ix += skipSpaces
  let headerStart = ix
  let headerNodeIdx = self.tree.push()
  var e, contentEnd: int
  var attrs = none(HeadingAttributes)
  if enableHeadingAttributes in self.options:
    let headerEnd = headerStart + scanNextline(self.bytes.sub(headerStart))
    let (ce, a) = self.extractAndParseHeadingAttributeBlock(headerStart, headerEnd)
    discard self.parseLine(ix, ce, tpmDisabled)
    (e, contentEnd, attrs) = (headerEnd, ce, a)
  else:
    let (lineIx, lineBrk) = self.parseLine(ix, -1, tpmDisabled)
    ix = lineIx
    if lineBrk.isSome and lineBrk.get.body.kind == ibHardBreak and lineBrk.get.body.b1:
      self.tree.appendText(lineBrk.get.start, lineBrk.get.`end`, false)
    (e, contentEnd) = (ix, ix)
  self.tree.nodes[headerNodeIdx].item.`end` = e
  var emptyTextNode = false
  if self.tree.cur != 0:
    let curIx = self.tree.cur
    let headerText = self.bytes.sub(headerStart, contentEnd)
    var limit = 0
    for k in countdown(headerText.len - 1, 0):
      if headerText[k] notin {'\n', '\r', ' '}:
        limit = k + 1
        break
    var closer = 0
    for k in countdown(limit - 1, 0):
      if headerText[k] != '#':
        closer = k + 1
        break
    if closer == 0:
      limit = closer
    else:
      let spaces = scanRevWhile(headerText.sub(0, closer), proc (b: char): bool = b == ' ')
      if spaces > 0:
        limit = closer - spaces
    self.tree.nodes[curIx].item.`end` = limit + headerStart
    if limit == 0:
      emptyTextNode = true
  if emptyTextNode:
    self.tree.removeNode()
  else:
    self.tree.pop()
  var body = ib(ibHeading)
  body.level = atxLevel
  if attrs.isSome:
    body.n = self.allocs.allocateHeading(attrs.get)
  self.tree.nodes[headingIx].item.body = body
  e

proc parseRefdefLabel(self: FirstPass, start: int): Option[(int, string)] =
  let selfp = unsafeAddr self
  scanLinkLabelRest(self.bytes.sub(start), proc (b: Bytes): int =
    var lineStart = newLineStart(b)
    let treePosition = scanContainers(selfp.tree, lineStart, selfp.options)
    let currentContainer = treePosition == selfp.tree.spineLen
    if lineStart.scanSpace(4):
      return lineStart.bytesScanned
    let bytesScanned = lineStart.bytesScanned
    let suffix = b.sub(bytesScanned)
    if selfp[].scanParagraphInterrupt(suffix, currentContainer, treePosition) or
        (currentContainer and scanSetextHeading(suffix).isSome):
      -1
    else:
      bytesScanned
  , self.tree.isInTable)

proc parseFootnote(self: var FirstPass, start: int): int =
  ## -1 for `None`.
  let b = self.bytes.sub(start)
  if not b.startsWith("[^"):
    return -1
  var r: Option[(int, string)]
  if self.options.hasGfmFootnotes:
    r = scanLinkLabelRest(self.bytes.sub(start + 2), proc (x: Bytes): int = -1,
      self.tree.isInTable)
  else:
    r = self.parseRefdefLabel(start + 2)
  if r.isNone: return -1
  var (i, label) = r.get
  if self.options.hasGfmFootnotes and ('\r' in label or '\n' in label):
    return -1
  i += 2
  if not b.isAt(i, ':'):
    return -1
  i += 1
  self.finishList(start)
  let up = self.tree.peekUp
  if up != 0 and self.tree.nodes[up].item.body.kind == ibFootnoteDefinition:
    self.pop(start)
  if self.options.hasGfmFootnotes:
    i += scanWhitespaceNoNl(b.sub(i))
  self.allocs.footdefs[foldCase(label)] = FootnoteDef(useCount: 0)
  self.tree.append(Item(start: start, `end`: 0,
    body: ibN(ibFootnoteDefinition, self.allocs.allocateCow(label))))
  self.tree.push()
  i

proc scanRefdefSpace(self: FirstPass, b: Bytes, i: int): Option[(int, int)] =
  var i = i
  var newlines = 0
  while true:
    let whitespaces = scanWhitespaceNoNl(b.sub(i))
    i += whitespaces
    let eolBytes = scanEol(b.sub(i))
    if eolBytes >= 0:
      i += eolBytes
      newlines += 1
      if newlines > 1:
        return
    else:
      break
    var lineStart = newLineStart(b.sub(i))
    let treePosition = scanContainers(self.tree, lineStart, self.options)
    let currentContainer = treePosition == self.tree.spineLen
    if not lineStart.scanSpace(4):
      let suffix = b.sub(i + lineStart.bytesScanned)
      if self.scanParagraphInterrupt(suffix, currentContainer, treePosition) or
          scanSetextHeading(suffix).isSome:
        return
    i += lineStart.bytesScanned
  some((i, newlines))

proc scanRefdefTitle(self: FirstPass, textStart: int): Option[(int, string)] =
  ## `text` is `self.text[textStart..]`.
  let b = self.bytes.sub(textStart)
  template text(a, e: int): string = self.text[textStart + a ..< textStart + e]
  if b.isEmpty: return
  let closingDelim =
    case b[0]
    of '\'': '\''
    of '"': '"'
    of '(': ')'
    else: return
  var bytecount = 1
  var lineBegin = 1
  var hasLinebuf = false
  var linebuf = ""
  while bytecount < b.len:
    let c = b[bytecount]
    if c == '(' and closingDelim == ')':
      return
    elif c in {'\n', '\r'}:
      hasLinebuf = true
      linebuf.add text(lineBegin, bytecount)
      linebuf.add '\n'
      bytecount += 1
      if c == '\r' and b.isAt(bytecount, '\n'):
        bytecount += 1
      var lineStart = newLineStart(b.sub(bytecount))
      let treePosition = scanContainers(self.tree, lineStart, self.options)
      let currentContainer = treePosition == self.tree.spineLen
      if not lineStart.scanSpace(4):
        let suffix = b.sub(bytecount + lineStart.bytesScanned)
        if self.scanParagraphInterrupt(suffix, currentContainer, treePosition) or
            scanSetextHeading(suffix).isSome:
          return
      lineStart.scanAllSpace()
      bytecount += lineStart.bytesScanned
      lineBegin = bytecount
      if scanBlankLine(b.sub(bytecount)) >= 0:
        return
    elif c == '\\':
      bytecount += 1
      if bytecount < b.len:
        let c = b[bytecount]
        if c != '\r' and c != '\n':
          bytecount += 1
    elif c == closingDelim:
      let cow =
        if hasLinebuf:
          linebuf.add text(lineBegin, bytecount)
          linebuf
        else:
          text(lineBegin, bytecount)
      return some((bytecount + 1, cow))
    else:
      bytecount += 1
  none((int, string))

proc scanRefdef(self: FirstPass, spanStart, start: int): Option[(int, LinkDef)] =
  let sp = self.scanRefdefSpace(self.bytes, start)
  if sp.isNone: return
  var i = sp.get[0]
  let d = scanLinkDest(self.bytes, i, linkMaxNestedParens)
  if d.isNone: return
  let (destLength, dest0) = d.get
  if destLength == 0:
    return
  let dest = unescape(dest0, self.tree.isInTable)
  i += destLength
  var backup = (i - start, LinkDef(dest: dest, title: none(string), span: spanStart .. i - 1))
  var newlines: int
  let sp2 = self.scanRefdefSpace(self.bytes, i)
  if sp2.isSome:
    var (newI, nl) = sp2.get
    if i == self.text.len:
      nl += 1
    if newI == i and nl == 0:
      return
    if nl > 1:
      return some(backup)
    (i, newlines) = (newI, nl)
  else:
    return some(backup)
  let t = self.scanRefdefTitle(i)
  if t.isSome:
    let (titleLength, title) = t.get
    i += titleLength
    if scanBlankLine(self.bytes.sub(i)) >= 0:
      backup[0] = i - start
      backup[1].span = spanStart .. i - 1
      backup[1].title = some(unescape(title, self.tree.isInTable))
      return some(backup)
  if newlines > 0:
    some(backup)
  else:
    none((int, LinkDef))

proc parseRefdefTotal(self: FirstPass, start: int): Option[(int, string, LinkDef)] =
  let b = self.bytes.sub(start)
  if not b.isAt(0, '['):
    return
  let l = self.parseRefdefLabel(start + 1)
  if l.isNone: return
  var (i, label) = l.get
  i += 1
  if not b.isAt(i, ':'):
    return
  i += 1
  let r = self.scanRefdef(start, start + i)
  if r.isNone: return
  let (bytecount, linkDef) = r.get
  some((bytecount + i, label, linkDef))

proc parseBlock(self: var FirstPass, startIx: int): int =
  var startIx = startIx
  var lineStart = newLineStart(self.bytes.sub(startIx))
  self.braceContextStack.setLen 0
  self.braceContextNext = 0
  let i = scanContainers(self.tree, lineStart, self.options)
  for _ in i ..< self.tree.spineLen:
    self.pop(startIx)
  if enableOldFootnotes <= self.options:
    let nodeIx = self.tree.peekUp
    if nodeIx != 0 and self.tree.nodes[nodeIx].item.body.kind == ibFootnoteDefinition:
      if self.lastLineBlank:
        self.pop(startIx)
  while true:
    let save = lineStart
    let outerIndent = lineStart.scanSpaceUpto(4)
    if outerIndent >= 4:
      lineStart = save
      break
    if enableFootnotes in self.options:
      let containerStart = startIx + lineStart.bytesScanned
      let bytecount = self.parseFootnote(containerStart)
      if bytecount >= 0:
        startIx = containerStart + bytecount
        if enableOldFootnotes <= self.options:
          startIx += max(scanBlankLine(self.bytes.sub(startIx)), 0)
        lineStart = newLineStart(self.bytes.sub(startIx))
        continue
    let containerStart = startIx + lineStart.bytesScanned
    let marker = lineStart.scanListMarkerWithIndent(outerIndent)
    if marker.isSome:
      let (ch, index, indent) = marker.get
      let afterMarkerIndex = startIx + lineStart.bytesScanned
      self.continueList(containerStart - outerIndent, ch, index)
      self.tree.append(Item(start: containerStart - outerIndent,
        `end`: afterMarkerIndex, body: ibN(ibListItem, indent)))
      self.tree.push()
      let n = scanBlankLine(self.bytes.sub(afterMarkerIndex))
      if n >= 0:
        self.beginListItem = afterMarkerIndex + n
        return afterMarkerIndex + n
      if enableTasklists in self.options:
        let checked = lineStart.scanTaskListMarker()
        if checked.isSome:
          let taskListMarker = Item(start: afterMarkerIndex,
            `end`: startIx + lineStart.bytesScanned,
            body: ibB(ibTaskListMarker, checked.get))
          let n = scanBlankLine(self.bytes.sub(taskListMarker.`end`))
          if n >= 0:
            self.tree.append(taskListMarker)
            self.beginListItem = taskListMarker.`end` + n
            return taskListMarker.`end` + n
          else:
            lineStart.scanAllSpace()
            let ix = startIx + lineStart.bytesScanned
            return self.parseParagraph(ix, some(taskListMarker))
      continue
    # The definition list marker.
    var defIndent = -1
    var defChild = 0
    if enableDefinitionList in self.options and self.tree.cur != 0:
      let cur = self.tree.cur
      if self.tree.nodes[cur].item.body.kind in {ibParagraph, ibTightParagraph,
          ibMaybeDefinitionListTitle, ibDefinitionListDefinition}:
        defIndent = lineStart.scanDefinitionListDefinitionMarkerWithIndent(outerIndent)
        defChild = self.tree.nodes[cur].child
    if defIndent >= 0:
      let cur = self.tree.cur
      case self.tree.nodes[cur].item.body.kind
      of ibParagraph, ibTightParagraph:
        self.tree.nodes[cur].item.body = ibB(ibDefinitionList, true)
        let (start, e) = (self.tree.nodes[cur].item.start, self.tree.nodes[cur].item.`end`)
        let listIdx = self.tree.cur
        let titleIdx = self.tree.createNode(Item(start: start, `end`: e,
          body: ib(ibDefinitionListTitle)))
        self.tree.nodes[titleIdx].child = defChild
        self.tree.nodes[listIdx].child = titleIdx
        self.tree.push()
      of ibMaybeDefinitionListTitle:
        self.tree.nodes[cur].item.body = ib(ibDefinitionListTitle)
      of ibDefinitionListDefinition: discard
      else: raiseAssert "unreachable"
      let afterMarkerIndex = startIx + lineStart.bytesScanned
      self.tree.append(Item(start: containerStart - outerIndent,
        `end`: afterMarkerIndex, body: ibN(ibDefinitionListDefinition, defIndent)))
      let up = self.tree.peekUp
      if up != 0 and self.tree.nodes[up].item.body.kind == ibDefinitionList:
        if self.lastLineBlank:
          self.tree.nodes[up].item.body.b1 = false
          self.lastLineBlank = false
      self.tree.push()
      let n = scanBlankLine(self.bytes.sub(afterMarkerIndex))
      if n >= 0:
        self.beginListItem = afterMarkerIndex + n
        return afterMarkerIndex + n
      continue
    if lineStart.scanBlockquoteMarker():
      let kind =
        if enableGfm in self.options: lineStart.scanBlockquoteTag()
        else: none(BlockQuoteKind)
      self.finishList(startIx)
      var body = ib(ibBlockQuote)
      body.quote = kind
      self.tree.append(Item(start: containerStart, `end`: 0, body: body))
      self.tree.push()
      if kind.isSome:
        let ix = startIx + lineStart.bytesScanned
        var lazyLineStart = newLineStart(self.bytes.sub(ix))
        let treePosition = scanContainers(self.tree, lazyLineStart, self.options)
        let currentContainer = treePosition == self.tree.spineLen
        if not lazyLineStart.scanSpace(4) and
            self.scanParagraphInterrupt(self.bytes.sub(ix + lazyLineStart.bytesScanned),
              currentContainer, treePosition):
          return ix
        else:
          lineStart = lazyLineStart
          lineStart.scanAllSpace()
          startIx = ix
          break
      continue
    lineStart = save
    break

  let ix = startIx + lineStart.bytesScanned
  let n = scanBlankLine(self.bytes.sub(ix))
  if n >= 0:
    let nodeIx = self.tree.peekUp
    if nodeIx != 0:
      case self.tree.nodes[nodeIx].item.body.kind
      of ibBlockQuote: discard
      of ibListItem, ibDefinitionListDefinition:
        if self.beginListItem >= 0:
          self.lastLineBlank = true
          self.tree.nodes[nodeIx].item.body.n = 0
        else:
          self.lastLineBlank = true
      else:
        self.lastLineBlank = true
    else:
      self.lastLineBlank = true
    return ix + n

  let remainingSpace = lineStart.remainingSpace
  let indent = lineStart.scanSpaceUpto(4)
  if indent == 4:
    self.finishList(startIx)
    let ix = startIx + lineStart.bytesScanned
    let remainingSpace = lineStart.remainingSpace
    return self.parseIndentedCodeBlock(ix, remainingSpace)

  let ix2 = startIx + lineStart.bytesScanned
  if indent == 0:
    let m = scanMetadataBlock(self.bytes.sub(ix2),
      enableYamlStyleMetadataBlocks in self.options,
      enablePlusesDelimitedMetadataBlocks in self.options)
    if m.isSome:
      self.finishList(startIx)
      return self.parseMetadataBlock(ix2, m.get[1])

  if self.text[ix2] == '<':
    let htmlEndTag = getHtmlEndTag(self.bytes.sub(ix2 + 1))
    if htmlEndTag != "":
      self.finishList(startIx)
      return self.parseHtmlBlockType1To5(ix2, htmlEndTag, remainingSpace, indent)
    if startsHtmlBlockType6(self.bytes.sub(ix2 + 1)):
      self.finishList(startIx)
      return self.parseHtmlBlockType6Or7(ix2, remainingSpace, indent)
    if scanHtmlType7(self.bytes.sub(ix2)) >= 0:
      self.finishList(startIx)
      return self.parseHtmlBlockType6Or7(ix2, remainingSpace, indent)

  let (hruleOk, hruleN) = scanHrule(self.bytes.sub(ix2))
  if hruleOk:
    self.finishList(startIx)
    return self.parseHrule(hruleN, ix2)

  let atx = scanAtxHeading(self.bytes.sub(ix2))
  if atx.isSome:
    self.finishList(startIx)
    return self.parseAtxHeading(ix2, atx.get)

  let fence = scanCodeFence(self.bytes.sub(ix2))
  if fence.isSome:
    self.finishList(startIx)
    return self.parseFencedCodeBlock(ix2, indent, fence.get[1], fence.get[0])

  while true:
    let r = self.parseRefdefTotal(startIx + lineStart.bytesScanned)
    if r.isNone: break
    let (bytecount, label, linkDef) = r.get
    let key = foldCase(label)
    if key notin self.allocs.refdefs:
      self.allocs.refdefs[key] = linkDef
    let containerStart = startIx + lineStart.bytesScanned
    var ix = containerStart + bytecount
    let nl = scanBlankLine(self.bytes.sub(ix))
    if nl >= 0:
      ix += nl
    else:
      self.finishList(startIx)
      return ix
    let lazy = self.scanNextLineOrLazyContinuation(self.bytes.sub(ix))
    if lazy.isSome:
      lineStart = lazy.get
      startIx = ix
    else:
      self.finishList(startIx)
      return ix

  let ix3 = startIx + lineStart.bytesScanned
  self.parseParagraph(ix3, none(Item))

proc runFirstPass*(text: string, options: Options): (Tree, Allocations) =
  var fp = FirstPass(
    text: text,
    tree: withCapacity(max(128, text.len div 32)),
    beginListItem: -1,
    options: options,
    lookupTable: specialBytes(options))
  fp.bytes = fp.text.view
  var ix = 0
  while ix < fp.text.len:
    ix = fp.parseBlock(ix)
  while fp.tree.spineLen > 0:
    fp.pop(ix)
  (move fp.tree, move fp.allocs)
