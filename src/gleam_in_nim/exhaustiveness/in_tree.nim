## port-part-of: compiler-core/src/exhaustiveness.rs
## (the types of the decision tree, which the syntax tree holds; data only)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/exhaustiveness.rs.

## The decision tree a `case` becomes, and everything it is made of. Every
## `case` and every `let` of the typed tree holds one (`CompiledCase`), and a
## `Variable` of the tree holds a `Type`. So these types are on the tree's
## side, in a file that `ast.nim` includes, as decision 0013 does for the
## types of the type checker. The compiler that builds the tree is the module
## `exhaustiveness.nim`, which imports `typ`.
##
## How this differs from the Rust:
##
## - `PartialEq` and `Hash` are written with `derivedEq` and `derivedHash`
##   (`rust_enum.nim`): Nim does not compare objects with a `case`.
## - A `Variable` is equal to another when their ids are: upstream also
##   compares the types, but one compiler gives one id one type.
## - `HashMap<usize, EcoString>` (the labels of a variant) and the
##   `imbl::HashMap` of an offset's variables are `OrderedTable`s: the order
##   of insertion, where upstream's order is the hash map's (decision 0012).
## - `imbl::Vector` is `seq`, `BitVec<u8, Msb0>` is `seq[bool]` (the first bit
##   is the most significant bit of the first byte), `Result<T, E>` is an
##   object with `ok`.
## - `u8`, `u32` and `usize` are `int`.

