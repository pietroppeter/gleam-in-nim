## port-part-of: compiler-core/src/exhaustiveness.rs
## (the case compiler; the types of the decision tree are in `exhaustiveness/in_tree.nim`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/exhaustiveness.rs.

## The case compiler: it turns the patterns of a `case` (or of a `let`) into
## a decision tree, and finds the patterns that are missing and the ones that
## can never match.
##
## The types of the decision tree are on the tree's side
## (`exhaustiveness/in_tree.nim`, included by `ast.nim`): import this module,
## or `ast`, to use them.

import ./typ
export typ

import std/[algorithm, deques, options, sets, tables]

type
  CaseEnvironment* = ref object of RootObj
    ## The three things the case compiler asks of the type checker's
    ## `Environment`: the module being checked, the names in scope (for
    ## printing missing patterns) and the constructors of a custom type. A
    ## stand-in until the environment is ported: the `types` step keeps these
    ## names.
    currentModule*: string
    names*: Names

method getConstructorsForType*(
    self: CaseEnvironment, module, name: string): Option[TypeVariantConstructors] {.base.} =
  none(TypeVariantConstructors)

proc collapseLinks(t: Type): Type =
  ## Upstream's `type_::collapse_links`. Here until the `types` step ports
  ## it with the rest of `type_.rs`.
  if t.kind == tpVar and t.vVar.typ.kind == tvLink:
    return collapseLinks(t.vVar.typ.vLink.typ)
  t

# -- Patterns -------------------------------------------------------------------

type
  PatternId* = distinct int
    ## `Id<Pattern>`: an index into the arena of patterns of one compiler.

  PatternKind* = enum
    ptDiscard
    ptInt
    ptFloat
    ptString
    ptStringPrefix
    ptStringPrefixSlice
      ## Binds the rest of a string whose prefix an earlier check has already
      ## matched, so there is nothing left to test.
      ##
      ## For example, after checking that `"wibble" <> rest` matches, all that
      ## remains is to bind `rest` to the string after `"wibble"`.
    ptAssign
    ptVariable
    ptTuple
    ptVariant
    ptNonEmptyList
    ptEmptyList
    ptBitArray

  PatternInt* = object of StructVariant
    intValue*: BigInt
  PatternFloat* = object of StructVariant
    floatValue*: LiteralFloatValue
  PatternString* = object of StructVariant
    value*: string
  PatternStringPrefix* = object of StructVariant
    prefix*: string
    prefixName*: Option[string]
    rest*: PatternId
  PatternStringPrefixSlice* = object of StructVariant
    restName*: string
    prefix*: string
  PatternAssign* = object of StructVariant
    name*: string
    pattern*: PatternId
  PatternVariable* = object of StructVariant
    name*: string
  PatternTuple* = object of StructVariant
    elements*: seq[PatternId]
  PatternVariant* = object of StructVariant
    index*: int
    usedName*: string
    name*: string
    module*: Option[string]
    fields*: seq[PatternId]
  PatternNonEmptyList* = object of StructVariant
    first*: PatternId
    rest*: PatternId
  PatternBitArray* = object of StructVariant
    tests*: Deque[BitArrayTest]

  Pattern* = object
    ## A user defined pattern such as `Some((x, 10))`.
    ## This is a bit simpler than the full fledged `TypedPattern` used for code analysis
    ## and only focuses on the relevant bits needed to perform exhaustiveness checking
    ## and code generation.
    ##
    ## Using this simplified version of a pattern for the case compiler makes it a
    ## whole lot simpler and more efficient (patterns will have to be cloned, so
    ## we use an arena to allocate those and only store ids to make this operation
    ## extra cheap).
    case kind*: PatternKind
    of ptDiscard, ptEmptyList: discard
    of ptInt: vInt*: PatternInt
    of ptFloat: vFloat*: PatternFloat
    of ptString: vString*: PatternString
    of ptStringPrefix: vStringPrefix*: PatternStringPrefix
    of ptStringPrefixSlice: vStringPrefixSlice*: PatternStringPrefixSlice
    of ptAssign: vAssign*: PatternAssign
    of ptVariable: vVariable*: PatternVariable
    of ptTuple: vTuple*: PatternTuple
    of ptVariant: vVariant*: PatternVariant
    of ptNonEmptyList: vNonEmptyList*: PatternNonEmptyList
    of ptBitArray: vBitArray*: PatternBitArray

  PatternCheck = object
    ## A single check making up a branch, checking that a variable matches with a
    ## given pattern. For example, the following branch has 2 checks:
    ##
    ## ```txt
    ## a is Some, b is 1 -> todo
    ## ┬    ─┬──
    ## │     ╰── This is the pattern being checked
    ## ╰── This is the variable being pattern matched on
    ## ─┬─────── ─┬────
    ##  ╰─────────┴── Two `PatternCheck`s
    ## ```
    `var`: Variable
    pattern: PatternId

