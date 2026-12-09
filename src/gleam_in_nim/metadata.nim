## port-of: compiler-core/src/metadata.rs
## port-status: verified
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/metadata.rs.

## Serialisation and deserialisation of Gleam compiler metadata into binary
## files: the `.cache` file of a module holds its `ModuleInterface`, written by
## bitcode's serde serializer.
##
## Upstream, `#[derive(Serialize, Deserialize)]` writes the walk of every type
## and `bitcode::serialize` does the rest. Here one generic walker
## (`serValue`, `deValue`) goes over the Nim value next to the serde shape of
## its Rust type: `metadata/serde_shapes.json`, traced from gleam-core by
## `tests/differential/metadata` (`schema`). The shape gives what the Nim type
## does not say (the width of an integer, that a `Version` is a string) and
## names every field and variant, so the walker checks the Nim type against
## it: a field missing, added, renamed or moved is an error, not a file that
## the reference cannot read. `checkShapes` checks every type at once.

import std/[algorithm, macros, enumutils, json, options, sequtils, sets, strutils, tables]
import pkg/bigints
import ./[bimap, bitcode, reinterpret, typ, uid]
import ./hexpm/version
import ./typ/module_interface

export bitcode.BitcodeError

# ---------------------------------------------------------------------------
# The serde shapes (serde-reflection's `Format` and `ContainerFormat`).

type
  FormatKind = enum
    fkUnit, fkBool, fkInt, fkF64, fkStr, fkOption, fkSeq, fkMap, fkTuple, fkName

  Format = ref object
    case kind: FormatKind
    of fkInt: intKind: IntKind
    of fkName:
      name: string
      resolved: Container ## The container of `name`, linked once the shapes are read.
    of fkTuple:
      tupleShape: Shape ## The tuple as a shape of fields without names, for `serShape`.
    else: discard
    inner: seq[Format] ## option, seq: the element; map: key, value; tuple: all.

  Field = tuple[name: string, format: Format]

  ShapeKind = enum
    skUnit ## A unit variant or struct.
    skNewType ## A newtype variant or struct: one value, no tuple around it.
    skFields ## A struct or tuple, or such a variant: a tuple of its fields.

  Shape = object
    name: string ## The variant's name, or the container's.
    kind: ShapeKind
    fields: seq[Field] ## A tuple's fields have no names.

  Container = ref object
    isEnum: bool
    shape: Shape ## Of a struct.
    variants: seq[Shape] ## Of an enum, by variant index.

const shapesJson = staticRead("metadata/serde_shapes.json")

proc parseFormat(j: JsonNode): Format =
  if j.kind == JString:
    case j.getStr
    of "UNIT": Format(kind: fkUnit)
    of "BOOL": Format(kind: fkBool)
    of "STR": Format(kind: fkStr)
    of "F64": Format(kind: fkF64)
    of "U8": Format(kind: fkInt, intKind: ikU8)
    of "U16": Format(kind: fkInt, intKind: ikU16)
    of "U32", "CHAR": Format(kind: fkInt, intKind: ikU32)
    of "U64": Format(kind: fkInt, intKind: ikU64)
    of "I8": Format(kind: fkInt, intKind: ikI8)
    of "I16": Format(kind: fkInt, intKind: ikI16)
    of "I32": Format(kind: fkInt, intKind: ikI32)
    of "I64": Format(kind: fkInt, intKind: ikI64)
    else: raise newException(ValueError, "unknown format " & j.getStr)
  else:
    let (key, value) = block:
      var r: (string, JsonNode)
      for k, v in j: r = (k, v)
      r
    case key
    of "TYPENAME": Format(kind: fkName, name: value.getStr)
    of "OPTION": Format(kind: fkOption, inner: @[parseFormat(value)])
    of "SEQ": Format(kind: fkSeq, inner: @[parseFormat(value)])
    of "MAP": Format(kind: fkMap, inner: @[parseFormat(value["KEY"]), parseFormat(value["VALUE"])])
    of "TUPLE":
      var f = Format(kind: fkTuple)
      for e in value: f.inner.add parseFormat(e)
      f
    of "TUPLEARRAY":
      var f = Format(kind: fkTuple)
      for _ in 1 .. value["SIZE"].getInt: f.inner.add parseFormat(value["CONTENT"])
      f
    else: raise newException(ValueError, "unknown format " & key)