type
  Variable* = object
    ## A variable that can be matched on in a branch.
    id*: int
    typ*: Type

  BoundValueKind* = enum
    bdvVariable ## `let a = variable`
    bdvLiteralString ## `let a = "a literal string"`
    bdvLiteralInt ## `let a = 123`
    bdvLiteralFloat ## `let a = 12.2`
    bdvBitArraySlice ## `let a = sliceAsInt(bit_array, 0, 16, ...)`
    bdvStringSlice ## `let a = subject.slice(N)`

  BoundValueBitArraySlice* = object of StructVariant
    bitArray*: Variable
    readAction*: ReadAction

  BoundValueStringSlice* = object of StructVariant
    subject*: Variable
    prefix*: string

  BoundValue* = object
    ## A value that can appear on the right hand side of one of the assignments we
    ## find at the top of a body.
    case kind*: BoundValueKind
    of bdvVariable: vVariable*: Variable
    of bdvLiteralString: vLiteralString*: string
    of bdvLiteralInt: vLiteralInt*: BigInt
    of bdvLiteralFloat: vLiteralFloat*: string
    of bdvBitArraySlice: vBitArraySlice*: BoundValueBitArraySlice
    of bdvStringSlice: vStringSlice*: BoundValueStringSlice

  Body* = object
    ## The body of a branch. It always starts with a series of variable assignments
    ## in the form: `let a = b`. As explained in `move_unconditional_patterns`' doc,
    ## each body starts with a series of assignments we keep track of as we're
    ## compiling each branch.
    bindings*: seq[(string, BoundValue)]
      ## Any variables to bind before running the code.
      ##
      ## The tuples are in the form `(name, value)`, so `(wibble, var)`
      ## corresponds to `let wibble = var`.
    clauseIndex*: int
      ## The index of the clause in the case expression that should be run.

  RuntimeCheckKindKind* = enum
    rckInt
    rckFloat
    rckString
    rckStringPrefix
    rckTuple
    rckVariant
    rckEmptyList
    rckNonEmptyList

  RuntimeCheckKindInt* = object of StructVariant
    intValue*: BigInt
  RuntimeCheckKindFloat* = object of StructVariant
    floatValue*: LiteralFloatValue
  RuntimeCheckKindString* = object of StructVariant
    value*: string
  RuntimeCheckKindStringPrefix* = object of StructVariant
    prefix*: string
  RuntimeCheckKindTuple* = object of StructVariant
    size*: int
  RuntimeCheckKindVariant* = object of StructVariant
    index*: int

  RuntimeCheckKind* = object
    case kind*: RuntimeCheckKindKind
    of rckInt: vInt*: RuntimeCheckKindInt
    of rckFloat: vFloat*: RuntimeCheckKindFloat
    of rckString: vString*: RuntimeCheckKindString
    of rckStringPrefix: vStringPrefix*: RuntimeCheckKindStringPrefix
    of rckTuple: vTuple*: RuntimeCheckKindTuple
    of rckVariant: vVariant*: RuntimeCheckKindVariant
    of rckEmptyList, rckNonEmptyList: discard

  RuntimeCheckTag* = enum
    rcInt
    rcFloat
    rcString
    rcStringPrefix
    rcTuple
    rcBitArray
    rcVariant
    rcNonEmptyList
    rcEmptyList

  RuntimeCheckInt* = object of StructVariant
    intValue*: BigInt
  RuntimeCheckFloat* = object of StructVariant
    floatValue*: LiteralFloatValue
  RuntimeCheckString* = object of StructVariant
    value*: string
  RuntimeCheckStringPrefix* = object of StructVariant
    prefix*: string
    rest*: Variable
  RuntimeCheckTuple* = object of StructVariant
    size*: int
    elements*: seq[Variable]
  RuntimeCheckBitArray* = object of StructVariant
    test*: BitArrayTest
  RuntimeCheckVariant* = object of StructVariant
    match*: VariantMatch
    index*: int
    labels*: OrderedTable[int, string]
    fields*: seq[Variable]
  RuntimeCheckNonEmptyList* = object of StructVariant
    first*: Variable
    rest*: Variable

  RuntimeCheck* = object
    ## This is one of the checks we can take at runtime to decide how to move
    ## forward in the decision tree.
    ##
    ## After performing a successful check on a value we will discover something
    ## about its shape: it might be an int, an variant of a custom type, ...
    ## Some values (like variants and lists) might hold onto additional data we
    ## will have to pattern match on: in order to do that we need a name to refer
    ## to those new variables we've discovered after performing a check. That's
    ## what `args` is for.
    ##
    ## Let's have a look at an example. Imagine we have a pattern like this one:
    ## `a is Wibble(1, _, [])`; after performing a runtime check to make sure `a`
    ## is indeed a `Wibble`, we'll need to perform additional checks on it's
    ## arguments: that pattern will be replaced by three new ones `a0 is 1`,
    ## `a1 is _` and `a2 is []`. Those new variables are the `args`.
    case kind*: RuntimeCheckTag
    of rcInt: vInt*: RuntimeCheckInt
    of rcFloat: vFloat*: RuntimeCheckFloat
    of rcString: vString*: RuntimeCheckString
    of rcStringPrefix: vStringPrefix*: RuntimeCheckStringPrefix
    of rcTuple: vTuple*: RuntimeCheckTuple
    of rcBitArray: vBitArray*: RuntimeCheckBitArray
    of rcVariant: vVariant*: RuntimeCheckVariant
    of rcNonEmptyList: vNonEmptyList*: RuntimeCheckNonEmptyList
    of rcEmptyList: discard

  VariantMatchKind* = enum
    vmExplicitlyMatchedOn
    vmNeverExplicitlyMatchedOn

  VariantMatchExplicitlyMatchedOn* = object of StructVariant
    usedName*: string ## The locally used name, including any alias
    name*: string ## The original name of the variant
    module*: Option[string]

  VariantMatchNeverExplicitlyMatchedOn* = object of StructVariant
    name*: string

  VariantMatch* = object
    ## All possible variant checks are automatically generated beforehand once we
    ## know we are matching on a value with a custom type.
    ## Then if the compiled case is explicitly matching on one of those, we update
    ## it to store additional information: for example how the variant is used
    ## (if qualified or unqualified and if it is aliased).
    ##
    ## This way when we get to code generation we can clump all variants that were
    ## never explicitly matched on in a single `else` block without blowing up code
    ## size!
    case kind*: VariantMatchKind
    of vmExplicitlyMatchedOn: vExplicitlyMatchedOn*: VariantMatchExplicitlyMatchedOn
    of vmNeverExplicitlyMatchedOn: vNeverExplicitlyMatchedOn*: VariantMatchNeverExplicitlyMatchedOn

  BitArrayTestKind* = enum
    btSize
    btMatch
    btCatchAllIsBytes
      ## This is a special test to check that the remaining part of a bit array
      ## has a whole number of bytes when using the `:bytes` option.
    btReadSizeIsNotNegative
      ## This test is made to ensure a given variable is positive: a segment
      ## pattern where the size is a variable with a negative value will never
      ## match. So we check this to make sure the test will fail.
    btSegmentIsFiniteFloat
      ## This test checks that the segment read by the given read action is a
      ## finite Float and not a `NaN` or `Infinity`.
      ## We need this check as `NaN` and `Infinity` will not match with float
      ## segments (like `<<_:32-float>>`) on the Erlang target and we must
      ## replicate the same behaviours on the JavaScript target as well.

  BitArrayTestCatchAllIsBytes* = object of StructVariant
    sizeSoFar*: Offset
  BitArrayTestReadSizeIsNotNegative* = object of StructVariant
    size*: ReadSize
  BitArrayTestSegmentIsFiniteFloat* = object of StructVariant
    readAction*: ReadAction

  BitArrayTest* = object
    ## When compiling a bit array pattern each segment is turned into a series of
    ## tests that all need to match in order for the pattern to succeed.
    ## Each segment might add some requirements on the total size of a bit array
    ## and/or on the value of some of its specific parts. (The whole explanation,
    ## with its examples, is upstream's doc comment of `BitArrayTest`.)
    case kind*: BitArrayTestKind
    of btSize: vSize*: SizeTest
    of btMatch: vMatch*: MatchTest
    of btCatchAllIsBytes: vCatchAllIsBytes*: BitArrayTestCatchAllIsBytes
    of btReadSizeIsNotNegative: vReadSizeIsNotNegative*: BitArrayTestReadSizeIsNotNegative
    of btSegmentIsFiniteFloat: vSegmentIsFiniteFloat*: BitArrayTestSegmentIsFiniteFloat

  SizeTest* = object
    ## Test to make sure the bit array has a specific number of bits.
    operator*: SizeOperator
    size*: Offset

  MatchTest* = object
    ## Test to make sure the segment read by the specified `read_action` matches
    ## a given value.
    value*: BitArrayMatchedValue
    readAction*: ReadAction

  BitArrayMatchedValueKind* = enum
    bmLiteralFloat
    bmLiteralInt
    bmLiteralString
    bmVariable
    bmDiscard
    bmAssign

  IntBits* = object
    ## `Result<BitVec<u8, Msb0>, IntToBitsError>`.
    case ok*: bool
    of true:
      bits*: seq[bool]
      head*: int
        ## The index of the first bit in the first byte of the `BitVec`, which
        ## its `Debug` prints: not zero only when the bits were sliced from
        ## the end of a byte.
    of false: error*: IntToBitsError

  BitArrayMatchedValueLiteralInt* = object of StructVariant
    value*: BigInt
    location*: SrcSpan
      ## This is carried around for better error reporting in case a segment
      ## is deemed unreachable: it is the location this literal value comes
      ## from in the whole pattern.
    bits*: IntBits
      ## The bits representing the given literal int, with the correct
      ## signed- and endianness as specified in the bit array segment.

  BitArrayMatchedValueLiteralString* = object of StructVariant
    value*: string
    encoding*: StringEncoding
    bytes*: seq[byte]
      ## The bytes representing the given literal string, with the correct
      ## encoding and endianness specified in the bit array segment.

  BitArrayMatchedValueAssign* = object of StructVariant
    name*: string
    value*: ref BitArrayMatchedValue

  BitArrayMatchedValue* = object
    ## A value that can be matched in a bit array pattern's segment. We do not use
    ## a `Pattern` directly since the allowed values are actually a subset of all
    ## the possible patterns: it can only contain literal floats, ints, strings,
    ## a variable name, and a discard.
    case kind*: BitArrayMatchedValueKind
    of bmLiteralFloat: vLiteralFloat*: string
    of bmLiteralInt: vLiteralInt*: BitArrayMatchedValueLiteralInt
    of bmLiteralString: vLiteralString*: BitArrayMatchedValueLiteralString
    of bmVariable: vVariable*: string
    of bmDiscard: vDiscard*: string
    of bmAssign: vAssign*: BitArrayMatchedValueAssign

  IntToBitsErrorKind* = enum
    ibUnrepresentable
    ibExceedsMaximumSize
    ibNonConstantSize

  IntToBitsErrorUnrepresentable* = object of StructVariant
    size*: int

  IntToBitsError* = object
    case kind*: IntToBitsErrorKind
    of ibUnrepresentable: vUnrepresentable*: IntToBitsErrorUnrepresentable
    of ibExceedsMaximumSize, ibNonConstantSize: discard

  StringEncoding* = enum
    seUtf8
    seUtf16
    seUtf32

  SizeOperator* = enum
    ## When performing a size test it could require that a size is exactly some
    ## specific number of bits (for example if we're matching the last segment
    ## of a bit array) or that it has at least some number of bits.
    soGreaterEqual
    soEqual

  ReadAction* = object
    ## Represents the action of reading a certain number of bits from a bit array
    ## at a given position, returning a value with the given type.
    ## Notice how the starting position and number of bits to read might not be
    ## known at compile time but also include variables!
    `from`*: Offset ## The offset to start reading the bits from.
    size*: ReadSize ## Number of _bits_ to read.
    typ*: ReadType ## The type of the read value.
    endianness*: Endianness ## Endianness of the read value.
    signed*: bool ## Signedness of the read value.

  ReadType* = enum
    ## Only a subset of all the possible Gleam types can be used for a pattern
    ## segment. We enumerate those out explicitly here.
    rtFloat
    rtInt
    rtString
    rtBitArray
    rtUtfCodepoint

  Offset* = object
    ## An offset, in bits, into a bit array. An offset contains three parts. For
    ## example, in the following pattern:
    ## ```txt
    ## <<a, b:size(a), c:size(b - 1), payload:size(c)>>
    ## ```
    ## The start of the `payload` segment is the sum of the length of `a` (which we
    ## know is 1 byte), plus the size of `b`, which is the value of `a`, plus the
    ## size of `c`, which is 1 less than the value of `b`.
    ## Here, `constant` would be `8`; `variables` would map `a` to `1`, because it
    ## is referenced once, in a segment with unit `1`; `calculations` would contain
    ## `b - 1`.
    constant*: BigInt
    variables*: OrderedTable[VariableUsage, int]
    calculations*: seq[OffsetCalculation]

  OffsetCalculation* = object
    left*: Offset
    right*: Offset
    operator*: IntOperator

  ReadSizeKind* = enum
    rsConstantBits
      ## Read a constant, compile-time-known number of bits.
    rsVariableBits
      ## Read a variable number of bits.
    rsBinaryOperator
      ## A maths expression calculating the read size from one or more variables.
    rsRemainingBits
      ## Read all the remaining bits in the bit array when using a catch all
      ## pattern.
    rsRemainingBytes

  ReadSizeVariableBits* = object of StructVariant
    variable*: ref VariableUsage
    unit*: int

  ReadSizeBinaryOperator* = object of StructVariant
    left*: ref ReadSize
    right*: ref ReadSize
    operator*: IntOperator

  ReadSize* = object
    ## The number of bits to read in a read action when reading a segment.
    case kind*: ReadSizeKind
    of rsConstantBits: vConstantBits*: BigInt
    of rsVariableBits: vVariableBits*: ReadSizeVariableBits
    of rsBinaryOperator: vBinaryOperator*: ReadSizeBinaryOperator
    of rsRemainingBits, rsRemainingBytes: discard

  VariableUsageKind* = enum
    vuPatternSegment
      ## A bit array named segment that was brought into scope in the bit array
      ## pattern itself and might be referenced by later segments.
    vuOutsideVariable
      ## A variable defined somewhere else

  VariableUsage* = object
    case kind*: VariableUsageKind
    of vuPatternSegment: vPatternSegment*: (string, ReadAction)
    of vuOutsideVariable: vOutsideVariable*: string

  DecisionKind* = enum
    deRun
      ## This is the final node of the tree, once we get to this one we know we
      ## have a body to run because a given pattern matched.
    deGuard
      ## We have to make this decision when we run into a branch that also has a
      ## guard: if it is true we can finally run the body of the branch, stored in
      ## `if_true`.
      ## If it is false we might still have to take other decisions and so we might
      ## have another `DecisionTree` to traverse, stored in `if_false`.
    deSwitch
      ## When reaching this node we'll have to see if any of the possible checks
      ## in `choices` will succeed on `var`. If it does, we know that's the path
      ## we have to go down to. If none of the checks matches, then we'll have to
      ## go down the `fallback` branch.
      ## The type system guarantees that all switches will always have at least
      ## one last choice that acts as a fallback to pick if none of the others
      ## matches; no matter the value we're matching on.
      ## In case we're dealing with exhaustive cases (for example on lists/custom
      ## types) we also keep track of the final check associated with the final
      ## branch: keep in mind, we don't actually have to run that check because
      ## we know that the type system guarantees it will always match; but it
      ## can hold useful informations for type generation so we keep it around.
    deFail
      ## This is a special node: it represents a missing pattern. If a tree
      ## contains such a node, then we know that the patterns it was compiled
      ## from are not exhaustive and the path leading to this node will describe
      ## what kind of pattern doesn't match!

  DecisionRun* = object of StructVariant
    body*: Body

  DecisionGuard* = object of StructVariant
    guard*: int
    ifTrue*: Body
    ifFalse*: ref Decision

  DecisionSwitch* = object of StructVariant
    `var`*: Variable
    choices*: seq[(RuntimeCheck, Decision)]
    fallback*: ref Decision
    fallbackCheck*: FallbackCheck

  Decision* = object
    ## This is the decision tree that a pattern matching expression gets turned
    ## into: it's a tree-like structure where each path to a root node contains a
    ## series of checks to perform at runtime to understand if a value matches with
    ## a given pattern.
    case kind*: DecisionKind
    of deRun: vRun*: DecisionRun
    of deGuard: vGuard*: DecisionGuard
    of deSwitch: vSwitch*: DecisionSwitch
    of deFail: discard

  FallbackCheckKind* = enum
    fcInfiniteCatchAll
      ## This corresponds to the catch all added at the end of a case expression
      ## matching on an infinite type.
    fcRuntimeCheck
      ## This happens when we're matching on a variant whose checks are all
      ## explicitly written down. The type system will make sure that this last
      ## check will always match, no matter what, if none of the other checks
      ## matches. We still keep the corresponding runtime check around because
      ## it's useful for code generation!
    fcCatchAll
      ## This is a special case for a catch all! It happens when we're matching
      ## on a variant and use a catch all pattern. We know exactly which
      ## variants we're skipping, so we keep track of those skipped checks
      ## (they will end up being useful for reporting missing patterns!)

  FallbackCheckRuntimeCheck* = object of StructVariant
    check*: ref RuntimeCheck

  FallbackCheckCatchAll* = object of StructVariant
    ignoredChecks*: seq[RuntimeCheck]

  FallbackCheck* = object
    ## When we have a swith in the decision tree we know there's always going to be
    ## at least one choice that comes last and we know is going to match no matter
    ## what. This might fall under three different categories.
    case kind*: FallbackCheckKind
    of fcInfiniteCatchAll: discard
    of fcRuntimeCheck: vRuntimeCheck*: FallbackCheckRuntimeCheck
    of fcCatchAll: vCatchAll*: FallbackCheckCatchAll

  CompiledCase* = object
    tree*: Decision
    subjectVariables*: seq[Variable]

  ImpossibleBitArraySegmentPatternKind* = enum
    ibsUnrepresentableInteger

  ImpossibleBitArraySegmentPatternUnrepresentableInteger* = object of StructVariant
    value*: BigInt
    size*: int
    location*: SrcSpan
    signed*: bool

  ImpossibleBitArraySegmentPattern* = object
    case kind*: ImpossibleBitArraySegmentPatternKind
    of ibsUnrepresentableInteger:
      vUnrepresentableInteger*: ImpossibleBitArraySegmentPatternUnrepresentableInteger

  UnreachablePatternReasonKind* = enum
    uprDuplicatePattern
      ## The clause is unreachable because a previous pattern
      ## matches the same case.
    uprImpossibleVariant
      ## The clause is unreachable because we have inferred the variant
      ## of the custom type that we are matching on, and this matches
      ## against one of the variants we know it isn't.
    uprImpossibleSegments
      ## The clause is unreachable because it is matching on a pattern segment
      ## that we could tell is never going to match

  UnreachablePatternReason* = object
    ## Upstream in `type_/error.rs`. It lives here, beside the segment
    ## patterns it holds, so that warnings and errors can name it without
    ## importing the checker.
    case kind*: UnreachablePatternReasonKind
    of uprDuplicatePattern, uprImpossibleVariant: discard
    of uprImpossibleSegments: vImpossibleSegments*: seq[ImpossibleBitArraySegmentPattern]

