# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: 2015 Google Inc.
#
# Not a port of a Gleam file. Translated to Nim from the Rust crate
# pulldown-cmark 0.13.4, src/parse.rs (MIT, decision 0014;
# LICENSES/MIT-pulldown-cmark.txt). The broken link callback is left out:
# Gleam passes none. The offset iterator is left out: Gleam does not use it.
# The parser is an iterator over events, `next` returning `none` at the end.

## The second pass of the Markdown parser: inline items (emphasis, code
## spans, links, images, inline HTML, math) resolved block by block as the
## events are read.

import std/[options, tables, deques, unicode]
import bytes, scanners, types, tree, firstpass

type
  InlineEl = object
    start: TreeIndex
    count: int
    runLength: int
    c: char
    both: bool

  InlineStack = object
    stack: seq[InlineEl]
    lowerBounds: array[9, int]

  LinkStackTy = enum lstLink, lstImage, lstDisabled

  LinkStackEl = object
    node: TreeIndex
    ty: LinkStackTy

  LinkStack = object
    inner: seq[LinkStackEl]
    disabledIx: int

  CodeDelims = object
    inner: Table[int, Deque[TreeIndex]]
    seenFirst: bool

  MathDelims = object
    inner: Table[uint8, Deque[(TreeIndex, bool, bool)]]

  RefScanKind = enum rsLinkLabel, rsCollapsed, rsUnexpectedFootnote, rsFailed

  RefScan = object
    kind: RefScanKind
    label: string ## of LinkLabel
    endIx: int ## of LinkLabel
    node: TreeIndex ## of Collapsed

  Parser* = ref object
    text: string
    bytes: Bytes
    options: Options
    tree: Tree
    allocs: Allocations
    htmlScanGuard: HtmlScanGuard
    linkRefExpansionLimit: int
    inlineStack: InlineStack
    linkStack: LinkStack
    wikilinkStack: LinkStack
    codeDelims: CodeDelims
    mathDelims: MathDelims

# --- InlineStack ---

const
  underscoreNotBoth = 0
  asteriskNotBoth = 1
  asteriskBase = 2
  tildes = 5
  underscoreBase = 6

proc popAll(self: var InlineStack, tree: var Tree) =
  for el in self.stack:
    for i in 0 ..< el.count:
      tree.nodes[el.start + i].item.body = textBody(false)
  self.stack.setLen 0
  self.lowerBounds = default(array[9, int])

func getLowerbound(self: InlineStack, c: char, count: int, both: bool): int =
  if c == '_':
    let mod3Lower = self.lowerBounds[underscoreBase + count mod 3]
    if both: mod3Lower
    else: min(mod3Lower, self.lowerBounds[underscoreNotBoth])
  elif c == '*':
    let mod3Lower = self.lowerBounds[asteriskBase + count mod 3]
    if both: mod3Lower
    else: min(mod3Lower, self.lowerBounds[asteriskNotBoth])
  else:
    self.lowerBounds[tildes]

proc setLowerbound(self: var InlineStack, c: char, count: int, both: bool, newBound: int) =
  if c == '_':
    if both:
      self.lowerBounds[underscoreBase + count mod 3] = newBound
    else:
      self.lowerBounds[underscoreNotBoth] = newBound
  elif c == '*':
    self.lowerBounds[asteriskBase + count mod 3] = newBound
    if not both:
      self.lowerBounds[asteriskNotBoth] = newBound
  else:
    self.lowerBounds[tildes] = newBound

proc truncate(self: var InlineStack, newBound: int) =
  self.stack.setLen newBound
  for lb in self.lowerBounds.mitems:
    if lb > newBound:
      lb = newBound

proc findMatch(self: var InlineStack, tree: var Tree, c: char, runLength: int,
    both: bool): Option[InlineEl] =
  let lowerbound = min(self.stack.len, self.getLowerbound(c, runLength, both))
  var found = -1
  for k in countdown(self.stack.high, lowerbound):
    let el = self.stack[k]
    if c == '~' and runLength != el.runLength:
      continue
    if el.c == c and ((not both and not el.both) or
        (runLength + el.runLength) mod 3 != 0 or runLength mod 3 == 0):
      found = k
      break
  if found >= 0:
    let matchingEl = self.stack[found]
    for k in found + 1 ..< self.stack.len:
      let el = self.stack[k]
      for i in 0 ..< el.count:
        tree.nodes[el.start + i].item.body = textBody(false)
    self.truncate(found)
    some(matchingEl)
  else:
    self.setLowerbound(c, runLength, both, self.stack.len)
    none(InlineEl)

proc trimLowerBound(self: var InlineStack, ix: int) =
  self.lowerBounds[ix] = min(self.lowerBounds[ix], self.stack.len)

proc push(self: var InlineStack, el: InlineEl) =
  if el.c == '~':
    self.trimLowerBound(tildes)
  self.stack.add el

# --- LinkStack ---

proc push(self: var LinkStack, el: LinkStackEl) = self.inner.add el

proc pop(self: var LinkStack): Option[LinkStackEl] =
  if self.inner.len == 0:
    self.disabledIx = min(self.disabledIx, 0)
    return none(LinkStackEl)
  result = some(self.inner.pop())
  self.disabledIx = min(self.disabledIx, self.inner.len)

proc clear(self: var LinkStack) =
  self.inner.setLen 0
  self.disabledIx = 0

proc disableAllLinks(self: var LinkStack) =
  for k in self.disabledIx ..< self.inner.len:
    if self.inner[k].ty == lstLink:
      self.inner[k].ty = lstDisabled
  self.disabledIx = self.inner.len

