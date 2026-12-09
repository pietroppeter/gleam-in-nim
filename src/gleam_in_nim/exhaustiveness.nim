## port-of: compiler-core/src/exhaustiveness.rs
## port-status: conformant
## (the types of the decision tree are in `exhaustiveness/in_tree.nim`, a `port-part-of` this file)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/exhaustiveness.rs.

## An implementation of the algorithm described in:
##
## - How to compile pattern matching, Jules Jacobs.
##   <https://julesjacobs.com/notes/patternmatching/patternmatching.pdf>
##
## - Efficient manipulation of binary data using pattern matching,
##   Per Gustafsson and Konstantinos Sagonas.
##   <https://user.it.uu.se/~kostis/Papers/JFP_06.pdf>
##
## - Compiling Pattern Matching to good Decision Trees, Luc Maranget.
##   <https://www.cs.tufts.edu/~nr/cs257/archive/luc-maranget/jun08.pdf>
##
## The first implementation of the decision tree was adapted from Yorick
## Peterse's implementation at
## <https://github.com/yorickpeterse/pattern-matching-in-rust>.
## Thank you Yorick!
##
## > This module comment (and all the following doc comments) are a rough
## > explanation. It's great to set some expectations on what to expect from
## > the following code and why the data looks the way it does.
## > If you want a more detailed explanation, the original paper is a lot more
## > detailed!
##
## A case to be compiled looks a bit different from the case expressions we're
## used to in Gleam: instead of having a variable to match on and a series of
## branches, a `CaseToCompile` is made up of a series of branches that can each
## contain multiple pattern checks. With a psedo-Gleam syntax, this is what it
## would look like:
##
## ```txt
## case {
##   a is Some, b is 1, c is _ -> todo
##   a is wibble -> todo
## }
## ```
##
## > You may wonder, why are we writing branches like this? Usually a case
## > expression matches on a single variable and each branch refers to it. For
## > example in gleam you'd write:
## >
## > ```gleam
## > case a {
## >   Some(_) -> todo
## >   None -> todo
## > }
## > ```
## >
## > In out representation that would turn into:
## >
## > ```txt
## > case {
## >   a is Some(_) -> todo
## >   a is None -> todo
## > }
## > ```
## >
## > This change makes it way easier to compile the pattern matching into a
## > decision tree, because now we can add multiple checks on different
## > variables in each branch.
##
## Starting from this data structure, we'll be splitting all the branches into
## a decision tree that can be used to perform exhaustiveness checking and code
## generation.
##
## In the port, the types of the decision tree are on the tree's side
## (`exhaustiveness/in_tree.nim`, included by `ast.nim`): import this module,
## or `ast`, to use them.

import ./typ
export typ

import std/[algorithm, deques, options, sequtils, sets, strutils, tables]
import ./[reinterpret, rust_debug, strings]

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
    self: CaseEnvironment, module, name: string): ptr TypeVariantConstructors {.base.} =
  ## Upstream returns a reference into the environment's tables, nil here for
  ## none: a copy cost a tenth of the check on large projects (decision 0021,
  ## the third way: the tables outlive the check of one `case`).
  nil

# -- Patterns -------------------------------------------------------------------

type
  # Upstream's `Pattern` is `pub`, but only this module uses it, and here its
  # names would clash with the patterns of the syntax tree: not exported.
  PatternId = distinct int
    ## `Id<Pattern>`: an index into the arena of patterns of one compiler.

  PatternKind = enum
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

  PatternInt = object of StructVariant
    intValue: BigInt
  PatternFloat = object of StructVariant
    floatValue: LiteralFloatValue
  PatternString = object of StructVariant
    value: string
  PatternStringPrefix = object of StructVariant
    prefix: string
    prefixName: Option[string]
    rest: PatternId
  PatternStringPrefixSlice = object of StructVariant
    restName: string
    prefix: string
  PatternAssign = object of StructVariant
    name: string
    pattern: PatternId
  PatternVariable = object of StructVariant
    name: string
  PatternTuple = object of StructVariant
    elements: seq[PatternId]
  PatternVariant = object of StructVariant
    index: int
    usedName: string
    name: string
    module: Option[string]
    fields: seq[PatternId]
  PatternNonEmptyList = object of StructVariant
    first: PatternId
    rest: PatternId
  PatternBitArray = object of StructVariant
    tests: Deque[BitArrayTest]

  Pattern = object
    ## A user defined pattern such as `Some((x, 10))`.
    ## This is a bit simpler than the full fledged `TypedPattern` used for code analysis
    ## and only focuses on the relevant bits needed to perform exhaustiveness checking
    ## and code generation.
    ##
    ## Using this simplified version of a pattern for the case compiler makes it a
    ## whole lot simpler and more efficient (patterns will have to be cloned, so
    ## we use an arena to allocate those and only store ids to make this operation
    ## extra cheap).
    case kind: PatternKind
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

# -- Runtime checks -----------------------------------------------------------------

func listType(innerType: Type): Type =
  ## `Type::list`.
  Type(kind: tpNamed, vNamed: TypeNamed(
    publicity: Publicity(kind: pbPublic), package: PRELUDE_PACKAGE_NAME,
    module: PRELUDE_MODULE_NAME, name: "List", arguments: @[innerType],
    inferredVariant: none(int)))

func checkKind*(self: RuntimeCheck): Option[RuntimeCheckKind] =
  ## `RuntimeCheck::kind`: the same check, without its variables.
  case self.kind
  of rcInt:
    some(RuntimeCheckKind(kind: rckInt, vInt: RuntimeCheckKindInt(intValue: self.vInt.intValue)))
  of rcFloat:
    some(RuntimeCheckKind(kind: rckFloat,
      vFloat: RuntimeCheckKindFloat(floatValue: self.vFloat.floatValue)))
  of rcString:
    some(RuntimeCheckKind(kind: rckString,
      vString: RuntimeCheckKindString(value: self.vString.value)))
  of rcStringPrefix:
    some(RuntimeCheckKind(kind: rckStringPrefix,
      vStringPrefix: RuntimeCheckKindStringPrefix(prefix: self.vStringPrefix.prefix)))
  of rcTuple:
    some(RuntimeCheckKind(kind: rckTuple, vTuple: RuntimeCheckKindTuple(size: self.vTuple.size)))
  of rcVariant:
    some(RuntimeCheckKind(kind: rckVariant,
      vVariant: RuntimeCheckKindVariant(index: self.vVariant.index)))
  of rcEmptyList: some(RuntimeCheckKind(kind: rckEmptyList))
  of rcNonEmptyList: some(RuntimeCheckKind(kind: rckNonEmptyList))
  of rcBitArray: none(RuntimeCheckKind)

func isIgnored*(self: RuntimeCheck): bool =
  self.kind == rcVariant and self.vVariant.match.kind == vmNeverExplicitlyMatchedOn

func referencedSegmentPatterns*(self: RuntimeCheck): seq[(string, ReadAction)] =
  ## Returns all the bit array segments referenced in this check.
  ## For each segment it returns its name and the read action used to access
  ## such segment.
  case self.kind
  of rcBitArray: self.vBitArray.test.referencedSegmentPatterns
  of rcInt, rcFloat, rcString, rcStringPrefix, rcTuple, rcVariant, rcNonEmptyList, rcEmptyList:
    @[]

func usedName*(self: VariantMatch): string =
  case self.kind
  of vmExplicitlyMatchedOn: self.vExplicitlyMatchedOn.usedName
  of vmNeverExplicitlyMatchedOn: self.vNeverExplicitlyMatchedOn.name

func variantName*(self: VariantMatch): string =
  case self.kind
  of vmExplicitlyMatchedOn: self.vExplicitlyMatchedOn.name
  of vmNeverExplicitlyMatchedOn: self.vNeverExplicitlyMatchedOn.name

func module*(self: VariantMatch): Option[string] =
  case self.kind
  of vmExplicitlyMatchedOn: self.vExplicitlyMatchedOn.module
  of vmNeverExplicitlyMatchedOn: none(string)

# -- Branch modes -----------------------------------------------------------------

type
  BranchModeKind = enum
    bmoInfinite ## This covers numbers, functions, variables, strings, and bitarrays.
    bmoTuple
    bmoList
    bmoNamedType

  BranchMode = object
    ## Different types need to be handled differently when compiling a case expression
    ## into a decision tree. There's some types that have infinite matching patterns
    ## (like ints, strings, ...) and thus will always need a fallback option.
    ##
    ## Other types, like custom types, only have a well defined and finite number
    ## of patterns that could match: when matching on a `Result` we know that we can
    ## only have an `Ok(_)` and an `Error(_)`, anything else would end up being a
    ## type error!
    ##
    ## So this enum is used to pick the correct strategy to compile a case that's
    ## performing a `PatternCheck` on a variable with a specific type.
    case kind: BranchModeKind
    of bmoInfinite: discard
    of bmoTuple: elements: seq[Type]
    of bmoList: innerType: Type
    of bmoNamedType:
      constructors: seq[TypeValueConstructor]
      inferredVariant: Option[int]

func branchingFactor(self: BranchMode): int =
  ## Returns a heuristic estimate of the branching factor.
  ##
  ## This value is used by the pivot-selection to prefer splits
  ## with fewer branches, which tends to produce smaller and shallower
  ## decision trees.
  case self.kind
  of bmoInfinite: high(int)
  of bmoTuple: self.elements.len
  of bmoList: 2
  of bmoNamedType: self.constructors.len

func isInfinite(self: BranchMode): bool = self.kind == bmoInfinite

proc specialiseConstructors(
    constructors: TypeVariantConstructors, typeArguments: seq[Type],
    currentModule, typeModule: string): seq[TypeValueConstructor]

proc branchMode(self: Variable, env: CaseEnvironment): BranchMode =
  let t = collapseLinks(self.typ)
  case t.kind
  of tpFn, tpVar: BranchMode(kind: bmoInfinite)
  of tpTuple: BranchMode(kind: bmoTuple, elements: t.vTuple.elements)
  of tpNamed:
    let named = t.vNamed
    if isPreludeModule(named.module) and
        named.name in ["Int", "Float", "BitArray", "String"]:
      BranchMode(kind: bmoInfinite)
    elif isPreludeModule(named.module) and named.name == "List":
      doAssert named.arguments.len > 0, "list has a type argument"
      BranchMode(kind: bmoList, innerType: named.arguments[0])
    else:
      let constructors = env.getConstructorsForType(named.module, named.name)
      doAssert constructors != nil, "Custom type variants must exist"
      BranchMode(
        kind: bmoNamedType,
        constructors: specialiseConstructors(
          constructors[], named.arguments, env.currentModule, named.module),
        inferredVariant: named.inferredVariant)

# -- The compiler ---------------------------------------------------------------------