func `==`*(a, b: PatternId): bool {.borrow.}

func `is`(self: Variable, pattern: PatternId): PatternCheck =
  ## Builds a `PatternCheck` that checks this variable matches the given pattern.
  ## So we can build pattern checks the same way we informally describe them:
  ## `var is pattern`.
  PatternCheck(`var`: self, pattern: pattern)

# -- Confidence -------------------------------------------------------------------

type Confidence = enum
  Certain
  Uncertain

func isCertain(self: Confidence): bool = self == Certain

template orElse(self: Confidence, fun: untyped): Confidence =
  (if self == Certain: Certain else: fun)

# -- Read types, sizes and offsets --------------------------------------------------

func isInt*(self: ReadType): bool = self == rtInt
func isFloat*(self: ReadType): bool = self == rtFloat

func name*(self: VariableUsage): string =
  case self.kind
  of vuPatternSegment: self.vPatternSegment[0]
  of vuOutsideVariable: self.vOutsideVariable

func constantBits*(self: ReadSize): Option[BigInt] =
  ## If this is a constant number of bits returns it wrapped in `Some`.
  case self.kind
  of rsConstantBits: some(self.vConstantBits)
  of rsVariableBits, rsBinaryOperator, rsRemainingBits, rsRemainingBytes: none(BigInt)

func constantBytes*(self: ReadSize): Option[BigInt] =
  ## If this is a constant number of bytes returns it wrapped in `Some`.
  let bits = self.constantBits
  if bits.isNone: return none(BigInt)
  if bits.get mod 8.initBigInt == 0.initBigInt: some(bits.get div 8.initBigInt)
  else: none(BigInt)

func referencedSegmentPatterns(self: ReadSize, references: var seq[(string, ReadAction)]) =
  case self.kind
  of rsVariableBits:
    let variable = self.vVariableBits.variable[]
    case variable.kind
    of vuPatternSegment: references.add variable.vPatternSegment
    of vuOutsideVariable: discard
  of rsBinaryOperator:
    self.vBinaryOperator.left[].referencedSegmentPatterns(references)
    self.vBinaryOperator.right[].referencedSegmentPatterns(references)
  of rsConstantBits, rsRemainingBits, rsRemainingBytes: discard

func canBeNegative(self: ReadSize): bool =
  case self.kind
  of rsConstantBits: self.vConstantBits < 0.initBigInt
  of rsVariableBits:
    let variable = self.vVariableBits.variable[]
    case variable.kind
    of vuPatternSegment: variable.vPatternSegment[1].signed
    of vuOutsideVariable: true
  of rsBinaryOperator:
    self.vBinaryOperator.operator == ioSubtract or
      self.vBinaryOperator.left[].canBeNegative or self.vBinaryOperator.right[].canBeNegative
  of rsRemainingBits, rsRemainingBytes: false

func constantOffset*(value: BigInt): Offset =
  ## `Offset::constant`. (`Offset.constant` would be the field.)
  Offset(constant: value)

func constantOffset*(value: int): Offset =
  Offset(constant: value.initBigInt)

func addSize(self: Offset, size: ReadSize): Offset

func fromSize(_: typedesc[Offset], size: ReadSize): Offset =
  constantOffset(0).addSize(size)