# --- CodeDelims, MathDelims ---

proc insert(self: var CodeDelims, count: int, ix: TreeIndex) =
  if self.seenFirst:
    self.inner.mgetOrPut(count, initDeque[TreeIndex]()).addLast ix
  else:
    self.seenFirst = true

func isPopulated(self: CodeDelims): bool = self.inner.len > 0

proc find(self: var CodeDelims, openIx: TreeIndex, count: int): TreeIndex =
  if count notin self.inner: return 0
  while self.inner[count].len > 0:
    let ix = self.inner[count].popFirst()
    if ix > openIx:
      return ix
  0

proc clear(self: var CodeDelims) =
  self.inner.clear()
  self.seenFirst = false

proc insert(self: var MathDelims, delimIsDisplay: bool, braceContext: uint8,
    ix: TreeIndex, canClose: bool) =
  self.inner.mgetOrPut(braceContext, initDeque[(TreeIndex, bool, bool)]()).addLast(
    (ix, canClose, delimIsDisplay))

func isPopulated(self: MathDelims): bool = self.inner.len > 0

proc find(self: var MathDelims, tree: Tree, openIx: TreeIndex, isDisplay: bool,
    braceContext: uint8): TreeIndex =
  if braceContext notin self.inner: return 0
  while self.inner[braceContext].len > 0:
    let (ix, canClose0, delimIsDisplay) = self.inner[braceContext].popFirst()
    if ix <= openIx or (isDisplay and tree.nodes[openIx].next == ix):
      continue
    let canClose = canClose0 and tree.nodes[openIx].item.`end` != tree.nodes[ix].item.start
    if (not isDisplay and canClose) or (isDisplay and delimIsDisplay):
      return ix
    self.inner[braceContext].addFirst((ix, canClose, delimIsDisplay))
    break
  0

proc clear(self: var MathDelims) = self.inner.clear()

# --- free functions ---

func scanNodesToIx(tree: Tree, node: TreeIndex, ix: int): TreeIndex =
  var node = node
  while node != 0:
    if tree.nodes[node].item.`end` <= ix:
      node = tree.nodes[node].next
    else:
      break
  node

proc scanLinkLabel(tree: Tree, text: Bytes, options: Options): Option[(int, ReferenceLabel)] =
  let b = text
  if b.len < 2 or b[0] != '[':
    return
  let tp = unsafeAddr tree # a closure would copy the tree
  let linebreakHandler = proc (x: Bytes): int = skipContainerPrefixes(tp[], x, options)
  if enableFootnotes in options and b[1] == '^' and not b.isAt(2, ']'):
    var handler: LinebreakHandler = linebreakHandler
    if options.hasGfmFootnotes:
      handler = proc (x: Bytes): int = -1
    let r = scanLinkLabelRest(b.sub(2), handler, tree.isInTable)
    if r.isSome:
      return some((r.get[0] + 2, ReferenceLabel(kind: rlFootnote, label: r.get[1])))
  let r = scanLinkLabelRest(b.sub(1), linebreakHandler, tree.isInTable)
  if r.isNone: return
  some((r.get[0] + 1, ReferenceLabel(kind: rlLink, label: r.get[1])))

proc scanReference(tree: Tree, text: Bytes, cur: TreeIndex, options: Options): RefScan =
  if cur == 0:
    return RefScan(kind: rsFailed)
  let start = tree.nodes[cur].item.start
  let tail = text.sub(start)
  if tail.startsWith("[]"):
    let closingNode = tree.nodes[cur].next
    RefScan(kind: rsCollapsed, node: tree.nodes[closingNode].next)
  else:
    let label = scanLinkLabel(tree, text.sub(start), options)
    if label.isSome:
      let (ix, l) = label.get
      if l.kind == rlLink:
        RefScan(kind: rsLinkLabel, label: l.label, endIx: start + ix)
      else:
        RefScan(kind: rsUnexpectedFootnote)
    else:
      RefScan(kind: rsFailed)

# --- Parser ---

proc newParser*(text: string, options: Options): Parser =
  ## `Parser::new_ext`.
  result = Parser(text: text, options: options)
  result.bytes = result.text.view
  let (tree, allocs) = runFirstPass(result.text, options)
  result.tree = tree
  result.allocs = allocs
  result.tree.reset()
  result.linkRefExpansionLimit = max(text.len, 100_000)

proc fetchLinkTypeUrlTitle(self: Parser, linkLabel: string,
    linkType: LinkType): Option[(LinkType, string, string)] =
  if self.linkRefExpansionLimit == 0:
    return
  let key = foldCase(linkLabel)
  if key notin self.allocs.refdefs:
    return # no broken link callback
  let matchingDef = self.allocs.refdefs[key]
  let title = matchingDef.title.get("")
  let url = matchingDef.dest
  self.linkRefExpansionLimit = max(0, self.linkRefExpansionLimit - (url.len + title.len))
  some((linkType, url, title))

proc disableAllLinks(self: Parser) =
  self.linkStack.disableAllLinks()
  self.wikilinkStack.disableAllLinks()