type
  Diagnostics* = object
    ## A type for storing diagnostics produced by the decision tree compiler.
    missing*: bool
      ## A flag indicating the match is missing one or more pattern.
    reachable*: HashSet[(int, int)]
      ## The patterns that are reachable. If a pattern isn't in this list it
      ## means it is redundant.
      ## Each entry is a pair of indices: The index of the clause the pattern
      ## belongs to, followed by the index of the pattern itself within the
      ## clause. For example, in this case expression:
      ## ```gleam
      ## case x {
      ##   1 -> todo
      ##   2 | 3 -> todo
      ##   _ -> todo
      ## }
      ## ```
      ## The `3` pattern would be `(1, 1)`, because it is the second pattern of
      ## the second clause, and both are zero-indexed.
    matchImpossibleVariants*: HashSet[(int, int)]
      ## Patterns which match on variants of a type which the compiler
      ## can tell will never be present, due to variant inference.
      ## See `reachable` for an explanation of its structure.
    matchImpossibleSegments*: Table[(int, int), seq[ImpossibleBitArraySegmentPattern]]
      ## Patterns that are matching on bit array segments the compiler can tell
      ## for sure will never match.

  Compiler = object
    ## The `case` compiler itself (shocking, I know).
    environment: CaseEnvironment
    patterns: seq[Pattern]
    variableId: int
    diagnostics: Diagnostics

  Branch = object
    ## A single branch composing a `case` expression to be compiled into a decision
    ## tree.
    ##
    ## As shown in the module documentation, branches are a bit different from the
    ## usual branches we see in Gleam's case expressions. Each branch can perform
    ## multiple checks (each on a different variable, which appears in the check
    ## itself!):
    ##
    ## ```txt
    ## a is Some, b is 1 if condition -> todo
    ## ─┬───────  ─┬──── ─┬──────────    ─┬──
    ##  │          │      │               ╰── body: an arbitrary expression
    ##  │          │      ╰── guard: an additional boolean condition
    ##  ╰──────────┴── checks: check that a variable matches with a pattern
    ## ─┬────────────────────────────────────
    ##  ╰── branch: one of the branches making up a pattern matching expression
    ## ```
    ##
    ## As shown here a branch can also optionally include a guard with a boolean
    ## condition and is followed by a body that is to be executed if all the checks
    ## match (and the guard evaluates to true).
    clauseIndex: int
      ## Each branch is identified by a numeric index, so we can nicely
      ## report errors once we find something's wrong with a branch.
    alternativeIndex: int
      ## Each alternative pattern in an alternative pattern matching (e.g.
      ## `one | two | three -> todo`) gets turned into its own branch in this
      ## internal representation. So we also keep track of the index of the
      ## alternative this comes from (0 being the first one and so on...)
    checks: seq[PatternCheck]
    hasGuard: bool
    body: Body

proc newCompiler(environment: CaseEnvironment, variableId: int, patterns: seq[Pattern]): Compiler =
  Compiler(environment: environment, patterns: patterns, variableId: variableId)

proc pattern(self: var Compiler, patternId: PatternId): var Pattern =
  doAssert int(patternId) < self.patterns.len, "unknown pattern id"
  self.patterns[int(patternId)]

proc alloc(self: var Compiler, pattern: Pattern): PatternId =
  ## `Arena::alloc`.
  self.patterns.add pattern
  PatternId(self.patterns.len - 1)

proc freshVariable(self: var Compiler, typ: Type): Variable =
  ## Returns a new fresh variable (i.e. guaranteed to have a unique `variable_id`)
  ## with the given type.
  result = Variable(id: self.variableId, typ: typ)
  inc self.variableId

proc stringPattern(self: var Compiler, value: string): PatternId =
  ## Allocates a new `StringPattern` with the given value.
  self.alloc(Pattern(kind: ptString, vString: PatternString(value: value)))

proc bitArrayPattern(self: var Compiler, tests: Deque[BitArrayTest]): PatternId =
  self.alloc(Pattern(kind: ptBitArray, vBitArray: PatternBitArray(tests: tests)))

proc stringPrefixPattern(self: var Compiler, prefix: string, rest: PatternId): PatternId =
  ## Allocates a new `StringPrefix` pattern with the given prefix and pattern
  ## for the rest of the string.
  self.alloc(Pattern(kind: ptStringPrefix,
    vStringPrefix: PatternStringPrefix(prefix: prefix, prefixName: none(string), rest: rest)))

# -- Bodies and branches ---------------------------------------------------------------

func assignLiteralString(self: var Body, variable, value: string) =
  self.bindings.add (variable, BoundValue(kind: bdvLiteralString, vLiteralString: value))

func assignStringSlice(self: var Body, variable: string, subject: Variable, prefix: string) =
  self.bindings.add (variable, BoundValue(kind: bdvStringSlice,
    vStringSlice: BoundValueStringSlice(subject: subject, prefix: prefix)))

func assignBitArraySlice(self: var Body, segmentName: string, bitArray: Variable, value: ReadAction) =
  self.bindings.add (segmentName, BoundValue(kind: bdvBitArraySlice,
    vBitArraySlice: BoundValueBitArraySlice(bitArray: bitArray, readAction: value)))

func assignSegmentConstantValue(self: var Body, name: string, value: BitArrayMatchedValue) =
  let bound =
    case value.kind
    of bmLiteralFloat: BoundValue(kind: bdvLiteralFloat, vLiteralFloat: value.vLiteralFloat)
    of bmLiteralInt: BoundValue(kind: bdvLiteralInt, vLiteralInt: value.vLiteralInt.value)
    of bmLiteralString:
      BoundValue(kind: bdvLiteralString, vLiteralString: value.vLiteralString.value)
    of bmVariable, bmDiscard, bmAssign:
      raiseAssert "aliased non constant value: " & $value.kind
  self.bindings.add (name, bound)

func newBranch(clauseIndex, alternativeIndex: int, checks: seq[PatternCheck], hasGuard: bool): Branch =
  Branch(clauseIndex: clauseIndex, alternativeIndex: alternativeIndex, checks: checks,
    hasGuard: hasGuard, body: newBody(clauseIndex))

func popCheckOnVar(self: var Branch, `var`: Variable): Option[PatternCheck] =
  ## Removes and returns a `PatternCheck` on the given variable from this
  ## branch.
  for index, check in self.checks:
    if check.`var` == `var`:
      result = some(check)
      self.checks.delete(index)
      return

func addCheck(self: var Branch, check: PatternCheck) =
  self.checks.add check

proc moveUnconditionalPatterns(self: var Branch, compiler: var Compiler) =
  ## To simplify compiling the pattern we can get rid of all catch-all
  ## patterns that are guaranteed to match by turning those into assignments.
  ## (Upstream's doc comment walks through an example: `a is otherwise`
  ## becomes `let otherwise = a` at the top of the body, and a branch with no
  ## checks left always matches.)
  var kept: seq[PatternCheck]
  for check in self.checks.mitems:
    var keep = true
    block loop:
      while true:
        let patternId = check.pattern
        # Read in place: a `let` would copy the pattern on every turn.
        template current: untyped = compiler.pattern(patternId)
        case current.kind
        # Variable patterns always match, so we move those to the body
        # and remove them from the branch's checks.
        of ptVariable:
          self.body.assign(current.vVariable.name, check.`var`)
          keep = false
          break loop
        # A discard pattern always matches, but since the value is not
        # used we can just remove it without even adding an assignment
        # to the body!
        of ptDiscard:
          keep = false
          break loop
        # Assigns are kind of special: they get turned into assignments
        # (shocking) but then we can't discard the pattern they wrap.
        # So we replace the assignment pattern with the one it's wrapping
        # and try again.
        of ptAssign:
          self.body.assign(current.vAssign.name, check.`var`)
          check.pattern = current.vAssign.pattern
        # There's a special case of assignments when it comes to string
        # prefix patterns. We can give a name to a literal prefix like this:
        # `"0" as digit <> rest`.
        # We also want to move this special case of an assignment to the
        # branch body!
        of ptStringPrefix:
          let prefixPattern = current.vStringPrefix
          if prefixPattern.prefixName.isNone:
            break loop
          # Move the literal prefix assignment to this branch's
          # body and give its check a pattern without the assignment.
          # Other branches still use the original shared pattern.
          check.pattern = compiler.stringPrefixPattern(prefixPattern.prefix, prefixPattern.rest)
          self.body.assignLiteralString(prefixPattern.prefixName.get, prefixPattern.prefix)
          break loop
        # There's a special case of assignments when it comes to bit
        # array patterns. We can give a name to one slice of the array and
        # bind it to a variable to be used by later steps of the pattern
        # like this: `<<len, payload:size(len)>>` (here we're binding
        # two variables! `len` and `payload`).
        #
        # This kind of slicing will always match if it's not guarded by
        # any size test, so if we find a `ReadAction` that is the first
        # test to perform in a bit array pattern we know it's always
        # going to match and can be safely moved into the branch's body.
        of ptBitArray:
          # Most patterns start with a test we can't move into the
          # body, like a size check. There's nothing to pop in that
          # case, so we leave the shared pattern alone rather than
          # copying it into an identical one.
          template tests0: untyped = current.vBitArray.tests  # copied below only if needed
          if not (tests0.len == 0 or tests0[0].bindsOrDiscardsValue):
            break loop

          # Patterns live in an arena shared by every branch, and
          # splitting can leave several branches pointing at this
          # one. Popping the unconditional tests out would bind
          # them only in the branch that happens to be compiled
          # first, so work on a copy and give this branch's check
          # a pattern of its own.
          var tests = tests0
          var keepPattern: bool
          while true:
            if tests.len == 0:
              # If a bit array pattern has no tests then it's always
              # going to match, no matter what. We just remove it.
              keepPattern = false
              break
            let test = tests[0]
            if test.kind == btMatch and test.vMatch.value.kind == bmVariable:
              self.body.assignBitArraySlice(
                test.vMatch.value.vVariable, check.`var`, test.vMatch.readAction)
              discard tests.popFirst
            elif test.kind == btMatch and test.vMatch.value.kind == bmAssign and
                test.vMatch.value.vAssign.value[].isDiscard:
              # If we have `_ as a` we treat that as a regular variable
              # assignment.
              tests[0] = BitArrayTest(kind: btMatch, vMatch: MatchTest(
                value: BitArrayMatchedValue(kind: bmVariable, vVariable: test.vMatch.value.vAssign.name),
                readAction: test.vMatch.readAction))
            elif test.kind == btMatch and test.vMatch.value.kind == bmAssign:
              # Just like regular assigns, those patterns are unrefutable
              # and will become assignments in the branch's body.
              let assign = test.vMatch.value.vAssign
              self.body.assignSegmentConstantValue(assign.name, assign.value[])
              # We will still need to check the aliased value!
              tests[0] = BitArrayTest(kind: btMatch, vMatch: MatchTest(
                value: assign.value[], readAction: test.vMatch.readAction))
            elif test.kind == btMatch and test.vMatch.value.kind == bmLiteralString and
                test.vMatch.value.vLiteralString.value.len == 0:
              # An empty string always matches so there is no test to perform.
              discard tests.popFirst
            elif test.isDiscard:
              # Discards are removed directly without even binding them
              # in the branch's body.
              discard tests.popFirst
            else:
              # Otherwise there's no unconditional test to pop, we
              # keep the pattern without changing it.
              keepPattern = true
              break

          if not keepPattern:
            keep = false
            break loop
          check.pattern = compiler.bitArrayPattern(tests)
          break loop

        # The pattern binds the rest of the string to a slice of the
        # subject and nothing else. Splitting only ever builds it from
        # a `StringPrefix` whose prefix name the case above has already
        # bound in the body, so no name is left to bind here.
        of ptStringPrefixSlice:
          self.body.assignStringSlice(
            # Patterns live in an arena shared by every branch, so the
            # rest name is cloned rather than taken out of it.
            current.vStringPrefixSlice.restName, check.`var`, current.vStringPrefixSlice.prefix)
          keep = false
          break loop

        # All other patterns are not unconditional, so we just keep them.
        of ptInt, ptFloat, ptString, ptTuple, ptVariant, ptNonEmptyList, ptEmptyList:
          break loop
    if keep:
      kept.add check
  self.checks = kept

