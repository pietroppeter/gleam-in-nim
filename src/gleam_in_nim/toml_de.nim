# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: Individual contributors of toml-rs
# SPDX-FileCopyrightText: Erick Tryzelaar and David Tolnay (serde)
#
# Not a port of a Gleam file. What a `toml::from_str::<T>` call does once the
# document is a table, for the types Gleam reads (decision 0015, and 0016 for
# this file). From the Rust crate toml 1.1.4+spec-1.1.0 (toml-rs
# contributors, MIT OR Apache-2.0, used here under Apache-2.0):
#   src/de/deserializer/{mod,value,table,array,key,table_enum}.rs
# and from the crates serde 1.0.229 and serde_core 1.0.229 (MIT OR
# Apache-2.0, used here under Apache-2.0), the words of their errors and the
# shapes of the code `#[derive(Deserialize)]` writes:
#   serde_core/src/de/mod.rs (`Unexpected`, `Error`'s messages, `OneOf`)
#   serde/src/private/de.rs (`Content`, `TaggedContentVisitor`,
#   `ContentDeserializer`, `FlatMapDeserializer`)
# https://github.com/toml-rs/toml, https://github.com/serde-rs/serde
#
# serde itself is not ported: a Rust `Deserialize` impl is a proc here that
# reads a `Value` and returns the Nim value, and the generic machinery of
# visitors and deserializers becomes the few procs below that every such proc
# shares. They raise `DeFailure` where Rust returns `Err`; `fromStr` catches
# it once and returns the error as a value.
#
# A `Value` is read in one of two ways, as in Rust:
# - directly, as toml's `ValueDeserializer` does: an error without a span
#   takes the span of the value it came from, and the key of every table it
#   passes through on the way out;
# - from serde's buffer (`Content`), for internally tagged and untagged enums
#   and flattened fields: the error has no span and no keys, so it takes the
#   span of the outer value that was read directly.

## The shared part of reading Gleam's config types from a TOML table, with
## serde's error messages and toml's spans.
import std/[options, strutils, algorithm]
import pkg/bigints
import toml, toml_parser, rust_debug
import parse/literals

type
  DeFailure* = object of CatchableError
    ## The `Err` of a Rust `Deserialize` impl, raised.
    error*: Error

  Value* = object
    ## A value being read, and how.
    value*: DeValue
    span*: Span
    content*: bool ## read from serde's buffer: no spans, no keys

  FieldKind* = enum
    ## What a struct does when the field is missing.
    fkRequired  ## `missing field`
    fkDefault   ## `#[serde(default)]`: the caller keeps its default
    fkOption    ## an `Option` without `default`: `None`

  Field* = object
    names*: seq[string] ## the name, then the aliases
    kind*: FieldKind

  StructSpec* = object
    ## What `#[derive(Deserialize)]` knows about a struct.
    expecting*: string  ## `struct Name`, `struct variant Enum::Variant`
    fields*: seq[Field]
    denyUnknownFields*: bool
    allNames*: seq[string] ## `FIELDS`, for `unknown field`

func field*(name: string, kind = fkRequired, aliases: openArray[string] = []): Field =
  Field(names: @[name] & @aliases, kind: kind)

func directValue*(v: Spanned[DeValue]): Value = Value(value: v.value, span: v.span)

# --- errors -------------------------------------------------------------------

proc fail*(message: string) {.noreturn.} =
  ## `de::Error::custom(message)`: an error without a span.
  raise (ref DeFailure)(msg: message, error: customError(message, none(Span)))

proc failAt*(message: string, span: Span) {.noreturn.} =
  ## `Error::custom(message, Some(span))`
  raise (ref DeFailure)(msg: message, error: customError(message, some(span)))

template spanning*(v: Value, body: untyped): untyped =
  ## `.map_err(|e| if e.span().is_none() { e.set_span(Some(span)) })` of
  ## `ValueDeserializer`. A value read from the buffer has no span to give.
  try:
    body
  except DeFailure as e:
    if not v.content and e.error.span.isNone:
      e.error.span = some(v.span)
    raise

template entry*(key: Spanned[string], v: Value, body: untyped): untyped =
  ## `TableMapAccess::next_value_seed`: the value's span, then its key.
  try:
    body
  except DeFailure as e:
    if not v.content:
      if e.error.span.isNone:
        e.error.span = some(v.span)
      e.error.addKey(key.value)
    raise

func oneOf(names: openArray[string]): string =
  ## serde's `OneOf`
  case names.len
  of 0: raiseAssert "explicit OneOf with no names"
  of 1: "`" & names[0] & "`"
  of 2: "`" & names[0] & "` or `" & names[1] & "`"
  else:
    var parts: seq[string]
    for name in names: parts.add "`" & name & "`"
    "one of " & parts.join(", ")

