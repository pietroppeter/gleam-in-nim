# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: Individual contributors of toml-rs
#
# Not a port of a Gleam file. Ported to Nim from the Rust crate toml
# 1.1.4+spec-1.1.0 (toml-rs contributors, MIT OR Apache-2.0, used here under
# Apache-2.0), the version in the lock file of the reference compiler, with
# the feature `preserve_order` that the compiler's dependencies turn on:
#   src/map.rs (the part the parser uses), src/de/error.rs,
#   src/de/parser/{mod,detable,devalue,dearray,document,key,value,array,
#   inline_table}.rs
# https://github.com/toml-rs/toml/tree/main/crates/toml
#
# What differs from the crate (decision 0015):
# - `Map` is an `IndexMap` upstream, with `preserve_order`: here a seq of
#   entries and a `Table` from key to position. Keys compare by their text
#   only, as `Spanned` does. `remove_entry` is `shift_remove_entry`.
# - `DeValue` is a `ref` object: the parser descends into tables and changes
#   them in place, where Rust hands out `&mut`.
# - `Spanned<T>` (crate serde_spanned) is `Spanned[T]`, a value and a
#   `Span` of toml_parser.
# - The serde `Deserializer` is not ported: the readers of Gleam's config
#   types read `DeValue`s and report errors through `customError`.

## Parse TOML into a table of values, and render its errors the way the crate
## does: `TOML parse error at line L, column C`, the line, and a caret.
import std/[options, strutils, tables, unicode]
import toml_parser, toml_datetime
export toml_datetime

type
  Spanned*[T] = object
    ## A value and where it is in the document.
    span*: Span
    value*: T

  DeValueKind* = enum
    dvString, dvInteger, dvFloat, dvBoolean, dvDatetime, dvArray, dvTable
  DeInteger* = object
    inner*: string
    radix*: int
  DeFloat* = object
    inner*: string
  DeArray* = object
    items*: seq[Spanned[DeValue]]
    arrayOfTables*: bool
  DeTable* = object
    ## Upstream `Map<Spanned<DeString>, Spanned<DeValue>>`.
    entries*: seq[(Spanned[string], Spanned[DeValue])]
    index: Table[string, int]
    dotted*, implicit*, inline*: bool
  DeValue* = ref object
    case kind*: DeValueKind
    of dvString: vString*: string
    of dvInteger: vInteger*: DeInteger
    of dvFloat: vFloat*: DeFloat
    of dvBoolean: vBoolean*: bool
    of dvDatetime: vDatetime*: Datetime
    of dvArray: vArray*: DeArray
    of dvTable: vTable*: DeTable

  Error* = object
    ## Errors that can occur when deserializing a type.
    message*: string
    input*: Option[string]
    keys*: seq[string]
    span*: Option[Span]

func spanned*[T](span: Span, value: T): Spanned[T] = Spanned[T](span: span, value: value)

# --- map.rs -----------------------------------------------------------------

func len*(t: DeTable): int = t.entries.len

func find*(t: DeTable, key: string): int =
  ## The position of `key`, or -1.
  t.index.getOrDefault(key, -1)

func get*(t: DeTable, key: string): Option[Spanned[DeValue]] =
  let i = t.find(key)
  if i < 0: none(Spanned[DeValue]) else: some(t.entries[i][1])

proc insert*(t: var DeTable, key: Spanned[string], value: Spanned[DeValue]): bool =
  ## `IndexMap::insert`: a new key goes last; an existing one keeps its key
  ## and position and gets the value. True when the key was there.
  let i = t.find(key.value)
  if i >= 0:
    t.entries[i][1] = value
    return true
  t.index[key.value] = t.entries.len
  t.entries.add (key, value)
  false

proc removeEntry*(t: var DeTable, key: string): Option[(Spanned[string], Spanned[DeValue])] =
  ## `IndexMap::shift_remove_entry`: the entries after it move up by one.
  let i = t.find(key)
  if i < 0: return
  result = some(t.entries[i])
  t.entries.delete(i)
  t.index.del(key)
  for j in i ..< t.entries.len:
    t.index[t.entries[j][0].value] = j

iterator pairs*(t: DeTable): (Spanned[string], Spanned[DeValue]) =
  for e in t.entries: yield e

# --- devalue.rs -------------------------------------------------------------

func newTable*(): DeValue = DeValue(kind: dvTable)