# -- What a pattern says about runtime checks ------------------------------------------

func toRuntimeCheckKind(self: Pattern): Option[RuntimeCheckKind] =
  ## Each pattern (with a couple exceptions) can be turned into a
  ## simpler `RuntimeCheck`: that is a check that can be performed at runtime
  ## to make sure a `PatternCheck` can succeed on a specific value.
  case self.kind
  # These patterns are unconditional: they will always match and be moved
  # out of a branch's checks. So there's no corresponding runtime check
  # we can perform for them.
  of ptDiscard, ptVariable, ptAssign, ptStringPrefixSlice: none(RuntimeCheckKind)
  of ptInt:
    some(RuntimeCheckKind(kind: rckInt, vInt: RuntimeCheckKindInt(intValue: self.vInt.intValue)))
  of ptFloat:
    some(RuntimeCheckKind(kind: rckFloat,
      vFloat: RuntimeCheckKindFloat(floatValue: self.vFloat.floatValue)))
  of ptString:
    some(RuntimeCheckKind(kind: rckString,
      vString: RuntimeCheckKindString(value: self.vString.value)))
  of ptStringPrefix:
    some(RuntimeCheckKind(kind: rckStringPrefix,
      vStringPrefix: RuntimeCheckKindStringPrefix(prefix: self.vStringPrefix.prefix)))
  of ptTuple:
    some(RuntimeCheckKind(kind: rckTuple,
      vTuple: RuntimeCheckKindTuple(size: self.vTuple.elements.len)))
  of ptVariant:
    some(RuntimeCheckKind(kind: rckVariant,
      vVariant: RuntimeCheckKindVariant(index: self.vVariant.index)))
  of ptNonEmptyList: some(RuntimeCheckKind(kind: rckNonEmptyList))
  of ptEmptyList: some(RuntimeCheckKind(kind: rckEmptyList))
  # Bit arrays have no corresponding kind as they're dealt with in a
  # completely different way.
  of ptBitArray: none(RuntimeCheckKind)

func isMatchingOnUnreachableVariant(self: Pattern, branchMode: BranchMode): bool =
  self.kind == ptVariant and branchMode.kind == bmoNamedType and
    branchMode.inferredVariant.isSome and self.vVariant.index != branchMode.inferredVariant.get

func isMatchingOnImpossibleSegment(self: Pattern): Option[seq[ImpossibleBitArraySegmentPattern]] =
  case self.kind
  of ptBitArray:
    var impossibleSegments: seq[ImpossibleBitArraySegmentPattern]
    for test in self.vBitArray.tests:
      case test.kind
      of btSize, btCatchAllIsBytes, btReadSizeIsNotNegative, btSegmentIsFiniteFloat: discard
      of btMatch:
        let impossible = test.vMatch.value.isImpossibleSegment(test.vMatch.readAction)
        if impossible.isSome: impossibleSegments.add impossible.get
    if impossibleSegments.len == 0: none(seq[ImpossibleBitArraySegmentPattern])
    else: some(impossibleSegments)
  of ptDiscard, ptInt, ptFloat, ptString, ptStringPrefix, ptStringPrefixSlice, ptAssign,
      ptVariable, ptTuple, ptVariant, ptNonEmptyList, ptEmptyList:
    none(seq[ImpossibleBitArraySegmentPattern])

# -- Choosing what to check first -------------------------------------------------------

proc findPivotCheck(firstBranch: Branch, branches: Deque[Branch], env: CaseEnvironment): Option[PatternCheck] =
  ## Returns a pattern check from `first_branch` to be used as a pivot to split all
  ## the `branches`.
  # To try and minimise code duplication, we use the following heuristic: we
  # choose the check matching on the variable that is referenced the most
  # across all checks in all branches.
  var varReferences = initTable[int, int]()
  for branch in branches:
    for check in branch.checks:
      if check.`var`.id in varReferences: inc varReferences[check.`var`.id]
      else: varReferences[check.`var`.id] = 0

  # We want to picke the variable that has the smallest branching factor
  # possible, this tends to yield smaller, shallower decision trees.
  # So, for example, we will pick a list (branching factor of 2 `[]` and
  # `[_, ..]`) over an integer (infinitely many choices).
  #
  # In case two variables are tied we break the tie by choosing the subject
  # that appears in the most clauses (i.e. a test that will pay off for more
  # rows).
  #
  # Both parts mirror standard guidance for good match trees (small branching
  # factor; prioritize columns that are widely useful):
  # https://www.cs.tufts.edu/~nr/cs257/archive/luc-maranget/jun08.pdf
  var best: (int, int)
  for check in firstBranch.checks:
    let branchingFactor = check.`var`.branchMode(env).branchingFactor
    let references = varReferences.getOrDefault(check.`var`.id, 0)
    # Notice how we're using `-references`: we want to favour the one
    # that has the most references, so the one were `-references` is
    # the smallest.
    let key = (branchingFactor, -references)
    # `min_by_key` keeps the first of equal keys.
    if result.isNone or key < best:
      best = key
      result = some(check)

# -- The constructors of a custom type, specialised -------------------------------------

type ConstructorSpecialiser = object
  specialisedTypes: Table[uint64, Type]

proc specialiseType(self: ConstructorSpecialiser, typ: Type): Type

proc specialiseVar(self: ConstructorSpecialiser, typ: TypeVar): TypeVar =
  case typ.kind
  of tvUnbound: TypeVar(kind: tvUnbound, vUnbound: TypeVarUnbound(id: typ.vUnbound.id))
  of tvLink: TypeVar(kind: tvLink, vLink: TypeVarLink(typ: self.specialiseType(typ.vLink.typ)))
  of tvGeneric:
    if typ.vGeneric.id in self.specialisedTypes:
      TypeVar(kind: tvLink, vLink: TypeVarLink(typ: self.specialisedTypes[typ.vGeneric.id]))
    else:
      TypeVar(kind: tvGeneric, vGeneric: TypeVarGeneric(id: typ.vGeneric.id))

func hasNoVariables(typ: Type): bool =
  ## Whether `typ` holds no type variable (the return type of a function
  ## aside, which `specialiseType` keeps as it is).
  case typ.kind
  of tpNamed:
    for argument in typ.vNamed.arguments:
      if not argument.hasNoVariables: return false
    true
  of tpFn:
    for argument in typ.vFn.arguments:
      if not argument.hasNoVariables: return false
    true
  of tpVar: false
  of tpTuple:
    for element in typ.vTuple.elements:
      if not element.hasNoVariables: return false
    true

proc specialiseType(self: ConstructorSpecialiser, typ: Type): Type =
  # Upstream builds a new `Arc` for every type. One without variables comes
  # out the same and is never changed (only variables are): shared here.
  if typ.hasNoVariables:
    return typ
  case typ.kind
  of tpNamed:
    var arguments: seq[Type]
    for argument in typ.vNamed.arguments: arguments.add self.specialiseType(argument)
    Type(kind: tpNamed, vNamed: TypeNamed(
      publicity: typ.vNamed.publicity, package: typ.vNamed.package, module: typ.vNamed.module,
      name: typ.vNamed.name, arguments: arguments, inferredVariant: typ.vNamed.inferredVariant))
  of tpFn:
    var arguments: seq[Type]
    for argument in typ.vFn.arguments: arguments.add self.specialiseType(argument)
    # Upstream leaves the return type as it is.
    Type(kind: tpFn, vFn: TypeFn(arguments: arguments, returns: typ.vFn.returns))
  of tpVar:
    Type(kind: tpVar, vVar: TypeVarFields(typ: self.specialiseVar(typ.vVar.typ)))
  of tpTuple:
    var elements: seq[Type]
    for element in typ.vTuple.elements: elements.add self.specialiseType(element)
    Type(kind: tpTuple, vTuple: TypeTuple(elements: elements))

proc specialiseTypeValueConstructor(self: ConstructorSpecialiser, v: TypeValueConstructor): TypeValueConstructor =
  var parameters: seq[TypeValueConstructorField]
  for p in v.parameters:
    parameters.add TypeValueConstructorField(
      typ: self.specialiseType(p.typ), label: p.label, documentation: p.documentation)
  TypeValueConstructor(name: v.name, parameters: parameters, documentation: v.documentation,
    deprecation: v.deprecation)

proc specialiseConstructors(
    constructors: TypeVariantConstructors, typeArguments: seq[Type],
    currentModule, typeModule: string): seq[TypeValueConstructor] =
  # If the type is opaque and we are not in the definition module of
  # that type, we don't have access to any constructors so we treat
  # it the same as an external type.
  if constructors.opaque == opOpaque and currentModule != typeModule:
    return @[]
  var specialiser: ConstructorSpecialiser
  for i in 0 ..< min(constructors.typeParametersIds.len, typeArguments.len):
    # `collect` into a `HashMap`: a later duplicate key wins.
    specialiser.specialisedTypes[constructors.typeParametersIds[i]] = typeArguments[i]
  for v in constructors.variants:
    result.add specialiser.specialiseTypeValueConstructor(v)

# -- Splitting branches ------------------------------------------------------------------

type
  PrefixTrie = object
    ## Upstream's `radix_trie::Trie<String, usize>`, for what the splitter
    ## asks of it: an entry by its key, the longest key that is a prefix of a
    ## string, and every key that starts with a string, in the trie's order
    ## (the order of the keys' bytes).
    entries: Table[string, int]

  BranchSplitter = object
    ## A handy data structure we use to split branches in different possible paths
    ## based on a check.
    choices: seq[(RuntimeCheck, Deque[Branch])]
    fallback: Deque[Branch]
    indices: Table[RuntimeCheckKind, int]
      ## This is used to allow quickly looking up a choice in the `choices`
      ## vector, without loosing track of the checks' order.
    prefixIndices: PrefixTrie
      ## This is used to store the indices of just the prefix checks as they have
      ## different rules from the other `RuntimeCheckKinds` whose indices are
      ## instead stored in the `indices` field, or in `literal_indices` in the
      ## case of exact strings.
      ## We discuss this in more detail in the `check_overlaps` function!
    literalIndices: PrefixTrie
      ## The indices of the exact string literal choices, keyed by the literal
      ## itself. A prefix check overlaps with every literal starting with it, so
      ## we need to look those up by prefix and not just by exact value the way
      ## `indices` does.

  CheckOverlaps = object
    ## Describes how a branch's runtime check relates to the choices discovered so
    ## far when splitting branches.
    overlapping: seq[int]
      ## The indices of the existing choices this branch is relevant to and so
      ## must be added to
    needsNewChoice: bool
      ## Whether the check also needs to become a new choice of its own. A new choice is a
      ## fresh branch of the decision tree, carrying its own runtime check.
      ## For example, suppose `"wib" <> _` is reached after `"wibble" <> _` is already a
      ## choice. A string can start with `"wib"` without starting with `"wibble"`
      ## (for example `"wibz"`), so `"wib"` is not subsumed and needs its own choice to
      ## match those values. With the order reversed, `"wibble"` would route through
      ## the existing `"wib"` choice and need no choice of its own.

func insert(self: var PrefixTrie, key: string, index: int) =
  self.entries[key] = index