proc scanLinkTitle(self: Parser, text: Bytes, startIx: int,
    node: TreeIndex): Option[(int, string)] =
  let b = text
  let c0 = b.get(startIx)
  if c0 notin [ord('\''), ord('"'), ord('(')]:
    return
  let open = chr(c0)
  let close = if open == '(': ')' else: open
  var title = ""
  var mark = startIx + 1
  var i = startIx + 1
  while i < b.len:
    let c = b[i]
    if c == close:
      if mark == 1:
        return some((i - startIx + 1, b.sub(mark, i).toStr))
      else:
        title.add b.sub(mark, i).toStr
        return some((i - startIx + 1, title))
    if c == open:
      return
    if c == '\n' or c == '\r':
      let nodeIx = scanNodesToIx(self.tree, node, i + 1)
      if nodeIx != 0:
        if self.tree.nodes[nodeIx].item.start > i:
          title.add b.sub(mark, i).toStr
          title.add '\n'
          i = self.tree.nodes[nodeIx].item.start
          mark = i
          continue
    if c == '&':
      let (n, value) = scanEntity(b.sub(i))
      if value.isSome:
        title.add b.sub(mark, i).toStr
        title.add value.get
        i += n
        mark = i
        continue
    if self.tree.isInTable and c == '\\' and i + 2 < b.len and b[i + 1] == '\\' and
        b[i + 2] == '|':
      title.add b.sub(mark, i).toStr
      i += 2
      mark = i
    if c == '\\' and i + 1 < b.len and isAsciiPunctuation(b[i + 1]):
      title.add b.sub(mark, i).toStr
      i += 1
      mark = i
    i += 1
  none((int, string))

proc scanInlineLink(self: Parser, underlying: Bytes, ix: int,
    node: TreeIndex): Option[(int, string, string)] =
  var ix = ix
  if not underlying.isAt(ix, '('):
    return
  ix += 1
  template scanSeparator(ix: var int) =
    ix += scanWhile(underlying.sub(ix), isAsciiWhitespaceNoNl)
    let bl = scanEol(underlying.sub(ix))
    if bl >= 0:
      ix += bl
      ix += skipContainerPrefixes(self.tree, underlying.sub(ix), self.options)
    ix += scanWhile(underlying.sub(ix), isAsciiWhitespaceNoNl)
  scanSeparator(ix)
  let d = scanLinkDest(underlying, ix, linkMaxNestedParens)
  if d.isNone: return
  let (destLength, dest0) = d.get
  let dest = unescape(dest0, self.tree.isInTable)
  ix += destLength
  scanSeparator(ix)
  var title = ""
  let t = self.scanLinkTitle(underlying, ix, node)
  if t.isSome:
    ix += t.get[0]
    scanSeparator(ix)
    title = t.get[1]
  if not underlying.isAt(ix, ')'):
    return
  ix += 1
  some((ix, dest, title))

proc makeMathSpan(self: Parser, open: TreeIndex, close: TreeIndex) =
  var close = close
  let n1 = self.tree.nodes[open].next
  let startIsDisplay = n1 != 0 and n1 != close and
    self.tree.nodes[n1].item.body.kind == ibMaybeMath
  let n2 = self.tree.nodes[close].next
  let endIsDisplay = n2 != 0 and self.tree.nodes[n2].item.body.kind == ibMaybeMath
  let isDisplay = startIsDisplay and endIsDisplay
  if isDisplay:
    close = self.tree.nodes[close].next
    self.tree.nodes[open].next = close
    self.tree.nodes[open].item.`end` += 1
    self.tree.nodes[close].item.start -= 1
  else:
    if self.tree.nodes[open].item.`end` == self.tree.nodes[close].item.start:
      self.tree.nodes[open].item.body = textBody(false)
      return
    self.tree.nodes[open].next = close
  let spanStart = self.tree.nodes[open].item.`end`
  let spanEnd = self.tree.nodes[close].item.start
  let sb = self.bytes.sub(spanStart, spanEnd)
  var hasBuf = false
  var buf = ""
  var startIx = 0
  var ix = 0
  while ix < sb.len:
    let c = sb[ix]
    if c == '\r' or c == '\n':
      ix += 1
      hasBuf = true
      buf.add sb.sub(startIx, ix).toStr
      ix += skipContainerPrefixes(self.tree, sb.sub(ix), self.options)
      startIx = ix
    elif c == '\\' and sb.isAt(ix + 1, '|') and self.tree.isInTable:
      hasBuf = true
      buf.add sb.sub(startIx, ix).toStr
      buf.add '|'
      ix += 2
      startIx = ix
    else:
      ix += 1
  let cow =
    if hasBuf:
      buf.add sb.sub(startIx).toStr
      buf
    else:
      sb.toStr
  var body = ibN(ibMath, self.allocs.allocateCow(cow))
  body.b1 = isDisplay
  self.tree.nodes[open].item.body = body
  self.tree.nodes[open].item.`end` = self.tree.nodes[close].item.`end`
  self.tree.nodes[open].next = self.tree.nodes[close].next