# What upstream derives (`PartialEq`, `Hash`), and the few functions the tree
# itself calls. The rest is in `exhaustiveness.nim`.

when not compiles(hash(initBigInt(0))):
  func hash*(self: BigInt): Hash =
    ## `bigints` has no hash; upstream's `BigInt` hashes its value.
    hash($self)

func `==`*(a, b: Variable): bool = a.id == b.id
func hash*(self: Variable): Hash = hash(self.id)

func `==`*(a, b: VariableUsage): bool
func `==`*(a, b: ReadSize): bool
func `==`*(a, b: Offset): bool
func hash*(self: VariableUsage): Hash
func hash*(self: ReadSize): Hash
func hash*(self: Offset): Hash

func `==`*(a, b: OffsetCalculation): bool = derivedEq(a, b)
func hash*(self: OffsetCalculation): Hash = derivedHash(self)
func `==`*(a, b: ReadAction): bool = derivedEq(a, b)
func hash*(self: ReadAction): Hash = derivedHash(self)

func `==`*(a, b: Offset): bool =
  a.constant == b.constant and a.calculations == b.calculations and
    a.variables.len == b.variables.len and
    (block:
      var same = true
      for key, value in a.variables:
        if b.variables.getOrDefault(key, -1) != value:
          same = false
          break
      same)
    # Upstream compares the maps as maps: the order does not count.