func addSize(self: Offset, size: ReadSize): Offset =
  result = self
  case size.kind
  of rsConstantBits:
    result.constant = self.constant + size.vConstantBits
  of rsVariableBits:
    let key = size.vVariableBits.variable[]
    result.variables[key] = result.variables.getOrDefault(key, 0) + size.vVariableBits.unit
  of rsRemainingBits, rsRemainingBytes: discard
  of rsBinaryOperator:
    let op = size.vBinaryOperator
    case op.operator
    of ioAdd: result = self.addSize(op.left[]).addSize(op.right[])
    of ioSubtract, ioMultiply, ioDivide, ioRemainder:
      result.calculations.add OffsetCalculation(
        left: Offset.fromSize(op.left[]), right: Offset.fromSize(op.right[]),
        operator: op.operator)

func addConstant*(self: Offset, constant: BigInt): Offset =
  result = self
  result.constant = self.constant + constant

func addConstant*(self: Offset, constant: int): Offset =
  self.addConstant(constant.initBigInt)

func superset(one, other: OrderedTable[VariableUsage, int]): bool

func greater(self, other: Offset): Confidence =
  ## Returns `true` if we can tell for certain this offset is greater than
  ## another one.
  # We can't easily tell if one calculation is greater than another, so
  # we can only be certain about one being greater if there are no calculations
  if self.constant > other.constant and self.calculations.len == 0 and
      other.calculations.len == 0 and superset(self.variables, other.variables):
    Certain
  else:
    Uncertain

func greaterEqual(self, other: Offset): Confidence =
  ## Returns `true` if we can tell for certain this offset is greater or equal
  ## to another one.
  # Like `greater`, we can only be certain if there are no calculations
  if self == other or (self.constant >= other.constant and self.calculations.len == 0 and
      other.calculations.len == 0 and superset(self.variables, other.variables)):
    Certain
  else:
    Uncertain

func different(self, other: Offset): Confidence =
  ## Returns `true` if we can tell for certain this offset is different from
  ## another one.
  self.greater(other).orElse(other.greater(self))

func isZero*(self: Offset): bool =
  self.constant == 0.initBigInt and self.variables.len == 0 and self.calculations.len == 0

func constantBits*(self: Offset): Option[BigInt] =
  ## If this offset has a constant size, returns its size in bits.
  if self.variables.len == 0 and self.calculations.len == 0: some(self.constant)
  else: none(BigInt)

func constantBytes*(self: Offset): Option[BigInt] =
  ## If this offset has a constant size that's a whole number of bytes,
  ## returns its size in bytes.
  let bits = self.constantBits
  if bits.isNone: return none(BigInt)
  if bits.get mod 8.initBigInt == 0.initBigInt: some(bits.get div 8.initBigInt)
  else: none(BigInt)

func referencedSegmentPatterns(self: Offset): seq[(string, ReadAction)] =
  for variableUsage in self.variables.keys:
    case variableUsage.kind
    of vuPatternSegment: result.add variableUsage.vPatternSegment
    of vuOutsideVariable: discard
  for calculation in self.calculations:
    result.add calculation.left.referencedSegmentPatterns
    result.add calculation.right.referencedSegmentPatterns

func superset(one, other: OrderedTable[VariableUsage, int]): bool =
  for key, otherOccurrences in other:
    let occurrences = one.getOrDefault(key, -1)
    if occurrences < 0 or occurrences < otherOccurrences:
      return false
  true

# -- Size and match tests -----------------------------------------------------------

func succeedsIfSucceeding(self: SizeTest, succeeding: SizeTest): Confidence =
  ## Tells us if this test is guaranteed to succeed given another test that
  ## we know has already succeeded.
  ## For example, ">= 5" is certainly going to succeed if ">= 6" has already
  ## succeeded.
  if succeeding.operator == soEqual and self.operator == soEqual and succeeding.size == self.size:
    Certain
  elif self.operator == soGreaterEqual:
    succeeding.size.greaterEqual(self.size)
  else:
    Uncertain

func failsIfFailing(self: SizeTest, failing: SizeTest): Confidence =
  ## Tells us if this test is guaranteed to fail given another test that
  ## we know has already failed.
  ## For example, ">= 5" is certainly going to fail if ">= 4" has already
  ## failed.
  if failing.operator == soGreaterEqual:
    self.size.greaterEqual(failing.size)
  elif self == failing:
    Certain
  else:
    Uncertain