proc invalidType*(unexpected, expected: string) {.noreturn.} =
  fail "invalid type: " & unexpected & ", expected " & expected

proc invalidValue*(unexpected, expected: string) {.noreturn.} =
  fail "invalid value: " & unexpected & ", expected " & expected

proc invalidLength*(length: int, expected: string) {.noreturn.} =
  fail "invalid length " & $length & ", expected " & expected

proc missingField*(name: string) {.noreturn.} =
  fail "missing field `" & name & "`"

proc duplicateField*(name: string) {.noreturn.} =
  fail "duplicate field `" & name & "`"

proc unknownField*(name: string, expected: openArray[string]) {.noreturn.} =
  if expected.len == 0: fail "unknown field `" & name & "`, there are no fields"
  else: fail "unknown field `" & name & "`, expected " & oneOf(expected)

proc unknownVariant*(name: string, expected: openArray[string]) {.noreturn.} =
  if expected.len == 0: fail "unknown variant `" & name & "`, there are no variants"
  else: fail "unknown variant `" & name & "`, expected " & oneOf(expected)

# --- numbers ------------------------------------------------------------------

type
  IntegerFit* = enum
    ## Which visit a TOML integer becomes: `visit_i64`, `visit_u64`,
    ## `visit_i128`, `visit_u128`, or `integer number overflowed`.
    ifI64, ifU64, ifI128, ifU128, ifOverflow

proc fit*(i: DeInteger): (IntegerFit, string) =
  ## `DeInteger::to_i64` and its siblings, tried in the order of
  ## `ValueDeserializer::deserialize_any`, and the number in decimal.
  var text = i.inner
  var negative = false
  if text.len > 0 and text[0] in {'+', '-'}:
    negative = text[0] == '-'
    text = text[1 .. ^1]
  if text.len == 0: return (ifOverflow, "")
  var n = initBigInt(text, i.radix)
  if negative: n = -n
  let decimal = $n
  let zero = initBigInt(0)
  let one = initBigInt(1)
  if n >= -(one shl 63) and n < (one shl 63): (ifI64, decimal)
  elif not negative and n < (one shl 64): (ifU64, decimal)
  elif n >= -(one shl 127) and n < (one shl 127): (ifI128, decimal)
  elif not negative and n >= zero and n < (one shl 128): (ifU128, decimal)
  else: (ifOverflow, decimal)

proc toF64*(f: DeFloat): Option[float] =
  ## `DeFloat::to_f64`: none when a finite number rounds to infinity.
  let text = f.inner
  let word = text.strip(trailing = false, chars = {'+', '-'})
  if word == "nan":
    return some(if text.startsWith('-'): -NaN else: NaN)
  let parsed = parseLiteralFloat(text)
  if parsed.isNone: return none(float) # not reached: the decoder checked it
  let x = parsed.get
  if (x == Inf or x == -Inf) and "inf" notin text: none(float) else: some(x)

func withDecimalPoint(x: float): string =
  ## serde's `WithDecimalPoint`
  result = rustFloatDisplay(x)
  if x == x and x != Inf and x != -Inf and '.' notin result:
    result.add ".0"

# --- what a value looks like to a visitor -------------------------------------

proc unexpected*(v: Value): string =
  ## The `Unexpected` a visitor without a method for this kind of value
  ## reports, after `deserialize_any` picked the visit. A 128-bit integer is
  ## `Unexpected::Other` (the default `visit_i128`).
  case v.value.kind
  of dvString: "string " & rustString(v.value.vString)
  of dvInteger:
    let (fit, decimal) = v.value.vInteger.fit
    case fit
    of ifI64, ifU64: "integer `" & decimal & "`"
    of ifI128: "integer `" & decimal & "` as i128"
    of ifU128: "integer `" & decimal & "` as u128"
    of ifOverflow: fail "integer number overflowed"
  of dvFloat:
    let f = v.value.vFloat.toF64
    if f.isNone: fail "floating-point number overflowed"
    "floating point `" & withDecimalPoint(f.get) & "`"
  of dvBoolean: "boolean `" & $v.value.vBoolean & "`"
  of dvDatetime, dvTable: "map"
  of dvArray: "sequence"

proc wrongType*(v: Value, expected: string) {.noreturn.} =
  ## A visitor that has no method for this value: `invalid type`.
  spanning(v):
    invalidType(v.unexpected, expected)

# --- serde's buffer -----------------------------------------------------------

