# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The gleam-in-nim contributors

## The Nim half of the exhaustiveness oracle (tests/differential/exhaustiveness).
##
## The reference type checker records each `case` and `let` it compiles: what
## its case compiler was given and what it gave back. `checkRecord` rebuilds
## the input as the port's types (the subject types, the typed patterns, the
## constructors of the custom types and how the module names them), runs the
## port's case compiler, and compares the decision tree (`{:#?}`), the
## reachability of every pattern and the missing patterns.
##
## Two things are normalised on both sides before comparing trees: the
## entries of a map are sorted (Rust's `HashMap` prints in an order of its
## own), and a `BitVec` prints only its bits (Rust prints its address too).
import std/[algorithm, json, options, strutils, tables]
import pkg/bigints
import ../src/gleam_in_nim/[analyse, exhaustiveness, rust_debug, src_span]
import ../src/gleam_in_nim/exhaustiveness/missing_patterns
import ../src/gleam_in_nim/parse/literals

# -- How the port prints what Rust prints differently ---------------------------------

proc rustDebugHook*(x: TypeVar, indent: string, into: var string) =
  ## `Arc<RefCell<TypeVar>>`: Rust prints the `RefCell`.
  into.add "RefCell {\n" & indent & "    value: "
  debugFmt(x[], indent & "    ", into)
  into.add ",\n" & indent & "}"

proc rustDebugHook*(x: IntBits, indent: string, into: var string) =
  ## `Result<BitVec<u8, Msb0>, IntToBitsError>`, with the `BitVec` as
  ## `normalise` leaves it.
  let inner = indent & "    "
  if x.ok:
    into.add "Ok(\n" & inner & "BitVec ["
    if x.bits.len == 0:
      into.add "]"
    else:
      into.add "\n"
      for bit in x.bits:
        into.add inner & "    " & (if bit: "1" else: "0") & ",\n"
      into.add inner & "]"
    into.add ",\n" & indent & ")"
  else:
    into.add "Err(\n" & inner
    debugFmt(x.error, inner, into)
    into.add ",\n" & indent & ")"

# -- Normalising a printed tree -------------------------------------------------------

func indentOf(line: string): int =
  while result < line.len and line[result] == ' ':
    inc result

func normaliseBitVecs(lines: seq[string]): seq[string] =
  var i = 0
  while i < lines.len:
    let line = lines[i]
    if line.endsWith("BitVec<u8, bitvec::order::Msb0> {"):
      let prefix = line[0 ..< line.len - "BitVec<u8, bitvec::order::Msb0> {".len]
      inc i
      while not lines[i].strip.startsWith("} ["):
        inc i
      result.add prefix & "BitVec " & lines[i].strip[2 .. ^1]
    else:
      result.add line
    inc i

proc sortMaps(lines: seq[string]): seq[string] =
  ## Sorts the entries of every map, innermost first.
  var i = 0
  while i < lines.len:
    let line = lines[i]
    result.add line
    inc i
    if not line.endsWith(": {") and line.strip != "{":
      continue
    let base = indentOf(line)
    var entries: seq[seq[string]]
    while i < lines.len and not (indentOf(lines[i]) == base and lines[i].strip.startsWith("}")):
      let l = lines[i]
      if indentOf(l) == base + 4 and l.strip[0] notin {'}', ']', ')'}:
        entries.add @[l]
      else:
        entries[^1].add l
      inc i
    var sorted: seq[string]
    for entry in entries:
      sorted.add sortMaps(entry).join("\n")
    sorted.sort
    for entry in sorted:
      result.add entry.split('\n')

proc normalise*(printed: string): string =
  sortMaps(normaliseBitVecs(printed.split('\n'))).join("\n")

# -- Reading the record -----------------------------------------------------------------