func get(self: PrefixTrie, key: string): Option[int] =
  if key in self.entries: some(self.entries[key]) else: none(int)

func getAncestor(self: PrefixTrie, key: string): Option[string] =
  ## The longest key of the trie that `key` starts with (`key` itself
  ## included).
  for length in countdown(key.len, 0):
    if key[0 ..< length] in self.entries:
      return some(key[0 ..< length])

func startingWith(self: PrefixTrie, prefix: string): seq[(string, int)] =
  ## Every entry whose key starts with `prefix`, in the order of the keys.
  for key, index in self.entries:
    if key.startsWith(prefix): result.add (key, index)
  result.sort(proc(a, b: (string, int)): int = cmp(a[0], b[0]))

func overlapCandidates(trie: PrefixTrie, key: string): seq[(string, int)] =
  ## `trie.get_ancestor(key)` and every entry under it.
  let ancestor = trie.getAncestor(key)
  if ancestor.isSome: trie.startingWith(ancestor.get) else: @[]

func descendantCandidates(trie: PrefixTrie, key: string): seq[(string, int)] =
  ## `trie.get_raw_descendant(key)` and every entry under it. Upstream then
  ## keeps the keys that start with `key`; the raw descendant may hold others.
  trie.startingWith(key)

func fromChecks(_: typedesc[BranchSplitter], checks: sink seq[RuntimeCheck]): BranchSplitter =
  ## Creates a new splitter with the given starting checks.
  var checks = checks
  for index in 0 ..< checks.len:
    let kind = checks[index].checkKind
    if kind.isNone: continue
    result.indices[kind.get] = index
    result.choices.add (move checks[index], initDeque[Branch]())

func addFallbackBranch(self: var BranchSplitter, branch: sink Branch) =
  ## Add a fallback branch: this is a branch that is relevant to all possible
  ## paths as it could still run, no matter the result of any of the `Check`s
  ## we've stored!
  for choice in self.choices.mitems:
    choice[1].addLast branch
  self.fallback.addLast branch

func saveIndexOfNewChoice(self: var BranchSplitter, kind: RuntimeCheckKind) =
  let index = self.choices.len
  case kind.kind
  of rckInt, rckFloat, rckTuple, rckVariant, rckEmptyList, rckNonEmptyList:
    self.indices[kind] = index
  # An exact literal is looked up both by its exact value, to find an
  # identical check, and by any prefix it starts with, so a prefix
  # check can find every literal it overlaps with. The literal trie
  # answers both.
  of rckString: self.literalIndices.insert(kind.vString.value, index)
  of rckStringPrefix: self.prefixIndices.insert(kind.vStringPrefix.prefix, index)

func overlappingStringLiterals(self: BranchSplitter, prefix: string): seq[int] =
  ## The indices of the choices for exact string literals that start with the
  ## given prefix.
  for (literal, index) in descendantCandidates(self.literalIndices, prefix):
    if literal.startsWith(prefix): result.add index

func checkOverlaps(self: BranchSplitter, kind: RuntimeCheckKind): CheckOverlaps =
  case kind.kind
  # All these checks will only overlap with a check that is exactly the
  # same, so we just look up their index in the `indices` map using the
  # kind as the lookup. An identical existing choice fully subsumes this
  # one, so we only need a new choice when there isn't one already.
  of rckInt, rckFloat, rckTuple, rckVariant, rckEmptyList, rckNonEmptyList:
    var overlapping: seq[int]
    if kind in self.indices: overlapping.add self.indices[kind]
    CheckOverlaps(overlapping: overlapping, needsNewChoice: overlapping.len == 0)

  # String patterns are a bit more tricky as they might end up overlapping
  # even if they're not exactly the same kind of check! (Upstream's comment
  # has the example: `"wibbler" <> rest` cannot match if `"wibble" <> rest`
  # doesn't.) So when we find a `String`/`StringPrefix` pattern we look for
  # a prefix among the ones we have discovered so far that could match with
  # it.
  of rckStringPrefix:
    let value = kind.vStringPrefix.prefix
    # A prefix pattern overlaps with any of its own prefixes, and also with a
    # longer prefix it is itself a prefix of: once that longer prefix matched,
    # this shorter one is guaranteed to match too, so control has to be able
    # to fall through to it if the longer prefix's branch then fails.
    #
    # The same goes for exact string literals that start with this
    # prefix: `"a" <> _` still matches a string we've checked is `"ab"`.
    let literals = self.overlappingStringLiterals(value)
    var overlapping: seq[int]
    if self.prefixIndices.getAncestor(value).isSome:
      # One of `value`'s own (shorter) prefixes is already a choice. Any
      # value that could match `value` is routed into that choice first, so
      # `value` doesn't need its own. It just joins that choice, along
      # with any longer prefixes nested under it that control could fall
      # through from.
      for (prefix, index) in overlapCandidates(self.prefixIndices, value):
        # An ancestor (or the prefix itself) always belongs in that
        # choice as `value` extends it. A longer prefix belongs in it
        # as a fall-through target. Anything else is unrelated.
        if value.startsWith(prefix) or prefix.startsWith(value):
          overlapping.add index
      overlapping.add literals
      CheckOverlaps(overlapping: overlapping, needsNewChoice: false)
    else:
      # No shorter prefix of `value` is a choice yet, so `value` needs its
      # own choice to match values outside any longer prefixes. It is also
      # added to each of those longer prefixes as a fall-through target,
      # for when one of them matches but its branch then fails.
      for (prefix, index) in descendantCandidates(self.prefixIndices, value):
        if prefix.startsWith(value): overlapping.add index
      overlapping.add literals
      CheckOverlaps(overlapping: overlapping, needsNewChoice: true)

  # Strings are almost exactly the same, except they could also have an exact
  # match with other string patterns. So a string pattern could overlap with
  # another string pattern (if they're matching on the same value), or with
  # one or more string prefix patterns with a matching prefix.
  of rckString:
    let value = kind.vString.value
    # Unlike a prefix pattern, an exact literal can only overlap with one of
    # its own prefixes. A longer prefix can never match an exact literal (the
    # literal is too short), so we leave those out.
    var overlapping: seq[int]
    let firstIndex = self.literalIndices.get(value)
    if firstIndex.isSome: overlapping.add firstIndex.get
    for (prefix, index) in overlapCandidates(self.prefixIndices, value):
      if value.startsWith(prefix): overlapping.add index
    CheckOverlaps(overlapping: overlapping, needsNewChoice: overlapping.len == 0)

# -- The compiler's work --------------------------------------------------------------------

proc markAsReached(self: var Compiler, branch: Branch) =
  self.diagnostics.reachable.incl (branch.clauseIndex, branch.alternativeIndex)

proc markAsMatchingImpossibleVariant(self: var Compiler, branch: Branch) =
  self.diagnostics.reachable.excl (branch.clauseIndex, branch.alternativeIndex)
  self.diagnostics.matchImpossibleVariants.incl (branch.clauseIndex, branch.alternativeIndex)

proc markAsMatchingImpossibleSegment(
    self: var Compiler, branch: Branch, segments: seq[ImpossibleBitArraySegmentPattern]) =
  self.diagnostics.reachable.excl (branch.clauseIndex, branch.alternativeIndex)
  self.diagnostics.matchImpossibleSegments[(branch.clauseIndex, branch.alternativeIndex)] = segments

proc isVariantCheck(self: var Compiler, index: int, constructor: TypeValueConstructor): RuntimeCheck =
  ## Builds an `IsVariant` runtime check, coming up with new fresh variable names
  ## for its arguments.
  var labels = initOrderedTable[int, string]()
  for i in 0 ..< constructor.parameters.len:  # `pairs` would copy each parameter
    template parameter: untyped = constructor.parameters[i]
    if parameter.label.isSome: labels[i] = parameter.label.get
  var fields: seq[Variable]
  for parameter in constructor.parameters:
    fields.add self.freshVariable(parameter.typ)
  RuntimeCheck(kind: rcVariant, vVariant: RuntimeCheckVariant(
    index: index,
    match: VariantMatch(kind: vmNeverExplicitlyMatchedOn,
      vNeverExplicitlyMatchedOn: VariantMatchNeverExplicitlyMatchedOn(name: constructor.name)),
    labels: labels,
    fields: fields))

proc isListCheck(self: var Compiler, innerType: Type): RuntimeCheck =
  ## Builds an `IsNonEmptyList` runtime check, coming up with fresh variable
  ## names for its arguments.
  let first = self.freshVariable(innerType)
  let rest = self.freshVariable(listType(innerType))
  RuntimeCheck(kind: rcNonEmptyList, vNonEmptyList: RuntimeCheckNonEmptyList(first: first, rest: rest))

proc isTupleCheck(self: var Compiler, elements: seq[Type]): RuntimeCheck =
  ## Builds an `IsTuple` runtime check, coming up with fresh variable
  ## names for its arguments.
  var variables: seq[Variable]
  for typ in elements: variables.add self.freshVariable(typ)
  RuntimeCheck(kind: rcTuple, vTuple: RuntimeCheckTuple(size: elements.len, elements: variables))

proc freshRuntimeCheck(self: var Compiler, kind: RuntimeCheckKind, branchMode: BranchMode): RuntimeCheck =
  ## Turns a `RuntimeCheckKind` into a new `RuntimeCheck` by coming up with
  ## the needed new fresh variables.
  ## All the type information needed to create these variables is in the
  ## `branch_mode` arg.
  case kind.kind
  of rckInt: RuntimeCheck(kind: rcInt, vInt: RuntimeCheckInt(intValue: kind.vInt.intValue))
  of rckFloat: RuntimeCheck(kind: rcFloat, vFloat: RuntimeCheckFloat(floatValue: kind.vFloat.floatValue))
  of rckString: RuntimeCheck(kind: rcString, vString: RuntimeCheckString(value: kind.vString.value))
  of rckStringPrefix:
    let rest = self.freshVariable(stringType())
    RuntimeCheck(kind: rcStringPrefix,
      vStringPrefix: RuntimeCheckStringPrefix(prefix: kind.vStringPrefix.prefix, rest: rest))
  of rckTuple:
    doAssert branchMode.kind == bmoTuple, "type checking should make this impossible"
    self.isTupleCheck(branchMode.elements)
  of rckVariant:
    doAssert branchMode.kind == bmoNamedType, "type checking should make this impossible"
    let index = kind.vVariant.index
    doAssert index < branchMode.constructors.len, "unknown variant index"
    self.isVariantCheck(index, branchMode.constructors[index])
  of rckEmptyList: RuntimeCheck(kind: rcEmptyList)
  of rckNonEmptyList:
    doAssert branchMode.kind == bmoList, "type checking should make this impossible"
    self.isListCheck(branchMode.innerType)

proc guaranteedPrefixChecks(
    self: var Compiler, subject: Variable, prefix: string, rest: PatternId): seq[PatternCheck] =
  ## The checks left for a string prefix pattern we already know will match,
  ## because an earlier runtime check on the same string matched its prefix.
  let restPattern = self.pattern(rest)
  let restName =
    case restPattern.kind
    of ptVariable: restPattern.vVariable.name
    # A discarded rest binds nothing, and the prefix is already known
    # to match, so there is no check to make at all.
    of ptDiscard: return @[]
    else: raiseAssert "rest should be Variable or Discard, got " & $restPattern.kind
  let pattern = self.alloc(Pattern(kind: ptStringPrefixSlice,
    vStringPrefixSlice: PatternStringPrefixSlice(restName: restName, prefix: prefix)))
  @[subject.`is`(pattern)]