func typeStr*(v: DeValue): string =
  case v.kind
  of dvString: "string"
  of dvInteger: "integer"
  of dvFloat: "float"
  of dvBoolean: "boolean"
  of dvDatetime: "datetime"
  of dvArray: "array"
  of dvTable: "table"

# --- de/error.rs ------------------------------------------------------------

proc renderLiteral(literal: string): string =
  if literal == "\n": return "newline"
  if literal == "`": return "'`'"
  var allControl = true
  for c in literal:
    if c.ord >= 0x80 or not (c.ord < 0x20 or c.ord == 0x7f): allControl = false
  if allControl:
    # `s.escape_debug()`
    result = "`"
    for c in literal:
      case c
      of '\t': result.add "\\t"
      of '\r': result.add "\\r"
      of '\n': result.add "\\n"
      of '\0': result.add "\\0"
      else: result.add "\\u{" & toHex(c.ord).strip(trailing = false, chars = {'0'}).toLowerAscii & "}"
    result.add "`"
  else:
    result = "`" & literal & "`"

func newError*(input: string, error: ParseError): Error =
  ## `Error::new`: a parse error of the document `input`.
  var message = error.description
  if error.expected.isSome:
    message.add ", expected "
    let expected = error.expected.get
    if expected.len == 0:
      message.add "nothing"
    else:
      for i, e in expected:
        if i != 0: message.add ", "
        case e.kind
        of exLiteral: message.add renderLiteral(e.vLiteral)
        of exDescription: message.add e.vDescription
  Error(message: message, input: some(input), span: error.unexpected)

func customError*(message: string, span: Option[Span]): Error =
  ## `Error::custom`: an error that is not about the syntax.
  Error(message: message, span: span)

proc addKey*(e: var Error, key: string) = e.keys.insert(key, 0)

proc setInput*(e: var Error, input: Option[string]) = e.input = input

proc translatePosition*(input: string, index: int): (int, int) =
  ## The line and the column, both from 0, of the byte `index` of `input`.
  ## The column counts characters.
  if input.len == 0:
    return (0, index)
  let safeIndex = min(index, input.len - 1)
  let columnOffset = index - safeIndex
  let index = safeIndex

  var lineStart = 0
  for i in countdown(index - 1, 0):
    if input[i] == '\n':
      lineStart = i + 1
      break
  let line = input[0 ..< lineStart].count('\n')

  let piece = input[lineStart .. index]
  var column =
    if piece.validateUtf8 == -1: piece.runeLen - 1
    else: index - lineStart
  column += columnOffset
  (line, column)

proc `$`*(e: Error): string =
  ## `Display for Error`
  var context = false
  if e.input.isSome and e.span.isSome:
    context = true
    let input = e.input.get
    let span = e.span.get
    let (line, column) = translatePosition(input, span.start)
    let lineNum = line + 1
    let colNum = column + 1
    let gutter = ($lineNum).len
    let content = input.split('\n')[line]
    let highlightLen = min(span.`end` - span.start, max(content.len - column, 0))

    result.add "TOML parse error at line " & $lineNum & ", column " & $colNum & "\n"
    result.add ' '.repeat(gutter + 1) & "|\n"
    result.add $lineNum & " | " & content & "\n"
    result.add ' '.repeat(gutter + 1) & "|" & ' '.repeat(column + 1) & "^"
    for _ in 1 ..< highlightLen: result.add "^"
    result.add "\n"
  result.add e.message & "\n"
  if not context and e.keys.len > 0:
    result.add "in `" & e.keys.join(".") & "`\n"

# --- de/parser --------------------------------------------------------------

const Limit = 80'u32

type
  Input = object
    ## winnow's `TokenSlice<Event>`
    events: seq[Event]
    pos: int

proc nextToken(input: var Input): Option[Event] =
  if input.pos >= input.events.len: return none(Event)
  result = some(input.events[input.pos])
  inc input.pos

func get(input: Input, i: int): Option[Event] =
  if input.pos + i >= input.events.len: none(Event) else: some(input.events[input.pos + i])

func first(input: Input): Option[Event] = input.get(0)

func toRange(s: Span): Span = s

proc value(input: var Input, source: Source, errors: ErrorSink): Spanned[DeValue]
proc onInlineTable(openEvent: Event, input: var Input, source: Source,
                   errors: ErrorSink): Spanned[DeValue]
proc onArray(openEvent: Event, input: var Input, source: Source,
             errors: ErrorSink): Spanned[DeValue]

