## Reading Rust's pretty Debug format (`{:#?}`) back into Nim values: the
## inverse of `src/gleam_in_nim/rust_debug.nim`, by the same conventions.
##
## The Erlang oracle (tests/differential/erlang) prints upstream's typed
## module with `{:#?}`; this reads it into the port's typed tree, so the port's
## code generator can be tested on upstream's typed modules before the port has
## a type checker of its own. Anything the conventions do not cover is an
## error, not a guess: `fromDebug` raises `DebugReadError` with the path to the
## value it could not read.
##
## Two steps: `parseDebug` makes the text a small tree (`DValue`), and
## `fromDebug[T]` fills a Nim value of type `T` from it, walking the type the
## way `debugFmt` walks it to print. A type that prints itself with a
## `rustDebugHook` reads itself with a `rustReadHook(d: DValue, x: var T)`.

import std/[macros, options, parseutils, sets, strutils, tables, typetraits, unicode]
import pkg/bigints
import gleam_in_nim/[bimap, rust_debug]

type
  DebugReadError* = object of CatchableError

  DKind* = enum
    dkStruct  ## `Name { field: value, ... }`
    dkTuple   ## `Name(value, ...)`, or `(value, ...)` with an empty name
    dkList    ## `[value, ...]`
    dkMap     ## `{key: value, ...}`
    dkSet     ## `{value, ...}`
    dkString  ## `"..."`, already unescaped
    dkChar    ## `'c'`, already unescaped
    dkNumber  ## `12`, `-1.5e-7`, `inf`, `NaN`
    dkIdent   ## `None`, `true`, `Public`: a word alone

  DValue* = ref object
    name*: string ## the struct's, tuple's or word's name; the text of a number, string or char
    fields*: seq[(string, DValue)] ## a struct's fields
    items*: seq[DValue] ## a tuple's, list's or set's items; a map's keys and values, alternating
    kind*: DKind

proc failRead(message: string) {.noreturn.} =
  raise newException(DebugReadError, message)

# -- Parsing the text --------------------------------------------------------

type Parser = object
  s: string
  i: int

proc skipSpace(p: var Parser) =
  while p.i < p.s.len and p.s[p.i] in {' ', '\n', '\r', '\t'}:
    inc p.i

proc peek(p: var Parser): char =
  p.skipSpace()
  if p.i < p.s.len: p.s[p.i] else: '\0'

proc expect(p: var Parser, c: char) =
  if p.peek() != c:
    failRead("expected '" & c & "' at byte " & $p.i & ", found '" & p.peek() & "'")
  inc p.i

proc word(p: var Parser): string =
  p.skipSpace()
  while p.i < p.s.len and p.s[p.i] in {'a' .. 'z', 'A' .. 'Z', '0' .. '9', '_', '.', '+', '-'}:
    result.add p.s[p.i]
    inc p.i

proc quoted(p: var Parser, quote: char): string =
  ## A Rust string or char literal as Debug writes it, unescaped.
  p.expect(quote)
  while true:
    if p.i >= p.s.len: failRead("unterminated literal")
    let c = p.s[p.i]
    if c == quote:
      inc p.i
      return
    if c == '\\':
      inc p.i
      let e = p.s[p.i]
      inc p.i
      case e
      of 'n': result.add '\n'
      of 'r': result.add '\r'
      of 't': result.add '\t'
      of '0': result.add '\0'
      of '\\', '"', '\'': result.add e
      of 'u':
        # \u{hex}
        let close = p.s.find('}', p.i)
        result.add Rune(parseHexInt(p.s[p.i + 1 ..< close])).toUTF8
        p.i = close + 1
      else: failRead("unknown escape \\" & e)
    else:
      result.add c
      inc p.i

proc value(p: var Parser): DValue

proc commaList(p: var Parser, close: char, into: var seq[DValue]) =
  while p.peek() != close:
    into.add p.value()
    if p.peek() == ',': inc p.i
  inc p.i