proc typeFromJson(node: JsonNode): Type =
  if node.hasKey("Named"):
    let named = node["Named"]
    let publicity = named["publicity"]
    var pub =
      if publicity.kind == JString and publicity.getStr == "Public": Publicity(kind: pbPublic)
      elif publicity.kind == JString: Publicity(kind: pbPrivate)
      else:
        let location = publicity["Internal"]
        Publicity(kind: pbInternal, vInternal: PublicityInternal(
          attributeLocation:
            if location.kind == JNull: none(SrcSpan)
            else: some(SrcSpan(start: location[0].getInt, stop: location[1].getInt))))
    var arguments: seq[Type]
    for argument in named["arguments"]:
      arguments.add typeFromJson(argument)
    let inferred = named["inferred_variant"]
    Type(kind: tpNamed, vNamed: TypeNamed(
      publicity: pub, package: named["package"].getStr, module: named["module"].getStr,
      name: named["name"].getStr, arguments: arguments,
      inferredVariant: if inferred.kind == JNull: none(int) else: some(inferred.getInt)))
  elif node.hasKey("Fn"):
    var arguments: seq[Type]
    for argument in node["Fn"]["arguments"]:
      arguments.add typeFromJson(argument)
    Type(kind: tpFn, vFn: TypeFn(arguments: arguments, returns: typeFromJson(node["Fn"]["return"])))
  elif node.hasKey("Tuple"):
    var elements: seq[Type]
    for element in node["Tuple"]:
      elements.add typeFromJson(element)
    Type(kind: tpTuple, vTuple: TypeTuple(elements: elements))
  elif node.hasKey("Link"):
    Type(kind: tpVar, vVar: TypeVarFields(typ: TypeVar(kind: tvLink,
      vLink: TypeVarLink(typ: typeFromJson(node["Link"])))))
  elif node.hasKey("Unbound"):
    Type(kind: tpVar, vVar: TypeVarFields(typ: TypeVar(kind: tvUnbound,
      vUnbound: TypeVarUnbound(id: uint64(node["Unbound"].getBiggestInt)))))
  else:
    Type(kind: tpVar, vVar: TypeVarFields(typ: TypeVar(kind: tvGeneric,
      vGeneric: TypeVarGeneric(id: uint64(node["Generic"].getBiggestInt)))))

proc sizeFromJson(node: JsonNode): TypedBitArraySize =
  if node.hasKey("Int"):
    TypedBitArraySize(kind: bsInt, vInt: BitArraySizeInt(
      value: node["Int"].getStr, intValue: initBigInt(node["Int"].getStr)))
  elif node.hasKey("Variable"):
    TypedBitArraySize(kind: bsVariable,
      vVariable: BitArraySizeVariable[Type](name: node["Variable"].getStr))
  elif node.hasKey("BinaryOperator"):
    let operation = node["BinaryOperator"]
    let operator = parseEnum[IntOperator]("io" & operation["operator"].getStr)
    TypedBitArraySize(kind: bsBinaryOperator, vBinaryOperator: BitArraySizeBinaryOperator[Type](
      operator: operator,
      left: box(sizeFromJson(operation["left"])),
      right: box(sizeFromJson(operation["right"]))))
  else:
    TypedBitArraySize(kind: bsBlock,
      vBlock: BitArraySizeBlock[Type](inner: box(sizeFromJson(node["Block"]))))

proc patternFromJson(node: JsonNode): TypedPattern

proc optionFromJson(node: JsonNode): BitArrayOption[TypedPattern] =
  if node.kind == JString:
    let kind = parseEnum[BitArrayOptionKind]("ba" & node.getStr)
    var option = BitArrayOption[TypedPattern](kind: kind)
    return option
  if node.hasKey("Size"):
    BitArrayOption[TypedPattern](kind: baSize, vSize: BitArrayOptionSize[TypedPattern](
      value: box(patternFromJson(node["Size"]))))
  else:
    BitArrayOption[TypedPattern](kind: baUnit,
      vUnit: BitArrayOptionUnit(value: uint8(node["Unit"].getInt)))

