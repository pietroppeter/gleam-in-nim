# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: 2015 Google Inc.
#
# Not a port of a Gleam file. Translated to Nim from the Rust crate
# pulldown-cmark 0.13.4, src/lib.rs (MIT, decision 0014;
# LICENSES/MIT-pulldown-cmark.txt): the types of the events the parser emits.
# Enums with data have the shape of decision 0010. A `CowStr` is a `string`.

## The events of a Markdown document, and the options of the parser.

import std/options
import ../rust_enum
export options, rust_enum

type
  CodeBlockKindKind* = enum cbkIndented, cbkFenced
  CodeBlockKind* = object
    case kind*: CodeBlockKindKind
    of cbkIndented: discard
    of cbkFenced: vFenced*: string

  BlockQuoteKind* = enum
    bqkNote, bqkTip, bqkImportant, bqkWarning, bqkCaution

  MetadataBlockKind* = enum
    mbkYamlStyle, mbkPlusesStyle

  HeadingLevel* = enum
    h1 = 1, h2, h3, h4, h5, h6

  Alignment* = enum
    alNone, alLeft, alCenter, alRight

  LinkTypeKind* = enum
    ltInline, ltReference, ltReferenceUnknown, ltCollapsed, ltCollapsedUnknown,
    ltShortcut, ltShortcutUnknown, ltAutolink, ltEmail, ltWikiLink

  LinkType* = object
    kind*: LinkTypeKind
    hasPothole*: bool ## of `WikiLink { has_pothole }`

  TagKind* = enum
    tkParagraph, tkHeading, tkBlockQuote, tkCodeBlock, tkHtmlBlock, tkList,
    tkItem, tkFootnoteDefinition, tkDefinitionList, tkDefinitionListTitle,
    tkDefinitionListDefinition, tkTable, tkTableHead, tkTableRow, tkTableCell,
    tkEmphasis, tkStrong, tkStrikethrough, tkSuperscript, tkSubscript, tkLink,
    tkImage, tkMetadataBlock

  TagHeading* = object of StructVariant
    level*: HeadingLevel
    id*: Option[string]
    classes*: seq[string]
    attrs*: seq[(string, Option[string])]

  TagLink* = object of StructVariant
    ## The fields of `Link { .. }` and of `Image { .. }`.
    linkType*: LinkType
    destUrl*: string
    title*: string
    id*: string

  Tag* = object
    case kind*: TagKind
    of tkHeading: vHeading*: TagHeading
    of tkBlockQuote: vBlockQuote*: Option[BlockQuoteKind]
    of tkCodeBlock: vCodeBlock*: CodeBlockKind
    of tkList: vList*: Option[uint64]
    of tkFootnoteDefinition: vFootnoteDefinition*: string
    of tkTable: vTable*: seq[Alignment]
    of tkLink: vLink*: TagLink
    of tkImage: vImage*: TagLink
    of tkMetadataBlock: vMetadataBlock*: MetadataBlockKind
    else: discard

  TagEnd* = object
    ## The end of a tag: its kind, and the one datum the HTML writer needs.
    kind*: TagKind
    level*: HeadingLevel ## of `Heading`
    quote*: Option[BlockQuoteKind] ## of `BlockQuote`
    ordered*: bool ## of `List`
    metadata*: MetadataBlockKind ## of `MetadataBlock`

  EventKind* = enum
    evStart, evEnd, evText, evCode, evInlineMath, evDisplayMath, evHtml,
    evInlineHtml, evFootnoteReference, evSoftBreak, evHardBreak, evRule,
    evTaskListMarker

  Event* = object
    case kind*: EventKind
    of evStart: vStart*: Tag
    of evEnd: vEnd*: TagEnd
    of evText, evCode, evInlineMath, evDisplayMath, evHtml, evInlineHtml,
        evFootnoteReference:
      text*: string
    of evTaskListMarker: vTaskListMarker*: bool
    of evSoftBreak, evHardBreak, evRule: discard

  OptionFlag* = enum
    ## One flag of the crate's `Options`.
    enableTables, enableFootnotes, enableStrikethrough, enableTasklists,
    enableSmartPunctuation, enableHeadingAttributes,
    enableYamlStyleMetadataBlocks, enablePlusesDelimitedMetadataBlocks,
    enableOldFootnotesBit, enableMath, enableGfm, enableDefinitionList,
    enableSuperscript, enableSubscript, enableWikilinks

  Options* = set[OptionFlag]

const
  enableOldFootnotes*: Options = {enableOldFootnotesBit, enableFootnotes}
    ## `ENABLE_OLD_FOOTNOTES` is two bits, one of them `ENABLE_FOOTNOTES`.
  allOptions*: Options = {low(OptionFlag) .. high(OptionFlag)}
    ## `Options::all()`, what Gleam renders its documentation with.

func hasGfmFootnotes*(o: Options): bool =
  enableFootnotes in o and enableOldFootnotesBit notin o

func `$`*(level: HeadingLevel): string = "h" & $ord(level)

func linkType*(kind: LinkTypeKind): LinkType = LinkType(kind: kind)

func toUnknown*(t: LinkType): LinkType =
  case t.kind
  of ltReference: linkType(ltReferenceUnknown)
  of ltCollapsed: linkType(ltCollapsedUnknown)
  of ltShortcut: linkType(ltShortcutUnknown)
  else: raiseAssert "unreachable"

func toEnd*(tag: Tag): TagEnd =
  result = TagEnd(kind: tag.kind)
  case tag.kind
  of tkHeading: result.level = tag.vHeading.level
  of tkBlockQuote: result.quote = tag.vBlockQuote
  of tkList: result.ordered = tag.vList.isSome
  of tkMetadataBlock: result.metadata = tag.vMetadataBlock
  else: discard

func headingLevel*(n: int): Option[HeadingLevel] =
  if n in 1 .. 6: some(HeadingLevel(n)) else: none(HeadingLevel)