proc value(p: var Parser): DValue =
  let c = p.peek()
  case c
  of '"': result = DValue(kind: dkString, name: p.quoted('"'))
  of '\'': result = DValue(kind: dkChar, name: p.quoted('\''))
  of '[':
    inc p.i
    result = DValue(kind: dkList)
    p.commaList(']', result.items)
  of '(':
    inc p.i
    result = DValue(kind: dkTuple)
    p.commaList(')', result.items)
  of '{':
    # a map or a set: a map's first item is followed by `:` (a `BiMap`'s
    # by `<>`)
    inc p.i
    result = DValue(kind: dkSet)
    while p.peek() != '}':
      result.items.add p.value()
      if p.peek() == ':':
        inc p.i
        result.kind = dkMap
        result.items.add p.value()
      elif p.peek() == '<' and p.i + 1 < p.s.len and p.s[p.i + 1] == '>':
        p.i += 2
        result.kind = dkMap
        result.items.add p.value()
      if p.peek() == ',': inc p.i
    inc p.i
  of '-', '0' .. '9':
    result = DValue(kind: dkNumber, name: p.word())
  else:
    let name = p.word()
    if name.len == 0: failRead("unexpected '" & c & "' at byte " & $p.i)
    if name in ["inf", "NaN"]: return DValue(kind: dkNumber, name: name)
    case p.peek()
    of '{':
      inc p.i
      result = DValue(kind: dkStruct, name: name)
      while p.peek() != '}':
        let field = p.word()
        p.expect(':')
        result.fields.add (field, p.value())
        if p.peek() == ',': inc p.i
      inc p.i
    of '(':
      inc p.i
      result = DValue(kind: dkTuple, name: name)
      p.commaList(')', result.items)
    of '[':
      # `BitVec [..]`, as the normalised oracle prints a bit vector
      inc p.i
      result = DValue(kind: dkList, name: name)
      p.commaList(']', result.items)
    else:
      result = DValue(kind: dkIdent, name: name)

proc parseDebug*(text: string): DValue =
  var p = Parser(s: text)
  result = p.value()
  p.skipSpace()
  if p.i != text.len: failRead("text left after the value at byte " & $p.i)

# -- Filling Nim values ------------------------------------------------------

proc describe(d: DValue): string =
  case d.kind
  of dkStruct: d.name & " { .. }"
  of dkTuple: d.name & "(..)"
  of dkList: "[..]"
  of dkMap, dkSet: "{..}"
  of dkString: "\"" & d.name & "\""
  of dkChar: "'" & d.name & "'"
  of dkNumber, dkIdent: d.name

proc mismatch(d: DValue, wanted: string) {.noreturn.} =
  failRead("expected " & wanted & ", found " & describe(d))

func baseName(name: string): string =
  result = name
  let bracket = result.find('[')
  if bracket >= 0: result = result[0 ..< bracket]
  if result.startsWith("ref "): result = result[4 .. ^1]
  let dot = result.rfind('.')
  if dot >= 0: result = result[dot + 1 .. ^1]

proc unwrapped(d: DValue): DValue =
  ## `RefCell { value: x }` reads as `x`: a shared cell is a `ref` here.
  if d.kind == dkStruct and d.name == "RefCell" and d.fields.len == 1 and
      d.fields[0][0] == "value":
    d.fields[0][1]
  else:
    d

macro isVariantObject(T: typedesc): bool =
  ## Whether an object type has a `case` part (as in rust_debug.nim).
  var impl = getTypeImpl(T)
  if impl.kind == nnkBracketExpr and impl.len == 2: # typedesc[T]
    impl = getTypeImpl(impl[1])
  while impl.kind == nnkRefTy:
    impl = getTypeImpl(impl[0])
  if impl.kind != nnkObjectTy:
    return newLit(false)
  for node in impl[2]:
    if node.kind == nnkRecCase:
      return newLit(true)
  newLit(false)

proc fromDebug*[T](d: DValue, x: var T)

proc readStruct[T](d: DValue, x: var T, path: string) =
  ## The fields of `x` from a struct, or from a word when `x` has no fields.
  var count = 0
  for fieldName, value in fieldPairs(x):
    inc count
    if d.kind != dkStruct: mismatch(d, path & " { " & rustFieldName(fieldName) & ": .. }")
    let wanted = rustFieldName(fieldName)
    var found = false
    for (name, item) in d.fields:
      if name == wanted:
        found = true
        try:
          fromDebug(item, value)
        except DebugReadError as e:
          failRead(path & "." & wanted & ": " & e.msg)
        break
    if not found:
      failRead(path & ": no field " & wanted & " in " & describe(d))
  if count == 0:
    if d.kind != dkIdent: mismatch(d, path)
  elif d.fields.len != count:
    failRead(path & ": " & $d.fields.len & " fields in the text, " & $count & " in Nim")

proc readNumber[T](d: DValue, x: var T) =
  if d.kind != dkNumber: mismatch(d, "a number")
  when T is SomeFloat:
    x = case d.name
      of "inf": Inf
      of "-inf": NegInf
      of "NaN": NaN
      else: T(parseFloat(d.name))
  elif T is SomeUnsignedInt:
    x = T(parseBiggestUInt(d.name))
  else:
    x = T(parseBiggestInt(d.name))