proc makeCodeSpan(self: Parser, open, close: TreeIndex, precedingBackslash: bool) =
  let spanStart = self.tree.nodes[open].item.`end`
  let spanEnd = self.tree.nodes[close].item.start
  let sb = self.bytes.sub(spanStart, spanEnd)
  var hasBuf = false
  var buf = ""
  var startIx = 0
  var ix = 0
  while ix < sb.len:
    let c = sb[ix]
    if c == '\r' or c == '\n':
      hasBuf = true
      buf.add sb.sub(startIx, ix).toStr
      buf.add ' '
      ix += 1
      ix += skipContainerPrefixes(self.tree, sb.sub(ix), self.options)
      startIx = ix
    elif c == '\\' and sb.isAt(ix + 1, '|') and self.tree.isInTable:
      hasBuf = true
      buf.add sb.sub(startIx, ix).toStr
      buf.add '|'
      ix += 2
      startIx = ix
    else:
      ix += 1
  if hasBuf:
    buf.add sb.sub(startIx).toStr
  let s = if hasBuf: buf else: sb.toStr
  let opening = s.len > 0 and s[0] == ' '
  let closing = s.len > 0 and s[^1] == ' '
  var allSpaces = true
  for ch in s:
    if ch != ' ':
      allSpaces = false
      break
  var cow: string
  if not allSpaces and opening and closing:
    if hasBuf:
      var b = buf
      if b.len > 0:
        b = b[1 .. ^1]
        # `String::pop` removes the last char; it is a space here.
        b.setLen b.len - 1
      cow = b
    else:
      cow = s[1 ..< max(s.len - 1, 1)]
  else:
    cow = s
  if precedingBackslash:
    self.tree.nodes[open].item.body = textBody(true)
    self.tree.nodes[open].item.`end` = self.tree.nodes[open].item.start + 1
    self.tree.nodes[open].next = close
    self.tree.nodes[close].item.body = ibN(ibCode, self.allocs.allocateCow(cow))
    self.tree.nodes[close].item.start = self.tree.nodes[open].item.start + 1
  else:
    self.tree.nodes[open].item.body = ibN(ibCode, self.allocs.allocateCow(cow))
    self.tree.nodes[open].item.`end` = self.tree.nodes[close].item.`end`
    self.tree.nodes[open].next = self.tree.nodes[close].next

proc scanInlineHtml(self: Parser, b: Bytes, ix: int): Option[(string, int)] =
  if ix >= b.len: return
  let c = b[ix]
  if c == '!':
    let r = scanInlineHtmlComment(b, ix + 1, self.htmlScanGuard)
    if r < 0: return
    some(("", r))
  elif c == '?':
    let r = scanInlineHtmlProcessing(b, ix + 1, self.htmlScanGuard)
    if r < 0: return
    some(("", r))
  else:
    let tree = addr self.tree
    let options = self.options
    let r = scanHtmlBlockInner(b.sub(ix - 1), proc (x: Bytes): int =
      skipContainerPrefixes(tree[], x, options))
    if r.isNone: return
    some((r.get[0], r.get[1] + ix - 1))

proc handleWikilink(self: Parser, blockText: Bytes, curIx: TreeIndex,
    prev: TreeIndex): TreeIndex =
  let nextIx = self.tree.nodes[curIx].next
  let tosOpt = self.wikilinkStack.pop()
  if tosOpt.isNone: return 0
  let tos = tosOpt.get
  if tos.ty == lstDisabled:
    return 0
  let n1 = self.tree.nodes[tos.node].next
  if n1 == 0: return 0
  var bodyNode = self.tree.nodes[n1].next
  if bodyNode == 0: return 0
  let startIx = self.tree.nodes[bodyNode].item.start
  let endIx = self.tree.nodes[curIx].item.start
  var hasPothole: bool
  var wikiname: string
  let pipe = scanWikilinkPipe(blockText, startIx, endIx - startIx)
  if pipe.isSome:
    let (rest, wikitext) = pipe.get
    if wikitext.len == 0:
      return 0
    let bn = scanNodesToIx(self.tree, bodyNode, rest)
    if bn != 0:
      self.tree.nodes[bn].item.start = rest
      (hasPothole, bodyNode, wikiname) = (true, bn, wikitext)
    else:
      return 0
  else:
    let wikitext = blockText.sub(startIx, endIx).toStr
    if wikitext.len == 0:
      return 0
    let bn = self.tree.createNode(Item(start: startIx, `end`: endIx, body: textBody(false)))
    (hasPothole, bodyNode, wikiname) = (false, bn, wikitext)
  let linkIx = self.allocs.allocateLink(
    LinkType(kind: ltWikiLink, hasPothole: hasPothole), wikiname, "", "")
  if prev != 0:
    self.tree.nodes[prev].next = 0
  if tos.ty == lstImage:
    self.tree.nodes[tos.node].item.body = ibN(ibImage, linkIx)
  else:
    self.tree.nodes[tos.node].item.body = ibN(ibLink, linkIx)
  self.tree.nodes[tos.node].child = bodyNode
  self.tree.nodes[tos.node].next = self.tree.nodes[nextIx].next
  self.tree.nodes[tos.node].item.`end` = endIx + 2
  self.disableAllLinks()
  tos.node