proc patternFromJson(node: JsonNode): TypedPattern =
  if node.kind == JString:
    doAssert node.getStr == "Invalid"
    return TypedPattern(kind: paInvalid)
  if node.hasKey("Int"):
    let int = node["Int"]
    TypedPattern(kind: paInt, vInt: PatternInt(
      location: SrcSpan(start: int["location"][0].getInt, stop: int["location"][1].getInt),
      value: int["value"].getStr, intValue: initBigInt(int["int_value"].getStr)))
  elif node.hasKey("Float"):
    let value = node["Float"]["value"].getStr
    TypedPattern(kind: paFloat, vFloat: PatternFloat(
      value: value, floatValue: LiteralFloatValue(parseLiteralFloat(value).get)))
  elif node.hasKey("String"):
    TypedPattern(kind: paString, vString: PatternString(value: node["String"]["value"].getStr))
  elif node.hasKey("Variable"):
    TypedPattern(kind: paVariable,
      vVariable: PatternVariable[Type](name: node["Variable"]["name"].getStr))
  elif node.hasKey("Discard"):
    TypedPattern(kind: paDiscard,
      vDiscard: PatternDiscard[Type](name: node["Discard"]["name"].getStr))
  elif node.hasKey("BitArraySize"):
    TypedPattern(kind: paBitArraySize, vBitArraySize: sizeFromJson(node["BitArraySize"]))
  elif node.hasKey("Assign"):
    TypedPattern(kind: paAssign, vAssign: PatternAssign[Type](
      name: node["Assign"]["name"].getStr, pattern: box(patternFromJson(node["Assign"]["pattern"]))))
  elif node.hasKey("Tuple"):
    var elements: seq[TypedPattern]
    for element in node["Tuple"]:
      elements.add patternFromJson(element)
    TypedPattern(kind: paTuple, vTuple: PatternTuple[Type](elements: elements))
  elif node.hasKey("List"):
    var elements: seq[TypedPattern]
    for element in node["List"]["elements"]:
      elements.add patternFromJson(element)
    let tail = node["List"]["tail"]
    TypedPattern(kind: paList, vList: PatternList[Type](
      elements: elements,
      tail:
        if tail.kind == JNull: none(ref TailPattern[Type])
        else: some(box(TailPattern[Type](pattern: patternFromJson(tail))))))
  elif node.hasKey("Constructor"):
    let constructor = node["Constructor"]
    var arguments: seq[CallArg[TypedPattern]]
    for argument in constructor["arguments"]:
      arguments.add CallArg[TypedPattern](value: patternFromJson(argument))
    let module = constructor["module"]
    TypedPattern(kind: paConstructor, vConstructor: PatternConstructorFields[Type](
      name: constructor["name"].getStr,
      arguments: arguments,
      module: if module.kind == JNull: none((string, SrcSpan)) else: some((module.getStr, SrcSpan())),
      constructor: known(PatternConstructor(
        name: constructor["constructor_name"].getStr,
        constructorIndex: constructor["constructor_index"].getInt))))
  elif node.hasKey("BitArray"):
    var segments: seq[TypedPatternBitArraySegment]
    for segment in node["BitArray"]:
      var options: seq[BitArrayOption[TypedPattern]]
      for option in segment["options"]:
        options.add optionFromJson(option)
      segments.add TypedPatternBitArraySegment(
        value: box(patternFromJson(segment["value"])),
        options: options,
        typ: typeFromJson(segment["type"]))
    TypedPattern(kind: paBitArray, vBitArray: PatternBitArray[Type](segments: segments))
  else:
    let prefix = node["StringPrefix"]
    let left = prefix["left_side_assignment"]
    let right = prefix["right_side_assignment"]
    TypedPattern(kind: paStringPrefix, vStringPrefix: PatternStringPrefix(
      leftSideString: prefix["left_side_string"].getStr,
      leftSideAssignment:
        if left.kind == JNull: none(StringPrefixLeftSideAssignment)
        else: some(StringPrefixLeftSideAssignment(name: left.getStr)),
      rightSideAssignment:
        if right.hasKey("Variable"): AssignName(kind: anVariable, vVariable: right["Variable"].getStr)
        else: AssignName(kind: anDiscard, vDiscard: right["Discard"].getStr)))

type OracleEnvironment = ref object of CaseEnvironment
  constructors: Table[(string, string), TypeVariantConstructors]

method getConstructorsForType*(
    self: OracleEnvironment, module, name: string): Option[TypeVariantConstructors] =
  if (module, name) in self.constructors: some(self.constructors[(module, name)])
  else: none(TypeVariantConstructors)