func hash*(self: Offset): Hash =
  # Upstream hashes the entries in the map's order. The entries are hashed
  # here in an order that does not depend on insertion, so that two equal
  # offsets hash the same.
  var entries: Hash = 0
  for key, value in self.variables:
    entries = entries xor hash((key, value))
  !$(hash(self.constant) !& entries !& hash(self.calculations))

func `==`*(a, b: ReadSize): bool =
  if a.kind != b.kind: return false
  case a.kind
  of rsConstantBits: a.vConstantBits == b.vConstantBits
  of rsVariableBits:
    a.vVariableBits.variable[] == b.vVariableBits.variable[] and
      a.vVariableBits.unit == b.vVariableBits.unit
  of rsBinaryOperator:
    a.vBinaryOperator.left[] == b.vBinaryOperator.left[] and
      a.vBinaryOperator.right[] == b.vBinaryOperator.right[] and
      a.vBinaryOperator.operator == b.vBinaryOperator.operator
  of rsRemainingBits, rsRemainingBytes: true

func hash*(self: ReadSize): Hash =
  case self.kind
  of rsConstantBits: !$(hash(self.kind) !& hash(self.vConstantBits))
  of rsVariableBits:
    !$(hash(self.kind) !& hash(self.vVariableBits.variable[]) !& hash(self.vVariableBits.unit))
  of rsBinaryOperator:
    !$(hash(self.kind) !& hash(self.vBinaryOperator.left[]) !&
      hash(self.vBinaryOperator.right[]) !& hash(self.vBinaryOperator.operator))
  of rsRemainingBits, rsRemainingBytes: hash(self.kind)