proc handleInlinePass1(self: Parser) =
  var cur = self.tree.cur
  var prev = 0
  let blockEnd = self.tree.nodes[self.tree.peekUp].item.`end`
  let blockText = self.bytes.sub(0, blockEnd)
  while cur != 0:
    var curIx = cur
    let body = self.tree.nodes[curIx].item.body
    block arm:
      case body.kind
      of ibMaybeHtml:
        let next = self.tree.nodes[curIx].next
        let autolink =
          if next != 0: scanAutolink(blockText, self.tree.nodes[next].item.start)
          else: none((int, string, LinkType))
        if autolink.isSome:
          let (ix, uri, linkType) = autolink.get
          let node = scanNodesToIx(self.tree, next, ix)
          let textNode = self.tree.createNode(Item(
            start: self.tree.nodes[curIx].item.start + 1, `end`: ix - 1,
            body: textBody(false)))
          let linkIx = self.allocs.allocateLink(linkType, uri, "", "")
          self.tree.nodes[curIx].item.body = ibN(ibLink, linkIx)
          self.tree.nodes[curIx].item.`end` = ix
          self.tree.nodes[curIx].next = node
          self.tree.nodes[curIx].child = textNode
          prev = cur
          cur = node
          if cur != 0:
            self.tree.nodes[cur].item.start = max(self.tree.nodes[cur].item.start, ix)
          continue
        else:
          let inlineHtml =
            if next != 0: self.scanInlineHtml(blockText, self.tree.nodes[next].item.start)
            else: none((string, int))
          if inlineHtml.isSome:
            let (span, ix) = inlineHtml.get
            let node = scanNodesToIx(self.tree, next, ix)
            self.tree.nodes[curIx].item.body =
              if span.len > 0: ibN(ibOwnedInlineHtml, self.allocs.allocateCow(span))
              else: ib(ibInlineHtml)
            self.tree.nodes[curIx].item.`end` = ix
            self.tree.nodes[curIx].next = node
            prev = cur
            cur = node
            if cur != 0:
              self.tree.nodes[cur].item.start = max(self.tree.nodes[cur].item.start, ix)
            continue
        self.tree.nodes[curIx].item.body = textBody(false)
      of ibMaybeMath:
        let canOpen = body.b1
        let braceContext = uint8(body.c)
        if not canOpen:
          self.tree.nodes[curIx].item.body = textBody(false)
          prev = cur
          cur = self.tree.nodes[curIx].next
          continue
        let nx = self.tree.nodes[curIx].next
        let isDisplay = nx != 0 and self.tree.nodes[nx].item.body.kind == ibMaybeMath
        var res: TreeIndex
        if self.mathDelims.isPopulated:
          res = self.mathDelims.find(self.tree, curIx, isDisplay, braceContext)
        else:
          var scan = self.tree.nodes[curIx].next
          if isDisplay:
            scan = self.tree.nodes[scan].next
          var invalid = false
          while scan != 0:
            let scanIx = scan
            let sb = self.tree.nodes[scanIx].item.body
            if sb.kind == ibMaybeMath:
              let canClose = sb.b2
              let delimBraceContext = uint8(sb.c)
              let sn = self.tree.nodes[scanIx].next
              let delimIsDisplay = sn != 0 and self.tree.nodes[sn].item.body.kind == ibMaybeMath
              if not invalid and delimBraceContext == braceContext:
                if (not isDisplay and canClose) or (isDisplay and delimIsDisplay):
                  self.mathDelims.clear()
                  break
                else:
                  invalid = true
              self.mathDelims.insert(delimIsDisplay, delimBraceContext, scanIx, canClose)
            scan = self.tree.nodes[scanIx].next
          res = scan
        if res != 0:
          self.makeMathSpan(curIx, res)
        else:
          self.tree.nodes[curIx].item.body = textBody(false)
      of ibMaybeCode:
        var searchCount = body.n
        let precededByBackslash = body.b1
        if precededByBackslash:
          searchCount -= 1
          if searchCount == 0:
            self.tree.nodes[curIx].item.body = textBody(false)
            prev = cur
            cur = self.tree.nodes[curIx].next
            continue
        if self.codeDelims.isPopulated:
          let scanIx = self.codeDelims.find(curIx, searchCount)
          if scanIx != 0:
            self.makeCodeSpan(curIx, scanIx, precededByBackslash)
          else:
            self.tree.nodes[curIx].item.body = textBody(false)
        else:
          var scan = if searchCount > 0: self.tree.nodes[curIx].next else: 0
          while scan != 0:
            let scanIx = scan
            let sb = self.tree.nodes[scanIx].item.body
            if sb.kind == ibMaybeCode:
              let delimCount = sb.n
              if searchCount == delimCount:
                self.makeCodeSpan(curIx, scanIx, precededByBackslash)
                self.codeDelims.clear()
                break
              else:
                self.codeDelims.insert(delimCount, scanIx)
            scan = self.tree.nodes[scanIx].next
          if scan == 0:
            self.tree.nodes[curIx].item.body = textBody(false)
      of ibMaybeLinkOpen, ibMaybeImage:
        self.tree.nodes[curIx].item.body = textBody(false)
        let nx = self.tree.nodes[curIx].next
        let linkOpenDoubled = nx != 0 and self.tree.nodes[nx].item.body.kind == ibMaybeLinkOpen
        let ty = if body.kind == ibMaybeImage: lstImage else: lstLink
        if enableWikilinks in self.options and linkOpenDoubled:
          self.wikilinkStack.push(LinkStackEl(node: curIx, ty: ty))
        self.linkStack.push(LinkStackEl(node: curIx, ty: ty))
      of ibMaybeLinkClose:
        let couldBeRef = body.b1
        self.tree.nodes[curIx].item.body = textBody(false)
        let tosLink = self.linkStack.pop()
        let nx = self.tree.nodes[curIx].next
        if enableWikilinks in self.options and nx != 0 and
            self.tree.nodes[nx].item.body.kind == ibMaybeLinkClose:
          let node = self.handleWikilink(blockText, curIx, prev)
          if node != 0:
            cur = self.tree.nodes[node].next
            continue
        if tosLink.isSome:
          let tos = tosLink.get
          if tos.ty != lstImage and
              self.tree.nodes[self.tree.peekUp].item.body.kind == ibLink:
            continue
          if tos.ty == lstDisabled:
            continue
          let next = self.tree.nodes[curIx].next
          let inl = self.scanInlineLink(blockText, self.tree.nodes[curIx].item.`end`, next)
          if inl.isSome:
            let (nextIx, url, title) = inl.get
            let nextNode = scanNodesToIx(self.tree, next, nextIx)
            if prev != 0:
              self.tree.nodes[prev].next = 0
            cur = tos.node
            curIx = tos.node
            let linkIx = self.allocs.allocateLink(linkType(ltInline), url, title, "")
            self.tree.nodes[curIx].item.body =
              if tos.ty == lstImage: ibN(ibImage, linkIx) else: ibN(ibLink, linkIx)
            self.tree.nodes[curIx].child = self.tree.nodes[curIx].next
            self.tree.nodes[curIx].next = nextNode
            self.tree.nodes[curIx].item.`end` = nextIx
            if nextNode != 0:
              self.tree.nodes[nextNode].item.start =
                max(self.tree.nodes[nextNode].item.start, nextIx)
            if tos.ty == lstLink:
              self.disableAllLinks()
          else:
            let scanResult = scanReference(self.tree, blockText, next, self.options)
            var nodeAfterLink: TreeIndex
            var lt: LinkType
            case scanResult.kind
            of rsLinkLabel:
              let referenceCloseNode = scanNodesToIx(self.tree, next, scanResult.endIx - 1)
              if referenceCloseNode == 0:
                continue
              self.tree.nodes[referenceCloseNode].item.body = ibB(ibMaybeLinkClose, false)
              nodeAfterLink = self.tree.nodes[referenceCloseNode].next
              lt = linkType(ltReference)
            of rsCollapsed:
              if not couldBeRef:
                continue
              nodeAfterLink = scanResult.node
              lt = linkType(ltCollapsed)
            of rsFailed, rsUnexpectedFootnote:
              if not couldBeRef:
                continue
              nodeAfterLink = next
              lt = linkType(ltShortcut)
            var label = none((ReferenceLabel, int))
            case scanResult.kind
            of rsLinkLabel:
              label = some((ReferenceLabel(kind: rlLink, label: scanResult.label),
                scanResult.endIx))
            else:
              let labelStart = self.tree.nodes[tos.node].item.`end` - 1
              let labelEnd = self.tree.nodes[curIx].item.`end`
              let l = scanLinkLabel(self.tree, self.bytes.sub(labelStart, labelEnd),
                self.options)
              if l.isSome and labelStart + l.get[0] == labelEnd:
                label = some((l.get[1], labelStart + l.get[0]))
            let id = if label.isSome: label.get[0].label else: ""
            if label.isSome and label.get[0].kind == rlFootnote:
              let (l, e) = (label.get[0].label, label.get[1])
              let footref = self.allocs.allocateCow(l)
              let key = foldCase(self.allocs.cows[footref])
              if key in self.allocs.footdefs:
                self.allocs.footdefs[key].useCount += 1
              if not self.options.hasGfmFootnotes or key in self.allocs.footdefs:
                let footnoteIx =
                  if tos.ty == lstImage:
                    self.tree.nodes[tos.node].next = curIx
                    self.tree.nodes[tos.node].child = 0
                    var b = ib(ibSynthesizeChar)
                    b.rune = Rune('!')
                    self.tree.nodes[tos.node].item.body = b
                    self.tree.nodes[curIx].item.start = self.tree.nodes[tos.node].item.start + 1
                    self.tree.nodes[tos.node].item.`end` = self.tree.nodes[tos.node].item.start + 1
                    curIx
                  else:
                    tos.node
                self.tree.nodes[footnoteIx].next = next
                self.tree.nodes[footnoteIx].child = 0
                self.tree.nodes[footnoteIx].item.body = ibN(ibFootnoteReference, footref)
                self.tree.nodes[footnoteIx].item.`end` = e
                prev = footnoteIx
                cur = next
                self.linkStack.clear()
                continue
            elif label.isSome and label.get[0].kind == rlLink:
              let (linkLabel, e) = (label.get[0].label, label.get[1])
              let f = self.fetchLinkTypeUrlTitle(linkLabel, lt)
              if f.isSome:
                let (defLinkType, url, title) = f.get
                let linkIx = self.allocs.allocateLink(defLinkType, url, title, id)
                self.tree.nodes[tos.node].item.body =
                  if tos.ty == lstImage: ibN(ibImage, linkIx) else: ibN(ibLink, linkIx)
                let labelNode = self.tree.nodes[tos.node].next
                self.tree.nodes[tos.node].next = nodeAfterLink
                if labelNode != cur:
                  self.tree.nodes[tos.node].child = labelNode
                  if prev != 0:
                    self.tree.nodes[prev].next = 0
                self.tree.nodes[tos.node].item.`end` = e
                cur = tos.node
                curIx = tos.node
                if tos.ty == lstLink:
                  self.disableAllLinks()
      else: discard
    prev = cur
    cur = self.tree.nodes[curIx].next
  self.linkStack.clear()
  self.wikilinkStack.clear()
  self.codeDelims.clear()
  self.mathDelims.clear()