proc buffer*(v: Value): Value =
  ## `Content::deserialize` (serde's `ContentVisitor`) on a value read
  ## directly: what can fail is a number too large for `Content`. The result
  ## is the same value, read from the buffer from now on.
  if v.content: return v
  spanning(v):
    case v.value.kind
    of dvInteger:
      let (fit, decimal) = v.value.vInteger.fit
      case fit
      of ifI64, ifU64: discard
      of ifI128: invalidType("integer `" & decimal & "` as i128", "any value")
      of ifU128: invalidType("integer `" & decimal & "` as u128", "any value")
      of ifOverflow: fail "integer number overflowed"
    of dvFloat:
      if v.value.vFloat.toF64.isNone: fail "floating-point number overflowed"
    of dvArray:
      for item in v.value.vArray.items:
        discard buffer(directValue(item))
    of dvTable:
      for key, value in v.value.vTable:
        let item = directValue(value)
        entry(key, item):
          discard buffer(item)
    of dvString, dvBoolean, dvDatetime: discard
  Value(value: v.value, span: v.span, content: true)

proc ignore*(v: Value) =
  ## `IgnoredAny`: it takes anything, but toml still has to make a number of
  ## it first.
  if v.content: return
  spanning(v):
    case v.value.kind
    of dvInteger:
      if v.value.vInteger.fit[0] == ifOverflow: fail "integer number overflowed"
    of dvFloat:
      if v.value.vFloat.toF64.isNone: fail "floating-point number overflowed"
    of dvArray:
      for item in v.value.vArray.items:
        ignore(directValue(item))
    of dvTable:
      for key, value in v.value.vTable:
        let item = directValue(value)
        entry(key, item):
          ignore(item)
    of dvString, dvBoolean, dvDatetime: discard

# --- simple types -------------------------------------------------------------

proc readStr*(v: Value, expecting = "a string"): string =
  ## A visitor with only `visit_str` (`String`, `EcoString`, and the
  ## `deserialize_str` visitors of Gleam's types with their own `expecting`).
  if v.value.kind == dvString: v.value.vString
  else: wrongType(v, expecting)

proc readBool*(v: Value): bool =
  if v.value.kind == dvBoolean: v.value.vBoolean
  else: wrongType(v, "a boolean")

template readSeq*(v: Value, item, body: untyped): untyped =
  ## `Vec<T>`: `body` reads each element, as `item`.
  if v.value.kind != dvArray: wrongType(v, "a sequence")
  for element in v.value.vArray.items:
    let item = Value(value: element.value, span: element.span, content: v.content)
    spanning(item):
      body

template readMap*(v: Value, expecting: string, key, item, body: untyped): untyped =
  ## A visitor with only `visit_map`: `body` reads each entry.
  if v.value.kind notin {dvTable, dvDatetime}: wrongType(v, expecting)
  if v.value.kind == dvDatetime:
    # `DatetimeDeserializer`: one entry, its key the private datetime field
    let key {.inject.} = Spanned[string](span: v.span, value: "$__toml_private_datetime")
    let item {.inject.} = Value(value: DeValue(kind: dvString, vString: $v.value.vDatetime),
                               span: v.span, content: true)
    spanning(v):
      body
  else:
    spanning(v):
      for k, element in v.value.vTable:
        let key {.inject.} = k
        let item {.inject.} = Value(value: element.value, span: element.span, content: v.content)
        entry(key, item):
          body

# --- structs ------------------------------------------------------------------

type FieldReader* = proc (index: int, value: Value)

proc fieldIndex(spec: StructSpec, name: string): int =
  for i, f in spec.fields:
    if name in f.names: return i
  -1

proc readStructMap(v: Value, spec: StructSpec, read: FieldReader,
                   rest: var seq[(Spanned[string], Value)], flatten: bool): seq[bool] =
  ## The `visit_map` that `#[derive(Deserialize)]` writes: fields in the
  ## order of the document, unknown ones ignored (or kept, for a flattened
  ## field), then the missing ones in the order of the struct.
  result = newSeq[bool](spec.fields.len)
  if v.value.kind == dvDatetime:
    # a datetime is a map of one private key: no field has that name
    if flatten:
      rest.add (Spanned[string](span: v.span, value: "$__toml_private_datetime"),
                Value(value: DeValue(kind: dvString, vString: $v.value.vDatetime),
                      span: v.span, content: true))
  else:
    for key, element in v.value.vTable:
      let item = Value(value: element.value, span: element.span, content: v.content)
      let i = spec.fieldIndex(key.value)
      if i < 0:
        if spec.denyUnknownFields:
          # the key's own error, from `next_key_seed`
          if v.content: unknownField(key.value, spec.allNames)
          try: unknownField(key.value, spec.allNames)
          except DeFailure as e:
            e.error.span = some(key.span)
            raise
        if flatten:
          var kept: Value
          entry(key, item):
            kept = buffer(item)
          rest.add (key, kept)
        else:
          entry(key, item):
            ignore(item)
        continue
      if result[i]:
        duplicateField(spec.fields[i].names[0])
      entry(key, item):
        read(i, item)
      result[i] = true
  for i, f in spec.fields:
    if not result[i] and f.kind == fkRequired:
      missingField(f.names[0])