proc newChecks(
    self: var Compiler, subject: Variable, forPattern: Pattern,
    afterSuccedingCheck: RuntimeCheck): seq[PatternCheck] =
  ## Comes up with new pattern cecks that have to match in case a given
  ## runtime check succeeds for the given pattern.
  ## Let's make an example: when we have a pattern - say `a is Wibble(1, [])` -
  ## we come up with a runtime check to perform on it. For our example the
  ## runtime check is to make sure that `a` is indeed a `Wibble` variant.
  ## However, after successfully performing that check we're left with much to
  ## do! We know that `a` is `Wibble` but now we'll have to make sure that its
  ## inner arguments also match the given patterns. So the new additional checks
  ## we have to add are `a0 is 1, a1 is []` (where `a0` and `a1` are the fresh
  ## variable names we use to refer to the constructor's arguments).
  template check: untyped = afterSuccedingCheck  # no copy
  case forPattern.kind
  # These patterns never result in adding new checks. After a runtime
  # check matches on them there's nothing else to discover.
  of ptDiscard, ptAssign, ptVariable, ptInt, ptFloat, ptBitArray, ptEmptyList:
    @[]

  # After making sure a value is not an empty list we'll have to perform
  # additional checks on its first item and on the tail.
  of ptNonEmptyList:
    doAssert check.kind == rcNonEmptyList, "invalid pattern overlapping"
    @[check.vNonEmptyList.first.`is`(forPattern.vNonEmptyList.first),
      check.vNonEmptyList.rest.`is`(forPattern.vNonEmptyList.rest)]

  # After making sure a value is a specific variant we'll have to check each
  # of its arguments respects the given patterns (as shown in the doc example for
  # this function!)
  of ptVariant:
    doAssert check.kind == rcVariant, "invalid pattern overlapping"
    var checks: seq[PatternCheck]
    for i in 0 ..< min(check.vVariant.fields.len, forPattern.vVariant.fields.len):
      checks.add check.vVariant.fields[i].`is`(forPattern.vVariant.fields[i])
    checks

  # Tuples are exactly the same as variants: after making sure we're dealing with
  # a tuple, we will have to check that each of its elements matches the given
  # pattern: `a is #(1, _)` will result in the following checks
  # `a0 is 1, a1 is _` (where `a0` and `a1` are fresh variable names we use to
  # refer to each of the tuple's elements).
  of ptTuple:
    doAssert check.kind == rcTuple, "invalid pattern overlapping"
    var checks: seq[PatternCheck]
    for i in 0 ..< min(check.vTuple.elements.len, forPattern.vTuple.elements.len):
      checks.add check.vTuple.elements[i].`is`(forPattern.vTuple.elements[i])
    checks

  of ptString:
    case check.kind
    of rcString: @[]
    # Strings are quite fun: if we've checked at runtime a string starts with a given
    # prefix and we want to check that it's some overlapping literal value we'll still
    # have some amount of work to perform.
    #
    # Let's have a look at an example: the pattern we care about is `a is "wibble"`
    # and we've just successfully ran the runtime check for `a is "wib" <> rest`.
    # So we know the string already starts with `"wib"` what we have to check now
    # is that the remaining part `rest` is `"ble"`.
    of rcStringPrefix:
      let value = forPattern.vString.value
      let prefix = check.vStringPrefix.prefix
      let remaining = if value.startsWith(prefix): value[prefix.len .. ^1] else: value
      @[check.vStringPrefix.rest.`is`(self.stringPattern(remaining))]
    else: raiseAssert "invalid pattern overlapping"

  of ptStringPrefix:
    let prefix1 = forPattern.vStringPrefix.prefix
    let rest1 = forPattern.vStringPrefix.rest
    case check.kind
    # String prefixes are similar to strings, but a bit more involved. If the
    # pattern is `"wibblest" <> rest1` and `"wibble" <> rest0` has already
    # succeeded, we check that `rest0 is "st" <> rest1`.
    #
    # The opposite can also happen. The prefix we've already checked might be longer
    # than (and start with) the pattern's prefix. This comes up when an earlier branch
    # matched the longer prefix but then failed for some other reason, such as a
    # guard or a pattern on another of the case's subjects, so control falls
    # through to this shorter-prefix branch.
    #
    # This rests on an invariant established by `check_overlaps`. A shorter prefix is
    # only ever paired with an already-succeeded longer prefix when that longer prefix
    # starts with it. So when `prefix1.strip_prefix(prefix0)` returns `None` below it
    # is precisely because `prefix0` starts with `prefix1`, and the pattern's prefix
    # is therefore already guaranteed to match.
    of rcStringPrefix:
      let prefix0 = check.vStringPrefix.prefix
      let rest0 = check.vStringPrefix.rest
      if prefix1.startsWith(prefix0):
        let remaining = prefix1[prefix0.len .. ^1]
        # The pattern's prefix extends (or equals) the one we've already checked.
        # If the prefixes are exactly the same then the only remaining check is
        # for the two remaining bits to be the same.
        if remaining.len == 0: @[rest0.`is`(rest1)]
        else: @[rest0.`is`(self.stringPrefixPattern(remaining, rest1))]
      else:
        # The prefix we've already checked is longer than the pattern's prefix, so
        # the pattern is guaranteed to match and all that's left is binding.
        self.guaranteedPrefixChecks(subject, prefix1, rest1)
    # Just like the case above, if we already know the string is exactly some
    # literal value then a prefix pattern that value starts with is guaranteed
    # to match.
    of rcString: self.guaranteedPrefixChecks(subject, prefix1, rest1)
    else: raiseAssert "invalid pattern overlapping"

  of ptStringPrefixSlice: raiseAssert "invalid pattern overlapping"

proc addCheckedBitArrayBranch(
    self: var BranchSplitter, patternCheck: PatternCheck, tests: Deque[BitArrayTest],
    branch: sink Branch, compiler: var Compiler) =
  ## When we work with bit array patterns the splitter follows a different
  ## strategy to split branches: instead of trying to create a multiway
  ## decision tree with possibly many branches, we create only two branches
  ## based on the first segment test we run into.
  ## One path is going to be for the branches that can match if the test is
  ## successful, and the other one is going to be the usual fallback to go
  ## down to if it's not successful.
  ## > "And now for the tricky bit..."
  var branch = branch
  # If we haven't found a test yet we just use the first one we find
  # as the pivot to split all the branches.
  let pivotTest =
    if self.choices.len == 0:
      doAssert tests.len > 0, "empty bit array test"
      let test = tests[0]
      self.choices.add (RuntimeCheck(kind: rcBitArray, vBitArray: RuntimeCheckBitArray(test: test)),
        initDeque[Branch]())
      test
    elif self.choices.len == 1 and self.choices[0][0].kind == rcBitArray:
      self.choices[0][0].vBitArray.test
    else:
      raiseAssert "non bit array check when splitting bit array patterns"

  var patternFailsIfTestSucceeds = false
  var patternFailsIfTestFails = false
  for test in tests:
    if test.failsIfSucceeding(pivotTest).isCertain: patternFailsIfTestSucceeds = true
    if test.failsIfFailing(pivotTest).isCertain: patternFailsIfTestFails = true

  # The branch is still relevant for the if_true path if it still has a
  # chance of matching knowing that the pivot test has matched.
  # So if we know for certain that the pattern would fail, we don't even
  # bother adding it to the if_true path.
  if not patternFailsIfTestSucceeds:
    # If the branch is relevant we can further simplify it by removing
    # all those tests that are guaranteed to succeed. For example,
    # if the succeeding pivot test is `size >= 20` there's no point
    # in checking that `size >= 10`, we know that's always true in this
    # path of the decision tree!
    var trueBranch = branch
    var kept = initDeque[BitArrayTest]()
    for test in tests:
      if test.succeedsIfSucceeding(pivotTest) == Uncertain:
        kept.addLast test
        continue
      # A test we're about to drop might still be giving a name to
      # the segment it matches on, so we turn that into an
      # assignment in the branch's body. Otherwise the name would
      # be left unbound in this path of the decision tree.
      if test.kind == btMatch:
        let value = test.vMatch.value
        case value.kind
        # A variable has no constant bits to compare with, and
        # a variable test at the front of a pattern is popped
        # before any split, so one never gets dropped here.
        of bmVariable: raiseAssert "variable segment dropped while splitting"
        of bmAssign: trueBranch.body.assignSegmentConstantValue(value.vAssign.name, value.vAssign.value[])
        of bmLiteralFloat, bmLiteralInt, bmLiteralString, bmDiscard: discard

    let variable = patternCheck.`var`
    trueBranch.addCheck(variable.`is`(compiler.bitArrayPattern(kept)))

    # We know that there's always going to be a single choice for the
    # successful check, so we get that and add the branch to it.
    doAssert self.choices.len > 0, "bit array compilation with no choice"
    self.choices[0][1].addLast trueBranch

  # Same goes for the if_false branch: knowing the pivot test has failed
  # we only want to keep those branches with a pattern that still have a
  # chance to match.
  if not patternFailsIfTestFails:
    # The main difference with the if true case is that we have no way
    # of pruning the number of needed tests, so we add this check back
    # exactly as it is.
    branch.addCheck(patternCheck)
    self.fallback.addLast branch

proc addCheckedBranch(
    self: var BranchSplitter, patternCheck: PatternCheck, branch: sink Branch,
    branchMode: BranchMode, compiler: var Compiler) =
  ## Given a branch and the pattern its using to check on the pivot variable,
  ## adds it to the paths where it's relevant, that is where we know from
  ## previous checks that this pattern has a chance of matching.
  var branch = branch
  let pattern = compiler.pattern(patternCheck.pattern)

  # Bit array patterns are split in a different way that requires special
  # handling. Instead of reasoning on overlapping checks what we do it we
  # always split the decision tree in two distinct paths based on one of
  # the bit array pattern's tests.
  if pattern.kind == ptBitArray:
    self.addCheckedBitArrayBranch(patternCheck, pattern.vBitArray.tests, move branch, compiler)
    return

  let kindOption = pattern.toRuntimeCheckKind
  doAssert kindOption.isSome, "no unconditional patterns left"
  let kind = kindOption.get

  let overlaps = self.checkOverlaps(kind)

  # The branch is relevant to every existing choice its check overlaps
  # with, so we add it (together with any newly discovered checks) to all
  # of those paths. For a string prefix this also includes any longer
  # prefixes and exact literals that start with it. When one of those
  # matched but its branch then failed, control falls through to this
  # shorter prefix.
  for index in overlaps.overlapping:
    doAssert index < self.choices.len, "check to already be a choice"
    var overlappingBranch = branch
    for newCheck in compiler.newChecks(patternCheck.`var`, pattern, self.choices[index][0]):
      overlappingBranch.addCheck(newCheck)
    self.choices[index][1].addLast overlappingBranch

  # Unless the check is fully subsumed by an existing choice, we also add
  # it as a new path we might have to go down to in the decision tree.
  # A shorter prefix still needs its own choice even when it overlaps
  # earlier longer prefixes, so it can match values outside those.
  if overlaps.needsNewChoice:
    self.saveIndexOfNewChoice(kind)
    let check = compiler.freshRuntimeCheck(kind, branchMode)
    for newCheck in compiler.newChecks(patternCheck.`var`, pattern, check):
      branch.addCheck(newCheck)
    var branches = self.fallback
    branches.addLast branch
    self.choices.add (check, branches)

  # Then we have to update all variant checks with any new name/module
  # we might have discovered from the pattern to make sure we're using
  # the correct qualification to refer to each constructor.
  if pattern.kind == ptVariant:
    for index in overlaps.overlapping:
      doAssert index < self.choices.len, "check to already be a choice"
      if self.choices[index][0].kind == rcVariant:
        self.choices[index][0].vVariant.match = VariantMatch(kind: vmExplicitlyMatchedOn,
          vExplicitlyMatchedOn: VariantMatchExplicitlyMatchedOn(
            module: pattern.vVariant.module, usedName: pattern.vVariant.usedName,
            name: pattern.vVariant.name))