proc handleEmphasisAndHardBreak(self: Parser) =
  var prev = 0
  var prevIx: TreeIndex
  var cur = self.tree.cur
  var singleQuoteOpen = 0
  var doubleQuoteOpen = false
  while cur != 0:
    var curIx = cur
    let body = self.tree.nodes[curIx].item.body
    case body.kind
    of ibMaybeEmphasis:
      var count = body.n
      let canOpen = body.b1
      let canClose = body.b2
      let runLength = count
      let c = self.text[self.tree.nodes[curIx].item.start]
      let both = canOpen and canClose
      if canClose:
        while true:
          let elOpt = self.inlineStack.findMatch(self.tree, c, runLength, both)
          if elOpt.isNone: break
          let el = elOpt.get
          if prev != 0:
            self.tree.nodes[prev].next = 0
          let matchCount = min(count, el.count)
          var e = curIx - 1
          var start = el.start + el.count
          while start > el.start + el.count - matchCount:
            let inc = if start > el.start + el.count - matchCount + 1: 2 else: 1
            let ty =
              if c == '~':
                if inc == 2:
                  if enableStrikethrough in self.options: ib(ibStrikethrough)
                  else: textBody(false)
                else:
                  if enableSubscript in self.options: ib(ibSubscript)
                  elif enableStrikethrough in self.options: ib(ibStrikethrough)
                  else: textBody(false)
              elif c == '^':
                if enableSuperscript in self.options: ib(ibSuperscript)
                else: textBody(false)
              elif inc == 2: ib(ibStrong)
              else: ib(ibEmphasis)
            let root = start - inc
            e = e + inc
            self.tree.nodes[root].item.body = ty
            self.tree.nodes[root].item.`end` = self.tree.nodes[e].item.`end`
            self.tree.nodes[root].child = start
            self.tree.nodes[root].next = 0
            start = root
          prevIx = el.start + el.count - matchCount
          prev = prevIx
          cur = self.tree.nodes[curIx + matchCount - 1].next
          self.tree.nodes[prevIx].next = cur
          if el.count > matchCount:
            self.inlineStack.push(InlineEl(start: el.start, count: el.count - matchCount,
              runLength: el.runLength, c: el.c, both: el.both))
          count -= matchCount
          if count > 0:
            curIx = cur
          else:
            break
      if count > 0:
        if canOpen:
          self.inlineStack.push(InlineEl(start: curIx, runLength: runLength,
            count: count, c: c, both: both))
        else:
          for i in 0 ..< count:
            self.tree.nodes[curIx + i].item.body = textBody(false)
        prevIx = curIx + count - 1
        prev = prevIx
        cur = self.tree.nodes[prevIx].next
    of ibMaybeSmartQuote:
      let c = body.c
      let canOpen = body.b1
      let canClose = body.b2
      var nb = ib(ibSynthesizeChar)
      if c == '\'':
        if singleQuoteOpen != 0 and canClose:
          var ob = ib(ibSynthesizeChar)
          ob.rune = Rune(0x2018)
          self.tree.nodes[singleQuoteOpen].item.body = ob
          singleQuoteOpen = 0
        elif canOpen:
          singleQuoteOpen = curIx
        nb.rune = Rune(0x2019)
      else:
        if canClose and doubleQuoteOpen:
          doubleQuoteOpen = false
          nb.rune = Rune(0x201D)
        else:
          if canOpen and not doubleQuoteOpen:
            doubleQuoteOpen = true
          nb.rune = Rune(0x201C)
      self.tree.nodes[curIx].item.body = nb
      prev = cur
      cur = self.tree.nodes[curIx].next
    of ibHardBreak:
      if body.b1 and self.tree.nodes[curIx].next == 0:
        var nb = ib(ibSynthesizeChar)
        nb.rune = Rune('\\')
        self.tree.nodes[curIx].item.body = nb
      prev = cur
      cur = self.tree.nodes[curIx].next
    else:
      prev = cur
      cur = self.tree.nodes[curIx].next
  self.inlineStack.popAll(self.tree)