proc parseShape(name: string, j: JsonNode, struct: bool): Shape =
  ## A variant (`UNIT`, `NEWTYPE`, `TUPLE`, `STRUCT`) or a struct
  ## (`UNITSTRUCT`, `NEWTYPESTRUCT`, `TUPLESTRUCT`, `STRUCT`).
  result.name = name
  if j.kind == JString or j.kind == JNull:
    result.kind = skUnit
    return
  for key, value in j:
    case key
    of "UNIT", "UNITSTRUCT": result.kind = skUnit
    of "NEWTYPE", "NEWTYPESTRUCT":
      result.kind = skNewType
      result.fields = @[("", parseFormat(value))]
    of "TUPLE", "TUPLESTRUCT":
      result.kind = skFields
      for e in value: result.fields.add ("", parseFormat(e))
    of "STRUCT":
      result.kind = skFields
      for e in value:
        for n, f in e: result.fields.add (n, parseFormat(f))
    else: raise newException(ValueError, "unknown container " & key)

proc parseShapes(): Table[string, Container] =
  for name, j in parseJson(shapesJson):
    if j.hasKey("ENUM"):
      var c = Container(isEnum: true)
      for i in 0 ..< j["ENUM"].len:
        for vname, v in j["ENUM"][$i]: c.variants.add parseShape(vname, v, false)
      result[name] = c
    else:
      result[name] = Container(shape: parseShape(name, j, true))

proc link(f: Format, shapes: Table[string, Container]) =
  ## Does once, for every format, what the walk would otherwise do for every
  ## value: find the container of a name, and see a tuple as a shape.
  case f.kind
  of fkName:
    if f.name in shapes: f.resolved = shapes[f.name]
  of fkTuple:
    f.tupleShape = Shape(kind: skFields, fields: f.inner.mapIt(("", it)))
  else: discard
  for g in f.inner: link(g, shapes)

proc linked(shapes: Table[string, Container]): Table[string, Container] =
  for c in shapes.values:
    for field in c.shape.fields: link(field.format, shapes)
    for v in c.variants:
      for field in v.fields: link(field.format, shapes)
  shapes

let shapes = linked(parseShapes())

proc container(f: Format): Container {.inline.} =
  if f.kind != fkName or f.resolved.isNil:
    raise newException(BitcodeError, "shape: no container for " & $f.kind)
  f.resolved

# ---------------------------------------------------------------------------
# Names: a Rust field is `snake_case`, a Nim one `camelCase`; some are
# renamed because the Rust name is a Nim keyword or reads badly.

const renamed = {"type": "typ", "end": "stop", "return": "returns"}.toTable

func normal(name: string): string =
  var n = name.strip(leading = false, chars = {'_'})
  if n in renamed: n = renamed[n]
  n.replace("_", "").toLowerAscii

proc shapeError(what: string) {.noreturn.} =
  raise newException(BitcodeError, "shape: " & what)

func sameName(nim, rust: string): bool =
  ## `normal(nim) == normal(rust)` without building two strings: this check
  ## runs for every field of every value of a cache (side quest *Where the time
  ## goes*), and nearly always passes.
  var i, j = 0
  while true:
    while i < nim.len and nim[i] == '_': inc i
    while j < rust.len and rust[j] == '_': inc j
    if i >= nim.len or j >= rust.len: break
    if toLowerAscii(nim[i]) != toLowerAscii(rust[j]): return normal(nim) == normal(rust)
    inc i
    inc j
  if i >= nim.len and j >= rust.len: true
  else: normal(nim) == normal(rust)

proc checkName(nim, rust, where: string) {.inline.} =
  if rust != "" and not sameName(nim, rust):
    shapeError(where & ": the Nim field " & nim & " is the Rust field " & rust)

func variantName[E: enum](k: E): string =
  ## `tpNamed` is the variant `Named`: the name without its lowercase prefix.
  let s = symbolName(k)
  var i = 0
  while i < s.len and s[i] in {'a' .. 'z'}: inc i
  s[i .. ^1]

proc checkVariant[E: enum](k: E, shape: Shape) =
  if variantName(k).toLowerAscii != shape.name.toLowerAscii:
    shapeError($E & ": the Nim variant " & symbolName(k) & " is the Rust variant " & shape.name)

