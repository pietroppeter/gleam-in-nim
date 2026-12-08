## The few edits of `gleam.toml` and `manifest.toml` that upstream makes with
## the crate toml_edit (`add.rs`, `remove.rs`), giving the text toml_edit
## gives: the rest of the file stays as it was written.
##
## toml_edit is not ported. Its rules, for what these edits touch:
##
## - The comments and blank lines above a key are the key's (its decor), and
##   go with it when it is removed; so do its trailing spaces and comment.
## - A new value has the default decor, one space before it and nothing
##   after: setting the value of a key drops its trailing comment.
## - A new key of a table goes after the table's last key.
## - A new table goes after the last item of the document (the comments and
##   blank lines at the very end stay last), with a blank line before it.
## - Every line ends with `\n` when written back.
##
## Tables written inline (`dependencies = { ... }`) and dotted keys are not
## edited here: such a key is not found.
# SPDX-License-Identifier: Apache-2.0
import std/[options, strutils]
import ../toml_parser

type
  KeyValue* = object
    table*: string      ## the header of its table, "" for the top level
    key*: string
    prefixStart*: int   ## where its decor starts: the end of the item before
    sepEnd*: int        ## the end of `=`
    valueStop*: int     ## the end of the value with its trailing spaces and comment
    lineEnd*: int       ## after its newline (or the end of the text)
    inner*: seq[(string, int, int)] ## an inline table's keys: the value's span
  TableInfo* = object
    name*: string
    headerEnd*: int     ## after the newline of its header line
    lastItemEnd*: int   ## after its last key's line, or its header's
  Layout* = object
    tables*: seq[TableInfo]
    keyValues*: seq[KeyValue]
    lastItemEnd*: int   ## after the last item of the document

func rendered*(toml: string): string =
  ## toml_edit writes every line with `\n`, the last one included.
  result = toml.replace("\r\n", "\n")
  if result.len > 0 and not result.endsWith('\n'): result.add '\n'

func quoted*(value: string): string =
  "\"" & value.multiReplace(("\\", "\\\\"), ("\"", "\\\"")) & "\""

proc unquote(text: string): string = text.strip(chars = {'"', '\''})

proc layout*(toml: string): Layout =
  ## The tables and the keys of a document, with the places the edits need.
  let events = newEventList()
  parseDocument(newSource(toml).tokens, events, proc (e: ParseError) = discard)
  let list = events.events
  var table = ""
  var itemEnd = 0
  var i = 0
  result.tables.add TableInfo(name: "", headerEnd: 0, lastItemEnd: 0)
  while i < list.len:
    let e = list[i]
    case e.kind
    of ekStdTableOpen, ekArrayTableOpen:
      var keys: seq[string]
      inc i
      while i < list.len and list[i].kind notin {ekStdTableClose, ekArrayTableClose}:
        if list[i].kind == ekSimpleKey:
          keys.add unquote(toml[list[i].span.start ..< list[i].span.`end`])
        inc i
      # the header's line runs to its newline
      while i < list.len and list[i].kind != ekNewline: inc i
      itemEnd = if i < list.len: list[i].span.`end` else: toml.len
      table = keys.join(".")
      result.tables.add TableInfo(name: table, headerEnd: itemEnd, lastItemEnd: itemEnd)
      result.lastItemEnd = itemEnd
    of ekSimpleKey:
      var keys: seq[string]
      while i < list.len and list[i].kind != ekKeyValSep:
        if list[i].kind == ekSimpleKey:
          keys.add unquote(toml[list[i].span.start ..< list[i].span.`end`])
        inc i
      if i >= list.len: break
      var kv = KeyValue(table: table, key: keys.join("."), prefixStart: itemEnd,
                        sepEnd: list[i].span.`end`)
      inc i
      var depth = 0
      var innerKey = ""
      var stop = kv.sepEnd
      while i < list.len:
        let v = list[i]
        case v.kind
        of ekInlineTableOpen, ekArrayOpen: inc depth
        of ekInlineTableClose, ekArrayClose: dec depth
        of ekSimpleKey:
          if depth == 1: innerKey = unquote(toml[v.span.start ..< v.span.`end`])
        of ekScalar:
          if depth == 1 and innerKey.len > 0:
            kv.inner.add (innerKey, v.span.start, v.span.`end`)
            innerKey = ""
        else: discard
        if v.kind == ekNewline and depth == 0: break
        stop = v.span.`end`
        inc i
      kv.valueStop = stop
      kv.lineEnd = if i < list.len: list[i].span.`end` else: toml.len
      itemEnd = kv.lineEnd
      result.tables[^1].lastItemEnd = itemEnd
      result.lastItemEnd = itemEnd
      result.keyValues.add kv
    else: discard
    inc i

proc find(l: Layout, table, key: string): Option[KeyValue] =
  for kv in l.keyValues:
    if kv.table == table and kv.key == key: return some(kv)

proc hasTable*(toml, table: string): bool =
  for t in layout(toml).tables:
    if t.name == table and t.name.len > 0: return true

proc setValue*(toml, table, key, value: string): string =
  ## `toml[table][key] = value(value)`, the table created if missing.
  let l = layout(toml)
  let found = l.find(table, key)
  if found.isSome:
    let kv = found.get
    return rendered(toml[0 ..< kv.sepEnd] & " " & quoted(value) & toml[kv.valueStop .. ^1])
  let line = key & " = " & quoted(value) & "\n"
  for t in l.tables:
    if t.name == table:
      var before = toml[0 ..< t.lastItemEnd]
      if before.len > 0 and not before.endsWith('\n'): before.add '\n'
      return rendered(before & line & toml[t.lastItemEnd .. ^1])
  var before = toml[0 ..< l.lastItemEnd]
  if before.len > 0 and not before.endsWith('\n'): before.add '\n'
  rendered(before & "\n[" & table & "]\n" & line & toml[l.lastItemEnd .. ^1])

proc removeKey*(toml, table, key: string): Option[string] =
  ## `toml[table].remove(key)`: the text without it, or none when there is no
  ## such key.
  let found = layout(toml).find(table, key)
  if found.isNone: return none(string)
  let kv = found.get
  some(rendered(toml[0 ..< kv.prefixStart] & toml[kv.lineEnd .. ^1]))

proc setInlineValue*(toml, table, key, innerKey, value: string): string =
  ## `toml[table][key][innerKey] = value.into()` for a key whose value is an
  ## inline table that has `innerKey`; the text unchanged otherwise.
  let found = layout(toml).find(table, key)
  if found.isNone: return rendered(toml)
  for (name, start, stop) in found.get.inner:
    if name == innerKey:
      return rendered(toml[0 ..< start] & quoted(value) & toml[stop .. ^1])
  rendered(toml)