proc compile(self: var Compiler, branches: sink Deque[Branch]): Decision

proc compileAllChoices(
    self: var Compiler, choices: sink seq[(RuntimeCheck, Deque[Branch])]): seq[(RuntimeCheck, Decision)] =
  # Rust takes the choices by value and moves each one's branches into
  # `compile`: so do we, a copy here would copy every branch below it.
  var choices = choices
  for i in 0 ..< choices.len:
    result.add (move choices[i][0], self.compile(move choices[i][1]))

proc splitterToSwitch(self: var Compiler, `var`: Variable, splitter: sink BranchSplitter): Decision =
  ## Compiles the branches in a splitter down to a switch matching on a type
  ## with infinite variants (like ints, floats and strings). With a fallaback
  ## branch.
  var splitter = splitter
  let choices = self.compileAllChoices(move splitter.choices)
  let lastChoice = self.compile(move splitter.fallback)
  Decision(kind: deSwitch, vSwitch: DecisionSwitch(
    `var`: `var`, choices: choices, fallback: box(lastChoice),
    fallbackCheck: FallbackCheck(kind: fcInfiniteCatchAll)))

proc splitterToExhaustiveSwitch(self: var Compiler, `var`: Variable, splitter: sink BranchSplitter): Decision =
  ## Compiles the branches in a splitter down to a switch matching on a type
  ## with a finite known number of variants.
  var splitter = splitter
  var choices = move splitter.choices
  var remaining: seq[(RuntimeCheck, Deque[Branch])]
  var fallbackBranches: Deque[Branch]
  var fallbackCheck: FallbackCheck
  var anyIgnored = false
  for (check, _) in choices:
    if check.isIgnored: anyIgnored = true
  if anyIgnored:
    # If there's any check that is ignored and not explicitly being
    # matched on then we want to ignore all of those and clump them
    # into a single "fallback" branch to avoid bloating the generated
    # tree.
    var ignoredChecks: seq[RuntimeCheck]
    for i in 0 ..< choices.len:
      if choices[i][0].isIgnored: ignoredChecks.add move choices[i][0]
      else: remaining.add move choices[i]
    fallbackCheck = FallbackCheck(kind: fcCatchAll,
      vCatchAll: FallbackCheckCatchAll(ignoredChecks: ignoredChecks))
    fallbackBranches = move splitter.fallback
  else:
    # Otherwise we just use the last check as the final one that
    # can be outright skipped.
    doAssert choices.len > 0, "at least one choice"
    var last = choices.pop
    fallbackCheck = FallbackCheck(kind: fcRuntimeCheck,
      vRuntimeCheck: FallbackCheckRuntimeCheck(check: box(last[0])))
    remaining = move choices
    fallbackBranches = move last[1]

  let compiledChoices = self.compileAllChoices(move remaining)
  let fallback = box(self.compile(move fallbackBranches))
  Decision(kind: deSwitch, vSwitch: DecisionSwitch(
    `var`: `var`, choices: compiledChoices, fallback: fallback, fallbackCheck: fallbackCheck))

proc splitBranches(
    self: var Compiler, splitter: var BranchSplitter, branches: sink Deque[Branch],
    pivotVar: Variable, branchMode: BranchMode) =
  var branches = branches
  for i in 0 ..< branches.len:
    var branch = moveOut(branches[i])
    let patternCheck = branch.popCheckOnVar(pivotVar)
    if patternCheck.isNone:
      # If the branch doesn't perform any check on the pivot variable, it means
      # it could still match no matter what shape `pivot_var` has. So we must
      # add it as a fallback branch, that is a branch that is still relevant
      # for all possible paths in the decision tree.
      splitter.addFallbackBranch(move branch)
      continue

    template checkedPattern: untyped = self.pattern(patternCheck.get.pattern)
    if checkedPattern.isMatchingOnUnreachableVariant(branchMode):
      self.markAsMatchingImpossibleVariant(branch)
      continue
    let unreachableSegments = checkedPattern.isMatchingOnImpossibleSegment
    if unreachableSegments.isSome:
      self.markAsMatchingImpossibleSegment(branch, unreachableSegments.get)
      continue

    splitter.addCheckedBranch(patternCheck.get, move branch, branchMode, self)

proc splitAndCompileWithPivotVar(self: var Compiler, pivotVar: Variable, branches: sink Deque[Branch]): Decision =
  # We first try and come up with a list of all the runtime checks we might
  # have to perform on the variable at runtime. In most cases it's a limited
  # number of checks that we know before hand (for example, when matching
  # on a list, or on a custom type).
  let branchMode = pivotVar.branchMode(self.environment)
  var knownChecks: seq[RuntimeCheck]
  case branchMode.kind
  # If the type being matched on is infinite there's no known runtime
  # check we could come up with in advance. So we'll build them as
  # we go.
  of bmoInfinite: discard
  # If the type is a tuple there's only one runtime check we could
  # perform that actually makes sense.
  of bmoTuple: knownChecks = @[self.isTupleCheck(branchMode.elements)]
  # If the type being matched on is a list we know the resulting
  # decision tree node is only ever going to have two different paths:
  # one to follow if the list is empty, and one to follow if it's not.
  of bmoList:
    knownChecks = @[RuntimeCheck(kind: rcEmptyList), self.isListCheck(branchMode.innerType)]
  of bmoNamedType:
    if branchMode.inferredVariant.isSome:
      # If we know that a specific variant is inferred we will require just
      # that one and not all the other ones we know for sure are not going to
      # be there.
      let index = branchMode.inferredVariant.get
      doAssert index < branchMode.constructors.len, "wrong index for inferred variant"
      knownChecks = @[self.isVariantCheck(index, branchMode.constructors[index])]
    else:
      # Otherwise we know we'll need a check for each of its possible variants.
      for index, constructor in branchMode.constructors:
        knownChecks.add self.isVariantCheck(index, constructor)

  # We then split all the branches using these checks and compile the
  # choices they've been split up into.
  var splitter = BranchSplitter.fromChecks(move knownChecks)
  self.splitBranches(splitter, move branches, pivotVar, branchMode)
  if branchMode.isInfinite:
    # If the branching is infinite, that means we always need to also have
    # a fallback (imagine you're pattern matching on an `Int` and put no
    # `_` at the end of the case expression).
    self.splitterToSwitch(pivotVar, move splitter)
  elif splitter.choices.len == 0:
    # If the branching doesn't need any fallback but we ended up with no
    # checks it means we're trying to pattern match on an external type
    # but haven't provided a catch-all case.
    # That's never going to match, so we produce a failure node.
    self.diagnostics.missing = true
    Decision(kind: deFail)
  else:
    # Otherwise we know that one of the possible runtime checks is always
    # going to succeed and there's no need to also have a fallback branch.
    self.splitterToExhaustiveSwitch(pivotVar, move splitter)

proc compile(self: var Compiler, branches: sink Deque[Branch]): Decision =
  var branches = branches
  for branch in branches.mitems:
    branch.moveUnconditionalPatterns(self)

  if branches.len == 0:
    # If there's no branches, that means we have a pattern that is not
    # exhaustive as there's nothing that could match!
    self.diagnostics.missing = true
    return Decision(kind: deFail)
  # Rust borrows the first branch; `let` would copy it (checks and body).
  template firstBranch: untyped = branches[0]

  self.markAsReached(firstBranch)

  # In order to compile the branches, we need to pick a `PatternCheck` from
  # the first branch, and use the variable it's pattern matching on to create
  # a new node in the tree. All the branches will be split into different
  # possible paths of this tree.
  let pivot = findPivotCheck(firstBranch, branches, self.environment)
  if pivot.isSome:
    self.splitAndCompileWithPivotVar(pivot.get.`var`, move branches)
  elif not firstBranch.hasGuard:
    # If the branch has no remaining checks, it means that we've moved all
    # its variable patterns as assignments into the body and there's no
    # additional checks remaining. So the only thing left that could result
    # in the match failing is the additional guard.
    # If there's no guard we're in the following situation:
    # `∅ -> body`. It means that this branch will always match no
    # matter what, all the remaining branches are just discarded and
    # we can produce a terminating node to run the body
    # unconditionally.
    Decision.run(move branches[0].body)
  else:
    # If we have a guard we're in this scenario:
    # `∅ if condition -> body`. We can produce a `Guard` node:
    # if the condition evaluates to `True` we can run its body.
    # Otherwise, we'll have to keep looking at the remaining branches
    # to know what to do if this branch doesn't match.
    let clauseIndex = firstBranch.clauseIndex
    let ifTrue = firstBranch.body
    # All the remaining branches will be compiled and end up
    # in the path of the tree to choose if the guard is false.
    discard branches.popFirst
    let ifFalse = self.compile(branches)
    Decision.guard(clauseIndex, ifTrue, ifFalse)

# -- The result of compiling a case ---------------------------------------------------

type
  ReachabilityKind* = enum
    reaReachable
    reaUnreachable

  Reachability* = object
    case kind*: ReachabilityKind
    of reaReachable: discard
    of reaUnreachable: vUnreachable*: UnreachablePatternReason

  CompileCaseResult* = object
    compiledCase*: CompiledCase
    diagnostics*: Diagnostics

func `==`*(a, b: Reachability): bool = derivedEq(a, b)

func isReachable*(self: CompileCaseResult, clause, patternIndex: int): Reachability =
  if (clause, patternIndex) in self.diagnostics.reachable:
    Reachability(kind: reaReachable)
  elif (clause, patternIndex) in self.diagnostics.matchImpossibleVariants:
    Reachability(kind: reaUnreachable,
      vUnreachable: UnreachablePatternReason(kind: uprImpossibleVariant))
  elif (clause, patternIndex) in self.diagnostics.matchImpossibleSegments:
    Reachability(kind: reaUnreachable,
      vUnreachable: UnreachablePatternReason(kind: uprImpossibleSegments,
        vImpossibleSegments: self.diagnostics.matchImpossibleSegments[(clause, patternIndex)]))
  else:
    Reachability(kind: reaUnreachable,
      vUnreachable: UnreachablePatternReason(kind: uprDuplicatePattern))

# -- Getting a case ready to compile ------------------------------------------------

type
  CaseToCompile* = object
    ## Intermiate data structure that's used to set up everything that's needed by
    ## the pattern matching compiler and get a case expression ready to be compiled,
    ## while hiding the intricacies of handling an arena to record different patterns.
    patterns: seq[Pattern]
    branches: seq[Branch]
    subjectVariables: seq[Variable]
    numberOfClauses: int ## The number of clauses in this case to compile.
    variableId: int

