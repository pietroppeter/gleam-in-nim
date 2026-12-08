## port-of: compiler-core/src/erlang/pattern.rs
## port-status: conformant
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/erlang/pattern.rs.

## The code of patterns. Included by `erlang.nim`, as upstream's `pattern.rs`
## is a submodule of `erlang.rs`: the two call each other. `PatternGenerator`
## and `AliasedLiteral` are declared there, before the function generator
## that uses them.

proc newPatternGenerator(generator: FunctionGenerator): PatternGenerator =
  PatternGenerator(generator: generator)

proc bitArraySize[B](self: PatternGenerator, builder: var B, size: TypedBitArraySize)
proc bitArrayPatternSegmentValue[B](self: PatternGenerator, builder: var B,
    segment: TypedPatternBitArraySegment)
proc bitArrayPatternSegmentSize[B](self: PatternGenerator, builder: var B,
    segment: TypedPatternBitArraySegment)

proc pattern[B](self: PatternGenerator, builder: var B, pattern: TypedPattern) =
  case pattern.kind
  of paDiscard: builder.discardPattern(pattern.vDiscard.location)
  of paFloat: builder.floatPattern(pattern.vFloat.location, pattern.vFloat.floatValue.value)
  of paInt: builder.intPattern(pattern.vInt.location, pattern.vInt.intValue)
  of paString: builder.stringPattern(pattern.vString.location, pattern.vString.value)
  of paVariable:
    let v = pattern.vVariable
    builder.variablePattern(v.location, self.generator.newErlangVariable(v.name, v.location))

  of paAssign:
    let a = pattern.vAssign
    builder.matchPattern(a.location)
    self.pattern(builder, a.pattern[])
    builder.variablePattern(a.location, self.generator.newErlangVariable(a.name, a.location))

  of paTuple:
    let tupl = builder.startTuplePattern(pattern.vTuple.location)
    for element in pattern.vTuple.elements:
      self.pattern(builder, element)
    builder.endTuplePattern(tupl)

  of paList:
    let list = pattern.vList
    for element in list.elements:
      builder.consListPattern(list.location)
      self.pattern(builder, element)
    if list.tail.isSome:
      self.pattern(builder, list.tail.get.pattern)
    else:
      builder.emptyListPattern(SrcSpan(start: list.location.stop, stop: list.location.stop))

  of paConstructor:
    let c = pattern.vConstructor
    if c.constructor.kind != inKnown:
      raiseAssert "uninferred constructor made it to codegen "
    let name = c.constructor.vKnown.name
    if c.arguments.len == 0:
      builder.atomPattern(c.nameLocation, toSnakeCase(name))
    else:
      let tupl = builder.startTuplePattern(c.location)
      builder.atomPattern(c.nameLocation, toSnakeCase(name))
      for argument in c.arguments:
        self.pattern(builder, argument.value)
      builder.endTuplePattern(tupl)

  of paStringPrefix:
    let p = pattern.vStringPrefix
    # If the constant string prefix is being aliased we need to add
    # that value to the variables that are going to be generated
    # later:
    if p.leftSideAssignment.isSome:
      let assignment = p.leftSideAssignment.get
      let prefixNameLocation = SrcSpan(start: assignment.nameStartPosition,
        stop: assignment.location.stop)
      self.variablesToAddLater[assignment.name] = AliasedLiteral(
        kind: alString, location: prefixNameLocation, stringValue: p.leftSideString)

    let bitArray = builder.startBitArrayPattern(p.location)

    # We first generate a segment matching on the literal prefix.
    builder.bitArraySegment(p.leftLocation)
    builder.stringPattern(p.leftLocation, p.leftSideString)
    builder.bitArraySegmentDefaultSize()
    builder.bitArraySegmentSpecifiers([specifier(spUtf8)])

    # We then add a segment matching on the rest of the string.
    builder.bitArraySegment(p.rightLocation)
    case p.rightSideAssignment.kind
    of anVariable:
      builder.variablePattern(p.rightLocation, self.generator.newErlangVariable(
        p.rightSideAssignment.vVariable, p.rightLocation))
    of anDiscard: builder.discardPattern(p.rightLocation)
    builder.bitArraySegmentDefaultSize()
    builder.bitArraySegmentSpecifiers([specifier(spBinary)])

    builder.endBitArrayPattern(bitArray)

  of paBitArray:
    let bitArray = builder.startBitArrayPattern(pattern.vBitArray.location)
    for segment in pattern.vBitArray.segments:
      builder.bitArraySegment(segment.location)
      self.bitArrayPatternSegmentValue(builder, segment)
      self.bitArrayPatternSegmentSize(builder, segment)
      self.generator.bitArraySegmentSpecifiers(builder, segment)
    builder.endBitArrayPattern(bitArray)

  of paBitArraySize: self.bitArraySize(builder, pattern.vBitArraySize)

  of paInvalid: raiseAssert "invalid patterns should not reach code generation"

