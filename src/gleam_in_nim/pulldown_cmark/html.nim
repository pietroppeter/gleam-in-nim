# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: 2015 Google Inc.
#
# Not a port of a Gleam file. Translated to Nim from the Rust crate
# pulldown-cmark 0.13.4, src/html.rs (MIT, decision 0014;
# LICENSES/MIT-pulldown-cmark.txt). Only `push_html` is here, writing into a
# string, the one way Gleam renders Markdown.

## Writing the events of a Markdown document as HTML.

import std/[options, tables, strutils]
import types, parse, escape

type
  TableState = enum tsHead, tsBody

  HtmlWriter = object
    parser: Parser
    writer: string
    endNewline: bool
    inNonWritingBlock: bool
    tableState: TableState
    tableAlignments: seq[Alignment]
    tableCellIndex: int
    numbers: Table[string, int]

proc writeNewline(self: var HtmlWriter) =
  self.endNewline = true
  self.writer.add "\n"

proc write(self: var HtmlWriter, s: string) =
  self.writer.add s
  if s.len > 0:
    self.endNewline = s.endsWith('\n')

proc number(self: var HtmlWriter, name: string): int =
  let len = self.numbers.len + 1
  self.numbers.mgetOrPut(name, len)

proc rawText(self: var HtmlWriter) =
  var nest = 0
  while true:
    let e = self.parser.next()
    if e.isNone: break
    let event = e.get
    case event.kind
    of evStart: nest += 1
    of evEnd:
      if nest == 0:
        break
      nest -= 1
    of evHtml: discard
    of evInlineHtml, evCode, evText:
      escapeHtml(self.writer, event.text)
      self.endNewline = event.text.endsWith('\n')
    of evInlineMath:
      self.write("$")
      escapeHtml(self.writer, event.text)
      self.write("$")
    of evDisplayMath:
      self.write("$$")
      escapeHtml(self.writer, event.text)
      self.write("$$")
    of evSoftBreak, evHardBreak, evRule:
      self.write(" ")
    of evFootnoteReference:
      let n = self.number(event.text)
      self.writer.add "[" & $n & "]"
    of evTaskListMarker:
      self.write(if event.vTaskListMarker: "[x]" else: "[ ]")

proc lineStartOr(self: HtmlWriter, s: string): string =
  ## `s` when the output ends a line, else a line break and `s`.
  if self.endNewline: s else: "\n" & s

proc startTag(self: var HtmlWriter, tag: Tag) =
  case tag.kind
  of tkHtmlBlock: discard
  of tkParagraph: self.write(self.lineStartOr("<p>"))
  of tkHeading:
    let h = tag.vHeading
    self.write(self.lineStartOr("<"))
    self.writer.add $h.level
    if h.id.isSome:
      self.write(" id=\"")
      escapeHtml(self.writer, h.id.get)
      self.write("\"")
    if h.classes.len > 0:
      self.write(" class=\"")
      escapeHtml(self.writer, h.classes[0])
      for class in h.classes[1 .. ^1]:
        self.write(" ")
        escapeHtml(self.writer, class)
      self.write("\"")
    for (attr, value) in h.attrs:
      self.write(" ")
      escapeHtml(self.writer, attr)
      if value.isSome:
        self.write("=\"")
        escapeHtml(self.writer, value.get)
        self.write("\"")
      else:
        self.write("=\"\"")
    self.write(">")
  of tkTable:
    self.tableAlignments = tag.vTable
    self.write("<table>")
  of tkTableHead:
    self.tableState = tsHead
    self.tableCellIndex = 0
    self.write("<thead><tr>")
  of tkTableRow:
    self.tableCellIndex = 0
    self.write("<tr>")
  of tkTableCell:
    case self.tableState
    of tsHead: self.write("<th")
    of tsBody: self.write("<td")
    let al =
      if self.tableCellIndex < self.tableAlignments.len:
        self.tableAlignments[self.tableCellIndex]
      else: alNone
    case al
    of alLeft: self.write(" style=\"text-align: left\">")
    of alCenter: self.write(" style=\"text-align: center\">")
    of alRight: self.write(" style=\"text-align: right\">")
    of alNone: self.write(">")
  of tkBlockQuote:
    let classStr =
      if tag.vBlockQuote.isNone: ""
      else:
        case tag.vBlockQuote.get
        of bqkNote: " class=\"markdown-alert-note\""
        of bqkTip: " class=\"markdown-alert-tip\""
        of bqkImportant: " class=\"markdown-alert-important\""
        of bqkWarning: " class=\"markdown-alert-warning\""
        of bqkCaution: " class=\"markdown-alert-caution\""
    self.write(self.lineStartOr("<blockquote" & classStr & ">\n"))
  of tkCodeBlock:
    if not self.endNewline:
      self.writeNewline()
    case tag.vCodeBlock.kind
    of cbkFenced:
      let info = tag.vCodeBlock.vFenced
      let sp = info.find(' ')
      let lang = if sp < 0: info else: info[0 ..< sp]
      if lang.len == 0:
        self.write("<pre><code>")
      else:
        self.write("<pre><code class=\"language-")
        escapeHtml(self.writer, lang)
        self.write("\">")
    of cbkIndented:
      self.write("<pre><code>")
  of tkList:
    if tag.vList.isSome and tag.vList.get == 1:
      self.write(self.lineStartOr("<ol>\n"))
    elif tag.vList.isSome:
      self.write(self.lineStartOr("<ol start=\""))
      self.writer.add $tag.vList.get
      self.write("\">\n")
    else:
      self.write(self.lineStartOr("<ul>\n"))
  of tkItem: self.write(self.lineStartOr("<li>"))
  of tkDefinitionList: self.write(self.lineStartOr("<dl>\n"))
  of tkDefinitionListTitle: self.write(self.lineStartOr("<dt>"))
  of tkDefinitionListDefinition: self.write(self.lineStartOr("<dd>"))
  of tkSubscript: self.write("<sub>")
  of tkSuperscript: self.write("<sup>")
  of tkEmphasis: self.write("<em>")
  of tkStrong: self.write("<strong>")
  of tkStrikethrough: self.write("<del>")
  of tkLink:
    let l = tag.vLink
    if l.linkType.kind == ltEmail:
      self.write("<a href=\"mailto:")
    else:
      self.write("<a href=\"")
    escapeHref(self.writer, l.destUrl)
    if l.title.len > 0:
      self.write("\" title=\"")
      escapeHtml(self.writer, l.title)
    self.write("\">")
  of tkImage:
    let l = tag.vImage
    self.write("<img src=\"")
    escapeHref(self.writer, l.destUrl)
    self.write("\" alt=\"")
    self.rawText()
    if l.title.len > 0:
      self.write("\" title=\"")
      escapeHtml(self.writer, l.title)
    self.write("\" />")
  of tkFootnoteDefinition:
    let name = tag.vFootnoteDefinition
    self.write(self.lineStartOr("<div class=\"footnote-definition\" id=\""))
    escapeHtml(self.writer, name)
    self.write("\"><sup class=\"footnote-definition-label\">")
    let n = self.number(name)
    self.writer.add $n
    self.write("</sup>")
  of tkMetadataBlock:
    self.inNonWritingBlock = true