proc fromDebug*[T](d: DValue, x: var T) =
  ## Fills `x` from `d`, the way `debugFmt` would have printed `x` as `d`.
  mixin rustReadHook
  let d = unwrapped(d)
  when compiles(rustReadHook(d, x)):
    rustReadHook(d, x)
  elif T is Unit:
    if not (d.kind == dkTuple and d.name == "" and d.items.len == 0): mismatch(d, "()")
  elif T is BiMap:
    fromDebug(d, x.table)
  elif T is Table or T is OrderedTable:
    if d.kind == dkSet and d.items.len == 0: return
    if d.kind != dkMap: mismatch(d, "a map")
    var i = 0
    while i < d.items.len:
      var key: typeof(block: (for k in x.keys: k))
      var item: typeof(block: (for v in x.values: v))
      fromDebug(d.items[i], key)
      fromDebug(d.items[i + 1], item)
      x[key] = item
      i += 2
  elif T is HashSet:
    if d.kind notin {dkSet} : mismatch(d, "a set")
    for item in d.items:
      var element: typeof(block: (for e in sets.items(x): e))
      fromDebug(item, element)
      x.incl element
  elif T is string:
    if d.kind != dkString: mismatch(d, "a string")
    x = d.name
  elif T is bool:
    if d.kind != dkIdent or d.name notin ["true", "false"]: mismatch(d, "a bool")
    x = d.name == "true"
  elif T is BigInt:
    if d.kind != dkNumber: mismatch(d, "an integer")
    x = initBigInt(d.name)
  elif T is SomeNumber:
    readNumber(d, x)
  elif T is distinct:
    if d.kind != dkTuple or d.items.len != 1: mismatch(d, baseName($T) & "(..)")
    fromDebug(d.items[0], distinctBase(x))
  elif T is enum:
    if d.kind != dkIdent: mismatch(d, "a variant of " & $T)
    for value in T:
      if withoutPrefix($value) == d.name:
        x = value
        return
    mismatch(d, "a variant of " & $T)
  elif T is Option:
    if d.kind == dkIdent and d.name == "None":
      x = none(typeof(x.get))
    elif d.kind == dkTuple and d.name == "Some" and d.items.len == 1:
      var inner: typeof(x.get)
      fromDebug(d.items[0], inner)
      x = some(inner)
    else:
      mismatch(d, "Some(..) or None")
  elif T is seq:
    if d.kind != dkList: mismatch(d, "a list")
    x.setLen(d.items.len)
    for i, item in d.items:
      fromDebug(item, x[i])
  elif T is array:
    if d.kind != dkList or d.items.len != x.len: mismatch(d, "a list of " & $x.len)
    for i, item in d.items:
      fromDebug(item, x[i])
  elif T is ref:
    new x
    fromDebug(d, x[])
  elif T is tuple:
    var count = 0
    for _ in fields(x): inc count
    if d.kind != dkTuple or d.name != "" or d.items.len != count: mismatch(d, "a tuple")
    var i = 0
    for value in fields(x):
      fromDebug(d.items[i], value)
      inc i
  elif T is object:
    when isVariantObject(T):
      # A Rust enum: find the variant by name, then read its payload.
      let variant =
        case d.kind
        of dkStruct, dkTuple, dkIdent: d.name
        else: mismatch(d, "a variant of " & baseName($T))
      var found = false
      for kind in typeof(x.kind):
        if withoutPrefix($kind) == variant:
          {.cast(uncheckedAssign).}:
            x = T(kind: kind)
          found = true
          break
      if not found: mismatch(d, "a variant of " & baseName($T))
      for fieldName, value in fieldPairs(x):
        when fieldName != "kind":
          when value is StructVariant:
            readStruct(d, value, variant)
          elif value is ref StructVariant:
            new value
            readStruct(d, value[], variant)
          elif value is tuple:
            var count = 0
            for _ in fields(value): inc count
            if d.kind != dkTuple or d.items.len != count:
              mismatch(d, variant & "(" & $count & " items)")
            var i = 0
            for item in fields(value):
              fromDebug(d.items[i], item)
              inc i
          else:
            if d.kind != dkTuple or d.items.len != 1: mismatch(d, variant & "(..)")
            try:
              fromDebug(d.items[0], value)
            except DebugReadError as e:
              failRead(variant & ": " & e.msg)
    else:
      readStruct(d, x, baseName($T))
  else:
    {.error: "fromDebug: unsupported type " & $T.}

proc readDebug*[T](text: string): T =
  ## The value of type `T` that Rust printed as `text` with `{:#?}`.
  fromDebug(parseDebug(text), result)