# --- key.rs

func moreKey(input: Input): bool =
  let first = input.get(0)
  let second = input.get(1)
  if first.isSome and first.get.kind == ekKeySep: true
  elif first.isSome and first.get.kind == ekWhitespace and second.isSome and
      second.get.kind == ekKeySep: true
  else: false

proc closeKey(currentKey: var Option[Event], resultPath: var seq[Spanned[string]],
              resultKey: var Option[Spanned[string]], source: Source, errors: ErrorSink) =
  if currentKey.isNone: return
  let key = currentKey.get
  currentKey = none(Event)
  let raw = source.get(key).get
  var decoded = ""
  raw.decodeKey(decoded, errors)
  let k = spanned(key.span, decoded)
  if resultKey.isSome: resultPath.add resultKey.get
  resultKey = some(k)

proc onKey(keyEvent: Event, input: var Input, source: Source,
           errors: ErrorSink): (seq[Spanned[string]], Option[Spanned[string]]) =
  var resultPath: seq[Spanned[string]]
  var resultKey = none(Spanned[string])

  var currentKey = some(keyEvent)
  if moreKey(input):
    while true:
      let next = input.nextToken()
      if next.isNone: break
      let event = next.get
      case event.kind
      of ekStdTableOpen, ekArrayTableOpen, ekInlineTableOpen, ekInlineTableClose, ekArrayOpen,
         ekArrayClose, ekScalar, ekValueSep, ekComment, ekNewline, ekKeyValSep,
         ekStdTableClose, ekArrayTableClose, ekError:
        continue
      of ekSimpleKey:
        currentKey = some(event)
        if not moreKey(input): break
      of ekWhitespace:
        discard
      of ekKeySep:
        closeKey(currentKey, resultPath, resultKey, source, errors)

  closeKey(currentKey, resultPath, resultKey, source, errors)

  if Limit <= resultPath.len.uint32:
    errors(newParseError("recursion limit"))
    return (@[], none(Spanned[string]))

  (resultPath, resultKey)

# --- value.rs

proc onScalar(event: Event, source: Source, errors: ErrorSink): Spanned[DeValue] =
  let valueSpan = event.span
  let raw = source.get(event).get
  var decoded = ""
  let kind = raw.decodeScalar(decoded, errors)
  case kind.kind
  of skString:
    spanned(valueSpan, DeValue(kind: dvString, vString: decoded))
  of skBoolean:
    spanned(valueSpan, DeValue(kind: dvBoolean, vBoolean: kind.vBoolean))
  of skDateTime:
    var err = none(DatetimeParseError)
    var value = parseDatetime(decoded, err)
    if err.isSome:
      errors(newParseError($err.get).withUnexpected(event.span))
      value = Datetime()
    spanned(valueSpan, DeValue(kind: dvDatetime, vDatetime: value))
  of skFloat:
    spanned(valueSpan, DeValue(kind: dvFloat, vFloat: DeFloat(inner: decoded)))
  of skInteger:
    spanned(valueSpan, DeValue(kind: dvInteger,
                               vInteger: DeInteger(inner: decoded, radix: kind.vInteger.value)))

proc value(input: var Input, source: Source, errors: ErrorSink): Spanned[DeValue] =
  let next = input.nextToken()
  if next.isSome:
    let event = next.get
    case event.kind
    of ekStdTableOpen, ekArrayTableOpen, ekInlineTableClose, ekArrayClose, ekValueSep,
       ekComment, ekNewline, ekError, ekSimpleKey, ekKeySep, ekKeyValSep, ekStdTableClose,
       ekArrayTableClose, ekWhitespace:
      discard
    of ekInlineTableOpen:
      return onInlineTable(event, input, source, errors)
    of ekArrayOpen:
      return onArray(event, input, source, errors)
    of ekScalar:
      return onScalar(event, source, errors)
  spanned(newSpan(0, 0), DeValue(kind: dvInteger, vInteger: DeInteger(inner: "0", radix: 10)))

# --- array.rs