proc endTag(self: var HtmlWriter, tag: TagEnd) =
  case tag.kind
  of tkHtmlBlock: discard
  of tkParagraph: self.write("</p>\n")
  of tkHeading:
    self.write("</")
    self.writer.add $tag.level
    self.write(">\n")
  of tkTable: self.write("</tbody></table>\n")
  of tkTableHead:
    self.write("</tr></thead><tbody>\n")
    self.tableState = tsBody
  of tkTableRow: self.write("</tr>\n")
  of tkTableCell:
    case self.tableState
    of tsHead: self.write("</th>")
    of tsBody: self.write("</td>")
    self.tableCellIndex += 1
  of tkBlockQuote: self.write("</blockquote>\n")
  of tkCodeBlock: self.write("</code></pre>\n")
  of tkList: self.write(if tag.ordered: "</ol>\n" else: "</ul>\n")
  of tkItem: self.write("</li>\n")
  of tkDefinitionList: self.write("</dl>\n")
  of tkDefinitionListTitle: self.write("</dt>\n")
  of tkDefinitionListDefinition: self.write("</dd>\n")
  of tkEmphasis: self.write("</em>")
  of tkSuperscript: self.write("</sup>")
  of tkSubscript: self.write("</sub>")
  of tkStrong: self.write("</strong>")
  of tkStrikethrough: self.write("</del>")
  of tkLink: self.write("</a>")
  of tkImage: discard
  of tkFootnoteDefinition: self.write("</div>\n")
  of tkMetadataBlock: self.inNonWritingBlock = false

proc run(self: var HtmlWriter) =
  while true:
    let e = self.parser.next()
    if e.isNone: break
    let event = e.get
    case event.kind
    of evStart: self.startTag(event.vStart)
    of evEnd: self.endTag(event.vEnd)
    of evText:
      if not self.inNonWritingBlock:
        escapeHtmlBodyText(self.writer, event.text)
        self.endNewline = event.text.endsWith('\n')
    of evCode:
      self.write("<code>")
      escapeHtmlBodyText(self.writer, event.text)
      self.write("</code>")
    of evInlineMath:
      self.write("<span class=\"math math-inline\">")
      escapeHtml(self.writer, event.text)
      self.write("</span>")
    of evDisplayMath:
      self.write("<span class=\"math math-display\">")
      escapeHtml(self.writer, event.text)
      self.write("</span>")
    of evHtml, evInlineHtml: self.write(event.text)
    of evSoftBreak: self.writeNewline()
    of evHardBreak: self.write("<br />\n")
    of evRule: self.write(self.lineStartOr("<hr />\n"))
    of evFootnoteReference:
      let len = self.numbers.len + 1
      self.write("<sup class=\"footnote-reference\"><a href=\"#")
      escapeHtml(self.writer, event.text)
      self.write("\">")
      let n = self.numbers.mgetOrPut(event.text, len)
      self.writer.add $n
      self.write("</a></sup>")
    of evTaskListMarker:
      if event.vTaskListMarker:
        self.write("<input disabled=\"\" type=\"checkbox\" checked=\"\"/>\n")
      else:
        self.write("<input disabled=\"\" type=\"checkbox\"/>\n")

proc pushHtml*(s: var string, parser: Parser) =
  ## `pulldown_cmark::html::push_html`: renders every event of `parser`.
  var w = HtmlWriter(parser: parser, endNewline: true, tableState: tsHead)
  w.writer = move s
  w.run()
  s = move w.writer

proc renderHtml*(text: string, options: Options): string =
  ## What Gleam does: `Parser::new_ext(text, options)`, then `push_html`.
  result = newStringOfCap(text.len * 3 div 2)
  pushHtml(result, newParser(text, options))