proc readStructSeq(v: Value, spec: StructSpec, read: FieldReader): seq[bool] =
  ## The `visit_seq` that `#[derive(Deserialize)]` writes: the fields in
  ## order; a missing one is an error unless it has a default.
  result = newSeq[bool](spec.fields.len)
  let items = v.value.vArray.items
  let expecting = spec.expecting & " with " & $spec.fields.len &
    (if spec.fields.len == 1: " element" else: " elements")
  for i, f in spec.fields:
    if i < items.len:
      let item = Value(value: items[i].value, span: items[i].span, content: v.content)
      spanning(item):
        read(i, item)
      result[i] = true
    elif f.kind != fkDefault:
      invalidLength(i, expecting)
  if v.content and items.len > spec.fields.len:
    # `SeqDeserializer::end`
    let n = spec.fields.len
    invalidLength(items.len, $n & (if n == 1: " element in sequence" else: " elements in sequence"))

proc readStruct*(v: Value, spec: StructSpec, read: FieldReader): seq[bool] =
  ## A struct, from a table or an array. Which fields were present.
  var rest: seq[(Spanned[string], Value)]
  spanning(v):
    case v.value.kind
    of dvTable, dvDatetime: result = readStructMap(v, spec, read, rest, false)
    of dvArray: result = readStructSeq(v, spec, read)
    of dvString, dvInteger, dvFloat, dvBoolean: invalidType(v.unexpected, spec.expecting)

proc readFlattenedStruct*(v: Value, spec: StructSpec, read: FieldReader,
                          rest: var seq[(Spanned[string], Value)]): seq[bool] =
  ## A struct with a `#[serde(flatten)]` field: only from a table; the
  ## entries that are not fields go in `rest`, buffered, for the flattened
  ## field (`FlatMapDeserializer`).
  spanning(v):
    case v.value.kind
    of dvTable, dvDatetime: result = readStructMap(v, spec, read, rest, true)
    of dvString, dvInteger, dvFloat, dvBoolean, dvArray: invalidType(v.unexpected, spec.expecting)

# --- enums --------------------------------------------------------------------

proc variantIdentifier*(v: Value, variants: openArray[seq[string]],
                        allNames: openArray[string]): int =
  ## The `__Field` of an enum, from a value (`deserialize_identifier`): a name,
  ## or an index given as a non-negative integer that does not fit in `i64`.
  spanning(v):
    case v.value.kind
    of dvString:
      for i, names in variants:
        if v.value.vString in names: return i
      unknownVariant(v.value.vString, allNames)
    of dvInteger:
      let (fit, decimal) = v.value.vInteger.fit
      if fit == ifU64:
        # `visit_u64`: a variant index; this one is past `i64::MAX`
        invalidValue("integer `" & decimal & "`",
                     "variant index 0 <= i < " & $variants.len)
      invalidType(v.unexpected, "variant identifier")
    of dvFloat, dvBoolean, dvDatetime, dvArray, dvTable:
      invalidType(v.unexpected, "variant identifier")

proc unitEnum*(v: Value, variants: openArray[seq[string]], allNames: openArray[string]): int =
  ## An enum of unit variants (`deserialize_enum`), read directly: a string,
  ## or a table of one entry whose key is the variant and whose value is
  ## empty (`TableEnumDeserializer::unit_variant`).
  doAssert not v.content, "an enum of unit variants is not read from serde's buffer here"
  spanning(v):
    case v.value.kind
    of dvString:
      result = variantIdentifier(v, variants, allNames)
    of dvTable:
      let table = v.value.vTable
      if table.len == 0:
        failAt "wanted exactly 1 element, found 0 elements", v.span
      if table.len != 1:
        failAt "wanted exactly 1 element, more than 1 element", v.span
      for key, value in table:
        let keyValue = Value(value: DeValue(kind: dvString, vString: key.value), span: key.span)
        result = variantIdentifier(keyValue, variants, allNames)
        case value.value.kind
        of dvArray:
          if value.value.vArray.items.len != 0: failAt "expected empty array", value.span
        of dvTable:
          if value.value.vTable.len != 0: failAt "expected empty table", value.span
        of dvString, dvInteger, dvFloat, dvBoolean, dvDatetime:
          failAt "expected table, found " & value.value.typeStr, value.span
    of dvInteger, dvFloat, dvBoolean, dvDatetime, dvArray:
      failAt "wanted string or table", v.span