proc handleInline(self: Parser) =
  self.handleInlinePass1()
  self.handleEmphasisAndHardBreak()

func bodyToTagEnd(body: ItemBody): TagEnd =
  case body.kind
  of ibParagraph: TagEnd(kind: tkParagraph)
  of ibEmphasis: TagEnd(kind: tkEmphasis)
  of ibSuperscript: TagEnd(kind: tkSuperscript)
  of ibSubscript: TagEnd(kind: tkSubscript)
  of ibStrong: TagEnd(kind: tkStrong)
  of ibStrikethrough: TagEnd(kind: tkStrikethrough)
  of ibLink: TagEnd(kind: tkLink)
  of ibImage: TagEnd(kind: tkImage)
  of ibHeading: TagEnd(kind: tkHeading, level: body.level)
  of ibIndentCodeBlock, ibFencedCodeBlock: TagEnd(kind: tkCodeBlock)
  of ibBlockQuote: TagEnd(kind: tkBlockQuote, quote: body.quote)
  of ibHtmlBlock: TagEnd(kind: tkHtmlBlock)
  of ibList: TagEnd(kind: tkList, ordered: body.c == '.' or body.c == ')')
  of ibListItem: TagEnd(kind: tkItem)
  of ibTableHead: TagEnd(kind: tkTableHead)
  of ibTableCell: TagEnd(kind: tkTableCell)
  of ibTableRow: TagEnd(kind: tkTableRow)
  of ibTable: TagEnd(kind: tkTable)
  of ibFootnoteDefinition: TagEnd(kind: tkFootnoteDefinition)
  of ibMetadataBlock: TagEnd(kind: tkMetadataBlock, metadata: body.metadata)
  of ibDefinitionList: TagEnd(kind: tkDefinitionList)
  of ibDefinitionListTitle: TagEnd(kind: tkDefinitionListTitle)
  of ibDefinitionListDefinition: TagEnd(kind: tkDefinitionListDefinition)
  else: raiseAssert "unexpected item body " & $body.kind

