# SPDX-License-Identifier: Apache-2.0
#
# Not a port of a Gleam file. Gleam renders its documentation pages with the
# Rust crate askama 0.16, which compiles templates into Rust code at build
# time. The port has no such macro: this file reads the same templates
# (src/gleam_in_nim/templates/documentation_*.html, copied unchanged) and
# interprets the small part of askama's language they use.

## A small interpreter for the askama templates of Gleam's documentation.
##
## What it knows, which is all the three templates use:
##
## - `{% extends "file" %}` and `{% block name %}...{% endblock %}`: a child
##   template fills the blocks of its layout; its text outside blocks is not
##   written.
## - `{% if cond %}...{% endif %}`, where `cond` is `path`, `!path` or
##   `!path.is_empty()`; `{% for x in path %}...{% endfor %}`.
## - `{{ path }}`, HTML-escaped as askama escapes (`"`, `&`, `'`, `<`, `>`
##   become `&#34;`, `&#38;`, `&#39;`, `&#60;`, `&#62;`), and
##   `{{ path|safe }}`, written as it is.
## - `{# comments #}`, and the whitespace control `{%-` and `-%}` (also on
##   `{{` and `{#`), which drop the whitespace before or after the tag.
##
## As askama, the text is kept as written (its default `whitespace =
## "preserve"`), except a single newline at the end of a template file,
## which is dropped.
##
## A path is a name and fields, `typ.name`, looked up in `Value`s.

import std/[strutils, tables]

type
  ValueKind* = enum
    vkString, vkBool, vkList, vkObject

  Value* = ref object
    case kind*: ValueKind
    of vkString: str*: string
    of vkBool: flag*: bool
    of vkList: items*: seq[Value]
    of vkObject: fields*: Table[string, Value]

  NodeKind = enum
    nText, nExpr, nIf, nFor, nBlock

  Node = ref object
    case kind: NodeKind
    of nText: text: string
    of nExpr:
      path: seq[string]
      safe: bool
    of nIf:
      negate: bool
      isEmpty: bool ## `path.is_empty()`, else the path is a bool
      condition: seq[string]
      then: seq[Node]
    of nFor:
      variable: string
      list: seq[string]
      body: seq[Node]
    of nBlock:
      name: string
      content: seq[Node]

  Template* = object
    extends: string ## the layout, or ""
    nodes: seq[Node]

  TemplateError* = object of CatchableError

func str*(s: string): Value = Value(kind: vkString, str: s)
func flag*(b: bool): Value = Value(kind: vkBool, flag: b)
func list*(items: seq[Value]): Value = Value(kind: vkList, items: items)
func obj*(fields: openArray[(string, Value)]): Value =
  Value(kind: vkObject, fields: fields.toTable)

proc fail(message: string) {.noreturn.} =
  raise newException(TemplateError, message)

# --- parsing --------------------------------------------------------------------

type
  TokenKind = enum
    tkText, tkTag, tkExpr

  Token = object
    kind: TokenKind
    text: string

proc tokenize(source: string): seq[Token] =
  ## Splits a template into text, `{% tags %}` and `{{ expressions }}`,
  ## applying the `-` whitespace control and dropping comments.
  var i = 0
  var text = ""
  var trimNext = false
  proc flushText(tokens: var seq[Token], text: var string) =
    if text.len > 0:
      tokens.add Token(kind: tkText, text: text)
      text = ""
  while i < source.len:
    if source[i] == '{' and i + 1 < source.len and source[i + 1] in {'%', '{', '#'}:
      let opener = source[i + 1]
      let closer = case opener
        of '%': "%}"
        of '{': "}}"
        else: "#}"
      var start = i + 2
      if start < source.len and source[start] == '-':
        # `{%-`: drop the whitespace before the tag.
        text = text.strip(leading = false)
        inc start
      if trimNext:
        text = text.strip(trailing = false)
        trimNext = false
      let close = source.find(closer, start)
      if close < 0: fail("unclosed tag")
      var stop = close
      if stop > start and source[stop - 1] == '-':
        trimNext = true
        dec stop
      result.flushText(text)
      let inner = source[start ..< stop].strip
      case opener
      of '%': result.add Token(kind: tkTag, text: inner)
      of '{': result.add Token(kind: tkExpr, text: inner)
      else: discard
      i = close + 2
    else:
      if trimNext:
        if source[i] in Whitespace:
          inc i
          continue
        trimNext = false
      text.add source[i]
      inc i
  result.flushText(text)

func parsePath(text: string): seq[string] =
  for part in text.split('.'):
    let part = part.strip
    if part.len == 0: fail("empty path in `" & text & "`")
    result.add part