proc onArray(openEvent: Event, input: var Input, source: Source,
             errors: ErrorSink): Spanned[DeValue] =
  var result0 = DeArray()
  var closeSpan = openEvent.span
  var currentValue = none(Spanned[DeValue])
  while true:
    let next = input.nextToken()
    if next.isNone: break
    let event = next.get
    closeSpan = event.span
    case event.kind
    of ekStdTableOpen, ekArrayTableOpen, ekInlineTableClose, ekSimpleKey, ekKeySep,
       ekKeyValSep, ekStdTableClose, ekArrayTableClose:
      break
    of ekError:
      continue
    of ekInlineTableOpen:
      currentValue = some(onInlineTable(event, input, source, errors))
    of ekArrayOpen:
      currentValue = some(onArray(event, input, source, errors))
    of ekScalar:
      currentValue = some(onScalar(event, source, errors))
    of ekValueSep:
      if currentValue.isSome:
        result0.items.add currentValue.get
        currentValue = none(Spanned[DeValue])
    of ekWhitespace, ekComment, ekNewline:
      discard
    of ekArrayClose:
      if currentValue.isSome:
        result0.items.add currentValue.get
        currentValue = none(Spanned[DeValue])
      break
  let span = newSpan(openEvent.span.start, closeSpan.`end`)
  spanned(span, DeValue(kind: dvArray, vArray: result0))

# --- inline_table.rs

proc descendPathInline(table: DeValue, path: seq[Spanned[string]], dotted: bool,
                       errors: ErrorSink): DeValue =
  ## `inline_table::descend_path`: the table at `path`, or nil.
  var table = table
  for key in path:
    let i = table.vTable.find(key.value)
    if i < 0:
      let newTable = newTable()
      newTable.vTable.implicit = true
      newTable.vTable.dotted = dotted
      newTable.vTable.inline = true
      discard table.vTable.insert(key, spanned(key.span, newTable))
      table = newTable
    else:
      let spannedValue = table.vTable.entries[i][1]
      let oldSpan = spannedValue.span
      let existing = spannedValue.value
      case existing.kind
      of dvTable:
        let mixedTableTypes = dotted and not existing.vTable.implicit
        if mixedTableTypes:
          errors(newParseError("duplicate key").withUnexpected(key.span))
          return nil
        table = existing
      of dvString, dvInteger, dvFloat, dvBoolean, dvDatetime, dvArray:
        errors(newParseError("cannot extend value of type " & existing.typeStr &
                             " with a dotted key")
          .withUnexpected(key.span)
          .withContext(oldSpan))
        return nil
  table

proc onInlineTable(openEvent: Event, input: var Input, source: Source,
                   errors: ErrorSink): Spanned[DeValue] =
  let result0 = newTable()
  result0.vTable.inline = true
  var closeSpan = openEvent.span

  var currentKey = none((seq[Spanned[string]], Spanned[string]))
  var currentValue = none(Spanned[DeValue])

  proc finishValue() =
    if currentKey.isSome and currentValue.isSome:
      let (path, key) = currentKey.get
      let value = currentValue.get
      currentKey = none((seq[Spanned[string]], Spanned[string]))
      currentValue = none(Spanned[DeValue])
      let table = descendPathInline(result0, path, true, errors)
      if table.isNil: return
      let mixedTableTypes = table.vTable.dotted == (path.len == 0)
      if mixedTableTypes:
        errors(newParseError("duplicate key").withUnexpected(key.span))
      else:
        let i = table.vTable.find(key.value)
        if i < 0:
          discard table.vTable.insert(key, value)
        else:
          let oldSpan = table.vTable.entries[i][0].span
          errors(newParseError("duplicate key")
            .withUnexpected(key.span)
            .withContext(oldSpan))
    else:
      # upstream `take`s both in the `if let`, so both are cleared
      currentKey = none((seq[Spanned[string]], Spanned[string]))
      currentValue = none(Spanned[DeValue])

  while true:
    let next = input.nextToken()
    if next.isNone: break
    let event = next.get
    closeSpan = event.span
    case event.kind
    of ekStdTableOpen, ekArrayTableOpen, ekStdTableClose, ekArrayClose, ekArrayTableClose,
       ekKeySep:
      break
    of ekError:
      continue
    of ekSimpleKey:
      let (path, key) = onKey(event, input, source, errors)
      if key.isSome:
        currentKey = some((path, key.get))
    of ekKeyValSep:
      discard
    of ekInlineTableOpen:
      currentValue = some(onInlineTable(event, input, source, errors))
    of ekArrayOpen:
      currentValue = some(onArray(event, input, source, errors))
    of ekScalar:
      currentValue = some(onScalar(event, source, errors))
    of ekValueSep:
      finishValue()
    of ekWhitespace, ekComment, ekNewline:
      discard
    of ekInlineTableClose:
      finishValue()
      break

  let span = newSpan(openEvent.span.start, closeSpan.`end`)
  spanned(span, result0)

