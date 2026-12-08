# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: 2015 Google Inc.
#
# Not a port of a Gleam file. Translated to Nim from the Rust crate
# pulldown-cmark 0.13.4, src/tree.rs, src/linklabel.rs and the types of
# src/parse.rs that both passes share (Item, ItemBody, Allocations, the
# definitions), with the case folding of the crate unicase 2.9.0 (MIT,
# decision 0014; LICENSES/MIT-pulldown-cmark.txt, LICENSES/MIT-unicase.txt).
#
# `ItemBody` is one flat object rather than an enum with data: the parser
# changes the kind of an item in place all the time, and a flat object lets it
# without a new value. Which fields a kind uses is listed at the type. A
# `TreeIndex` is an `int` and `Option<TreeIndex>` is 0 for `None`, because
# index 0 is the root and never pointed at.

## The tree the Markdown parser builds, one node per block or inline item.

import std/[tables, unicode, options]
import bytes, scanners, types, tables as pctables

type
  TreeIndex* = int
    ## 0 is `None`.

  ItemBodyKind* = enum
    ibMaybeEmphasis, ibMaybeMath, ibMaybeSmartQuote, ibMaybeCode, ibMaybeHtml,
    ibMaybeLinkOpen, ibMaybeLinkClose, ibMaybeImage, ibEmphasis, ibStrong,
    ibStrikethrough, ibSuperscript, ibSubscript, ibMath, ibCode, ibLink,
    ibImage, ibFootnoteReference, ibTaskListMarker, ibInlineHtml,
    ibOwnedInlineHtml, ibSynthesizeText, ibSynthesizeChar, ibHtml, ibText,
    ibSoftBreak, ibHardBreak, ibRoot, ibParagraph, ibTightParagraph, ibRule,
    ibHeading, ibFencedCodeBlock, ibIndentCodeBlock, ibHtmlBlock,
    ibBlockQuote, ibList, ibListItem, ibFootnoteDefinition, ibMetadataBlock,
    ibDefinitionList, ibMaybeDefinitionListTitle, ibDefinitionListTitle,
    ibDefinitionListDefinition, ibTable, ibTableHead, ibTableRow, ibTableCell

  ItemBody* = object
    ## - `n`: the count of MaybeEmphasis and MaybeCode; the index (into the
    ##   allocations) of Math, Code, Link, Image, FootnoteReference,
    ##   OwnedInlineHtml, SynthesizeText, FencedCodeBlock, FootnoteDefinition,
    ##   Table; the heading index + 1 of Heading (0 is `None`); the indent of
    ##   ListItem and DefinitionListDefinition.
    ## - `b1`, `b2`: the first and second bool of MaybeEmphasis (can open,
    ##   can close), MaybeMath, MaybeSmartQuote; the bool of MaybeCode,
    ##   MaybeLinkClose, Math, TaskListMarker, Text (backslash escaped),
    ##   HardBreak, List and DefinitionList (tight).
    ## - `c`: the brace context of MaybeMath, the quote of MaybeSmartQuote,
    ##   the list character of List.
    ## - `start`: the start of an ordered List.
    ## - `rune`: of SynthesizeChar. `level`: of Heading. `quote`: of
    ##   BlockQuote. `metadata`: of MetadataBlock.
    kind*: ItemBodyKind
    n*: int
    b1*, b2*: bool
    c*: char
    start*: uint64
    rune*: Rune
    level*: HeadingLevel
    quote*: Option[BlockQuoteKind]
    metadata*: MetadataBlockKind

  Item* = object
    start*: int
    `end`*: int
    body*: ItemBody

  Node* = object
    child*: TreeIndex
    next*: TreeIndex
    item*: Item

  Tree* = object
    nodes*: seq[Node]
    spine*: seq[TreeIndex]
    cur*: TreeIndex

func ib*(kind: ItemBodyKind): ItemBody = ItemBody(kind: kind, level: h1)