func failsIfSucceeding(self: SizeTest, succeeding: SizeTest): Confidence =
  ## Tells us if this test is guaranteed to fail given another test that
  ## we know has already succeeded.
  ## For example, "= 1" is certainly going to fail if "= 2" has already
  ## succeeded.
  if succeeding.operator == soGreaterEqual and self.operator == soEqual:
    succeeding.size.greater(self.size)
  elif succeeding.operator == soEqual and self.operator == soGreaterEqual:
    self.size.greater(succeeding.size)
  elif succeeding.operator == soEqual and self.operator == soEqual:
    succeeding.size.different(self.size)
  else:
    Uncertain

type Interference = object
  interferingBitsAreEqual: bool
  firstEnclosesSecond: bool
  secondEnclosesFirst: bool

const MAX_BITS_INTERFERENCE = 65535
  ## `BitArrayMatchedValue::MAX_BITS_INTERFERENCE` (`u16::MAX`): this is an
  ## arbitrary limit beyond which interference _may_ no longer be done.
  ## This is necessary because people may write very silly segments like
  ## `<<0:9_007_199_254_740_992>>`, which would allocate around a wee petabyte
  ## of memory. Literal strings are already in memory, and thus ignore this limit.

func toInt(value: BigInt): Option[int] =
  ## `to_usize`: the value, when it is not negative and fits.
  if value < 0.initBigInt or value > high(int).initBigInt: none(int)
  else: some(toInt[int](value).get)

func bytesToBits(bytes: openArray[byte]): seq[bool] =
  ## `view_bits::<Msb0>()`: the most significant bit of each byte first.
  for b in bytes:
    for i in countdown(7, 0):
      result.add ((b shr i) and 1) == 1

func isLiteral*(self: BitArrayMatchedValue): bool =
  case self.kind
  of bmLiteralFloat, bmLiteralInt, bmLiteralString: true
  of bmVariable, bmDiscard: false
  of bmAssign: self.vAssign.value[].isLiteral

func constantBits(self: BitArrayMatchedValue): Option[seq[bool]] =
  ## If the matched value is a literal value for which we implement
  ## interference pruning, this returns the bits representing it to be used
  ## for interference.
  case self.kind
  of bmLiteralString: some(bytesToBits(self.vLiteralString.bytes))
  of bmAssign: self.vAssign.value[].constantBits
  of bmLiteralInt:
    if self.vLiteralInt.bits.ok: some(self.vLiteralInt.bits.bits) else: none(seq[bool])
  # TODO: We could also implement the interfering optimisation for
  # literal floats as well, but the usefulness is questionable
  of bmLiteralFloat, bmVariable, bmDiscard: none(seq[bool])

func rangeContains(one, other: (int, int)): bool =
  ## Returns true if the first (inclusive) range fully contains the other one.
  one[0] <= other[0] and other[0] <= one[1] and one[0] <= other[1] and other[1] <= one[1]

func interferingBits(self, other: MatchTest): Option[Interference] =
  ## If this match test interferes with the other one, this will return
  ## information about how they interfere. (Upstream's doc comment explains
  ## interference at length, with drawings: two reads of known literal bits,
  ## at known offsets, the second starting inside the first.)
  # The first requirement for interference is: `o1 <= o2`
  let fromOne = self.readAction.`from`.constantBits
  if fromOne.isNone: return
  let offsetOne = fromOne.get.toInt
  if offsetOne.isNone: return
  let fromOther = other.readAction.`from`.constantBits
  if fromOther.isNone: return
  let offsetOther = fromOther.get.toInt
  if offsetOther.isNone: return
  if offsetOne.get > offsetOther.get: return

  # The second requirement is that: `o1 + s1 > o2`
  let sizeOneBits = self.readAction.size.constantBits
  if sizeOneBits.isNone: return
  let sizeOne = sizeOneBits.get.toInt
  if sizeOne.isNone: return
  let sizeOtherBits = other.readAction.size.constantBits
  if sizeOtherBits.isNone: return
  let sizeOther = sizeOtherBits.get.toInt
  if sizeOther.isNone: return
  let (o1, o2, s1, s2) = (offsetOne.get, offsetOther.get, sizeOne.get, sizeOther.get)
  if o1 + s1 <= o2: return

  # At this point we know that both are interfering, so we compare the
  # overlapping slice of bits they're matching against.
  let bitsOne = self.value.constantBits
  if bitsOne.isNone: return
  let bitsOther = other.value.constantBits
  if bitsOther.isNone: return
  let stop = min(o2 + s2, o1 + s1)

  let rangeOne = (o1, o1 + s1)
  let rangeOther = (o2, o2 + s2)

  some(Interference(
    interferingBitsAreEqual: bitsOne.get[o2 - o1 ..< stop - o1] == bitsOther.get[0 ..< stop - o2],
    firstEnclosesSecond: rangeContains(rangeOne, rangeOther),
    secondEnclosesFirst: rangeContains(rangeOther, rangeOne)))