func `==`*(a, b: VariableUsage): bool = derivedEq(a, b)
func hash*(self: VariableUsage): Hash = derivedHash(self)

func `==`*(a, b: IntToBitsErrorUnrepresentable): bool = derivedEq(a, b)
func `==`*(a, b: IntToBitsError): bool = derivedEq(a, b)
func `==`*(a, b: IntBits): bool =
  a.ok == b.ok and (if a.ok: a.bits == b.bits else: a.error == b.error)

func `==`*(a, b: BitArrayMatchedValue): bool

func `==`*(a, b: BitArrayMatchedValueLiteralInt): bool = derivedEq(a, b)
func `==`*(a, b: BitArrayMatchedValueLiteralString): bool = derivedEq(a, b)
func `==`*(a, b: BitArrayMatchedValueAssign): bool =
  a.name == b.name and a.value[] == b.value[]
func `==`*(a, b: BitArrayMatchedValue): bool = derivedEq(a, b)
func `==`*(a, b: SizeTest): bool = derivedEq(a, b)
func `==`*(a, b: MatchTest): bool = derivedEq(a, b)
func `==`*(a, b: BitArrayTestCatchAllIsBytes): bool = derivedEq(a, b)
func `==`*(a, b: BitArrayTestReadSizeIsNotNegative): bool = derivedEq(a, b)
func `==`*(a, b: BitArrayTestSegmentIsFiniteFloat): bool = derivedEq(a, b)
func `==`*(a, b: BitArrayTest): bool = derivedEq(a, b)