func ibN*(kind: ItemBodyKind, n: int): ItemBody =
  ItemBody(kind: kind, n: n, level: h1)

func ibB*(kind: ItemBodyKind, b: bool): ItemBody =
  ItemBody(kind: kind, b1: b, level: h1)

func textBody*(backslashEscaped: bool): ItemBody = ibB(ibText, backslashEscaped)

func isMaybeInline*(b: ItemBody): bool =
  b.kind in {ibMaybeEmphasis, ibMaybeMath, ibMaybeSmartQuote, ibMaybeCode,
    ibMaybeHtml, ibMaybeLinkOpen, ibMaybeLinkClose, ibMaybeImage}

func isInline*(b: ItemBody): bool =
  b.kind in {ibMaybeEmphasis, ibMaybeMath, ibMaybeSmartQuote, ibMaybeCode,
    ibMaybeHtml, ibMaybeLinkOpen, ibMaybeLinkClose, ibMaybeImage, ibEmphasis,
    ibStrong, ibStrikethrough, ibMath, ibCode, ibLink, ibImage,
    ibFootnoteReference, ibTaskListMarker, ibInlineHtml, ibOwnedInlineHtml,
    ibSynthesizeText, ibSynthesizeChar, ibHtml, ibText, ibSoftBreak,
    ibHardBreak}

# --- tree.rs ---

func withCapacity*(cap: int): Tree =
  result.nodes = newSeqOfCap[Node](cap)
  result.nodes.add Node(item: Item(body: ib(ibRoot)))

template `[]`*(t: Tree, ix: TreeIndex): Node = t.nodes[ix]
template `[]`*(t: var Tree, ix: TreeIndex): var Node = t.nodes[ix]

proc createNode*(t: var Tree, item: Item): TreeIndex =
  result = t.nodes.len
  t.nodes.add Node(item: item)

proc append*(t: var Tree, item: Item): TreeIndex {.discardable.} =
  let ix = t.createNode(item)
  if t.cur != 0:
    t.nodes[t.cur].next = ix
  elif t.spine.len > 0:
    t.nodes[t.spine[^1]].child = ix
  t.cur = ix
  ix

proc push*(t: var Tree): TreeIndex {.discardable.} =
  let curIx = t.cur
  assert curIx != 0
  t.spine.add curIx
  t.cur = t.nodes[curIx].child
  curIx

proc pop*(t: var Tree): TreeIndex {.discardable.} =
  ## 0 when the spine is empty.
  if t.spine.len == 0: return 0
  let ix = t.spine.pop()
  t.cur = ix
  ix

proc removeNode*(t: var Tree): TreeIndex {.discardable.} =
  if t.spine.len == 0: return 0
  let ix = t.spine.pop()
  t.cur = ix
  discard t.nodes.pop()
  t.nodes[ix].child = 0
  ix

func peekUp*(t: Tree): TreeIndex =
  if t.spine.len > 0: t.spine[^1] else: 0

func peekGrandparent*(t: Tree): TreeIndex =
  if t.spine.len >= 2: t.spine[^2] else: 0

func isEmpty*(t: Tree): bool = t.nodes.len <= 1

func spineLen*(t: Tree): int = t.spine.len

proc reset*(t: var Tree) =
  t.cur = if t.isEmpty: 0 else: 1
  t.spine.setLen 0

proc nextSibling*(t: var Tree, curIx: TreeIndex): TreeIndex {.discardable.} =
  t.cur = t.nodes[curIx].next
  t.cur

proc truncateToParent*(t: var Tree, childIx: TreeIndex) =
  let next = t.nodes[childIx].next
  t.nodes[childIx].next = 0
  if t.cur != 0:
    t.nodes[t.cur].next = next
  elif t.spine.len > 0:
    t.nodes[t.spine[^1]].child = next
  if next != 0:
    t.cur = next