# --- document.rs

type
  TableHeader = object
    path: seq[Spanned[string]]
    key: Option[Spanned[string]]
    span: Span
    isArray: bool

  State = object
    root: DeValue
    currentTable: DeValue
    currentHeader: Option[TableHeader]
    currentPosition: int

proc descendPath(table: DeValue, path: seq[Spanned[string]], dotted: bool,
                 errors: ErrorSink): DeValue =
  ## `document::descend_path`: the table at `path`, or nil.
  var table = table
  for key in path:
    let i = table.vTable.find(key.value)
    if i < 0:
      let newTable = newTable()
      newTable.vTable.implicit = true
      newTable.vTable.dotted = dotted
      discard table.vTable.insert(key, spanned(key.span, newTable))
      table = newTable
    else:
      let spannedValue = table.vTable.entries[i][1]
      let oldSpan = spannedValue.span
      let existing = spannedValue.value
      case existing.kind
      of dvArray:
        if not existing.vArray.arrayOfTables:
          errors(newParseError("cannot extend value of type array with a dotted key")
            .withUnexpected(key.span)
            .withContext(oldSpan))
          return nil
        let lastChild = existing.vArray.items[^1].value
        case lastChild.kind
        of dvTable:
          table = lastChild
        of dvString, dvInteger, dvFloat, dvBoolean, dvDatetime, dvArray:
          errors(newParseError("cannot extend value of type " & lastChild.typeStr &
                               " with a dotted key")
            .withUnexpected(key.span)
            .withContext(oldSpan))
          return nil
      of dvTable:
        if existing.vTable.inline:
          errors(newParseError("cannot extend value of type inline table with a dotted key")
            .withUnexpected(key.span))
          return nil
        if dotted and existing.vTable.implicit:
          existing.vTable.dotted = true
        let mixedTableTypes = dotted and not existing.vTable.implicit
        if mixedTableTypes:
          errors(newParseError("duplicate key").withUnexpected(key.span))
          return nil
        table = existing
      of dvString, dvInteger, dvFloat, dvBoolean, dvDatetime:
        errors(newParseError("cannot extend value of type " & existing.typeStr &
                             " with a dotted key")
          .withUnexpected(key.span)
          .withContext(oldSpan))
        return nil
  table

proc captureKeyValue(state: var State, path: seq[Spanned[string]], key: Spanned[string],
                     value: Spanned[DeValue], errors: ErrorSink) =
  let dotted = path.len > 0
  let parentTable = descendPath(state.currentTable, path, dotted, errors)
  if parentTable.isNil: return
  let mixedTableTypes = dotted and not parentTable.vTable.implicit
  if mixedTableTypes:
    errors(newParseError("duplicate key").withUnexpected(key.span))
    return
  let i = parentTable.vTable.find(key.value)
  if i < 0:
    discard parentTable.vTable.insert(key, value)
  else:
    let oldSpan = parentTable.vTable.entries[i][0].span
    errors(newParseError("duplicate key")
      .withUnexpected(key.span)
      .withContext(oldSpan))

proc finishTable(state: var State, errors: ErrorSink) =
  let prevTable = state.currentTable
  state.currentTable = newTable()
  if state.currentHeader.isSome:
    let header = state.currentHeader.get
    state.currentHeader = none(TableHeader)
    if header.key.isNone: return
    let key = header.key.get
    let headerSpan = header.span
    let prev = spanned(headerSpan, prevTable)

    let parentTable = descendPath(state.root, header.path, false, errors)
    if parentTable.isNil: return
    if header.isArray:
      var i = parentTable.vTable.find(key.value)
      if i < 0:
        var array = DeArray(arrayOfTables: true)
        discard parentTable.vTable.insert(key, spanned(headerSpan,
                                                       DeValue(kind: dvArray, vArray: array)))
        i = parentTable.vTable.find(key.value)
      let entry = parentTable.vTable.entries[i][1]
      if entry.value.kind != dvArray or not entry.value.vArray.arrayOfTables:
        errors(newParseError("duplicate key")
          .withUnexpected(key.span)
          .withContext(entry.span))
        return
      entry.value.vArray.items.add prev
    else:
      discard parentTable.vTable.insert(key, prev)
  else:
    state.root = prevTable