proc environmentFromJson(record: JsonNode): OracleEnvironment =
  result = OracleEnvironment(currentModule: record["current_module"].getStr, names: initNames())
  for custom in record["constructors"]:
    var constructors = TypeVariantConstructors(
      opaque: if custom["opaque"].getBool: opOpaque else: opNotOpaque)
    for id in custom["type_parameters_ids"]:
      constructors.typeParametersIds.add uint64(id.getBiggestInt)
    for variant in custom["variants"]:
      var value = TypeValueConstructor(name: variant["name"].getStr)
      for parameter in variant["parameters"]:
        let label = parameter["label"]
        value.parameters.add TypeValueConstructorField(
          typ: typeFromJson(parameter["type"]),
          label: if label.kind == JNull: none(string) else: some(label.getStr))
      constructors.variants.add value
    result.constructors[(custom["module"].getStr, custom["name"].getStr)] = constructors
  for name in record["names"]:
    let context = name["context"]
    if context.kind == JString:
      continue
    if context.hasKey("Unqualified"):
      result.names.namedConstructorInScope(
        name["module"].getStr, name["name"].getStr, context["Unqualified"].getStr)
    else:
      discard result.names.importedModule(
        name["module"].getStr, context["Qualified"].getStr, SrcSpan())

# -- Checking ---------------------------------------------------------------------------

type Mismatch* = object
  what*: string     ## `tree`, `missing`, `missing patterns` or `reachability`
  expected*, got*: string

type Compiled* = object
  result*: CompileCaseResult
  environment*: CaseEnvironment

proc compileRecord*(record: JsonNode): Compiled =
  ## Runs the port's case compiler on what a recorded case was given.
  let environment = environmentFromJson(record)
  var subjects: seq[Type]
  for subject in record["subjects"]:
    subjects.add typeFromJson(subject)
  var case0 = newCaseToCompile(subjects)
  if record["kind"].getStr == "let":
    case0.addPattern(patternFromJson(record["clauses"][0]["patterns"][0][0]))
  else:
    for clauseJson in record["clauses"]:
      var clause = Clause[int, Type]()
      for i, patterns in clauseJson["patterns"].elems:
        var multi: seq[TypedPattern]
        for pattern in patterns:
          multi.add patternFromJson(pattern)
        if i == 0: clause.pattern = multi
        else: clause.alternativePatterns.add multi
      if clauseJson["guard"].getBool:
        clause.guard = some(ClauseGuard[Type]())
      case0.addClause(clause)
  Compiled(result: case0.compile(environment), environment: environment)

proc checkRecord*(record: JsonNode): seq[Mismatch] =
  ## Runs the port's case compiler on a recorded case: the differences.
  let run = compileRecord(record)
  let compiled = run.result
  let environment = run.environment

  let expected = record["expected"]
  let tree = normalise(debugRepr(compiled.compiledCase))
  let expectedTree = normalise(expected["tree"].getStr)
  if tree != expectedTree:
    result.add Mismatch(what: "tree", expected: expectedTree, got: tree)
  if compiled.diagnostics.missing != expected["missing"].getBool:
    result.add Mismatch(what: "missing", expected: $expected["missing"].getBool,
      got: $compiled.diagnostics.missing)
  var expectedMissing: seq[string]
  for pattern in expected["missing_patterns"]:
    expectedMissing.add pattern.getStr
  let missing = compiled.missingPatterns(environment)
  if missing != expectedMissing:
    result.add Mismatch(what: "missing patterns", expected: $expectedMissing, got: $missing)
  var reachability: seq[string]
  if record["kind"].getStr == "let":
    reachability.add debugRepr(compiled.isReachable(0, 0))
  else:
    for clauseIndex, clauseJson in record["clauses"].elems:
      for patternIndex in 0 ..< clauseJson["patterns"].len:
        reachability.add debugRepr(compiled.isReachable(clauseIndex, patternIndex))
  for i, item in expected["reachability"].elems:
    if i >= reachability.len or normalise(item.getStr) != normalise(reachability[i]):
      result.add Mismatch(what: "reachability", expected: item.getStr,
        got: if i < reachability.len: reachability[i] else: "nothing")
      break