proc truncateSiblings*(t: var Tree, endByteIx: int) =
  let parentIx = t.peekUp
  var nextChildIx = t.nodes[parentIx].child
  var prevChildIx = 0
  while nextChildIx != 0:
    let childIx = nextChildIx
    let childEnd = t.nodes[childIx].item.`end`
    if childEnd < endByteIx:
      prevChildIx = childIx
      nextChildIx = t.nodes[childIx].next
      continue
    elif childEnd == endByteIx:
      t.nodes[childIx].next = 0
      t.cur = childIx
    elif t.nodes[childIx].item.start == endByteIx:
      let body = t.nodes[childIx].item.body
      let isPreviousCharBackslashEscape = body.kind == ibText and body.b1
      if isPreviousCharBackslashEscape:
        let lastByteIx = endByteIx - 1
        t.nodes[childIx].item.start = lastByteIx
        t.nodes[childIx].item.`end` = endByteIx
        t.cur = childIx
      elif prevChildIx != 0:
        t.nodes[prevChildIx].next = 0
        t.cur = prevChildIx
      else:
        t.nodes[parentIx].child = 0
        t.cur = 0
    else:
      t.nodes[childIx].item.`end` = endByteIx
      t.nodes[childIx].next = 0
      t.cur = childIx
    break

# --- from parse.rs: Tree<Item> ---

proc appendText*(t: var Tree, start, `end`: int, backslashEscaped: bool) =
  if `end` > start:
    if t.cur != 0:
      let ix = t.cur
      if t.nodes[ix].item.body.kind == ibText and t.nodes[ix].item.`end` == start:
        t.nodes[ix].item.`end` = `end`
        return
    t.append(Item(start: start, `end`: `end`, body: textBody(backslashEscaped)))

func isInTable*(t: Tree): bool =
  for k in countdown(t.spine.high, 0):
    let item = t.nodes[t.spine[k]].item
    if item.body.kind == ibTable:
      return true
    if not (item.body.isInline or
        item.body.kind in {ibTableHead, ibTableRow, ibTableCell}):
      return false
  false

# --- unicase ---

func foldRune(r: Rune, s: var string) =
  let cp = r.int32
  if cp >= 0x41 and cp <= 0x5a:
    s.add chr(cp + 0x20)
    return
  if cp < 0x80:
    s.add chr(cp)
    return
  var lo = 0
  var hi = foldSingle.len
  while lo < hi:
    let mid = (lo + hi) div 2
    if foldSingle[mid][0] == cp:
      s.add $Rune(foldSingle[mid][1])
      return
    if foldSingle[mid][0] < cp: lo = mid + 1 else: hi = mid
  for (k, v) in foldMulti:
    if k == cp:
      s.add v
      return
  s.add $r

func foldCase*(s: string): string =
  ## `UniCase::new(s)` as a key: its case folded form, which is what two
  ## labels that are equal under UniCase share.
  for r in s.runes:
    foldRune(r, result)

# --- linklabel.rs ---

type
  ReferenceLabelKind* = enum rlLink, rlFootnote
  ReferenceLabel* = object
    kind*: ReferenceLabelKind
    label*: string

  LinebreakHandler* = proc (b: Bytes): int {.closure.}
    ## -1 for `None`.