func isImpossibleSegment(
    self: BitArrayMatchedValue, readAction: ReadAction): Option[ImpossibleBitArraySegmentPattern] =
  ## If we can statically tell the segment will never match, this will return
  ## the reason why it can't match. Otherwise it returns `None`.
  case self.kind
  of bmAssign: self.vAssign.value[].isImpossibleSegment(readAction)
  of bmLiteralInt:
    let int = self.vLiteralInt
    if not int.bits.ok and int.bits.error.kind == ibUnrepresentable:
      some(ImpossibleBitArraySegmentPattern(
        kind: ibsUnrepresentableInteger,
        vUnrepresentableInteger: ImpossibleBitArraySegmentPatternUnrepresentableInteger(
          value: int.value, size: int.bits.error.vUnrepresentable.size,
          location: int.location, signed: readAction.signed)))
    else:
      none(ImpossibleBitArraySegmentPattern)
  of bmLiteralFloat, bmLiteralString, bmVariable, bmDiscard:
    none(ImpossibleBitArraySegmentPattern)

func checkingSameValue(self, other: BitArrayMatchedValue): bool =
  ## Returns true if the two `MatchedValue`s are matching for the exact same
  ## thing. Note how this doesn't automatically mean they will be matching
  ## for the exact same thing in a whole bit array pattern as they could be
  ## matching at different positions!
  if self.kind != other.kind: return false
  case self.kind
  # Ints need special care: they're carrying around information about
  # where they come from. But as for equality is concerned for the
  # pattern match compilation, they are considered equal as long as
  # the two values are equal, no matter where the values come from.
  of bmLiteralInt: self.vLiteralInt.value == other.vLiteralInt.value
  of bmLiteralFloat: self.vLiteralFloat == other.vLiteralFloat
  # Two literal string matches are the same if they match for the
  # same bytes. No matter the original starting string and encoding.
  of bmLiteralString: self.vLiteralString.bytes == other.vLiteralString.bytes
  of bmVariable: self.vVariable == other.vVariable
  of bmDiscard: true
  of bmAssign: self.vAssign.value[].checkingSameValue(other.vAssign.value[])

func isDiscard*(self: BitArrayMatchedValue): bool =
  self.kind == bmDiscard

# -- Bit array tests -------------------------------------------------------------------

func bindsOrDiscardsValue(self: BitArrayTest): bool =
  ## Whether this test binds the matched value to a name (a variable or an
  ## `as` assignment) or discards it, instead of checking it against
  ## something. When such a test is the first one of a pattern,
  ## `move_unconditional_patterns` can pop it into the branch's body, or
  ## rewrite an assignment into a test on the value it aliases.
  case self.kind
  of btMatch:
    let value = self.vMatch.value
    case value.kind
    of bmVariable, bmAssign, bmDiscard: true
    of bmLiteralString: value.vLiteralString.value.len == 0
    of bmLiteralFloat, bmLiteralInt: false
  of btSize, btCatchAllIsBytes, btReadSizeIsNotNegative, btSegmentIsFiniteFloat: false

func isDiscard(self: BitArrayTest): bool =
  self.kind == btMatch and self.vMatch.value.kind == bmDiscard