func newCaseToCompile*(subjectTypes: openArray[Type]): CaseToCompile =
  for typ in subjectTypes:
    result.subjectVariables.add Variable(id: result.variableId, typ: typ)
    inc result.variableId

proc register(self: var CaseToCompile, pattern: TypedPattern): PatternId

proc addClause*[E](self: var CaseToCompile, branch: Clause[E, Type]) =
  ## Registers a `TypedClause` as one of the branches to be compiled.
  ##
  ## If you don't have a clause and just have a simple `TypedPattern` you want
  ## to generate a decision tree for you can use `addPattern`.
  # Upstream chains the pattern and the alternatives into one iterator; a
  # `seq` of them here would copy every pattern.
  template addAlternative(alternativeIndex: int, patterns: untyped) =
    var checks = newSeqOfCap[PatternCheck](patterns.len)
    for i in 0 ..< patterns.len:
      let pattern = self.register(patterns[i])
      doAssert i < self.subjectVariables.len, "wrong number of subjects"
      checks.add self.subjectVariables[i].`is`(pattern)

    let hasGuard = branch.guard.isSome
    self.branches.add newBranch(self.numberOfClauses, alternativeIndex, checks, hasGuard)

  addAlternative(0, branch.pattern)
  for k in 0 ..< branch.alternativePatterns.len:
    addAlternative(k + 1, branch.alternativePatterns[k])

  inc self.numberOfClauses

proc addPattern*(self: var CaseToCompile, pattern: TypedPattern) =
  ## Add a single pattern as a branch to be compiled.
  ##
  ## This is useful in case one wants to check exhaustiveness of a single
  ## pattern without having a fully fledged `TypedClause` to pass to the `addClause`
  ## method. For example, in `let` destructurings.
  let pattern = self.register(pattern)
  doAssert self.subjectVariables.len > 0, "wrong number of subject variables for pattern"
  let branch = newBranch(self.numberOfClauses, 0, @[self.subjectVariables[0].`is`(pattern)], false)
  inc self.numberOfClauses
  self.branches.add branch

proc compile*(self: CaseToCompile, env: CaseEnvironment): CompileCaseResult =
  var compiler = newCompiler(env, self.variableId, self.patterns)

  let decision =
    if self.branches.len == 0:
      doAssert self.subjectVariables.len > 0, "case with no subjects"
      compiler.splitAndCompileWithPivotVar(self.subjectVariables[0], initDeque[Branch]())
    else:
      compiler.compile(self.branches.toDeque)

  CompileCaseResult(
    diagnostics: compiler.diagnostics,
    compiledCase: CompiledCase(tree: decision, subjectVariables: self.subjectVariables))

proc insert(self: var CaseToCompile, pattern: Pattern): PatternId =
  self.patterns.add pattern
  PatternId(self.patterns.len - 1)

proc bitArrayToTests(
    self: var CaseToCompile, segments: seq[TypedPatternBitArraySegment]): Deque[BitArrayTest]

proc register(self: var CaseToCompile, pattern: TypedPattern): PatternId =
  ## Registers a typed pattern (and all its sub-patterns) into this
  ## `CaseToCompile`'s pattern arena, returning an id to get the pattern back.
  case pattern.kind
  of paInvalid, paDiscard:
    self.insert(Pattern(kind: ptDiscard))

  of paInt:
    self.insert(Pattern(kind: ptInt, vInt: PatternInt(intValue: pattern.vInt.intValue)))

  of paFloat:
    self.insert(Pattern(kind: ptFloat,
      vFloat: PatternFloat(floatValue: pattern.vFloat.floatValue)))

  of paString:
    self.insert(Pattern(kind: ptString, vString: PatternString(value: pattern.vString.value)))

  of paVariable:
    self.insert(Pattern(kind: ptVariable,
      vVariable: PatternVariable(name: pattern.vVariable.name)))

  of paAssign:
    let inner = self.register(pattern.vAssign.pattern[])
    self.insert(Pattern(kind: ptAssign,
      vAssign: PatternAssign(name: pattern.vAssign.name, pattern: inner)))

  of paTuple:
    var elements: seq[PatternId]
    for element in pattern.vTuple.elements:
      elements.add self.register(element)
    self.insert(Pattern(kind: ptTuple, vTuple: PatternTuple(elements: elements)))

  of paList:
    let list = pattern.vList
    var rest =
      if list.tail.isSome: self.register(list.tail.get.pattern)
      else: self.insert(Pattern(kind: ptEmptyList))
    for i in countdown(list.elements.high, 0):
      let first = self.register(list.elements[i])
      rest = self.insert(Pattern(kind: ptNonEmptyList,
        vNonEmptyList: PatternNonEmptyList(first: first, rest: rest)))
    rest

  of paConstructor:
    let fieldsOf = pattern.vConstructor
    let constructor = fieldsOf.constructor.expect("must be inferred")
    let module =
      if fieldsOf.module.isSome: some(fieldsOf.module.get[0]) else: none(string)
    var fields: seq[PatternId]
    for argument in fieldsOf.arguments:
      fields.add self.register(argument.value)
    self.insert(Pattern(kind: ptVariant, vVariant: PatternVariant(
      usedName: fieldsOf.name, name: constructor.name, module: module,
      index: constructor.constructorIndex, fields: fields)))

  of paBitArray:
    let tests = self.bitArrayToTests(pattern.vBitArray.segments)
    self.insert(Pattern(kind: ptBitArray, vBitArray: PatternBitArray(tests: tests)))

  of paStringPrefix:
    let prefixPattern = pattern.vStringPrefix
    let prefixName =
      if prefixPattern.leftSideAssignment.isSome:
        some(prefixPattern.leftSideAssignment.get.name)
      else: none(string)
    let restPattern =
      case prefixPattern.rightSideAssignment.kind
      of anVariable:
        Pattern(kind: ptVariable,
          vVariable: PatternVariable(name: prefixPattern.rightSideAssignment.vVariable))
      of anDiscard: Pattern(kind: ptDiscard)
    let rest = self.insert(restPattern)
    self.insert(Pattern(kind: ptStringPrefix, vStringPrefix: PatternStringPrefix(
      prefix: prefixPattern.leftSideString, prefixName: prefixName, rest: rest)))

  of paBitArraySize:
    raiseAssert "Cannot convert BitArraySize to exhaustiveness pattern"

# -- Bit array segments ------------------------------------------------------------

func representableWithBits*(value: BigInt, bits: int, signed: bool): bool =
  ## `bits` is a `u32` upstream: whether `value` fits in that many bits.
  # No number is representable in 0 bits.
  if bits == 0:
    return false

  let zero = 0.initBigInt
  let requiredBits =
    if value == zero:
      # Zero always needs one bit.
      1
    elif value > zero:
      # `fastLog2` (upstream `BigInt::bits`) does not consider the sign!
      # Therefore we need to add the sign bit here: `10` -> `010`
      if signed: fastLog2(value) + 2 else: fastLog2(value) + 1
    elif not signed:
      # A negative number must be signed
      return false
    else:
      let magnitude = -value
      let bitsUnsigned = fastLog2(magnitude) + 1
      let isPowerOf2 = magnitude == 1.initBigInt shl (bitsUnsigned - 1)
      # Negative powers of two don't need an extra sign bit. E.g. `-2 == 0b10`
      if isPowerOf2: bitsUnsigned else: bitsUnsigned + 1

  bits >= requiredBits

func magnitudeBytesBe(value: BigInt): seq[byte] =
  ## num-bigint's `to_bytes_be().1`: the bytes of the absolute value, most
  ## significant first; zero is one zero byte.
  var hex = toString(abs(value), 16)
  if hex.len mod 2 == 1:
    hex = "0" & hex
  for i in countup(0, hex.len - 2, 2):
    result.add byte(parseHexInt(hex[i .. i + 1]))