proc scanLinkLabelRest*(text: Bytes, linebreakHandler: LinebreakHandler,
    isInTable: bool): Option[(int, string)] =
  let b = text
  var ix = 0
  var onlyWhiteSpace = true
  var codepoints = 0
  var label = ""
  var mark = 0
  while true:
    if codepoints >= 1000:
      return
    if ix >= b.len: return
    let c = b[ix]
    if c == '[':
      return
    elif c == ']':
      break
    elif c == '|' and isInTable and ix != 0 and b.isAt(ix - 1, '\\'):
      label.add b.sub(mark, ix - 1).toStr
      label.add '|'
      ix += 1
      onlyWhiteSpace = false
      mark = ix
    elif c == '\\' and isInTable and b.isAt(ix + 1, '|'):
      label.add b.sub(mark, ix).toStr
      label.add '|'
      ix += 2
      codepoints += 1
      onlyWhiteSpace = false
      mark = ix
    elif c == '\\' and ix + 1 >= b.len:
      return # the `?` of `*bytes.get(ix + 1)?`
    elif c == '\\' and isAsciiPunctuation(b[ix + 1]):
      ix += 2
      codepoints += 2
      onlyWhiteSpace = false
    elif isAsciiWhitespace(c):
      var whitespaces = 0
      var linebreaks = 0
      let whitespaceStart = ix
      while ix < b.len and isAsciiWhitespace(b[ix]):
        let eolBytes = scanEol(b.sub(ix))
        if eolBytes >= 0:
          linebreaks += 1
          if linebreaks > 1:
            return
          ix += eolBytes
          let skip = linebreakHandler(b.sub(ix))
          if skip < 0: return
          ix += skip
          whitespaces += 2
        else:
          whitespaces += (if b[ix] == ' ': 1 else: 2)
          ix += 1
      if whitespaces > 1:
        label.add b.sub(mark, whitespaceStart).toStr
        label.add ' '
        mark = ix
        codepoints += ix - whitespaceStart
      else:
        codepoints += 1
    else:
      onlyWhiteSpace = false
      ix += 1
      if (c.uint8 and 0b1000_0000) != 0:
        codepoints += 1
  if onlyWhiteSpace:
    none((int, string))
  else:
    const ws = {' ', '\r', '\n', '\t'}
    var res: string
    if mark == 0:
      var a = 0
      var e = ix
      while a < e and b[a] in ws: inc a
      while e > a and b[e - 1] in ws: dec e
      res = b.sub(a, e).toStr
    else:
      label.add b.sub(mark, ix).toStr
      var e = label.len
      while e > 0 and label[e - 1] in ws: dec e
      var a = 0
      while a < e and label[a] in ws: inc a
      res = label[a ..< e]
    some((ix + 1, res))

# --- the allocations of parse.rs ---

type
  LinkDef* = object
    dest*: string
    title*: Option[string]
    span*: Slice[int]

  FootnoteDef* = object
    useCount*: int

  HeadingAttributes* = object
    id*: Option[string]
    classes*: seq[string]
    attrs*: seq[(string, Option[string])]

  Allocations* = object
    refdefs*: Table[string, LinkDef] ## keyed by `foldCase` of the label
    footdefs*: Table[string, FootnoteDef] ## keyed by `foldCase` of the label
    links*: seq[(LinkType, string, string, string)]
    cows*: seq[string]
    alignments*: seq[seq[Alignment]]
    headings*: seq[HeadingAttributes]

proc allocateCow*(a: var Allocations, cow: string): int =
  result = a.cows.len
  a.cows.add cow

proc allocateLink*(a: var Allocations, ty: LinkType, url, title, id: string): int =
  result = a.links.len
  a.links.add (ty, url, title, id)

proc allocateAlignment*(a: var Allocations, alignment: seq[Alignment]): int =
  result = a.alignments.len
  a.alignments.add alignment

proc allocateHeading*(a: var Allocations, attrs: HeadingAttributes): int =
  ## The index + 1, so that 0 stays `None`.
  a.headings.add attrs
  a.headings.len

proc takeCow*(a: var Allocations, ix: int): string =
  result = move a.cows[ix]
  a.cows[ix] = ""

proc takeLink*(a: var Allocations, ix: int): (LinkType, string, string, string) =
  result = a.links[ix]
  a.links[ix] = (linkType(ltShortcutUnknown), "", "", "")

proc takeAlignment*(a: var Allocations, ix: int): seq[Alignment] =
  result = move a.alignments[ix]
  a.alignments[ix] = @[]