func referencedSegmentPatterns*(self: BitArrayTest): seq[(string, ReadAction)] =
  case self.kind
  of btReadSizeIsNotNegative:
    self.vReadSizeIsNotNegative.size.referencedSegmentPatterns(result)
  of btSize: result = self.vSize.size.referencedSegmentPatterns
  of btCatchAllIsBytes: result = self.vCatchAllIsBytes.sizeSoFar.referencedSegmentPatterns
  of btSegmentIsFiniteFloat, btMatch:
    let readAction =
      if self.kind == btMatch: self.vMatch.readAction
      else: self.vSegmentIsFiniteFloat.readAction
    result.add readAction.`from`.referencedSegmentPatterns
    readAction.size.referencedSegmentPatterns(result)

func equivalentTo(self, other: BitArrayTest): bool =
  ## Wether two bit array tests are equivalent, that is they are checking
  ## for the same thing.
  if self.kind != other.kind: return false
  case self.kind
  of btSize: self.vSize == other.vSize
  of btMatch:
    self.vMatch.value.checkingSameValue(other.vMatch.value) and
      self.vMatch.readAction == other.vMatch.readAction
  of btCatchAllIsBytes: self.vCatchAllIsBytes == other.vCatchAllIsBytes
  of btReadSizeIsNotNegative: self.vReadSizeIsNotNegative == other.vReadSizeIsNotNegative
  of btSegmentIsFiniteFloat: self.vSegmentIsFiniteFloat == other.vSegmentIsFiniteFloat

func succeedsIfSucceeding(self: BitArrayTest, succeeding: BitArrayTest): Confidence =
  ## Tells us if this test is guaranteed to succeed given another test that
  ## we know has already succeeded.
  if succeeding.equivalentTo(self): return Certain
  if succeeding.kind == btSize and self.kind == btSize:
    return self.vSize.succeedsIfSucceeding(succeeding.vSize)
  if succeeding.kind == btMatch and self.kind == btMatch:
    # This is example 2. in the doc comment of `interfering_bits`:
    # if the bits are the same and the second one is fully enclosed
    # in the first one, then the second one will succeed as well!
    let interference = succeeding.vMatch.interferingBits(self.vMatch)
    if interference.isSome and interference.get.interferingBitsAreEqual and
        interference.get.firstEnclosesSecond:
      return Certain
    return Uncertain
  # The tests are not comparable, we can't deduce any new information.
  Uncertain

func failsIfFailing(self: BitArrayTest, failing: BitArrayTest): Confidence =
  ## Tells us if this test is guaranteed to fail given another test that
  ## we know has already failed.
  if failing.equivalentTo(self): return Certain
  if failing.kind == btSize and self.kind == btSize:
    return self.vSize.failsIfFailing(failing.vSize)
  if failing.kind == btMatch and self.kind == btMatch:
    # This is example 3. in the doc comment of `interfering_bits`:
    # if the bits are the same and the second one is fully
    # enclosing the first one, then the second one will fail as
    # well!
    let interference = failing.vMatch.interferingBits(self.vMatch)
    if interference.isSome and interference.get.interferingBitsAreEqual and
        interference.get.secondEnclosesFirst:
      return Certain
    return Uncertain
  # The tests are not comparable, we can't deduce any new information.
  Uncertain

func failsIfSucceeding(self: BitArrayTest, succeeding: BitArrayTest): Confidence =
  ## Tells us if this test is guaranteed to fail given another test that
  ## we know has already succeeded.
  # This is an implementation of Table 6 (a) of the bit array pattern
  # matching paper linked at the top of this module's documentation!
  if succeeding.kind == btSize and self.kind == btSize:
    return self.vSize.failsIfSucceeding(succeeding.vSize)
  if succeeding.kind == btMatch and self.kind == btMatch:
    # This is example 1. in the doc comment of `interfering_bits`:
    # if the bits are the different and the first one is succeeding
    # then we know the second one will fail.
    let interference = succeeding.vMatch.interferingBits(self.vMatch)
    if interference.isSome and not interference.get.interferingBitsAreEqual:
      return Certain
    return Uncertain
  # The tests are not comparable, we can't deduce any new information.
  Uncertain