func `==`*(a, b: VariantMatchExplicitlyMatchedOn): bool = derivedEq(a, b)
func `==`*(a, b: VariantMatchNeverExplicitlyMatchedOn): bool = derivedEq(a, b)
func `==`*(a, b: VariantMatch): bool = derivedEq(a, b)

func `==`*(a, b: RuntimeCheckKindInt): bool = derivedEq(a, b)
func `==`*(a, b: RuntimeCheckKindFloat): bool = derivedEq(a, b)
func `==`*(a, b: RuntimeCheckKindString): bool = derivedEq(a, b)
func `==`*(a, b: RuntimeCheckKindStringPrefix): bool = derivedEq(a, b)
func `==`*(a, b: RuntimeCheckKindTuple): bool = derivedEq(a, b)
func `==`*(a, b: RuntimeCheckKindVariant): bool = derivedEq(a, b)
func `==`*(a, b: RuntimeCheckKind): bool = derivedEq(a, b)
func hash*(self: RuntimeCheckKind): Hash = derivedHash(self)

func `==`*(a, b: RuntimeCheckInt): bool = derivedEq(a, b)
func `==`*(a, b: RuntimeCheckFloat): bool = derivedEq(a, b)
func `==`*(a, b: RuntimeCheckString): bool = derivedEq(a, b)
func `==`*(a, b: RuntimeCheckStringPrefix): bool = derivedEq(a, b)
func `==`*(a, b: RuntimeCheckTuple): bool = derivedEq(a, b)
func `==`*(a, b: RuntimeCheckBitArray): bool = derivedEq(a, b)
func `==`*(a, b: RuntimeCheckVariant): bool =
  # The labels are compared as a map, as upstream's `HashMap` is.
  a.match == b.match and a.index == b.index and a.fields == b.fields and
    a.labels.len == b.labels.len and
    (block:
      var same = true
      for key, value in a.labels:
        if b.labels.getOrDefault(key, "\0") != value:
          same = false
          break
      same)