func signedBytesBe(value: BigInt): seq[byte] =
  ## num-bigint's `to_signed_bytes_be`: two's complement, in as few bytes as
  ## hold the sign.
  result = magnitudeBytesBe(value)
  let negative = value < 0.initBigInt
  let first = result[0]
  var onlyHighBit = first == 0x80
  if onlyHighBit:
    for i in 1 ..< result.len:
      if result[i] != 0:
        onlyHighBit = false
        break
  if first > 0x7f and not (onlyHighBit and negative):
    # msb used by magnitude, extend by 1 byte
    result.insert(0'u8, 0)
  if negative:
    # Two's complement: flip every bit, then add one.
    var carry = true
    for i in countdown(result.high, 0):
      result[i] = not result[i]
      if carry:
        result[i] = result[i] + 1
        carry = result[i] == 0

func intToBytes(value: BigInt, endianness: ast.Endianness, signed: bool): seq[byte] =
  result = if signed: signedBytesBe(value) else: magnitudeBytesBe(value)
  if endianness == enLittle:
    result.reverse

func intToBits*(value: BigInt, readSize: ReadSize, endianness: ast.Endianness,
    signed: bool): IntBits =
  ## The bits of a literal int read with the given size, endianness and
  ## sign, or why there are none. Upstream returns a
  ## `Result<BitVec<u8, Msb0>, IntToBitsError>`.
  template failWith(problem: IntToBitsError): untyped =
    return IntBits(ok: false, error: problem)

  let constant = readSize.constantBits
  if constant.isNone:
    failWith IntToBitsError(kind: ibNonConstantSize)
  if constant.get < 0.initBigInt or constant.get > high(uint32).initBigInt:
    failWith IntToBitsError(kind: ibExceedsMaximumSize)
  let size = toInt[int](constant.get).get

  if not representableWithBits(value, size, signed):
    failWith IntToBitsError(kind: ibUnrepresentable,
      vUnrepresentable: IntToBitsErrorUnrepresentable(size: size))
  elif size > MAX_BITS_INTERFERENCE:
    failWith IntToBitsError(kind: ibExceedsMaximumSize)

  # Pad negative numbers with 1s (true) and non-negative numbers with 0s (false)
  let padDigit = value < 0.initBigInt
  var bytes = intToBytes(value, endianness, signed)
  let bytesSize = bytes.len * 8

  var bits: seq[bool]
  var head = 0
  if bytesSize == size:
    bits = bytesToBits(bytes)
  elif endianness == enBig and bytesSize > size:
    # Even though we return an error if `value` cannot be represented in `size` bits,
    # we may need to slice off up a couple bits if the read size is not a multiple of 8.
    # <3:4> yields the bytes [0b0000_0011]. We slice off 4 bits and get 0011
    bits = bytesToBits(bytes)[bytesSize - size .. ^1]
    head = bytesSize - size
  elif endianness == enBig:
    # If the number needs fewer bits than the read size, we pad it.
    # <3:9> yields the bytes [0b0000_0011]. We add one digit and get 0_0000_0011
    bits = newSeqWith(size - bytesSize, padDigit) & bytesToBits(bytes)
  elif bytesSize > size:
    # If the difference is greater than a byte, we returned an Error earlier
    let remainder = size mod 8
    if remainder == 0:
      bits = bytesToBits(bytes)
    else:
      # If the size is not a multiple of 8, we need to truncate the most significant bits.
      # As they are in the last byte, we leftshift by the appropriate amount and
      # truncate the final bits after conversion
      bytes[^1] = bytes[^1] shl (8 - remainder)
      bits = bytesToBits(bytes)
      bits.setLen(size)
  else:
    bits = bytesToBits(bytes) & newSeqWith(size - bytesSize, padDigit)
  IntBits(ok: true, bits: bits, head: head)

func segmentMatchedValue(
    segment: TypedPatternBitArraySegment,
    pattern: Option[TypedPattern],
    readAction: ReadAction): BitArrayMatchedValue =
  ## If we are compiling an assignment pattern, we still need access to the
  ## `typ` and `options` fields of the `segment`, so we must still pass that
  ## in above. However, we need to check the correct sub-pattern of the original
  ## pattern, so if they are different we set `pattern` to `some`.
  let pattern = if pattern.isSome: pattern.get else: segment.value[]
  case pattern.kind
  of paInt:
    BitArrayMatchedValue(kind: bmLiteralInt, vLiteralInt: BitArrayMatchedValueLiteralInt(
      value: pattern.vInt.intValue,
      location: pattern.vInt.location,
      bits: intToBits(pattern.vInt.intValue, readAction.size, readAction.endianness,
        readAction.signed)))
  of paFloat:
    BitArrayMatchedValue(kind: bmLiteralFloat, vLiteralFloat: pattern.vFloat.value)
  of paString:
    let value = pattern.vString.value
    if segment.hasUtf16Option:
      BitArrayMatchedValue(kind: bmLiteralString, vLiteralString: BitArrayMatchedValueLiteralString(
        value: value, encoding: seUtf16,
        bytes: stringToUtf16Bytes(convertStringEscapeChars(value), readAction.endianness)))
    elif segment.hasUtf32Option:
      BitArrayMatchedValue(kind: bmLiteralString, vLiteralString: BitArrayMatchedValueLiteralString(
        value: value, encoding: seUtf32,
        bytes: stringToUtf32Bytes(convertStringEscapeChars(value), readAction.endianness)))
    else:
      BitArrayMatchedValue(kind: bmLiteralString, vLiteralString: BitArrayMatchedValueLiteralString(
        value: value, encoding: seUtf8,
        bytes: asBytes(convertStringEscapeChars(value))))
  of paVariable:
    BitArrayMatchedValue(kind: bmVariable, vVariable: pattern.vVariable.name)
  of paDiscard:
    BitArrayMatchedValue(kind: bmDiscard, vDiscard: pattern.vDiscard.name)
  of paAssign:
    BitArrayMatchedValue(kind: bmAssign, vAssign: BitArrayMatchedValueAssign(
      name: pattern.vAssign.name,
      value: box(segmentMatchedValue(segment, some(pattern.vAssign.pattern[]), readAction))))
  of paBitArraySize, paList, paConstructor, paTuple, paBitArray, paStringPrefix, paInvalid:
    raiseAssert "unexpected segment value pattern " & $pattern.kind

func bitArraySize(
    unit: int, patternVariables: Table[string, ReadAction],
    size: TypedBitArraySize): ReadSize =
  case size.kind
  of bsInt:
    ReadSize(kind: rsConstantBits, vConstantBits: size.vInt.intValue * unit.initBigInt)
  of bsVariable:
    let name = size.vVariable.name
    let variable =
      if name in patternVariables:
        VariableUsage(kind: vuPatternSegment, vPatternSegment: (name, patternVariables[name]))
      else:
        VariableUsage(kind: vuOutsideVariable, vOutsideVariable: name)
    ReadSize(kind: rsVariableBits,
      vVariableBits: ReadSizeVariableBits(variable: box(variable), unit: unit))
  of bsBinaryOperator:
    let operation = size.vBinaryOperator
    let readSize = ReadSize(kind: rsBinaryOperator, vBinaryOperator: ReadSizeBinaryOperator(
      left: box(bitArraySize(1, patternVariables, operation.left[])),
      right: box(bitArraySize(1, patternVariables, operation.right[])),
      operator: operation.operator))
    if unit == 1:
      readSize
    else:
      ReadSize(kind: rsBinaryOperator, vBinaryOperator: ReadSizeBinaryOperator(
        left: box(readSize),
        right: box(ReadSize(kind: rsConstantBits, vConstantBits: unit.initBigInt)),
        operator: ioMultiply))
  of bsBlock:
    bitArraySize(unit, patternVariables, size.vBlock.inner[])

func constantBits(bits: int): ReadSize =
  ReadSize(kind: rsConstantBits, vConstantBits: bits.initBigInt)

func segmentSize(
    segment: TypedPatternBitArraySegment,
    patternVariables: Table[string, ReadAction],
    pattern: Option[TypedPattern]): ReadSize =
  ## See `segmentMatchedValue` for `pattern`.
  let pattern = if pattern.isSome: pattern.get else: segment.value[]
  let size = segment.size

  if size.isSome:
    # The size of a segment must be a `BitArraySize` pattern.
    if size.get[].kind != paBitArraySize:
      raiseAssert "invalid pattern size made it to code generation " & $size.get[].kind
    return bitArraySize(int(segment.unit), patternVariables, size.get[].vBitArraySize)

  # If a segment has the `bits`/`bytes` option and has no size, that
  # means it's the final catch all segment: we'll have to read any number
  # of bits.
  if segment.hasBitsOption:
    return ReadSize(kind: rsRemainingBits)
  if segment.hasBytesOption:
    return ReadSize(kind: rsRemainingBytes)

  # If there's no size option we go for a default: 8 bits for int
  # segments, and 64 for anything else.
  if segment.typ.isInt:
    return constantBits(8)
  case pattern.kind
  of paAssign:
    segmentSize(segment, patternVariables, some(pattern.vAssign.pattern[]))
  of paString:
    let value = convertStringEscapeChars(pattern.vString.value)
    if segment.hasUtf16Option:
      # Each utf16 code unit is 16 bits
      constantBits(lengthUtf16(value) * 16)
    elif segment.hasUtf32Option:
      # Each utf32 code unit is 32 bits
      constantBits(lengthUtf32(value) * 32)
    else:
      # If the segment is a literal string then it has an automatic size
      # given by its number of bytes.
      constantBits(value.len * 8)
  # In all other cases the segment is considered to be 64 bits
  of paInt, paFloat, paVariable, paBitArraySize, paDiscard, paList, paConstructor,
      paTuple, paBitArray, paStringPrefix, paInvalid:
    constantBits(64)

proc bitArrayToTests(
    self: var CaseToCompile, segments: seq[TypedPatternBitArraySegment]): Deque[BitArrayTest] =
  # If there's no segments then we just add a single check to make sure
  # the bit array is empty.
  if segments.len == 0:
    result.addFirst BitArrayTest(kind: btSize,
      vSize: SizeTest(operator: soEqual, size: constantOffset(0)))
    return

  var previousEnd = constantOffset(0)
  result = initDeque[BitArrayTest](segments.len * 2)
  var patternVariables = initTable[string, ReadAction]()

  for i, segment in segments:
    let segmentSize = segmentSize(segment, patternVariables, none(TypedPattern))

    # If we're reading a variable number of bits we need to make sure
    # that that variable is not negative!
    if segmentSize.canBeNegative:
      result.addLast BitArrayTest(kind: btReadSizeIsNotNegative,
        vReadSizeIsNotNegative: BitArrayTestReadSizeIsNotNegative(size: segmentSize))

    # All segments but the last will require the original bit array to
    # have a minimum number of bits for the pattern to succeed. The
    # final segment is special as it could require a specific size, or
    # be a catch all that matches with any number of remaining bits.
    let isLastSegment = i + 1 == segments.len
    case segmentSize.kind
    of rsRemainingBits: discard
    of rsRemainingBytes:
      # `(bitSize - c) % 8 === 0` is equivalent to
      # `(bitSize - (c % 8)) % 8 === 0` for any constant c,
      # because c ≡ c%8 (mod 8). This ensures structurally
      # identical JS checks regardless of the accumulated offset.
      var normalized = previousEnd
      normalized.constant = normalized.constant mod 8.initBigInt
      result.addLast BitArrayTest(kind: btCatchAllIsBytes,
        vCatchAllIsBytes: BitArrayTestCatchAllIsBytes(sizeSoFar: normalized))
    of rsConstantBits, rsVariableBits, rsBinaryOperator:
      let size = previousEnd.addSize(segmentSize)
      let operator = if isLastSegment: soEqual else: soGreaterEqual
      result.addLast BitArrayTest(kind: btSize,
        vSize: SizeTest(operator: operator, size: size))

    let segmentType = segment.typ
    let typ =
      if segmentType.isInt: rtInt
      elif segmentType.isFloat: rtFloat
      elif segmentType.isString: rtString
      elif segmentType.isBitArray: rtBitArray
      elif segmentType.isUtfCodepoint: rtUtfCodepoint
      else: raiseAssert "invalid segment type in exhaustiveness"

    let readAction = ReadAction(
      size: segmentSize,
      `from`: previousEnd,
      typ: typ,
      endianness: segment.endianness,
      signed: segment.signed)

    # Each segment is also turned into a match test, checking the
    # selected bits match with the pattern's value.
    let value = segmentMatchedValue(segment, none(TypedPattern), readAction)

    # Then if the matched value is a variable that is in scope for the
    # rest of the pattern we keep track of it, so it can be used in the
    # following read actions as a valid size.
    case value.kind
    of bmLiteralFloat, bmLiteralInt, bmLiteralString, bmDiscard: discard
    of bmVariable: patternVariables[value.vVariable] = readAction
    of bmAssign: patternVariables[value.vAssign.name] = readAction

    # If we are matching on a float segment that is not a literal we want
    # to add an additional check to make sure that we won't match with
    # `NaN` and `Infinity`!
    if typ.isFloat and not value.isLiteral:
      result.addLast BitArrayTest(kind: btSegmentIsFiniteFloat,
        vSegmentIsFiniteFloat: BitArrayTestSegmentIsFiniteFloat(readAction: readAction))
    result.addLast BitArrayTest(kind: btMatch,
      vMatch: MatchTest(value: value, readAction: readAction))

    previousEnd = previousEnd.addSize(segmentSize)

proc rustDebugHook*(x: IntBits, indent: string, into: var string) =
  ## `{:#?}` of upstream's `Result<BitVec<u8, Msb0>, IntToBitsError>`. A
  ## `BitVec` prints its pointer (which the comparison tools blank), the
  ## index of its first bit in binary, its length and its capacity in bits:
  ## the bytes it holds, less the head.
  let inner = indent & "    "
  if not x.ok:
    into.add "Err(\n" & inner
    debugFmt(x.error, inner, into)
    into.add ",\n" & indent & ")"
    return
  let size = x.bits.len
  let capacity = (x.head + size + 7) div 8 * 8 - x.head
  var head = ""
  for shift in countdown(2, 0):
    head.add (if ((x.head shr shift) and 1) == 1: '1' else: '0')
  into.add "Ok(\n" & inner & "BitVec<u8, bitvec::order::Msb0> {\n"
  into.add inner & "    addr: 0x0,\n"
  into.add inner & "    head: " & head & ",\n"
  into.add inner & "    bits: " & $size & ",\n"
  into.add inner & "    capacity: " & $capacity & ",\n"
  into.add inner & "} ["
  if size > 0:
    into.add "\n"
    for bit in x.bits:
      into.add inner & "    " & (if bit: "1" else: "0") & ",\n"
    into.add inner
  into.add "],\n" & indent & ")"