proc textEvent(kind: EventKind, s: string): Event =
  result = Event(kind: kind)
  result.text = s

proc itemToEvent(item: Item, text: string, allocs: var Allocations): Event =
  var tag: Tag
  case item.body.kind
  of ibText: return textEvent(evText, text[item.start ..< item.`end`])
  of ibCode: return textEvent(evCode, allocs.takeCow(item.body.n))
  of ibSynthesizeText: return textEvent(evText, allocs.takeCow(item.body.n))
  of ibSynthesizeChar: return textEvent(evText, $item.body.rune)
  of ibHtmlBlock: tag = Tag(kind: tkHtmlBlock)
  of ibHtml: return textEvent(evHtml, text[item.start ..< item.`end`])
  of ibInlineHtml: return textEvent(evInlineHtml, text[item.start ..< item.`end`])
  of ibOwnedInlineHtml: return textEvent(evInlineHtml, allocs.takeCow(item.body.n))
  of ibSoftBreak: return Event(kind: evSoftBreak)
  of ibHardBreak: return Event(kind: evHardBreak)
  of ibFootnoteReference: return textEvent(evFootnoteReference, allocs.takeCow(item.body.n))
  of ibTaskListMarker: return Event(kind: evTaskListMarker, vTaskListMarker: item.body.b1)
  of ibRule: return Event(kind: evRule)
  of ibParagraph: tag = Tag(kind: tkParagraph)
  of ibEmphasis: tag = Tag(kind: tkEmphasis)
  of ibSuperscript: tag = Tag(kind: tkSuperscript)
  of ibSubscript: tag = Tag(kind: tkSubscript)
  of ibStrong: tag = Tag(kind: tkStrong)
  of ibStrikethrough: tag = Tag(kind: tkStrikethrough)
  of ibLink, ibImage:
    let (lt, destUrl, title, id) = allocs.takeLink(item.body.n)
    let v = TagLink(linkType: lt, destUrl: destUrl, title: title, id: id)
    if item.body.kind == ibLink: tag = Tag(kind: tkLink, vLink: v)
    else: tag = Tag(kind: tkImage, vImage: v)
  of ibHeading:
    var h = TagHeading(level: item.body.level)
    if item.body.n != 0:
      let a = allocs.headings[item.body.n - 1]
      h.id = a.id
      h.classes = a.classes
      h.attrs = a.attrs
    tag = Tag(kind: tkHeading, vHeading: h)
  of ibFencedCodeBlock:
    tag = Tag(kind: tkCodeBlock, vCodeBlock: CodeBlockKind(kind: cbkFenced,
      vFenced: allocs.takeCow(item.body.n)))
  of ibIndentCodeBlock:
    tag = Tag(kind: tkCodeBlock, vCodeBlock: CodeBlockKind(kind: cbkIndented))
  of ibBlockQuote: tag = Tag(kind: tkBlockQuote, vBlockQuote: item.body.quote)
  of ibList:
    if item.body.c == '.' or item.body.c == ')':
      tag = Tag(kind: tkList, vList: some(item.body.start))
    else:
      tag = Tag(kind: tkList, vList: none(uint64))
  of ibListItem: tag = Tag(kind: tkItem)
  of ibTableHead: tag = Tag(kind: tkTableHead)
  of ibTableCell: tag = Tag(kind: tkTableCell)
  of ibTableRow: tag = Tag(kind: tkTableRow)
  of ibTable: tag = Tag(kind: tkTable, vTable: allocs.takeAlignment(item.body.n))
  of ibFootnoteDefinition:
    tag = Tag(kind: tkFootnoteDefinition, vFootnoteDefinition: allocs.takeCow(item.body.n))
  of ibMetadataBlock: tag = Tag(kind: tkMetadataBlock, vMetadataBlock: item.body.metadata)
  of ibMath:
    let s = allocs.takeCow(item.body.n)
    return textEvent(if item.body.b1: evDisplayMath else: evInlineMath, s)
  of ibDefinitionList: tag = Tag(kind: tkDefinitionList)
  of ibDefinitionListTitle: tag = Tag(kind: tkDefinitionListTitle)
  of ibDefinitionListDefinition: tag = Tag(kind: tkDefinitionListDefinition)
  else: raiseAssert "unexpected item body " & $item.body.kind
  Event(kind: evStart, vStart: tag)

proc next*(self: Parser): Option[Event] =
  ## The next event, or `none` at the end.
  while true:
    if self.tree.cur == 0:
      let ix = self.tree.pop()
      if ix == 0: return none(Event)
      if self.tree.nodes[ix].item.body.kind == ibTightParagraph:
        self.tree.nextSibling(ix)
        continue
      let tagEnd = bodyToTagEnd(self.tree.nodes[ix].item.body)
      self.tree.nextSibling(ix)
      return some(Event(kind: evEnd, vEnd: tagEnd))
    else:
      var curIx = self.tree.cur
      if self.tree.nodes[curIx].item.body.kind == ibTightParagraph:
        self.tree.push()
        curIx = self.tree.cur
        if curIx == 0:
          return none(Event)
      if self.tree.nodes[curIx].item.body.isMaybeInline:
        self.handleInline()
      let item = self.tree.nodes[curIx].item
      let event = itemToEvent(item, self.text, self.allocs)
      if event.kind == evStart:
        self.tree.push()
      else:
        self.tree.nextSibling(curIx)
      return some(event)

iterator events*(self: Parser): Event =
  while true:
    let e = self.next()
    if e.isNone: break
    yield e.get