macro hasCase(T: typedesc): bool =
  ## Whether an object type has a `case` part: then it is an enum of
  ## decision 0010's shape, a `kind` and one field per variant.
  var t = getTypeImpl(T)
  if t.kind == nnkBracketExpr: t = getTypeImpl(t[1])
  while t.kind == nnkBracketExpr: t = getTypeImpl(t[0])
  var found = false
  if t.kind == nnkObjectTy:
    for part in t[2]:
      if part.kind == nnkRecCase: found = true
  newLit(found)

template isCaseObject(T: typedesc): bool =
  when T is object: hasCase(T) else: false

func keyType[K, V](t: Table[K, V]): K = discard
func valueType[K, V](t: Table[K, V]): V = discard
func keyType[K, V](t: BiMap[K, V]): K = discard
func valueType[K, V](t: BiMap[K, V]): V = discard
func elementType[T](t: HashSet[T]): T = discard

# BigInt (num-bigint's serde): the sign (-1, 0 or 1, an `i8`), then the
# magnitude in base 2^32, least significant first.

const base32 = 4294967296'u64

proc bigIntParts(x: BigInt): (int8, seq[uint64]) =
  let zero = initBigInt(0)
  if x == zero: return (0'i8, @[])
  var m = if x < zero: -x else: x
  let b = initBigInt(base32)
  var digits: seq[uint64]
  while m > zero:
    let (q, r) = divmod(m, b)
    digits.add uint64(toInt[int64](r).get)
    m = q
  let sign = if x < zero: -1'i8 else: 1'i8
  (sign, digits)

proc bigIntFromParts(sign: int64, digits: seq[uint64]): BigInt =
  result = initBigInt(0)
  let b = initBigInt(base32)
  for i in countdown(digits.high, 0):
    result = result * b + initBigInt(digits[i])
  case sign
  of -1: result = -result
  of 0, 1: discard
  else: raise newException(BitcodeError, "invalid sign")

proc keyCmp[K](a, b: K): int =
  when compiles(cmp(a, b)): cmp(a, b)
  else: cmp($a, $b)

proc sortedKeys[T](x: T): auto =
  ## The keys of a table, or the items of a set, in order. Upstream writes
  ## its `HashMap`s and `HashSet`s in their own order, which is random; the
  ## port writes them sorted (decision 0012), so the same interface always
  ## gives the same bytes.
  when T is HashSet:
    var keys = toSeq(x.items)
  else:
    var keys: seq[typeof(keyType(x))]
    for k, _ in x.pairs: keys.add k
  when compiles(cmp(keys[0], keys[0])):
    keys.sort(keyCmp)
    keys
  else:
    # Ordered by `$`, each key printed once rather than at every comparison.
    var printed = newSeqOfCap[(string, int)](keys.len)
    for i, k in keys: printed.add ($k, i)
    printed.sort(proc (a, b: (string, int)): int = cmp(a[0], b[0]))
    var sorted = newSeqOfCap[typeof(keys[0])](keys.len)
    for (_, i) in printed: sorted.add keys[i]
    sorted

# ---------------------------------------------------------------------------
# Serialize.

proc serValue[T](s: var Serializer, n: EncoderNode, x: T, f: Format)

proc serShape[T](s: var Serializer, n: EncoderNode, x: T, shape: Shape, where: string) =
  ## The content of a struct or variant: `x` holds its fields, or is its one
  ## value.
  case shape.kind
  of skUnit: discard
  of skNewType: serValue(s, n, x, shape.fields[0].format)
  of skFields:
    when T is StructVariant or (T is object and not (T is BigInt or T is Version or
        T is Unit or isCaseObject(T) or T is Table or T is HashSet or T is BiMap)):
      let nodes = s.encTuple(n, shape.fields.len)
      var i = 0
      for fname, fval in fieldPairs(x):
        if i >= shape.fields.len: shapeError(where & ": the Nim field " & fname & " is not in Rust")
        serValue(s, nodes[i], fval, shape.fields[i].format)
        inc i
      if i != shape.fields.len: shapeError(where & ": Rust has more fields than Nim")
    elif T is tuple:
      let nodes = s.encTuple(n, shape.fields.len)
      var i = 0
      for fval in fields(x):
        serValue(s, nodes[i], fval, shape.fields[i].format)
        inc i
    else:
      # A struct variant of one field, written here as that field.
      if shape.fields.len != 1: shapeError(where & ": " & $T & " is not a struct")
      serValue(s, n, x, shape.fields[0].format)

proc serValue[T](s: var Serializer, n: EncoderNode, x: T, f: Format) =
  template expect(k: FormatKind) =
    if f.kind != k: shapeError($T & " is a " & $f.kind & " in Rust, not a " & $k)
  when T is ref:
    if x.isNil: shapeError("nil " & $T)
    serValue(s, n, x[], f)
  elif T is bool:
    expect fkBool
    s.encBool(n, x)
  elif T is SomeInteger:
    expect fkInt
    s.encInt(n, f.intKind, cast[uint64](BiggestInt(x)))
  elif T is SomeFloat or T is LiteralFloatValue:
    expect fkF64
    s.encInt(n, ikU64, toBits(float64(x)))
  elif T is string:
    expect fkStr
    s.encStr(n, x)
  elif T is Version:
    expect fkStr
    s.encStr(n, $x)
  elif T is BigInt:
    expect fkTuple
    let (sign, digits) = bigIntParts(x)
    let nodes = s.encTuple(n, 2)
    s.encInt(nodes[0], ikI8, cast[uint64](BiggestInt(sign)))
    let element = s.encSeq(nodes[1], digits.len)
    for d in digits: s.encInt(element, ikU32, d)
  elif T is Unit:
    expect fkUnit
  elif T is Option:
    expect fkOption
    if x.isSome: serValue(s, s.encSome(n), x.get, f.inner[0])
    else: s.encNone(n)
  elif T is Table or T is BiMap:
    expect fkMap
    let (keys, values) = s.encMap(n, x.len)
    for k in sortedKeys(x):
      serValue(s, keys, k, f.inner[0])
      serValue(s, values, x[k], f.inner[1])
  elif T is HashSet:
    expect fkSeq
    let element = s.encSeq(n, x.len)
    for e in sortedKeys(x): serValue(s, element, e, f.inner[0])
  elif T is seq or T is array:
    if f.kind == fkTuple:
      if x.len != f.inner.len: shapeError($T & " has the wrong length")
      let nodes = s.encTuple(n, x.len)
      for i, e in x: serValue(s, nodes[i], e, f.inner[i])
    else:
      expect fkSeq
      let element = s.encSeq(n, x.len)
      for e in x: serValue(s, element, e, f.inner[0])
  elif T is tuple:
    expect fkTuple
    serShape(s, n, x, f.tupleShape, $T)
  elif T is enum:
    let c = container(f)
    if not c.isEnum: shapeError($T & " is not an enum in Rust")
    if ord(x) >= c.variants.len: shapeError($T & " has more variants than in Rust")
    s.encUnitVariant(n, ord(x))
  elif isCaseObject(T):
    let c = container(f)
    if not c.isEnum: shapeError($T & " is not an enum in Rust")
    let index = ord(x.kind)
    if index >= c.variants.len: shapeError($T & " has more variants than in Rust")
    template shape: Shape = c.variants[index]
    if shape.kind == skUnit:
      s.encUnitVariant(n, index)
    else:
      let content = s.encVariant(n, index)
      var found = false
      for fname, fval in fieldPairs(x):
        when fname != "kind":
          const where = $T & "." & fname
          serShape(s, content, fval, c.variants[index], where)
          found = true
      if not found: shapeError($T & "." & shape.name & " has no content in Nim")
  elif T is object:
    let c = container(f)
    if c.isEnum: shapeError($T & " is an enum in Rust")
    serShape(s, n, x, c.shape, $T)
  else:
    {.error: "no serde shape for " & $T.}

# ---------------------------------------------------------------------------
# Deserialize.

proc deValue[T](d: var Deserializer, n: DecoderNode, x: var T, f: Format)

proc deShape[T](d: var Deserializer, n: DecoderNode, x: var T, shape: Shape, where: string) =
  case shape.kind
  of skUnit: discard
  of skNewType: deValue(d, n, x, shape.fields[0].format)
  of skFields:
    when T is StructVariant or (T is object and not (T is BigInt or T is Version or
        T is Unit or isCaseObject(T) or T is Table or T is HashSet or T is BiMap)):
      let nodes = d.decTuple(n, shape.fields.len)
      var i = 0
      for fname, fval in fieldPairs(x):
        if i >= shape.fields.len: shapeError(where & ": the Nim field " & fname & " is not in Rust")
        deValue(d, nodes[i], fval, shape.fields[i].format)
        inc i
      if i != shape.fields.len: shapeError(where & ": Rust has more fields than Nim")
    elif T is tuple:
      let nodes = d.decTuple(n, shape.fields.len)
      var i = 0
      for fval in fields(x):
        deValue(d, nodes[i], fval, shape.fields[i].format)
        inc i
    else:
      if shape.fields.len != 1: shapeError(where & ": " & $T & " is not a struct")
      deValue(d, n, x, shape.fields[0].format)

proc deValue[T](d: var Deserializer, n: DecoderNode, x: var T, f: Format) =
  template expect(k: FormatKind) =
    if f.kind != k: shapeError($T & " is a " & $f.kind & " in Rust, not a " & $k)
  when T is ref:
    new x
    deValue(d, n, x[], f)
  elif T is bool:
    expect fkBool
    x = d.decBool(n)
  elif T is SomeInteger:
    expect fkInt
    let bits = d.decInt(n, f.intKind)
    x = if f.intKind.signed: T(signedValue(bits, f.intKind)) else: T(bits)
  elif T is SomeFloat or T is LiteralFloatValue:
    expect fkF64
    x = T(fromBits(d.decInt(n, ikU64)))
  elif T is string:
    expect fkStr
    x = d.decStr(n)
  elif T is Version:
    expect fkStr
    let parsed = Version.parse(d.decStr(n))
    if not parsed.isOk: raise newException(BitcodeError, "invalid version")
    x = parsed.value
  elif T is BigInt:
    expect fkTuple
    let nodes = d.decTuple(n, 2)
    let sign = signedValue(d.decInt(nodes[0], ikI8), ikI8)
    let (len, element) = d.decSeq(nodes[1])
    var digits: seq[uint64]
    for _ in 1 .. len: digits.add d.decInt(element, ikU32)
    x = bigIntFromParts(sign, digits)
  elif T is Unit:
    expect fkUnit
  elif T is Option:
    expect fkOption
    let (some, content) = d.decOption(n)
    if some:
      var value: typeof(x.get)
      deValue(d, content, value, f.inner[0])
      x = some(value)
    else:
      x = none(typeof(x.get))
  elif T is Table or T is BiMap:
    expect fkMap
    let (len, keys, values) = d.decMap(n)
    for _ in 1 .. len:
      var k: typeof(keyType(x))
      var v: typeof(valueType(x))
      deValue(d, keys, k, f.inner[0])
      deValue(d, values, v, f.inner[1])
      x[k] = v
  elif T is HashSet:
    expect fkSeq
    let (len, element) = d.decSeq(n)
    for _ in 1 .. len:
      var e: typeof(elementType(x))
      deValue(d, element, e, f.inner[0])
      x.incl e
  elif T is array:
    expect fkTuple
    if x.len != f.inner.len: shapeError($T & " has the wrong length")
    let nodes = d.decTuple(n, x.len)
    for i in 0 ..< x.len: deValue(d, nodes[i], x[i], f.inner[i])
  elif T is seq:
    if f.kind == fkTuple:
      x.setLen f.inner.len
      let nodes = d.decTuple(n, x.len)
      for i in 0 ..< x.len: deValue(d, nodes[i], x[i], f.inner[i])
    else:
      expect fkSeq
      let (len, element) = d.decSeq(n)
      x.setLen len
      for i in 0 ..< len: deValue(d, element, x[i], f.inner[0])
  elif T is tuple:
    expect fkTuple
    deShape(d, n, x, f.tupleShape, $T)
  elif T is enum:
    let c = container(f)
    if not c.isEnum: shapeError($T & " is not an enum in Rust")
    let (index, _) = d.decVariant(n)
    if index > ord(high(T)) or index >= c.variants.len:
      raise newException(BitcodeError, "invalid variant of " & $T)
    x = T(index)
  elif isCaseObject(T):
    let c = container(f)
    if not c.isEnum: shapeError($T & " is not an enum in Rust")
    let (index, content) = d.decVariant(n)
    type K = typeof(x.kind)
    if index > ord(high(K)) or index >= c.variants.len:
      raise newException(BitcodeError, "invalid variant of " & $T)
    template shape: Shape = c.variants[index]
    {.cast(uncheckedAssign).}:
      x = T(kind: K(index))
    if shape.kind != skUnit:
      var found = false
      for fname, fval in fieldPairs(x):
        when fname != "kind":
          const where = $T & "." & fname
          deShape(d, content, fval, c.variants[index], where)
          found = true
      if not found: shapeError($T & "." & shape.name & " has no content in Nim")
  elif T is object:
    let c = container(f)
    if c.isEnum: shapeError($T & " is an enum in Rust")
    deShape(d, n, x, c.shape, $T)
  else:
    {.error: "no serde shape for " & $T.}

# ---------------------------------------------------------------------------
# The check of every type against its Rust shape, value or not.

proc checkType[T](x: var T, f: Format, seen: var HashSet[string])

proc checkShape[T](x: var T, shape: Shape, where: string, seen: var HashSet[string]) =
  case shape.kind
  of skUnit: discard
  of skNewType: checkType(x, shape.fields[0].format, seen)
  of skFields:
    when T is StructVariant or (T is object and not (T is BigInt or T is Version or
        T is Unit or isCaseObject(T) or T is Table or T is HashSet or T is BiMap)):
      var i = 0
      for fname, fval in fieldPairs(x):
        if i >= shape.fields.len: shapeError(where & ": the Nim field " & fname & " is not in Rust")
        checkName(fname, shape.fields[i].name, where)
        checkType(fval, shape.fields[i].format, seen)
        inc i
      if i != shape.fields.len: shapeError(where & ": Rust has more fields than Nim")
    elif T is tuple:
      var i = 0
      for fval in fields(x):
        checkType(fval, shape.fields[i].format, seen)
        inc i
      if i != shape.fields.len: shapeError(where & ": the tuples differ")
    else:
      if shape.fields.len != 1: shapeError(where & ": " & $T & " is not a struct")
      checkType(x, shape.fields[0].format, seen)

proc checkType[T](x: var T, f: Format, seen: var HashSet[string]) =
  template expect(k: FormatKind) =
    if f.kind != k: shapeError($T & " is a " & $f.kind & " in Rust, not a " & $k)
  when T is ref:
    new x
    checkType(x[], f, seen)
  elif T is bool: expect fkBool
  elif T is SomeInteger: expect fkInt
  elif T is SomeFloat or T is LiteralFloatValue: expect fkF64
  elif T is string or T is Version: expect fkStr
  elif T is BigInt:
    expect fkTuple
    if f.inner.len != 2 or f.inner[0].kind != fkInt or f.inner[0].intKind != ikI8:
      shapeError("BigInt")
  elif T is Unit: expect fkUnit
  elif T is Option:
    expect fkOption
    var value: typeof(x.get)
    checkType(value, f.inner[0], seen)
  elif T is Table or T is BiMap:
    expect fkMap
    var k: typeof(keyType(x))
    var v: typeof(valueType(x))
    checkType(k, f.inner[0], seen)
    checkType(v, f.inner[1], seen)
  elif T is HashSet:
    expect fkSeq
    var e: typeof(elementType(x))
    checkType(e, f.inner[0], seen)
  elif T is array:
    expect fkTuple
    if x.len != f.inner.len: shapeError($T & " has the wrong length")
    for i in 0 ..< x.len: checkType(x[i], f.inner[i], seen)
  elif T is seq:
    var e: typeof(x[0])
    if f.kind == fkTuple:
      for g in f.inner: checkType(e, g, seen)
    else:
      expect fkSeq
      checkType(e, f.inner[0], seen)
  elif T is tuple:
    expect fkTuple
    checkShape(x, Shape(kind: skFields, fields: f.inner.mapIt(("", it))), $T, seen)
  elif T is enum:
    let c = container(f)
    if not c.isEnum: shapeError($T & " is not an enum in Rust")
    if c.variants.len != ord(high(T)) + 1:
      shapeError($T & " has " & $(ord(high(T)) + 1) & " variants, Rust " & $c.variants.len)
    for k in T:
      checkVariant(k, c.variants[ord(k)])
  elif isCaseObject(T):
    let c = container(f)
    if not c.isEnum: shapeError($T & " is not an enum in Rust")
    type K = typeof(x.kind)
    if c.variants.len != ord(high(K)) + 1:
      shapeError($T & " has " & $(ord(high(K)) + 1) & " variants, Rust " & $c.variants.len)
    let key = $T & "|" & f.name
    if key in seen: return
    seen.incl key
    for k in K:
      let shape = c.variants[ord(k)]
      checkVariant(k, shape)
      var y: T
      {.cast(uncheckedAssign).}:
        y = T(kind: k)
      var found = false
      for fname, fval in fieldPairs(y):
        when fname != "kind":
          checkShape(fval, shape, $T & "." & fname, seen)
          found = true
      if not found and shape.kind != skUnit:
        shapeError($T & "." & shape.name & " has no content in Nim")
  elif T is object:
    let c = container(f)
    if c.isEnum: shapeError($T & " is an enum in Rust")
    let key = $T & "|" & f.name
    if key in seen: return
    seen.incl key
    checkShape(x, c.shape, $T, seen)
  else:
    {.error: "no serde shape for " & $T.}

let moduleInterfaceFormat = block:
  let f = Format(kind: fkName, name: "ModuleInterface")
  {.cast(gcsafe).}: link(f, shapes)
  f

proc checkShapes*() =
  ## Checks every type a `ModuleInterface` holds against the serde shape of
  ## its Rust type, every variant included. Raises `BitcodeError` on the first
  ## difference.
  var seen: HashSet[string]
  var module: ModuleInterface
  {.cast(gcsafe).}:
    checkType(module, moduleInterfaceFormat, seen)

# ---------------------------------------------------------------------------
# Upstream.

var shapesChecked = false

proc checkShapesOnce() =
  ## The walk of `encode` and `decode` does not check names: `checkShapes`
  ## does, for every type and variant at once, before the first of them.
  {.cast(gcsafe).}:
    if not shapesChecked:
      checkShapes()
      shapesChecked = true

proc encode*(module: ModuleInterface): seq[uint8] =
  ## Upstream `bitcode::serialize(module)`.
  checkShapesOnce()
  var s = initSerializer()
  {.cast(gcsafe).}:
    serValue(s, s.root, module, moduleInterfaceFormat)
  s.finish()

proc decodeWithoutRemap*(bytes: openArray[uint8]): ModuleInterface =
  ## `bitcode::deserialize`, keeping the ids of the type variables as they
  ## were written. Raises `BitcodeError`.
  checkShapesOnce()
  var d = initDeserializer(bytes)
  {.cast(gcsafe).}:
    deValue(d, d.root, result, moduleInterfaceFormat)
  d.finish()

type RemapIds = object
  ids: UniqueIdGenerator
  remappedVariableIds: Table[uint64, uint64]

proc id(self: var RemapIds, id: uint64): uint64 =
  if id in self.remappedVariableIds:
    return self.remappedVariableIds[id]
  let newId = self.ids.next()
  self.remappedVariableIds[id] = newId
  newId

proc typ(self: var RemapIds, typ: Type): Type

proc typeVar(self: var RemapIds, variable: TypeVar): Type =
  case variable.kind
  of tvLink: self.typ(variable.vLink.typ)
  of tvUnbound: unboundVar(self.id(variable.vUnbound.id))
  of tvGeneric: genericVar(self.id(variable.vGeneric.id))

proc typ(self: var RemapIds, typ: Type): Type =
  case typ.kind
  of tpNamed:
    var named = typ.vNamed
    for argument in named.arguments.mitems: argument = self.typ(argument)
    Type(kind: tpNamed, vNamed: named)
  of tpFn:
    var fn = typ.vFn
    for argument in fn.arguments.mitems: argument = self.typ(argument)
    fn.returns = self.typ(fn.returns)
    Type(kind: tpFn, vFn: fn)
  of tpVar: self.typeVar(typ.vVar.typ)
  of tpTuple:
    var tup = typ.vTuple
    for element in tup.elements.mitems: element = self.typ(element)
    Type(kind: tpTuple, vTuple: tup)

proc valueConstructor(self: var RemapIds, value: var ValueConstructor)

proc constant(self: var RemapIds, constant: var TypedConstant) =
  case constant.kind
  of coInt, coFloat, coString: discard
  of coTuple:
    for element in constant.vTuple.elements.mitems: self.constant(element)
    constant.vTuple.typ = self.typ(constant.vTuple.typ)
  of coList:
    for element in constant.vList.elements.mitems: self.constant(element)
    constant.vList.typ = self.typ(constant.vList.typ)
    if constant.vList.tail.isSome:
      self.constant(constant.vList.tail.get[])
  of coRecord:
    if constant.vRecord.arguments.isSome:
      var arguments = constant.vRecord.arguments.get
      for argument in arguments.mitems: self.constant(argument.value)
      constant.vRecord.arguments = some(arguments)
    constant.vRecord.typ = self.typ(constant.vRecord.typ)
    if constant.vRecord.recordConstructor.isSome:
      self.valueConstructor(constant.vRecord.recordConstructor.get[])
  of coRecordUpdate:
    self.constant(constant.vRecordUpdate.record.base[])
    for argument in constant.vRecordUpdate.arguments.mitems: self.constant(argument.value)
    constant.vRecordUpdate.typ = self.typ(constant.vRecordUpdate.typ)
  of coBitArray:
    for segment in constant.vBitArray.segments.mitems:
      self.constant(segment.value[])
      for option in segment.options.mitems:
        if option.kind == baSize: self.constant(option.vSize.value[])
      segment.typ = self.typ(segment.typ)
  of coVar:
    if constant.vVar.constructor.isSome:
      self.valueConstructor(constant.vVar.constructor.get[])
    constant.vVar.typ = self.typ(constant.vVar.typ)
  of coBinaryOperator:
    self.constant(constant.vBinaryOperator.left[])
    self.constant(constant.vBinaryOperator.right[])
  of coInvalid:
    constant.vInvalid.typ = self.typ(constant.vInvalid.typ)
  of coTodo:
    constant.vTodo.typ = self.typ(constant.vTodo.typ)
    if constant.vTodo.message.isSome:
      self.constant(constant.vTodo.message.get[])

proc valueConstructor(self: var RemapIds, value: var ValueConstructor) =
  if value.variant.kind == vcModuleConstant:
    self.constant(value.variant.vModuleConstant.literal)
  value.typ = self.typ(value.typ)

proc recordAccessor(self: var RemapIds, accessor: var RecordAccessor) =
  accessor.typ = self.typ(accessor.typ)

proc module(self: var RemapIds, module: var ModuleInterface) =
  ## The tables are walked in the order of their keys: upstream walks its
  ## `HashMap`s in their own order, which is random. Each value is changed
  ## where it is, not copied out and back.
  for name in sortedKeys(module.types):
    template t: untyped = module.types[name]
    for parameter in t.parameters.mitems: parameter = self.typ(parameter)
    t.typ = self.typ(t.typ)
  for name in sortedKeys(module.typesValueConstructors):
    template t: untyped = module.typesValueConstructors[name]
    for id in t.typeParametersIds.mitems: id = self.id(id)
    for variant in t.variants.mitems:
      for parameter in variant.parameters.mitems:
        parameter.typ = self.typ(parameter.typ)
  for name in sortedKeys(module.values):
    self.valueConstructor(module.values[name])
  for name in sortedKeys(module.accessors):
    template a: untyped = module.accessors[name]
    a.typ = self.typ(a.typ)
    for label in sortedKeys(a.sharedAccessors):
      self.recordAccessor(a.sharedAccessors[label])
    for variant in a.variantSpecificAccessors.mitems:
      for label in sortedKeys(variant):
        self.recordAccessor(variant[label])
    for variant in a.variantPositionalAccessors.mitems:
      for t in variant.mitems: t = self.typ(t)
  for name in sortedKeys(module.typeAliases):
    template t: untyped = module.typeAliases[name]
    t.typ = self.typ(t.typ)
    for parameter in t.parameters.mitems: parameter = self.typ(parameter)

proc decode*(bytes: openArray[uint8], ids: UniqueIdGenerator): Option[ModuleInterface] =
  ## Upstream `decode`: the interface, with fresh ids for its type variables
  ## taken from `ids`, or none when the bytes are not an interface.
  var module: ModuleInterface
  try:
    module = decodeWithoutRemap(bytes)
  except BitcodeError:
    return none(ModuleInterface)
  var remap = RemapIds(ids: ids)
  remap.module(module)
  some(module)