proc contentTable(entries: seq[(Spanned[string], Value)]): DeValue =
  result = newTable()
  for (key, value) in entries:
    discard result.vTable.insert(key, Spanned[DeValue](span: value.span, value: value.value))

proc taggedContent*(v: Value, tag, expecting: string, variants: openArray[seq[string]],
                    allNames: openArray[string]): (int, Value) =
  ## `TaggedContentVisitor` of an internally tagged enum: the variant named
  ## by the field `tag`, and the rest of the value, buffered.
  var variant = -1
  spanning(v):
    case v.value.kind
    of dvTable, dvDatetime:
      var rest: seq[(Spanned[string], Value)]
      if v.value.kind == dvDatetime:
        rest.add (Spanned[string](span: v.span, value: "$__toml_private_datetime"),
                  Value(value: DeValue(kind: dvString, vString: $v.value.vDatetime),
                        span: v.span, content: true))
      else:
        for key, element in v.value.vTable:
          let item = Value(value: element.value, span: element.span, content: v.content)
          if key.value == tag:
            if variant >= 0: duplicateField(tag)
            entry(key, item):
              variant = variantIdentifier(item, variants, allNames)
          else:
            var kept: Value
            entry(key, item):
              kept = buffer(item)
            rest.add (key, kept)
      if variant < 0: missingField(tag)
      return (variant, Value(value: contentTable(rest), span: v.span, content: true))
    of dvArray:
      let items = v.value.vArray.items
      if items.len == 0: missingField(tag)
      let first = Value(value: items[0].value, span: items[0].span, content: v.content)
      spanning(first):
        variant = variantIdentifier(first, variants, allNames)
      var rest = DeValue(kind: dvArray)
      for item in items[1 .. ^1]:
        let kept = buffer(Value(value: item.value, span: item.span, content: v.content))
        rest.vArray.items.add Spanned[DeValue](span: item.span, value: kept.value)
      return (variant, Value(value: rest, span: v.span, content: true))
    of dvString, dvInteger, dvFloat, dvBoolean:
      invalidType(v.unexpected, expecting)

proc flatTaggedContent*(rest: seq[(Spanned[string], Value)], tag: string,
                        variants: openArray[seq[string]], allNames: openArray[string]): (int, Value) =
  ## `TaggedContentVisitor` over `FlatMapDeserializer`: the entries a struct
  ## did not take, all buffered already.
  var variant = -1
  var others: seq[(Spanned[string], Value)]
  for (key, item) in rest:
    if key.value == tag:
      if variant >= 0: duplicateField(tag)
      variant = variantIdentifier(item, variants, allNames)
    else:
      others.add (key, item)
  if variant < 0: missingField(tag)
  (variant, Value(value: contentTable(others), span: Span(), content: true))

template untagged*(v: Value, name: string, body: untyped): untyped =
  ## `#[serde(untagged)]`: `body` tries the variants in order on the buffered
  ## value `it`, returning the first that reads; when none does, serde says
  ## so and nothing else.
  block:
    let it {.inject.} = buffer(v)
    body
    spanning(v):
      fail "data did not match any variant of untagged enum " & name

template attempt*(body: untyped): untyped =
  ## One variant of `untagged`: its error is dropped.
  try:
    body
  except DeFailure:
    discard

# --- the entry point ----------------------------------------------------------

type
  FromStrResult*[T] = object
    ## `Result<T, toml::de::Error>`
    case isOk*: bool
    of true: value*: T
    of false: error*: Error

proc fromStr*[T](input: string, read: proc (v: Value): T): FromStrResult[T] =
  ## `toml::from_str::<T>`: parse, then read the root table with `read`.
  var parseError = none(Error)
  let root = parse(input, parseError)
  if parseError.isSome:
    return FromStrResult[T](isOk: false, error: parseError.get)
  try:
    FromStrResult[T](isOk: true, value: read(directValue(root)))
  except DeFailure as e:
    var error = e.error
    error.setInput(some(input))
    FromStrResult[T](isOk: false, error: error)

func variantNames*(variants: openArray[seq[string]]): seq[string] =
  ## serde_derive's `VARIANTS`: the variants in order, and the names of each
  ## (its name and its aliases) sorted, as a `BTreeSet` keeps them.
  for names in variants: result.add names.sorted()