proc startTable(state: var State, header: TableHeader, errors: ErrorSink) =
  if not header.isArray:
    let parentTable = descendPath(state.root, header.path, false, errors)
    if not parentTable.isNil and header.key.isSome:
      let key = header.key.get
      let removed = parentTable.vTable.removeEntry(key.value)
      if removed.isSome:
        let (oldKey, oldValue) = removed.get
        let t = oldValue.value
        if t.kind == dvTable and t.vTable.implicit and not t.vTable.dotted:
          state.currentTable = t
        else:
          errors(newParseError("duplicate key")
            .withUnexpected(key.span)
            .withContext(oldKey.span))
          if t.kind == dvTable:
            state.currentTable = t

  state.currentPosition += 1
  state.currentTable.vTable.implicit = false
  state.currentTable.vTable.dotted = false
  state.currentHeader = some(header)

proc onTable(openEvent: Event, input: var Input, source: Source,
             errors: ErrorSink): TableHeader =
  let isArray = openEvent.kind == ekArrayTableOpen
  var currentPath = none(seq[Spanned[string]])
  var currentKey = none(Spanned[string])
  var currentSpan = openEvent.span

  while true:
    let next = input.nextToken()
    if next.isNone: break
    let event = next.get
    case event.kind
    of ekInlineTableOpen, ekInlineTableClose, ekArrayOpen, ekArrayClose, ekScalar, ekValueSep,
       ekError, ekKeySep, ekKeyValSep, ekStdTableOpen, ekArrayTableOpen, ekComment, ekNewline:
      continue
    of ekArrayTableClose, ekStdTableClose:
      currentSpan = currentSpan.append(event.span)
      break
    of ekSimpleKey:
      let (path, key) = onKey(event, input, source, errors)
      currentPath = some(path)
      currentKey = key
    of ekWhitespace:
      discard

  TableHeader(path: currentPath.get(@[]), key: currentKey, span: currentSpan, isArray: isArray)

proc document(input: var Input, source: Source, errors: ErrorSink): Spanned[DeValue] =
  var state = State(root: newTable(), currentTable: newTable())
  while true:
    let next = input.nextToken()
    if next.isNone: break
    let event = next.get
    case event.kind
    of ekInlineTableOpen, ekInlineTableClose, ekArrayOpen, ekArrayClose, ekScalar, ekValueSep,
       ekError, ekKeySep, ekKeyValSep, ekStdTableClose, ekArrayTableClose:
      continue
    of ekStdTableOpen, ekArrayTableOpen:
      state.finishTable(errors)
      let header = onTable(event, input, source, errors)
      state.startTable(header, errors)
    of ekSimpleKey:
      let (path, key) = onKey(event, input, source, errors)
      if key.isNone: break
      let next = input.nextToken()
      if next.isNone: break
      var keyvalEvent = next.get
      if keyvalEvent.kind == ekWhitespace:
        let next = input.nextToken()
        if next.isNone: break
        keyvalEvent = next.get
      if keyvalEvent.kind != ekKeyValSep: break

      let first = input.first
      if first.isSome and first.get.kind == ekWhitespace:
        discard input.nextToken()
      let value = value(input, source, errors)

      state.captureKeyValue(path, key.get, value, errors)
    of ekWhitespace, ekComment, ekNewline:
      discard

  state.finishTable(errors)
  spanned(newSpan(0, 0), state.root)

proc parseDocument(source: Source, errors: ErrorSink): Spanned[DeValue] =
  ## `de::parser::parse_document`
  let tokens = source.tokens
  let events = newEventList()
  let receiver = newRecursionGuard(newValidateWhitespace(events, source), Limit)
  toml_parser.parseDocument(tokens, receiver, errors)
  var input = Input(events: events.events)
  document(input, source, errors)

proc parse*(input: string, error: var Option[Error]): Spanned[DeValue] =
  ## `DeTable::parse`: the document as a table, and its first error, if any.
  let source = newSource(input)
  var first = none(Error)
  let sink: ErrorSink = proc (e: ParseError) =
    if first.isNone: first = some(newError(input, e))
  result = parseDocument(source, sink)
  error = first

proc parseRecoverable*(input: string): (Spanned[DeValue], seq[Error]) =
  ## `DeTable::parse_recoverable`: the document as a table, and every error.
  let source = newSource(input)
  var errors: seq[Error]
  let sink: ErrorSink = proc (e: ParseError) = errors.add newError(input, e)
  let value = parseDocument(source, sink)
  (value, errors)