proc parseNodes(tokens: seq[Token], i: var int, stop: openArray[string],
                extends: var string): seq[Node] =
  while i < tokens.len:
    let token = tokens[i]
    inc i
    case token.kind
    of tkText:
      result.add Node(kind: nText, text: token.text)
    of tkExpr:
      var expression = token.text
      var safe = false
      if expression.endsWith("|safe"):
        safe = true
        expression = expression[0 ..< ^5]
      result.add Node(kind: nExpr, path: parsePath(expression), safe: safe)
    of tkTag:
      let words = token.text.splitWhitespace
      let keyword = words[0]
      if keyword in stop:
        dec i
        return
      case keyword
      of "extends":
        extends = words[1].strip(chars = {'"'})
      of "block":
        let content = parseNodes(tokens, i, ["endblock"], extends)
        inc i
        result.add Node(kind: nBlock, name: words[1], content: content)
      of "if":
        var condition = token.text[2 .. ^1].strip
        var node = Node(kind: nIf)
        if condition.startsWith('!'):
          node.negate = true
          condition = condition[1 .. ^1]
        if condition.endsWith(".is_empty()"):
          node.isEmpty = true
          condition = condition[0 ..< ^".is_empty()".len]
        node.condition = parsePath(condition)
        node.then = parseNodes(tokens, i, ["endif"], extends)
        inc i
        result.add node
      of "for":
        if words.len != 4 or words[2] != "in": fail("unknown for: " & token.text)
        let body = parseNodes(tokens, i, ["endfor"], extends)
        inc i
        result.add Node(kind: nFor, variable: words[1], list: parsePath(words[3]), body: body)
      else:
        fail("unknown tag: " & token.text)

proc parseTemplate*(source: string): Template =
  var source = source
  if source.endsWith('\n'): source.setLen(source.len - 1)
  let tokens = tokenize(source)
  var i = 0
  result.nodes = parseNodes(tokens, i, [], result.extends)

# --- rendering ------------------------------------------------------------------

func escapeHtml*(output: var string, text: string) =
  ## askama's `Html` escaper.
  for c in text:
    case c
    of '"': output.add "&#34;"
    of '&': output.add "&#38;"
    of '\'': output.add "&#39;"
    of '<': output.add "&#60;"
    of '>': output.add "&#62;"
    else: output.add c

proc lookup(scopes: seq[Table[string, Value]], path: seq[string]): Value =
  var found = false
  for k in countdown(scopes.high, 0):
    if path[0] in scopes[k]:
      result = scopes[k][path[0]]
      found = true
      break
  if not found: fail("unknown variable `" & path[0] & "`")
  for field in path[1 .. ^1]:
    if result.kind != vkObject or field notin result.fields:
      fail("unknown field `" & field & "`")
    result = result.fields[field]

proc render(nodes: seq[Node], blocks: Table[string, seq[Node]],
            scopes: var seq[Table[string, Value]], output: var string) =
  for node in nodes:
    case node.kind
    of nText: output.add node.text
    of nExpr:
      let value = lookup(scopes, node.path)
      if value.kind != vkString: fail("not a string: " & node.path.join("."))
      if node.safe: output.add value.str
      else: output.escapeHtml(value.str)
    of nIf:
      let value = lookup(scopes, node.condition)
      var holds =
        if node.isEmpty:
          case value.kind
          of vkString: value.str.len == 0
          of vkList: value.items.len == 0
          else: fail("is_empty of " & node.condition.join("."))
        elif value.kind == vkBool: value.flag
        else: fail("not a bool: " & node.condition.join("."))
      if node.negate: holds = not holds
      if holds: render(node.then, blocks, scopes, output)
    of nFor:
      let value = lookup(scopes, node.list)
      if value.kind != vkList: fail("not a list: " & node.list.join("."))
      for item in value.items:
        scopes.add {node.variable: item}.toTable
        render(node.body, blocks, scopes, output)
        discard scopes.pop
    of nBlock:
      let content = blocks.getOrDefault(node.name, node.content)
      render(content, blocks, scopes, output)

proc collectBlocks(nodes: seq[Node], blocks: var Table[string, seq[Node]]) =
  for node in nodes:
    case node.kind
    of nBlock:
      blocks[node.name] = node.content
      collectBlocks(node.content, blocks)
    of nIf: collectBlocks(node.then, blocks)
    of nFor: collectBlocks(node.body, blocks)
    else: discard

proc render*(self: Template, layouts: Table[string, Template],
             context: Table[string, Value]): string =
  ## Renders a template with the given variables. A template that extends
  ## another finds it in `layouts`, by file name.
  var scopes = @[context]
  if self.extends.len == 0:
    render(self.nodes, initTable[string, seq[Node]](), scopes, result)
  else:
    var blocks = initTable[string, seq[Node]]()
    collectBlocks(self.nodes, blocks)
    let layout = layouts[self.extends]
    render(layout.nodes, blocks, scopes, result)