func `==`*(a, b: RuntimeCheckNonEmptyList): bool = derivedEq(a, b)
func `==`*(a, b: RuntimeCheck): bool = derivedEq(a, b)

func `==`*(a, b: BoundValueBitArraySlice): bool = derivedEq(a, b)
func `==`*(a, b: BoundValueStringSlice): bool = derivedEq(a, b)
func `==`*(a, b: BoundValue): bool = derivedEq(a, b)
func `==`*(a, b: Body): bool = derivedEq(a, b)

func `==`*(a, b: Decision): bool
func `==`*(a, b: FallbackCheckRuntimeCheck): bool = a.check[] == b.check[]
func `==`*(a, b: FallbackCheckCatchAll): bool = derivedEq(a, b)
func `==`*(a, b: FallbackCheck): bool = derivedEq(a, b)
func `==`*(a, b: DecisionRun): bool = derivedEq(a, b)
func `==`*(a, b: DecisionGuard): bool =
  a.guard == b.guard and a.ifTrue == b.ifTrue and a.ifFalse[] == b.ifFalse[]
func `==`*(a, b: DecisionSwitch): bool =
  a.`var` == b.`var` and a.choices == b.choices and a.fallback[] == b.fallback[] and
    a.fallbackCheck == b.fallbackCheck