proc bitArraySizeDivide[B](self: PatternGenerator, location: SrcSpan, builder: var B,
    left, right: TypedBitArraySize, operator: string) =
  if right.nonZeroCompileTimeNumber:
    builder.binaryOperator(location, operator)
    self.bitArraySize(builder, left)
    self.bitArraySize(builder, right)
  else:
    let cas = builder.startCase(location)
    self.bitArraySize(builder, right)
    let branches = builder.endCaseSubject(cas)

    block:
      let clause = builder.startCaseClause(location)
      builder.intPattern(location, zero)
      let guards = builder.endClausePattern(clause)
      let body = builder.endClauseGuards(guards)
      builder.intExpression(location, zero)
      builder.endClauseBody(body)

    let clause = builder.startCaseClause(location)
    let denominator = self.generator.newGeneratedVariable()
    builder.variablePattern(right.location, denominator)
    let guards = builder.endClausePattern(clause)
    let body = builder.endClauseGuards(guards)
    builder.binaryOperator(location, operator)
    self.bitArraySize(builder, left)
    builder.variable(right.location, denominator)
    builder.endClauseBody(body)
    builder.endCase(branches)

proc bitArraySize[B](self: PatternGenerator, builder: var B, size: TypedBitArraySize) =
  case size.kind
  of bsInt: builder.intExpression(size.vInt.location, size.vInt.intValue)
  of bsBlock: self.bitArraySize(builder, size.vBlock.inner[])
  of bsVariable:
    let v = size.vVariable
    if v.name in self.variablesToAddLater:
      let aliased = self.variablesToAddLater[v.name]
      if aliased.kind != alInt:
        raiseAssert "segment size that is not int made it through type checking"
      builder.intExpression(aliased.location, aliased.intValue)
    else:
      if v.constructor.isNone:
        raiseAssert "variable with no constructor"
      let variant = v.constructor.get.variant
      case variant.kind
      of vcModuleConstant:
        self.generator.inlinedConstant(builder, variant.vModuleConstant.literal)
      of vcLocalVariable:
        let location = variant.vLocalVariable.location
        builder.variable(location, self.generator.localVarName(location))
      of vcModuleFn, vcRecord: raiseAssert "invalid segment"
  of bsBinaryOperator:
    let b = size.vBinaryOperator
    let operator =
      case b.operator
      of ioAdd: "+"
      of ioSubtract: "-"
      of ioMultiply: "*"
      of ioDivide:
        self.bitArraySizeDivide(b.location, builder, b.left[], b.right[], "div")
        return
      of ioRemainder:
        self.bitArraySizeDivide(b.location, builder, b.left[], b.right[], "rem")
        return
    builder.binaryOperator(b.location, operator)
    self.bitArraySize(builder, b.left[])
    self.bitArraySize(builder, b.right[])

proc bitArrayPatternSegmentValue[B](self: PatternGenerator, builder: var B,
    segment: TypedPatternBitArraySegment) =
  let value = segment.value[]
  if value.kind != paAssign:
    # If the pattern is not an assign, it needs no extra care, we can
    # just produce the code for such pattern!
    self.pattern(builder, value)
    return

  # But if we're dealing with an assign pattern inside a bit array
  # segment we have to give it the same treatment we reserve for string
  # prefixes: in Gleam we can write `<<1 as a, _:bits>>` but in Erlang we
  # can't produce the following pattern: `<<1 = A, _:bits>>`.
  # So what we will do is match on the literal value and keep track of
  # the constant value we'll have to add into scope later.
  let assign = value.vAssign
  let inner = assign.pattern[]
  let aliasedValue =
    case inner.kind
    of paInt: AliasedLiteral(kind: alInt, location: assign.location,
      intValue: inner.vInt.intValue)
    of paFloat: AliasedLiteral(kind: alFloat, location: assign.location,
      floatValue: inner.vFloat.floatValue)
    of paString: AliasedLiteral(kind: alString, location: assign.location,
      stringValue: inner.vString.value)
    # Aliasing a discard is the same as just producing a variable
    # pattern, that makes things even simpler, we can just produce the
    # code for a variable pattern with the wanted name and call it a day
    of paDiscard:
      builder.variablePattern(assign.location,
        self.generator.newErlangVariable(assign.name, assign.location))
      return
    else:
      raiseAssert "invalid pattern inside aliased bit array pattern segment"

  self.variablesToAddLater[assign.name] = aliasedValue
  self.pattern(builder, inner)

proc bitArrayPatternSegmentSize[B](self: PatternGenerator, builder: var B,
    segment: TypedPatternBitArraySegment) =
  let size = segment.size
  if size.isNone:
    builder.bitArraySegmentDefaultSize()
    return
  if size.get[].kind != paBitArraySize:
    raiseAssert "invalid size in pattern size segment"
  self.bitArraySize(builder, size.get[].vBitArraySize)