func `==`*(a, b: Decision): bool = derivedEq(a, b)
func `==`*(a, b: CompiledCase): bool = derivedEq(a, b)

func `==`*(a, b: ImpossibleBitArraySegmentPatternUnrepresentableInteger): bool = derivedEq(a, b)
func `==`*(a, b: ImpossibleBitArraySegmentPattern): bool = derivedEq(a, b)
func `==`*(a, b: UnreachablePatternReason): bool = derivedEq(a, b)

func location*(self: ImpossibleBitArraySegmentPattern): SrcSpan =
  case self.kind
  of ibsUnrepresentableInteger: self.vUnrepresentableInteger.location

func newBody*(clauseIndex: int): Body =
  Body(bindings: @[], clauseIndex: clauseIndex)

func assign*(self: var Body, variable: string, value: Variable) =
  ## Adds a new assignment to the body, binding `let variable = value`
  self.bindings.add (variable, BoundValue(kind: bdvVariable, vVariable: value))

func run*(_: typedesc[Decision], body: Body): Decision =
  Decision(kind: deRun, vRun: DecisionRun(body: body))

func guard*(_: typedesc[Decision], guard: int, ifTrue: Body, ifFalse: Decision): Decision =
  Decision(kind: deGuard, vGuard: DecisionGuard(guard: guard, ifTrue: ifTrue, ifFalse: box(ifFalse)))

func failure*(_: typedesc[CompiledCase]): CompiledCase =
  CompiledCase(tree: Decision(kind: deFail), subjectVariables: @[])

func simpleVariableAssignment*(_: typedesc[CompiledCase], name: string, typ: Type): CompiledCase =
  ## The decision tree for simple variable assignment, such as in the following
  ## assignment:
  ## ```gleam
  ## let x = 10
  ## ```
  let variable = Variable(id: 0, typ: typ)
  var body = newBody(0)
  body.assign(name, variable)
  CompiledCase(tree: Decision.run(body), subjectVariables: @[variable])
