## port-of: compiler-core/src/javascript/expression.rs
## port-status: conformant
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/javascript/expression.rs.

## The generator of expressions, statements and constants, for one function
## or constant of a module. Included into `javascript.nim`.
##
## How this differs from the Rust:
##
## - Upstream's `Generator` here is `ExprGenerator`, a `ref`, as the module
##   generator of `javascript.nim` is already called `Generator`.
## - The closures upstream passes to `not_in_tail_position`, `wrap_block` and
##   `immediately_invoked_function_expression` are templates with a body.
##   Each runs where upstream's closure runs, so the order of effects (the
##   counters of variables, the tracker) is the same.
## - `int`, `float` and `string` are `jsInt`, `jsFloat` and `jsString`.

const
  ASSIGNMENT_VAR = "$"
    ## Upstream in `decision.rs`.
  PIPE_VARIABLE = "_pipe"
  BLOCK_VARIABLE = "_block"
  USE_ASSIGNMENT_VARIABLE = "_use"
  RECORD_UPDATE_VARIABLE = "_record"
  CAPTURE_VARIABLE = "_capture"
  ASSERT_SUBJECT_VARIABLE = "_assert_subject"
  ASSERT_FAIL_VARIABLE = "_assert_fail"

type
  Ordering = enum
    ## Determines whether we can lift blocks into statement level instead of using
    ## immediately invoked function expressions. Consider the following piece of code:
    ##
    ## ```gleam
    ## some_function(function_with_side_effect(), {
    ##   let a = 10
    ##   other_function_with_side_effects(a)
    ## })
    ## ```
    ## Here, if we lift the block that is the second argument of the function, we
    ## would end up running `other_function_with_side_effects` before
    ## `function_with_side_effects`. This would be invalid, as code in Gleam should be
    ## evaluated left-to-right, top-to-bottom. In this case, the ordering would be
    ## `Strict`, indicating that we cannot lift the block.
    ##
    ## However, in this example:
    ##
    ## ```gleam
    ## let value = !{
    ##   let value = False
    ##   some_function_with_side_effect()
    ##   value
    ## }
    ## ```
    ## The only expression is the block, meaning it can be safely lifted without
    ## changing the evaluation order of the program. So the ordering is `Loose`.
    orStrict
    orLoose

  PositionKind = enum
    poTail
      ## We are compiling the last expression in a function, meaning that it should
      ## use `return` to return the value it produces from the function.
    poStatement
      ## We are inside a function, but the value of this expression isn't being
      ## used, so we don't need to do anything with the returned value.
    poExpression
      ## The value of this expression needs to be used inside another expression,
      ## so we need to use the value that is returned by this expression.
    poAssign
      ## We are compiling an expression inside a block, meaning we must assign
      ## to the `_block` variable at the end of the scope, because blocks are not
      ## expressions in JS.
      ## Since JS doesn't have variable shadowing, we must store the name of the
      ## variable being used, which will include the incrementing counter.
      ## For example, `block$2`

  Position = object
    case kind: PositionKind
    of poTail, poStatement: discard
    of poExpression: vExpression: Ordering
    of poAssign: vAssign: string

  CurrentFunction = enum
    ## Tracking where the current function is a module function or an anonymous function.
    cfModule
      ## The current function is a module function
    cfModuleWithShadowingArgument
      ## The current function is a module function, but one of its arguments shadows
      ## the reference to itself so it cannot recurse.
    cfAnonymous
      ## The current function is an anonymous function

  Scope = object
    ## The variables in scope while generating the code for a function.
    ##
    ## User variables are tracked in a map keyed by name, so a shadowed name can be
    ## given a unique JavaScript identifier. The compiler synthesised variables
    ## (the `$` case subject, `_pipe`, `_block`, ...) are held in their own fields
    ## instead. They can't be referenced by user code, and a branch that generates
    ## directly into its enclosing scope needs to restore the user variables while
    ## leaving the synthesised counters advanced, so that later code doesn't
    ## redeclare one of them.
    userVariables: Table[string, int]
    highWater: Table[string, int]
      ## The highest suffix handed out for each user variable still declared in
      ## the current JS scope, kept across a directly matching `case` branch so a
      ## variable that leaked out of it is not redeclared by a later `let`.
    assignment: Option[int]
    pipe: Option[int]
    blockVar: Option[int]
    useAssignment: Option[int]
    recordUpdate: Option[int]
    capture: Option[int]
    assertSubject: Option[int]
    assertFail: Option[int]

  ExprGenerator = ref object
    moduleName: string
    srcPath: string
    lineNumbers: LineNumbers
    functionName: string
    functionArguments: seq[Option[string]]
    currentFunction: CurrentFunction
    currentScope: Scope
    functionPosition: Position
    scopePosition: Position
    tracker: UsageTracker
      ## We register whether these features are used within an expression so that
      ## the module generator can output a suitable function if it is needed.
    tailRecursionUsed: bool
      ## We track whether tail call recursion is used so that we can render a loop
      ## at the top level of the function to use in place of pushing new stack
      ## frames.
    statementLevel: seq[Document]
      ## Statements to be compiled when lifting blocks into statement scope.
      ## For example, when compiling the following code:
      ## ```gleam
      ## let a = {
      ##   let b = 1
      ##   b + 1
      ## }
      ## ```
      ## There will be 2 items in `statement_level`: The first will be `let _block;`
      ## The second will be the generated code for the block being assigned to `a`.
      ## This lets use return `_block` as the value that the block evaluated to,
      ## while still including the necessary code in the output at the right place.
      ##
      ## Once the `let` statement has compiled its value, it will add anything accumulated
      ## in `statement_level` to the generated code, so it will result in:
      ##
      ## ```javascript
      ## let _block;
      ## {...}
      ## let a = _block;
      ## ```
    letAssertAlwaysPanics: bool
      ## This will be true if we've generated a `let assert` statement that we know
      ## is guaranteed to throw.
      ## This means we can stop code generation for all the following statements
      ## in the same block!
    sourceMapBuilder: Option[SourceMapBuilder]

  AssertExpression = enum
    aeLiteral
    aeExpression
    aeUnevaluated

  Context = enum
    ## The context where the constant expression is used, it might be inside a
    ## function call, or in the definition of another constant.
    ##
    ## Based on the context we might want to annotate pure function calls as
    ## "@__PURE__".
    cxConstant
    cxGuard

  BitArraySegmentTypeKind = enum
    bsBitArray
    bsInt
    bsFloat
    bsString
    bsUtfCodepoint

  BitArraySegmentType = object
    kind: BitArraySegmentTypeKind
    encoding: StringEncoding ## For `bsString` and `bsUtfCodepoint`.

  BitArraySegmentDetails = object
    typ: BitArraySegmentType
    size: Document
    sizeValue: Option[BigInt]
      ## The size of the bit array segment stored as a BigInt.
      ## This has a value when the segment's size is known at compile time.
    endianness: ast.Endianness

func tail(): Position = Position(kind: poTail)
func statementPosition(): Position = Position(kind: poStatement)
func expressionPosition(ordering: Ordering): Position =
  Position(kind: poExpression, vExpression: ordering)
func assignPosition(name: string): Position = Position(kind: poAssign, vAssign: name)

func isTail(self: Position): bool = self.kind == poTail

func ordering(self: Position): Ordering =
  case self.kind
  of poExpression: self.vExpression
  of poTail, poAssign, poStatement: orLoose

func canRecurse(self: CurrentFunction): bool =
  case self
  of cfModule: true
  of cfModuleWithShadowingArgument: false
  of cfAnonymous: false

# -- Scope -----------------------------------------------------------------

func newScope(userVariables: Table[string, int]): Scope =
  Scope(userVariables: userVariables)

func counter(self: Scope, name: string): Option[int] =
  ## The counter for a variable name, whether user or synthesised.
  case name
  of ASSIGNMENT_VAR: self.assignment
  of PIPE_VARIABLE: self.pipe
  of BLOCK_VARIABLE: self.blockVar
  of USE_ASSIGNMENT_VARIABLE: self.useAssignment
  of RECORD_UPDATE_VARIABLE: self.recordUpdate
  of CAPTURE_VARIABLE: self.capture
  of ASSERT_SUBJECT_VARIABLE: self.assertSubject
  of ASSERT_FAIL_VARIABLE: self.assertFail
  else:
    if name in self.userVariables: some(self.userVariables[name]) else: none(int)

proc setCounter(self: var Scope, name: string, value: int) =
  ## Set the counter for a variable name, whether user or synthesised.
  case name
  of ASSIGNMENT_VAR: self.assignment = some(value)
  of PIPE_VARIABLE: self.pipe = some(value)
  of BLOCK_VARIABLE: self.blockVar = some(value)
  of USE_ASSIGNMENT_VARIABLE: self.useAssignment = some(value)
  of RECORD_UPDATE_VARIABLE: self.recordUpdate = some(value)
  of CAPTURE_VARIABLE: self.capture = some(value)
  of ASSERT_SUBJECT_VARIABLE: self.assertSubject = some(value)
  of ASSERT_FAIL_VARIABLE: self.assertFail = some(value)
  else: self.userVariables[name] = value

proc advanceCounter(self: var Scope, name: string) =
  ## Advance the counter for a name to its next suffix, skipping any suffix
  ## already handed out for it in the current scope so a name that leaked out
  ## of a directly matching branch can't be redeclared.
  let c = self.counter(name)
  let inScope = if c.isSome: c.get + 1 else: 0
  let highWater = if name in self.highWater: self.highWater[name] + 1 else: 0
  let next = max(inScope, highWater)
  self.setCounter(name, next)
  # Only user variables leak out of a directly matching branch; the
  # synthesised counters survive the restore on their own.
  if name in self.userVariables:
    self.highWater[name] = next

func userVariables(self: Scope): Table[string, int] =
  ## The user variables currently in scope.
  self.userVariables

proc restoreUserVariables(self: var Scope, previous: Table[string, int]) =
  ## Restore previously saved user variables, returning to a previous scope.
  self.userVariables = previous

# -- Free functions --------------------------------------------------------

func fromExpression(expression: TypedExpr): AssertExpression =
  if expression.isLiteral: aeLiteral else: aeExpression

proc ecoStringInt(value: string): Document =
  var output = ""
  if value.startsWith('-'):
    output.add '-'
  elif value.startsWith('+'):
    output.add '+'
  var value = value
  while value.len > 0 and value[0] in {'+', '-'}: value = value[1 .. ^1]
  for prefix in ["0x", "0o", "0b"]:
    if value.startsWith(prefix):
      output.add prefix
      while value.startsWith(prefix): value = value[2 .. ^1]
      break
  while value.len > 0 and value[0] in {'0', '_'}: value = value[1 .. ^1]
  if value.len == 0:
    output.add '0'
  output.add value
  output.toDoc

proc jsInt(value: string): Document =
  ## Upstream `int`.
  ecoStringInt(value)

proc jsFloat(value: string): Document =
  ## Upstream `float`.
  var output = ""
  if value.startsWith('-'):
    output.add '-'
  elif value.startsWith('+'):
    output.add '+'
  var value = value
  while value.len > 0 and value[0] in {'+', '-'}: value = value[1 .. ^1]
  while value.len > 0 and value[0] in {'0', '_'}: value = value[1 .. ^1]
  if value.len > 0 and value[0] in {'.', 'e', 'E'}:
    output.add '0'
  output.add value
  output.toDoc

proc floatFromValue(value: float): Document =
  if value == Inf:
    infinityDocument
  elif value == NegInf:
    minusInfinityDocument
  elif value != value:
    # NOTE: this case is probably unnecessary, as this function is only
    # invoked with `LiteralFloatValue` values, which cannot be nan.
    nanDocument
  else:
    rustFloat(value).toDoc

proc fromSegment[Value](segment: BitArraySegment[Value, Type]): BitArraySegmentType =
  if segment.typ.isInt:
    BitArraySegmentType(kind: bsInt)
  elif segment.typ.isFloat:
    BitArraySegmentType(kind: bsFloat)
  elif segment.typ.isBitArray:
    BitArraySegmentType(kind: bsBitArray)
  elif segment.typ.isString:
    let encoding =
      if segment.hasUtf16Option: seUtf16
      elif segment.hasUtf32Option: seUtf32
      else: seUtf8
    BitArraySegmentType(kind: bsString, encoding: encoding)
  elif segment.typ.isUtfCodepoint:
    let encoding =
      if segment.hasUtf16CodepointOption: seUtf16
      elif segment.hasUtf32CodepointOption: seUtf32
      else: seUtf8
    BitArraySegmentType(kind: bsUtfCodepoint, encoding: encoding)
  else:
    raiseAssert "Invalid bit array segment type reached code generation"

proc jsString(value: string): Document =
  ## Upstream `string`.
  if '\n' in value:
    value.replace("\n", "\\n").toDoc.surround(doubleQuoteDocument, doubleQuoteDocument)
  else:
    value.toDoc.surround(doubleQuoteDocument, doubleQuoteDocument)

proc array(elements: openArray[Document]): Document =
  let elements = join(elements, commaBreakDocument)
  if elements.isEmpty:
    # Do not add a trailing comma since that adds an 'undefined' element
    openCloseSquareDocument
  else:
    docvec(openSquareDocument, docvec(emptyBreakDocument, elements).nest(INDENT),
      trailingCommaBreakDocument, closeSquareDocument).group

proc callArguments(elements: openArray[Document]): Document =
  let elements = join(elements, commaBreakDocument)
  if elements.isEmpty:
    return openCloseParenDocument
  docvec(openParenDocument, docvec(emptyBreakDocument, elements).nest(INDENT),
    trailingCommaBreakDocument, closeParenDocument).group

proc constructRecord(module: Option[string], name: string,
    arguments: openArray[Document]): Document =
  let anyArguments = arguments.len > 0
  let argumentsDoc = docvec(emptyBreakDocument, join(arguments, commaBreakDocument)).nest(INDENT)
  let name =
    if module.isSome: docvec(dollarDocument, module.get, dotDocument, name)
    else: name.toDoc
  if anyArguments:
    docvec(newSpaceDocument, name, openParenDocument, argumentsDoc,
      trailingCommaBreakDocument, closeParenDocument).group
  else:
    docvec(newSpaceDocument, name, openCloseParenDocument)

func handlesOwnReturn(self: TypedExpr): bool =
  case self.kind
  of teTodo, teCall, teCase, tePanic, teBlock, teEcho, tePipeline, teRecordUpdate: true
  of teInt, teFloat, teString, teVar, teFn, teList, teBinOp, teRecordAccess,
      tePositionalAccess, teModuleSelect, teTuple, teTupleIndex, teBitArray, teNegateBool,
      teNegateInt, teInvalid: false

func isOperatorToWrap(self: BinOp): bool =
  self != boMultInt

func isJsScalar(t: Type): bool =
  t.isInt or t.isFloat or t.isBool or t.isNilType or t.isString

func expressionRequiresSemicolon(expression: TypedExpr): bool =
  case expression.kind
  of teInt, teFn, teVar, teList, teCall, teEcho, teFloat, teString, teBinOp, teTuple,
      teNegateInt, teBitArray, teTupleIndex, teNegateBool, teRecordAccess,
      tePositionalAccess, teModuleSelect: true
  of teTodo, teCase, tePanic, tePipeline, teRecordUpdate, teInvalid, teBlock: false

proc immediatelyInvokedFunctionExpressionDocument(document: Document): Document =
  ## Wrap a document in an immediately invoked function expression
  docvec(
    docvec(openParenOpenCloseParenEqualArrowOpenCurlyDocument, breakableSpaceDocument,
      document).nest(INDENT),
    breakableSpaceDocument,
    closeCurlyCloseParenOpenCloseParenDocument).group

proc u8Slice(bytes: openArray[uint8]): Document =
  var docs: seq[Document]
  for byte in bytes: docs.add toDoc(int(byte))
  join(docs, commaSpaceDocument)

# -- The generator ---------------------------------------------------------

proc newExprGenerator(moduleName, srcPath: string, lineNumbers: LineNumbers,
    functionName: string, functionArguments: seq[Option[string]], tracker: UsageTracker,
    initialScopeVars: Table[string, int],
    sourceMapBuilder: Option[SourceMapBuilder]): ExprGenerator =
  var currentScope = newScope(initialScopeVars)
  var currentFunction = cfModule
  for name in functionArguments:
    if name.isNone: continue
    # Initialise the function arguments
    currentScope.setCounter(name.get, 0)
    # If any of the function arguments shadow the current function then
    # recursion is no longer possible.
    if functionName == name.get:
      currentFunction = cfModuleWithShadowingArgument
  ExprGenerator(tracker: tracker, moduleName: moduleName, srcPath: srcPath,
    lineNumbers: lineNumbers, functionName: functionName,
    functionArguments: functionArguments, tailRecursionUsed: false,
    currentScope: currentScope, currentFunction: currentFunction,
    functionPosition: tail(), scopePosition: tail(), letAssertAlwaysPanics: false,
    sourceMapBuilder: sourceMapBuilder)

proc localVar(self: ExprGenerator, name: string): string =
  let c = self.currentScope.counter(name)
  if c.isNone:
    self.currentScope.setCounter(name, 0)
    maybeEscapeIdentifier(name)
  elif c.get == 0:
    maybeEscapeIdentifier(name)
  elif name == "$":
    "$" & $c.get
  else:
    name & "$" & $c.get

proc nextLocalVar(self: ExprGenerator, name: string): string =
  self.currentScope.advanceCounter(name)
  self.localVar(name)

proc sourceMapTracker(self: ExprGenerator, startIndex: int): Document =
  createCursorPositionObserver(self.sourceMapBuilder, self.lineNumbers, startIndex)

template notInTailPosition(self: ExprGenerator, order: Option[Ordering],
    compile: untyped): untyped =
  ## If ordering is None, it is inherited from the parent scope.
  ## It will be None in cases like `!x`, where `x` can be lifted
  ## only if the ordering is already loose.
  let newOrdering = if order.isSome: order.get else: self.scopePosition.ordering
  let savedFunctionPosition = self.functionPosition
  self.functionPosition = expressionPosition(newOrdering)
  let savedScopePosition = self.scopePosition
  self.scopePosition = expressionPosition(newOrdering)
  let notInTailResult = block:
    compile
  self.functionPosition = savedFunctionPosition
  self.scopePosition = savedScopePosition
  notInTailResult

template strict(): Option[Ordering] = some(orStrict)
template loose(): Option[Ordering] = some(orLoose)
template inherit(): Option[Ordering] = none(Ordering)

# Forward declarations: the generator is mutually recursive, and some of it
# is in `decision.nim`.
proc expression(self: ExprGenerator, expression: TypedExpr): Document
proc statements(self: ExprGenerator, statements: openArray[TypedStatement]): Document
proc wrapExpression(self: ExprGenerator, expression: TypedExpr): Document
proc childExpression(self: ExprGenerator, expression: TypedExpr): Document
proc assignment(self: ExprGenerator, assignment: TypedAssignment): Document
proc assert(self: ExprGenerator, assert: TypedAssert): Document
proc echo(self: ExprGenerator, expression: Document, message: Option[ref TypedExpr],
  location: SrcSpan): Document
proc callWithDocArguments(self: ExprGenerator, fun: TypedExpr,
  arguments: seq[Document]): Document
proc binOpWithDocOperands(self: ExprGenerator, name: BinOp, left, right: Document,
  typ: Type): Document
proc throwError(self: ExprGenerator, errorName: string, message: Document,
  location: SrcSpan, fields: seq[(string, Document)]): Document
proc equal(self: ExprGenerator, left, right: TypedExpr, shouldBeEqual: bool): Document
proc printBinOp(self: ExprGenerator, left, right: TypedExpr, op: string): Document
proc recordConstructor(self: ExprGenerator, typ: Type, qualifier: Option[string],
  variantName, name: string, arity: int): Document
proc list(self: ExprGenerator, elements: openArray[TypedExpr]): Document
proc prepend(self: ExprGenerator, elements: openArray[TypedExpr], tail: TypedExpr): Document
proc constantExpression(self: ExprGenerator, context: Context,
  expression: TypedConstant): Document
proc guard(self: ExprGenerator, guard: TypedClauseGuard): Document
proc decisionCase(compiledCase: CompiledCase, clauses: openArray[TypedClause],
  subjects: openArray[TypedExpr], generator: ExprGenerator): Document
proc decisionLet(compiledCase: CompiledCase, subject: TypedExpr, kind: AssignmentKind[TypedExpr],
  generator: ExprGenerator, pattern: TypedPattern): Document

proc functionBody(self: ExprGenerator, body: openArray[TypedStatement],
    arguments: openArray[TypedArg]): Document

proc tailCallLoop(self: ExprGenerator, body: Document,
    arguments: openArray[TypedArg]): Document =
  var loopAssignments: seq[Document]
  for arg in arguments:
    let name = arg.getVariableName
    if name.isSome:
      let variable = maybeEscapeIdentifier(name.get)
      loopAssignments.add docvec(self.sourceMapTracker(arg.location.start), letSpaceDocument,
        variable, spaceEqualLoopDollarDocument, name.get, semicolonDocument, lineDocument)
  docvec(whileTrueOpenParenDocument,
    docvec(lineDocument, concat(loopAssignments), body).nest(INDENT),
    lineDocument, closeCurlyDocument)

proc functionBody(self: ExprGenerator, body: openArray[TypedStatement],
    arguments: openArray[TypedArg]): Document =
  let body = self.statements(body)
  if self.tailRecursionUsed:
    self.tailCallLoop(body, arguments)
  else:
    body

proc addStatementLevel(self: ExprGenerator, expression: Document): Document =
  if self.statementLevel.len == 0:
    expression
  else:
    var statements = move self.statementLevel
    self.statementLevel = @[]
    statements.add expression
    join(statements, lineDocument)

proc statement(self: ExprGenerator, statement: TypedStatement): Document =
  let expressionDoc =
    case statement.kind
    of stExpression: self.expression(statement.vExpression)
    of stAssignment: self.assignment(statement.vAssignment[])
    of stUse: self.expression(statement.vUse.call[])
    of stAssert: self.assert(statement.vAssert)
  self.addStatementLevel(expressionDoc)

proc wrapReturn(self: ExprGenerator, document: Document): Document =
  case self.scopePosition.kind
  of poTail: docvec(returnSpaceDocument, document, semicolonDocument)
  of poExpression, poStatement: document
  of poAssign:
    docvec(self.scopePosition.vAssign, spaceEqualSpaceDocument, document, semicolonDocument)

proc emptyList(self: ExprGenerator): Document =
  ## Return the singleton empty list; all empty lists are the same underlying
  ## reference, which makes comparison faster.
  self.tracker.listEmptyConstUsed = true
  dollarListDollarEmptyDollarConstDocument

proc negateWith(self: ExprGenerator, with: Document, value: TypedExpr): Document =
  self.notInTailPosition(inherit()):
    docvec(with, self.wrapExpression(value))

proc bitArraySegmentDetails(self: ExprGenerator,
    segment: TypedExprBitArraySegment): BitArraySegmentDetails =
  let size = segment.size
  let unit = segment.unit
  var sizeValue: Option[BigInt]
  var sizeDoc: Document
  if size.isSome and size.get[].kind == teInt:
    let v = size.get[].vInt.intValue * initBigInt(int(unit))
    sizeDoc = toDoc($v)
    sizeValue = some(v)
  elif size.isSome:
    sizeDoc = self.notInTailPosition(strict()):
      self.wrapExpression(size.get[])
    if unit != 1:
      sizeDoc = sizeDoc.group.append(spaceTimesSpaceDocument.append(toDoc(int(unit))))
  else:
    let v = if segment.typ.isInt: 8 else: 64
    sizeValue = some(initBigInt(v))
    sizeDoc = toDoc(v)
  BitArraySegmentDetails(typ: fromSegment(segment), size: sizeDoc, sizeValue: sizeValue,
    endianness: segment.endianness)

proc segmentDocument[Value](self: ExprGenerator, segment: BitArraySegment[Value, Type],
    value: Document, details: BitArraySegmentDetails,
    literalInt: Option[BigInt]): Option[Document] =
  ## The part shared by `bit_array` and `constant_bit_array`: the document of
  ## one segment, or nothing when its size is not positive. `literalInt` is
  ## the value of the segment when it is an integer literal.
  case details.typ.kind
  of bsBitArray:
    if segment.size.isSome:
      self.tracker.bitArraySliceUsed = true
      some(docvec(bitArraySliceOpenParenDocument, value, commaZeroCommaSpace,
        details.size, closeParenDocument))
    else:
      some(value)
  of bsInt:
    let sizeValue = details.sizeValue
    if sizeValue.isSome and sizeValue.get <= initBigInt(0):
      none(Document)
    elif sizeValue.isSome and literalInt.isSome and
        sizeValue.get <= initBigInt(SAFE_INT_SEGMENT_MAX_SIZE) and
        sizeValue.get mod initBigInt(8) == initBigInt(0):
      let bytes = bitArraySegmentIntValueToBytes(literalInt.get, sizeValue.get,
        segment.endianness)
      some(u8Slice(bytes))
    elif sizeValue.isSome and sizeValue.get == initBigInt(8):
      some(value)
    else:
      self.tracker.sizedIntegerSegmentUsed = true
      let isBig = jsBool(segment.endianness.isBig)
      some(docvec(sizedIntOpenParenDocument, value, commaSpaceDocument, details.size,
        commaSpaceDocument, isBig, closeParenDocument))
  of bsFloat:
    self.tracker.floatBitArraySegmentUsed = true
    let isBig = jsBool(details.endianness.isBig)
    some(docvec(sizedFloatOpenParenDocument, value, commaSpaceDocument, details.size,
      commaSpaceDocument, isBig, closeParenDocument))
  of bsString:
    case details.typ.encoding
    of seUtf8:
      self.tracker.stringBitArraySegmentUsed = true
      some(docvec(stringBitsOpenParenDocument, value, closeParenDocument))
    of seUtf16:
      self.tracker.stringUtf16BitArraySegmentUsed = true
      some(docvec(stringToUtf16OpenParenDocument, value, commaSpaceDocument,
        jsBool(details.endianness.isBig), closeParenDocument))
    of seUtf32:
      self.tracker.stringUtf32BitArraySegmentUsed = true
      some(docvec(stringToUtf32OpenParenDocument, value, commaSpaceDocument,
        jsBool(details.endianness.isBig), closeParenDocument))
  of bsUtfCodepoint:
    case details.typ.encoding
    of seUtf8:
      self.tracker.codepointBitArraySegmentUsed = true
      some(docvec(codepointBitsOpenParenDocument, value, closeParenDocument))
    of seUtf16:
      self.tracker.codepointUtf16BitArraySegmentUsed = true
      some(docvec(codepointToUtf16OpenParenDocument, value, commaSpaceDocument,
        jsBool(details.endianness.isBig), closeParenDocument))
    of seUtf32:
      self.tracker.codepointUtf32BitArraySegmentUsed = true
      some(docvec(codepointToUtf32OpenParenDocument, value, commaSpaceDocument,
        jsBool(details.endianness.isBig), closeParenDocument))

proc bitArray(self: ExprGenerator, segments: openArray[TypedExprBitArraySegment]): Document =
  self.tracker.bitArrayLiteralUsed = true
  # Collect all the values used in segments.
  var documents: seq[Document]
  for segment in segments:
    let value = self.notInTailPosition(strict()):
      self.wrapExpression(segment.value[])
    let details = self.bitArraySegmentDetails(segment)
    let literalInt =
      if segment.value[].kind == teInt: some(segment.value[].vInt.intValue)
      else: none(BigInt)
    let document = self.segmentDocument(segment, value, details, literalInt)
    if document.isSome: documents.add document.get
  docvec(toBitArrayOpenParenDocument, array(documents), closeParenDocument)

template immediatelyInvokedFunctionExpression(self: ExprGenerator,
    compile: untyped): Document =
  ## Wrap an expression in an immediately invoked function expression
  # Save initial state
  let savedScopePosition = self.scopePosition
  self.scopePosition = tail()
  let savedStatementLevel = move self.statementLevel
  self.statementLevel = @[]
  # Set state for in this iife
  let savedCurrentScope = self.currentScope
  # Generate the expression
  let iifeResult = block:
    compile
  let iifeDoc = immediatelyInvokedFunctionExpressionDocument(self.addStatementLevel(iifeResult))
  # Reset
  self.currentScope = savedCurrentScope
  self.scopePosition = savedScopePosition
  self.statementLevel = savedStatementLevel
  self.wrapReturn(iifeDoc)

template wrapBlock(self: ExprGenerator, compile: untyped): Document =
  let blockVariable = self.nextLocalVar(BLOCK_VARIABLE)
  # Save initial state
  let savedScopePosition = self.scopePosition
  self.scopePosition = assignPosition(blockVariable)
  let savedFunctionPosition = self.functionPosition
  self.functionPosition = expressionPosition(orStrict)
  # Generate the expression
  let statementDoc = block:
    compile
  # Reset
  self.scopePosition = savedScopePosition
  self.functionPosition = savedFunctionPosition
  self.statementLevel.add docvec(letSpaceDocument, blockVariable, semicolonDocument)
  self.statementLevel.add statementDoc
  self.wrapReturn(blockVariable.toDoc)

func isStatementLike(expression: TypedExpr): bool =
  ## The expressions `wrap_expression` puts in a block or a function: JS
  ## statements.
  case expression.kind
  of tePanic, teTodo, teCase, tePipeline: true
  of teRecordUpdate:
    # Record updates that assign a variable generate multiple statements
    expression.vRecordUpdate.updatedRecordAssignedName.isSome
  else: false

proc wrapExpression(self: ExprGenerator, expression: TypedExpr): Document =
  ## Use the `_block` variable if the expression is JS statement.
  if self.scopePosition.kind in {poTail, poAssign}:
    self.expression(expression)
  elif expression.isStatementLike and self.scopePosition.kind == poExpression and
      self.scopePosition.vExpression == orLoose:
    self.wrapBlock(self.expression(expression))
  elif expression.isStatementLike and self.scopePosition.kind == poExpression and
      self.scopePosition.vExpression == orStrict:
    self.immediatelyInvokedFunctionExpression(self.expression(expression))
  else:
    self.expression(expression)

proc childExpression(self: ExprGenerator, expression: TypedExpr): Document =
  ## Wrap an expression using the `_block` variable if required due to being
  ## a JS statement, or in parens if required due to being an operator or
  ## a function literal.
  let wrap =
    (expression.kind == teBinOp and expression.vBinOp.operator.isOperatorToWrap) or
    expression.kind == teFn
  if not wrap:
    return self.wrapExpression(expression)
  let document = self.expression(expression)
  case self.scopePosition.kind
  # Here the document is a return statement: `return <expr>;`
  # or an assignment: `_block = <expr>;`
  of poTail, poAssign, poStatement: document
  of poExpression: docvec(openParenDocument, document, closeParenDocument)

proc variable(self: ExprGenerator, name: string, constructor: ValueConstructor): Document =
  case constructor.variant.kind
  of vcRecord:
    let r = constructor.variant.vRecord
    self.recordConstructor(constructor.typ, none(string), r.name, name, r.arity)
  of vcModuleFn, vcModuleConstant, vcLocalVariable:
    self.localVar(name).toDoc

proc simpleVariableAssignment(self: ExprGenerator, name: string, value: TypedExpr,
    location: SrcSpan): Document

proc pipeline(self: ExprGenerator, firstValue: TypedPipelineAssignment,
    assignments: openArray[(TypedPipelineAssignment, PipelineAssignmentKind)],
    final: TypedExpr): Document =
  var documents: seq[Document]
  var allAssignments = @[firstValue]
  for (assignment, _) in assignments: allAssignments.add assignment
  var latestLocalVar: Option[string]
  for assignment in allAssignments:
    # An echo in a pipeline won't result in an assignment, instead it
    # just prints the previous variable assigned in the pipeline.
    let value = assignment.value[]
    if value.kind == teEcho and value.vEcho.expression.isNone:
      documents.add(self.notInTailPosition(strict()) do:
        let variable = latestLocalVar.get
        self.echo(variable.toDoc, value.vEcho.message, value.vEcho.location))
      documents.add semicolonDocument
    else:
      # Otherwise we assign the intermediate pipe value to a variable.
      let assignmentDocument = self.notInTailPosition(strict()):
        self.simpleVariableAssignment(assignment.name, value, assignment.location)
      documents.add self.addStatementLevel(assignmentDocument)
      latestLocalVar = some(self.localVar(assignment.name))
    documents.add lineDocument
  if final.kind == teEcho and final.vEcho.expression.isNone:
    let variable = latestLocalVar.get
    documents.add self.echo(variable.toDoc, final.vEcho.message, final.vEcho.location)
    case self.scopePosition.kind
    of poStatement: documents.add semicolonDocument
    of poExpression, poTail, poAssign: discard
  else:
    let finalDoc = self.expression(final)
    documents.add self.addStatementLevel(finalDoc)
  concat(documents).forceBreak

proc expressionFlatteningBlocks(self: ExprGenerator, expression: TypedExpr): Document =
  if expression.kind == teBlock:
    self.statements(expression.vBlock.statements)
  else:
    self.expression(expression)

proc blockDocument(self: ExprGenerator, statements: openArray[TypedStatement]): Document =
  let statements = self.statements(statements)
  docvec(openCurlyDocument, docvec(lineDocument, statements).nest(INDENT), lineDocument,
    closeCurlyDocument)

proc blockExpression(self: ExprGenerator, statements: seq[TypedStatement]): Document =
  ## Upstream `block`.
  if statements.len == 1:
    let first = statements[0]
    case first.kind
    of stExpression:
      return self.childExpression(first.vExpression)
    of stAssignment:
      case first.vAssignment.kind.kind
      of akLet, akGenerated:
        return self.childExpression(first.vAssignment.value)
      # We can't just return the right-hand side of a `let assert`
      # assignment; we still need to check that the pattern matches.
      of akAssert: discard
    of stUse:
      return self.childExpression(first.vUse.call[])
    # Similar to `let assert`, we can't immediately return the value
    # that is asserted; we have to actually perform the assertion.
    of stAssert: discard
  case self.scopePosition.kind
  of poTail, poAssign, poStatement:
    self.blockDocument(statements)
  of poExpression:
    case self.scopePosition.vExpression
    of orStrict:
      self.immediatelyInvokedFunctionExpression(self.statements(statements))
    of orLoose:
      self.wrapBlock:
        # Save previous scope
        let currentScope = self.currentScope
        let document = self.blockDocument(statements)
        # Restore previous state
        self.currentScope = currentScope
        document

proc statements(self: ExprGenerator, statements: openArray[TypedStatement]): Document =
  # If there are any statements that need to be printed at statement level, that's
  # for an outer scope so we don't want to print them inside this one.
  let statementLevel = move self.statementLevel
  self.statementLevel = @[]
  let count = statements.len
  var documents: seq[Document]
  for i, statement in statements:
    if i + 1 < count:
      let functionPosition = self.functionPosition
      self.functionPosition = statementPosition()
      let scopePosition = self.scopePosition
      self.scopePosition = statementPosition()
      documents.add self.statement(statement)
      self.functionPosition = functionPosition
      self.scopePosition = scopePosition
      documents.add lineDocument
    else:
      documents.add self.statement(statement)
    # If we've generated code for a statement that always throws, we
    # can skip code generation for all the following ones.
    if self.letAssertAlwaysPanics:
      self.letAssertAlwaysPanics = false
      break
  self.statementLevel = statementLevel
  if count == 1:
    concat(documents)
  else:
    concat(documents).forceBreak

proc simpleVariableAssignment(self: ExprGenerator, name: string, value: TypedExpr,
    location: SrcSpan): Document =
  # Subject must be rendered before the variable for variable numbering
  let subject = self.notInTailPosition(loose()):
    self.wrapExpression(value)
  let jsName = self.nextLocalVar(name)
  let assignment = docvec(self.sourceMapTracker(location.start), letSpaceDocument, jsName,
    spaceEqualSpaceDocument, subject, semicolonDocument)
  let full =
    case self.scopePosition.kind
    of poExpression, poStatement: assignment
    of poTail:
      docvec(assignment, lineDocument, returnSpaceDocument, jsName, semicolonDocument)
    of poAssign:
      docvec(assignment, lineDocument, self.scopePosition.vAssign, spaceEqualSpaceDocument,
        jsName, semicolonDocument)
  full.forceBreak

proc assignment(self: ExprGenerator, assignment: TypedAssignment): Document =
  # In case the pattern is just a variable, we special case it to
  # generate just a simple assignment instead of using the decision tree
  # for the code generation step.
  if assignment.pattern.kind == paVariable:
    return self.simpleVariableAssignment(assignment.pattern.vVariable.name,
      assignment.value, assignment.location)
  docvec(self.sourceMapTracker(assignment.location.start),
    decisionLet(assignment.compiledCase, assignment.value, assignment.kind, self,
      assignment.pattern))

proc assertedExpression(self: ExprGenerator, kind: AssertExpression,
    value: Option[Document], location: SrcSpan): Document =
  let kindDoc =
    case kind
    of aeLiteral: jsString("literal")
    of aeExpression: jsString("expression")
    of aeUnevaluated: jsString("unevaluated")
  let start = location.start.toDoc
  let finish = location.stop.toDoc
  let items =
    if value.isSome:
      @[("kind", kindDoc), ("value", value.get), ("start", start), ("end", finish)]
    else:
      @[("kind", kindDoc), ("start", start), ("end", finish)]
  var objectItems: seq[(Document, Option[Document])]
  for (key, value) in items: objectItems.add (key.toDoc, some(value))
  wrapObject(objectItems)

proc assignToVariable(self: ExprGenerator, value: TypedExpr): Document =
  if value.kind == teVar:
    self.expression(value)
  else:
    let valueDoc = self.wrapExpression(value)
    let variable = self.nextLocalVar(ASSIGNMENT_VAR)
    let assignment = docvec(letSpaceDocument, variable, spaceEqualSpaceDocument, valueDoc,
      semicolonDocument)
    self.statementLevel.add assignment
    variable.toDoc

proc negateBoolExpression(self: ExprGenerator, value: TypedExpr): Document =
  case value.kind
  of teBinOp:
    let b = value.vBinOp
    case b.operator
    of boAnd: self.printBinOp(b.left[], b.right[], "||")
    of boOr: self.printBinOp(b.left[], b.right[], "&&")
    of boEq: self.equal(b.left[], b.right[], false)
    of boNotEq: self.equal(b.left[], b.right[], true)
    of boLtInt, boLtFloat: self.printBinOp(b.left[], b.right[], ">=")
    of boLtEqInt, boLtEqFloat: self.printBinOp(b.left[], b.right[], ">")
    of boGtInt, boGtFloat: self.printBinOp(b.left[], b.right[], "<=")
    of boGtEqInt, boGtEqFloat: self.printBinOp(b.left[], b.right[], "<")
    of boAddInt, boAddFloat, boSubInt, boSubFloat, boMultInt, boMultFloat, boDivInt,
        boDivFloat, boRemainderInt, boConcatenate:
      raiseAssert "type checking should make this impossible"
  of teNegateBool: self.wrapExpression(value.vNegateBool.value[])
  else: docvec(exclamationMarkDocument, self.wrapExpression(value))

proc assertAnd(self: ExprGenerator, left, right: TypedExpr, message: Document,
    location: SrcSpan): Document =
  ## In Gleam, the `&&` operator is short-circuiting, meaning that we can't
  ## pre-evaluate both sides of it, and use them in the exception that is
  ## thrown.
  ## Instead, we need to implement this short-circuiting logic ourself.
  ##
  ## If we short-circuit, we must leave the second expression unevaluated,
  ## and signal that using the `unevaluated` variant, as detailed in the
  ## exception format. For the first expression, we know it must be `false`,
  ## otherwise we would have continued by evaluating the second expression.
  ##
  ## Similarly, if we do evaluate the second expression and fail, we know
  ## that the first expression must have evaluated to `true`, and the second
  ## to `false`. This way, we avoid needing to evaluate either expression
  ## twice.
  let leftKind = fromExpression(left)
  let rightKind = fromExpression(right)
  let fieldsIfShortCircuiting = @[
    ("kind", jsString("binary_operator")),
    ("operator", jsString("&&")),
    ("left", self.assertedExpression(leftKind, some(falseLowercaseDocument), left.location)),
    ("right", self.assertedExpression(aeUnevaluated, none(Document), right.location)),
    ("start", location.start.toDoc),
    ("end", right.location.stop.toDoc),
    ("expression_start", left.location.start.toDoc)]
  let fields = @[
    ("kind", jsString("binary_operator")),
    ("operator", jsString("&&")),
    ("left", self.assertedExpression(leftKind, some(trueLowercaseDocument), left.location)),
    ("right", self.assertedExpression(rightKind, some(falseLowercaseDocument),
      right.location)),
    ("start", location.start.toDoc),
    ("end", right.location.stop.toDoc),
    ("expression_start", left.location.start.toDoc)]
  let leftValue = self.notInTailPosition(loose()):
    self.wrapExpression(left)
  let rightValue = self.notInTailPosition(strict()):
    self.negateBoolExpression(right)
  let rightCheck = docvec(lineDocument, ifSpaceOpenParenDocument, rightValue.nest(INDENT),
    closeParenSpaceOpenCurlyDocument,
    docvec(lineDocument, self.throwError("assert", message, location, fields)).nest(INDENT),
    lineDocument, closeCurlyDocument)
  docvec(self.sourceMapTracker(location.start), ifSpaceOpenParenDocument,
    leftValue.nest(INDENT), closeParenSpaceOpenCurlyDocument, rightCheck.nest(INDENT),
    lineDocument, closeCurlyElseOpenCurlyDocument,
    docvec(lineDocument,
      self.throwError("assert", message, location, fieldsIfShortCircuiting)).nest(INDENT),
    lineDocument, closeCurlyDocument)

proc assertOr(self: ExprGenerator, left, right: TypedExpr, message: Document,
    location: SrcSpan): Document =
  ## Similar to `&&`, `||` is also short-circuiting in Gleam. However, if `||`
  ## short-circuits, that's because the first expression evaluated to `true`,
  ## meaning the whole assertion succeeds. This allows us to directly use the
  ## `||` operator in JavaScript.
  ##
  ## The only difference is that due to the nature of `||`, if the assertion fails,
  ## we know that both sides must have evaluated to `false`, so we don't
  ## need to store the values of them in variables beforehand.
  let fields = @[
    ("kind", jsString("binary_operator")),
    ("operator", jsString("||")),
    ("left", self.assertedExpression(fromExpression(left), some(falseLowercaseDocument),
      left.location)),
    ("right", self.assertedExpression(fromExpression(right), some(falseLowercaseDocument),
      right.location)),
    ("start", location.start.toDoc),
    ("end", right.location.stop.toDoc),
    ("expression_start", left.location.start.toDoc)]
  let leftValue = self.notInTailPosition(loose()):
    self.childExpression(left)
  let rightValue = self.notInTailPosition(strict()):
    self.childExpression(right)
  docvec(lineDocument, self.sourceMapTracker(location.start), ifSpaceOpenParenDocument,
    docvec(exclamationMarkOpenParenDocument, leftValue, spaceDoubleVerticalBarSpaceDocument,
      rightValue, closeParenDocument).nest(INDENT),
    closeParenSpaceOpenCurlyDocument,
    docvec(lineDocument, self.throwError("assert", message, location, fields)).nest(INDENT),
    lineDocument, closeCurlyDocument)

proc assertCheck(self: ExprGenerator, subject: TypedExpr, message: Document,
    location: SrcSpan): Document =
  var subjectDocument: Document
  var fields: seq[(string, Document)]
  case subject.kind
  of teCall:
    let arguments = subject.vCall.arguments
    var argumentVariables: seq[Document]
    for element in arguments:
      argumentVariables.add(self.notInTailPosition(strict()) do:
        self.assignToVariable(element.value))
    subjectDocument = self.callWithDocArguments(subject.vCall.fun[], argumentVariables)
    var asserted: seq[Document]
    for i, variable in argumentVariables:
      asserted.add self.assertedExpression(fromExpression(arguments[i].value),
        some(variable), arguments[i].location)
    fields = @[("kind", jsString("function_call")), ("arguments", array(asserted))]
  of teBinOp:
    let b = subject.vBinOp
    case b.operator
    of boAnd: return self.assertAnd(b.left[], b.right[], message, location)
    of boOr: return self.assertOr(b.left[], b.right[], message, location)
    else: discard
    let leftDocument = self.notInTailPosition(loose()):
      self.assignToVariable(b.left[])
    let rightDocument = self.notInTailPosition(loose()):
      self.assignToVariable(b.right[])
    subjectDocument = self.binOpWithDocOperands(b.operator, leftDocument, rightDocument,
      b.left[].typ).surround(openParenDocument, closeParenDocument)
    fields = @[
      ("kind", jsString("binary_operator")),
      ("operator", jsString(b.operator.name)),
      ("left", self.assertedExpression(fromExpression(b.left[]), some(leftDocument),
        b.left[].location)),
      ("right", self.assertedExpression(fromExpression(b.right[]), some(rightDocument),
        b.right[].location))]
  else:
    subjectDocument = self.wrapExpression(subject)
    fields = @[
      ("kind", jsString("expression")),
      ("expression", self.assertedExpression(fromExpression(subject),
        some(falseLowercaseDocument), subject.location))]
  fields.add ("start", location.start.toDoc)
  fields.add ("end", subject.location.stop.toDoc)
  fields.add ("expression_start", subject.location.start.toDoc)
  docvec(self.sourceMapTracker(location.start), ifSpaceOpenParenDocument,
    docvec(exclamationMarkDocument, subjectDocument).nest(INDENT), emptyBreakDocument,
    closeParenSpaceOpenCurlyDocument,
    docvec(lineDocument, self.throwError("assert", message, location, fields)).nest(INDENT),
    lineDocument, closeCurlyDocument).group

proc assert(self: ExprGenerator, assert: TypedAssert): Document =
  let message =
    if assert.message.isSome:
      self.notInTailPosition(strict()):
        self.expression(assert.message.get)
    else:
      jsString("Assertion failed.")
  let check = self.notInTailPosition(loose()):
    self.assertCheck(assert.value, message, assert.location)
  case self.scopePosition.kind
  of poExpression, poStatement: check
  of poTail, poAssign: docvec(check, lineDocument, self.wrapReturn(undefinedDocument))

proc tupleExpression(self: ExprGenerator, elements: openArray[TypedExpr]): Document =
  ## Upstream `tuple`.
  self.notInTailPosition(strict()):
    var docs: seq[Document]
    for element in elements: docs.add self.wrapExpression(element)
    array(docs)

proc call(self: ExprGenerator, fun: TypedExpr, arguments: openArray[TypedCallArg]): Document =
  var docs: seq[Document]
  for element in arguments:
    docs.add(self.notInTailPosition(strict()) do:
      self.wrapExpression(element.value))
  self.callWithDocArguments(fun, docs)

func namedTypeNameAndPackage(t: Type): Option[(string, string, string)] =
  ## Upstream `Type::named_type_name_and_package`.
  let t = collapseLinks(t)
  if t.kind == tpNamed:
    some((t.vNamed.package, t.vNamed.module, t.vNamed.name))
  else:
    none((string, string, string))

proc callWithDocArguments(self: ExprGenerator, fun: TypedExpr,
    arguments: seq[Document]): Document =
  # Qualified record construction
  if fun.kind == teModuleSelect and fun.vModuleSelect.constructor.kind == mvRecord:
    return self.wrapReturn(constructRecord(some(fun.vModuleSelect.moduleAlias),
      fun.vModuleSelect.constructor.vRecord.name, arguments))
  # Record construction
  if fun.kind == teVar and fun.vVar.constructor.variant.kind == vcRecord:
    let name = fun.vVar.name
    if fun.vVar.constructor.typ.isResultConstructor:
      if name == "Ok":
        self.tracker.okUsed = true
      elif name == "Error":
        self.tracker.errorUsed = true
    return self.wrapReturn(constructRecord(none(string), name, arguments))
  # Tail call optimisation. If we are calling the current function
  # and we are in tail position we can avoid creating a new stack
  # frame, enabling recursion with constant memory usage.
  if fun.kind == teVar and self.functionName == fun.vVar.name and
      self.currentFunction.canRecurse and self.functionPosition.isTail and
      self.currentScope.counter(fun.vVar.name) == some(0):
    # Record that tail recursion is happening so that we know to
    # render the loop at the top level of the function.
    self.tailRecursionUsed = true
    var docs: seq[Document]
    for i in 0 ..< min(arguments.len, self.functionArguments.len):
      var doc = emptyDocument
      if i != 0:
        doc = doc.append(lineDocument)
      # Create an assignment for each variable created by the function arguments
      let argument = self.functionArguments[i]
      if argument.isSome:
        doc = docvec(doc, loopDollarDocument, argument.get, spaceEqualSpaceDocument)
      # Render the value given to the function. Even if it is not
      # assigned we still render it because the expression may
      # have some side effects.
      docs.add docvec(doc, arguments[i], semicolonDocument)
    return concat(docs)
  let funDoc = self.notInTailPosition(inherit()):
    let isFnLiteral = fun.kind == teFn
    let wrapped = self.wrapExpression(fun)
    if isFnLiteral: docvec(openParenDocument, wrapped, closeParenDocument) else: wrapped
  let argumentsDoc = callArguments(arguments)
  self.wrapReturn(docvec(funDoc, argumentsDoc))

proc fn(self: ExprGenerator, arguments: openArray[TypedArg],
    body: openArray[TypedStatement], kind: FunctionLiteralKind): Document =
  # New function, this is now the tail position
  let functionPosition = self.functionPosition
  self.functionPosition = tail()
  let scopePosition = self.scopePosition
  self.scopePosition = tail()
  # And there's a new scope
  let scope = self.currentScope
  for argument in arguments:
    let name = argument.getVariableName
    if name.isSome:
      self.currentScope.setCounter(name.get, 0)
  # This is a new function so track that so that we don't
  # mistakenly trigger tail call optimisation
  let currentFunction = self.currentFunction
  self.currentFunction = cfAnonymous
  # Generate the function body
  let generated = self.statements(body)
  # Reset function name, scope, and tail position tracking
  self.functionPosition = functionPosition
  self.scopePosition = scopePosition
  self.currentScope = scope
  self.currentFunction = currentFunction
  var docs = emptyDocument
  # If the function is a use then we need to add a source map tracker
  # before the result to denote that the function is created by the use
  if kind.kind == flUse:
    docs = docs.append(self.sourceMapTracker(kind.vUse.location.start))
  docs = docs.append(funArguments(arguments, false))
  docs = docs.append(spaceEqualArrowSpaceOpenCurlyDocument)
  docs = docs.append(breakableSpaceDocument)
  docs = docs.append(generated)
  docvec(docs.nest(INDENT).append(breakableSpaceDocument).group, closeCurlyDocument)

proc recordAccess(self: ExprGenerator, record: TypedExpr, label: string): Document =
  self.notInTailPosition(inherit()):
    let recordDoc = self.wrapExpression(record)
    docvec(recordDoc, dotDocument, maybeEscapeProperty(label))

proc positionalAccess(self: ExprGenerator, record: TypedExpr, index: uint64): Document =
  self.notInTailPosition(inherit()):
    let recordDoc = self.wrapExpression(record)
    docvec(recordDoc, openSquareDocument, $index, closeSquareDocument)

proc recordUpdate(self: ExprGenerator, updatedRecordAssignedName: Option[string],
    updatedRecord: TypedExpr, constructor: TypedExpr,
    arguments: openArray[TypedCallArg]): Document =
  if updatedRecordAssignedName.isSome:
    let assignment = self.notInTailPosition(inherit()):
      self.simpleVariableAssignment(updatedRecordAssignedName.get, updatedRecord,
        updatedRecord.location)
    docvec(assignment, lineDocument, self.call(constructor, arguments))
  else:
    self.call(constructor, arguments)

proc tupleIndex(self: ExprGenerator, tupl: TypedExpr, index: uint64): Document =
  self.notInTailPosition(inherit()):
    let tupleDoc = self.wrapExpression(tupl)
    docvec(tupleDoc, "[" & $index & "]")

proc divInt(self: ExprGenerator, left, right: TypedExpr): Document =
  let leftDoc = self.notInTailPosition(strict()):
    self.childExpression(left)
  let rightDoc = self.notInTailPosition(strict()):
    self.childExpression(right)
  # If we have a constant value divided by zero then it's safe to replace
  # it directly with 0.
  if left.isLiteral and right.isZeroCompileTimeNumber:
    "0".toDoc
  elif right.isNonZeroCompileTimeNumber:
    let division =
      if left.kind == teBinOp:
        docvec(leftDoc.surround(openParenDocument, closeParenDocument),
          spaceSlashSpaceDocument, rightDoc)
      else:
        docvec(leftDoc, spaceSlashSpaceDocument, rightDoc)
    docvec(globalThisDotMathDotTruncDocument, wrapArguments([division]))
  else:
    self.tracker.intDivisionUsed = true
    docvec(divideIntDocument, wrapArguments([leftDoc, rightDoc]))

proc remainderInt(self: ExprGenerator, left, right: TypedExpr): Document =
  let leftDoc = self.notInTailPosition(strict()):
    self.childExpression(left)
  let rightDoc = self.notInTailPosition(strict()):
    self.childExpression(right)
  # If we have a constant value divided by zero then it's safe to replace
  # it directly with 0.
  if left.isLiteral and right.isZeroCompileTimeNumber:
    "0".toDoc
  elif right.isNonZeroCompileTimeNumber:
    if left.kind == teBinOp:
      docvec(leftDoc.surround(openParenDocument, closeParenDocument),
        spaceModuloSpaceDocument, rightDoc)
    else:
      docvec(leftDoc, spaceModuloSpaceDocument, rightDoc)
  else:
    self.tracker.intRemainderUsed = true
    docvec("remainderInt", wrapArguments([leftDoc, rightDoc]))

proc divFloat(self: ExprGenerator, left, right: TypedExpr): Document =
  let leftDoc = self.notInTailPosition(strict()):
    self.childExpression(left)
  let rightDoc = self.notInTailPosition(strict()):
    self.childExpression(right)
  # If we have a constant value divided by zero then it's safe to replace
  # it directly with 0.
  if left.isLiteral and right.isZeroCompileTimeNumber:
    "0.0".toDoc
  elif right.isNonZeroCompileTimeNumber:
    if left.kind == teBinOp:
      docvec(leftDoc.surround(openParenDocument, closeParenDocument),
        spaceSlashSpaceDocument, rightDoc)
    else:
      docvec(leftDoc, spaceSlashSpaceDocument, rightDoc)
  else:
    self.tracker.floatDivisionUsed = true
    docvec("divideFloat", wrapArguments([leftDoc, rightDoc]))

proc binOp(self: ExprGenerator, name: BinOp, left, right: TypedExpr): Document =
  case name
  of boAnd: self.printBinOp(left, right, "&&")
  of boOr: self.printBinOp(left, right, "||")
  of boLtInt, boLtFloat: self.printBinOp(left, right, "<")
  of boLtEqInt, boLtEqFloat: self.printBinOp(left, right, "<=")
  of boEq: self.equal(left, right, true)
  of boNotEq: self.equal(left, right, false)
  of boGtInt, boGtFloat: self.printBinOp(left, right, ">")
  of boGtEqInt, boGtEqFloat: self.printBinOp(left, right, ">=")
  of boConcatenate, boAddInt, boAddFloat: self.printBinOp(left, right, "+")
  of boSubInt, boSubFloat: self.printBinOp(left, right, "-")
  of boMultInt, boMultFloat: self.printBinOp(left, right, "*")
  of boRemainderInt: self.remainderInt(left, right)
  of boDivInt: self.divInt(left, right)
  of boDivFloat: self.divFloat(left, right)

proc preludeEqualCall(self: ExprGenerator, shouldBeEqual: bool,
    left, right: Document): Document =
  # Record that we need to import the prelude's isEqual function into the module
  self.tracker.objectEqualityUsed = true
  # Construct the call
  let arguments = wrapArguments([left, right])
  let operator = if shouldBeEqual: isEqualDocument else: exclamationMarkIsEqualDocument
  docvec(operator, arguments)

proc singletonEqual(self: ExprGenerator, value: Document, module: Option[string],
    name: string, shouldBeEqual: bool, variantName: string, typ: Type): Document =
  # If we're using this variant unqualified, register it as used so that
  # we know to import it. This `instanceof` check only happens if the
  # variant has no fields, so we don't need to check that here.
  if module.isNone:
    let named = typ.namedTypeNameAndPackage
    if named.isSome:
      let (package, module, typeName) = named.get
      self.tracker.variantsUsedInInstanceof.incl TypeVariant(package: package,
        module: module, typeName: typeName, name: variantName)
  let record =
    if module.isSome: docvec(dollarDocument, module.get, dotDocument, name)
    else: name.toDoc
  if shouldBeEqual:
    docvec(value, spaceInstanceOfSpaceDocument, record)
  else:
    docvec(exclamationMarkOpenParenDocument, value, spaceInstanceOfSpaceDocument, record,
      closeParenDocument)

proc singletonVariantEquality(self: ExprGenerator, left, right: TypedExpr,
    shouldBeEqual: bool): Option[Document] =
  if right.kind == teVar and right.vVar.constructor.variant.kind == vcRecord and
      right.vVar.constructor.variant.vRecord.arity == 0:
    let leftDoc = self.notInTailPosition(strict()):
      self.wrapExpression(left)
    some(self.singletonEqual(leftDoc, none(string), right.vVar.name, shouldBeEqual,
      right.vVar.constructor.variant.vRecord.name, right.typ))
  elif right.kind == teModuleSelect and right.vModuleSelect.constructor.kind == mvRecord and
      right.vModuleSelect.constructor.vRecord.arity == 0:
    let leftDoc = self.notInTailPosition(strict()):
      self.wrapExpression(left)
    let name = right.vModuleSelect.constructor.vRecord.name
    some(self.singletonEqual(leftDoc, some(right.vModuleSelect.moduleAlias), name,
      shouldBeEqual, name, right.typ))
  # Empty lists are implemented as a variant with no fields, so we can
  # use `instanceof` for a faster check.
  elif right.kind == teList and right.vList.elements.len == 0:
    let leftDoc = self.notInTailPosition(strict()):
      self.wrapExpression(left)
    self.tracker.listEmptyClassUsed = true
    some(self.singletonEqual(leftDoc, none(string), "$Empty", shouldBeEqual, "Empty",
      right.typ))
  else:
    none(Document)

proc equal(self: ExprGenerator, left, right: TypedExpr, shouldBeEqual: bool): Document =
  # If it is a simple scalar type then we can use JS' reference identity
  if isJsScalar(left.typ):
    let leftDoc = self.notInTailPosition(strict()):
      self.childExpression(left)
    let rightDoc = self.notInTailPosition(strict()):
      self.childExpression(right)
    let operator =
      if shouldBeEqual: spaceTripleEqualSpaceDocument
      else: spaceExclamationMarkDoubleEqualSpaceDocument
    return docvec(leftDoc, operator, rightDoc)
  # For comparison with singleton custom types, ie, one with no fields.
  # If you have some code like this
  # ```gleam
  #  pub type Wibble {
  #    Wibble
  #    Wobble
  #  }
  #
  #  pub fn is_wibble(w: Wibble) -> Bool {
  #    w == Wibble
  #  }
  # ```
  # Instead of `isEqual(w, new Wibble())`, generate `w instanceof Wibble`
  # because the first approach needs to construct a new Wibble, and then call the isEqual function,
  # which supports any shape of data, and so does a lot of extra logic which isn't necessary.
  let doc = self.singletonVariantEquality(left, right, shouldBeEqual)
  if doc.isSome:
    return doc.get
  let doc2 = self.singletonVariantEquality(right, left, shouldBeEqual)
  if doc2.isSome:
    return doc2.get
  # Other types must be compared using structural equality
  let leftDoc = self.notInTailPosition(strict()):
    self.wrapExpression(left)
  let rightDoc = self.notInTailPosition(strict()):
    self.wrapExpression(right)
  self.preludeEqualCall(shouldBeEqual, leftDoc, rightDoc)

proc equalWithDocOperands(self: ExprGenerator, left, right: Document, typ: Type,
    shouldBeEqual: bool): Document =
  # If it is a simple scalar type then we can use JS' reference identity
  if isJsScalar(typ):
    let operator =
      if shouldBeEqual: spaceTripleEqualSpaceDocument
      else: spaceExclamationMarkDoubleEqualSpaceDocument
    return docvec(left, operator, right)
  # Other types must be compared using structural equality
  self.preludeEqualCall(shouldBeEqual, left, right)

proc printBinOp(self: ExprGenerator, left, right: TypedExpr, op: string): Document =
  let leftDoc = self.notInTailPosition(strict()):
    self.childExpression(left)
  let rightDoc = self.notInTailPosition(strict()):
    self.childExpression(right)
  docvec(leftDoc, spaceDocument, op, spaceDocument, rightDoc)

proc binOpWithDocOperands(self: ExprGenerator, name: BinOp, left, right: Document,
    typ: Type): Document =
  case name
  of boAnd: docvec(left, spaceDoubleAmpersandSpaceDocument, right)
  of boOr: docvec(left, spaceDoubleVerticalBarSpaceDocument, right)
  of boLtInt, boLtFloat: docvec(left, spaceLtIntSpaceDocument, right)
  of boLtEqInt, boLtEqFloat: docvec(left, spaceLtEqIntSpaceDocument, right)
  of boEq: self.equalWithDocOperands(left, right, typ, true)
  of boNotEq: self.equalWithDocOperands(left, right, typ, false)
  of boGtInt, boGtFloat: docvec(left, spaceGtIntSpaceDocument, right)
  of boGtEqInt, boGtEqFloat: docvec(left, spaceGtEqIntSpaceDocument, right)
  of boConcatenate, boAddInt, boAddFloat: docvec(left, spacePlusSpaceDocument, right)
  of boSubInt, boSubFloat: docvec(left, spaceMinusSpaceDocument, right)
  of boMultInt, boMultFloat: docvec(left, spaceTimesSpaceDocument, right)
  of boRemainderInt:
    self.tracker.intRemainderUsed = true
    docvec(camelCaseRemainderIntDocument, wrapArguments([left, right]))
  of boDivInt:
    self.tracker.intDivisionUsed = true
    docvec(divideIntDocument, wrapArguments([left, right]))
  of boDivFloat:
    self.tracker.floatDivisionUsed = true
    docvec(divideFloatDocument, wrapArguments([left, right]))

proc throwError(self: ExprGenerator, errorName: string, message: Document,
    location: SrcSpan, fields: seq[(string, Document)]): Document =
  self.tracker.makeErrorUsed = true
  let module = self.moduleName.toDoc.surround(doubleQuoteDocument, doubleQuoteDocument)
  let function = self.functionName.toDoc.surround(doubleQuoteDocument, doubleQuoteDocument)
  let line = self.lineNumbers.lineNumber(location.start).toDoc
  var items: seq[(Document, Option[Document])]
  for (k, v) in fields: items.add (k.toDoc, some(v))
  let fieldsDoc = wrapObject(items)
  docvec(self.sourceMapTracker(location.start), throwMakeErrorDocument,
    wrapArguments([jsString(errorName), filepathUppercaseDocument, module, line, function,
      message, fieldsDoc]))

proc todo(self: ExprGenerator, message: Option[ref TypedExpr], location: SrcSpan): Document =
  let message =
    if message.isSome:
      self.notInTailPosition(inherit()):
        self.wrapExpression(message.get[])
    else:
      jsString("`todo` expression evaluated. This code has not yet been implemented.")
  self.throwError("todo", message, location, @[])

proc panic(self: ExprGenerator, location: SrcSpan, message: Option[ref TypedExpr]): Document =
  let message =
    if message.isSome:
      self.notInTailPosition(inherit()):
        self.wrapExpression(message.get[])
    else:
      jsString("`panic` expression evaluated.")
  self.throwError("panic", message, location, @[])

proc moduleSelect(self: ExprGenerator, module: string, label: string,
    constructor: ModuleValueConstructor): Document =
  case constructor.kind
  of mvFn, mvConstant:
    docvec(dollarDocument, module, dotDocument, maybeEscapeIdentifier(label))
  of mvRecord:
    let r = constructor.vRecord
    self.recordConstructor(r.typ, some(module), r.name, r.name, r.arity)

proc echo(self: ExprGenerator, expression: Document, message: Option[ref TypedExpr],
    location: SrcSpan): Document =
  self.tracker.echoUsed = true
  let message =
    if message.isSome:
      self.notInTailPosition(strict()):
        self.wrapExpression(message.get[])
    else:
      undefinedDocument
  let echoArguments = callArguments([expression, message, self.srcPath.toDoc,
    self.lineNumbers.lineNumber(location.start).toDoc])
  self.wrapReturn(docvec(echoDocument, echoArguments))

proc expression(self: ExprGenerator, expression: TypedExpr): Document =
  var document: Document
  case expression.kind
  of teString: document = jsString(expression.vString.value)
  of teInt: document = jsInt(expression.vInt.value)
  of teFloat: document = floatFromValue(expression.vFloat.floatValue.value)
  of teList:
    let l = expression.vList
    document = self.notInTailPosition(strict()):
      if l.tail.isSome:
        self.prepend(l.elements, l.tail.get[])
      elif l.elements.len == 0:
        self.emptyList()
      else:
        self.list(l.elements)
  of teTuple: document = self.tupleExpression(expression.vTuple.elements)
  of teTupleIndex:
    document = self.tupleIndex(expression.vTupleIndex.tupl[], expression.vTupleIndex.index)
  of teCase:
    let c = expression.vCase
    document = decisionCase(c.compiledCase, c.clauses, c.subjects, self)
  of teCall: document = self.call(expression.vCall.fun[], expression.vCall.arguments)
  of teFn:
    let f = expression.vFn
    document = self.fn(f.arguments, f.body, f.kind)
  of teRecordAccess:
    document = self.recordAccess(expression.vRecordAccess.record[],
      expression.vRecordAccess.label)
  of tePositionalAccess:
    document = self.positionalAccess(expression.vPositionalAccess.record[],
      expression.vPositionalAccess.index)
  of teRecordUpdate:
    let r = expression.vRecordUpdate
    document = self.recordUpdate(r.updatedRecordAssignedName, r.updatedRecord[],
      r.constructor[], r.arguments)
  of teVar: document = self.variable(expression.vVar.name, expression.vVar.constructor)
  of tePipeline:
    let p = expression.vPipeline
    document = self.pipeline(p.firstValue, p.assignments, p.final[])
  of teBlock: document = self.blockExpression(expression.vBlock.statements)
  of teBinOp:
    let b = expression.vBinOp
    document = self.binOp(b.operator, b.left[], b.right[])
  of teTodo: document = self.todo(expression.vTodo.message, expression.vTodo.location)
  of tePanic: document = self.panic(expression.vPanic.location, expression.vPanic.message)
  of teBitArray: document = self.bitArray(expression.vBitArray.segments)
  of teModuleSelect:
    let m = expression.vModuleSelect
    document = self.moduleSelect(m.moduleAlias, m.label, m.constructor)
  of teNegateBool:
    document = self.negateWith(exclamationMarkDocument, expression.vNegateBool.value[])
  of teNegateInt:
    document = self.negateWith(minusSpaceDocument, expression.vNegateInt.value[])
  of teEcho:
    let e = expression.vEcho
    let inner = e.expression.get # echo with no expression outside of pipe
    let expressionDoc = self.notInTailPosition(inherit()):
      self.wrapExpression(inner[])
    document = self.echo(expressionDoc, e.message, e.location)
  of teInvalid:
    raiseAssert "invalid expressions should not reach code generation"
  if self.scopePosition.kind == poStatement and expressionRequiresSemicolon(expression):
    document = document.append(semicolonDocument)
  if expression.handlesOwnReturn:
    docvec(self.sourceMapTracker(expression.location.start), document)
  else:
    docvec(self.sourceMapTracker(expression.location.start), self.wrapReturn(document))

const MAX_PREPEND_LIST_SIZE = 10

proc foldPrepend(tail: Document, reversedElements: openArray[Document]): Document =
  ## `prepend(e1, prepend(e2, ... tail))`, from the elements in reverse order.
  result = tail
  for element in reversedElements:
    let arguments = callArguments([element, result])
    result = docvec(listPrependDocument, arguments)

template listOf(self: ExprGenerator, elements: openArray, toDoc: untyped): Document =
  ## Upstream `list`. `toDoc` is a template of one element. As upstream maps
  ## the elements and then reverses the iterator, the elements of a list
  ## built with `prepend` are generated last to first.
  if elements.len > MAX_PREPEND_LIST_SIZE:
    self.tracker.toListUsed = true
    var docs: seq[Document]
    for element in elements: docs.add toDoc(element)
    docvec(toListOpenParenDocument, array(docs), closeParenDocument)
  else:
    self.tracker.prependUsed = true
    self.tracker.listEmptyConstUsed = true
    var docs: seq[Document]
    for i in countdown(elements.high, 0): docs.add toDoc(elements[i])
    foldPrepend(dollarListDollarEmptyDollarConstDocument, docs)

template prependTo(self: ExprGenerator, elements: openArray, tail: typed,
    toDoc: untyped): Document =
  ## Upstream `prepend`.
  self.tracker.prependUsed = true
  let tailDoc = toDoc(tail)
  var docs: seq[Document]
  for i in countdown(elements.high, 0): docs.add toDoc(elements[i])
  foldPrepend(tailDoc, docs)

proc list(self: ExprGenerator, elements: openArray[TypedExpr]): Document =
  template wrap(element: TypedExpr): Document = self.wrapExpression(element)
  self.listOf(elements, wrap)

proc prepend(self: ExprGenerator, elements: openArray[TypedExpr], tail: TypedExpr): Document =
  template wrap(element: TypedExpr): Document = self.wrapExpression(element)
  self.prependTo(elements, tail, wrap)

proc guardConstantExpression(self: ExprGenerator, expression: TypedConstant): Document

proc constantBitArraySegmentDetails(self: ExprGenerator,
    segment: TypedConstantBitArraySegment, context: Context): BitArraySegmentDetails =
  let size = segment.size
  let unit = segment.unit
  var sizeValue: Option[BigInt]
  var sizeDoc: Document
  if size.isSome and size.get[].kind == coInt:
    let v = size.get[].vInt.intValue * initBigInt(int(unit))
    sizeDoc = toDoc($v)
    sizeValue = some(v)
  elif size.isSome:
    sizeDoc =
      case context
      of cxConstant: self.constantExpression(context, size.get[])
      of cxGuard: self.guardConstantExpression(size.get[])
    if unit != 1:
      sizeDoc = sizeDoc.group.append(spaceTimesSpaceDocument.append(toDoc(int(unit))))
  else:
    let v = if segment.typ.isInt: 8 else: 64
    sizeValue = some(initBigInt(v))
    sizeDoc = toDoc(v)
  BitArraySegmentDetails(typ: fromSegment(segment), size: sizeDoc, sizeValue: sizeValue,
    endianness: segment.endianness)

proc constantBitArray(self: ExprGenerator, segments: openArray[TypedConstantBitArraySegment],
    context: Context): Document =
  self.tracker.bitArrayLiteralUsed = true
  var documents: seq[Document]
  for segment in segments:
    let value =
      case context
      of cxConstant: self.constantExpression(context, segment.value[])
      of cxGuard: self.guardConstantExpression(segment.value[])
    let details = self.constantBitArraySegmentDetails(segment, context)
    let literalInt =
      if segment.value[].kind == coInt: some(segment.value[].vInt.intValue)
      else: none(BigInt)
    let document = self.segmentDocument(segment, value, details, literalInt)
    if document.isSome: documents.add document.get
  docvec(toBitArrayOpenParenDocument, array(documents), closeParenDocument)

proc recordConstructor(self: ExprGenerator, typ: Type, qualifier: Option[string],
    variantName, name: string, arity: int): Document =
  if qualifier.isNone and typ.isResultConstructor:
    if name == "Ok":
      self.tracker.okUsed = true
    elif name == "Error":
      self.tracker.errorUsed = true
  let named = typ.namedTypeNameAndPackage
  if typ.isBool and name == "True":
    trueLowercaseDocument
  elif typ.isBool:
    falseLowercaseDocument
  elif typ.isNilType:
    undefinedDocument
  elif arity == 0 and named.isSome:
    let (package, module, typeName) = named.get
    # If the variant has no fields, return the singleton constant so
    # that all values of the variant are the same underlying reference,
    # and are faster to compare.
    if qualifier.isSome:
      docvec(dollarDocument, qualifier.get, dotDocument, typeName, dollarDocument, name,
        dollarConstDocument)
    else:
      if module != self.moduleName:
        let alias =
          if name == variantName: none(string)
          else: some(typeName & "$" & name & "$const")
        # Since this constant is an implementation detail and not
        # present in Gleam code, we need to track it so that we
        # import it, as it doesn't appear directly in the `import`s
        # in the source code.
        self.tracker.variantConstantsUsed[TypeVariant(package: package, module: module,
          typeName: typeName, name: variantName)] = alias
      docvec(typeName, dollarDocument, name, dollarConstDocument)
  else:
    var vars: seq[Document]
    for i in 0 ..< arity: vars.add toDoc("var" & $i)
    let body = docvec(returnSpaceDocument, constructRecord(qualifier, name, vars),
      semicolonDocument)
    docvec(
      docvec(wrapArguments(vars), spaceEqualArrowSpaceOpenCurlyDocument,
        breakableSpaceDocument, body).nest(INDENT).append(breakableSpaceDocument).group,
      closeCurlyDocument)

proc constantExpression(self: ExprGenerator, context: Context,
    expression: TypedConstant): Document =
  template pure(document: Document): Document =
    case context
    of cxConstant: docvec(pureJavascriptCommentDocument, document)
    of cxGuard: document
  template element(c: TypedConstant): Document = self.constantExpression(context, c)
  case expression.kind
  of coInt: jsInt(expression.vInt.value)
  of coFloat: jsFloat(expression.vFloat.value)
  of coString: jsString(expression.vString.value)
  of coTuple:
    var docs: seq[Document]
    for e in expression.vTuple.elements: docs.add self.constantExpression(context, e)
    array(docs)
  of coList:
    let l = expression.vList
    if l.tail.isNone and l.elements.len == 0:
      return self.emptyList()
    let list =
      if l.tail.isNone:
        # There's no tail in the list, we join all the elements and
        # call it a day.
        self.listOf(l.elements, element)
      else:
        let tailElements = l.tail.get[].listElements
        if tailElements.isSome:
          # There's a tail in the list whose elements are all
          # known at compile time. In this case we replace the
          # tail with those elements and create a single flat
          # list.
          self.listOf(l.elements & tailElements.get, element)
        else:
          # There's a tail in the list but we can't really tell
          # what its elements are at compile time. This means we
          # have to prepend to this list.
          self.prependTo(l.elements, l.tail.get[], element)
    pure(list)
  of coRecord:
    let r = expression.vRecord
    if r.typ.isBool and r.name == "True":
      return trueLowercaseDocument
    if r.typ.isBool and r.name == "False":
      return falseLowercaseDocument
    if r.typ.isNilType:
      return undefinedDocument
    let tag = expression.constantRecordTag.get
      # record without inferred constructor made it to code generation
    if r.module.isNone and r.typ.isResult:
      if tag == "Ok":
        self.tracker.okUsed = true
      else:
        self.tracker.errorUsed = true
    let module = if r.module.isSome: some(r.module.get[0]) else: none(string)
    # If there's no arguments, then this is either a constructor
    # which takes arguments being referenced rather than called,
    # or a variant with no fields at all.
    if r.arguments.isNone:
      # If the constructor is not a function that takes arguments,
      # it effectively has zero arity.
      let arity = r.typ.fnArity.get(0)
      return self.recordConstructor(r.typ, module, tag, r.name, arity)
    # Otherwise we're always constructing a record! Record updates
    # are fully expanded during type checking, so we just need to
    # handle the arguments here.
    var fieldValues: seq[Document]
    for argument in r.arguments.get:
      fieldValues.add self.constantExpression(context, argument.value)
    pure(constructRecord(module, r.name, fieldValues))
  of coBitArray:
    pure(self.constantBitArray(expression.vBitArray.segments, context))
  of coVar:
    let v = expression.vVar
    if v.module.isSome:
      # JS keywords can be accessed here, but we must escape anyway
      # as we escape when exporting such names in the first place,
      # and the imported name has to match the exported name.
      docvec(dollarDocument, v.module.get[0], dotDocument, maybeEscapeIdentifier(v.name))
    else:
      case context
      of cxGuard: self.localVar(v.name).toDoc
      of cxConstant: maybeEscapeIdentifier(v.name).toDoc
  of coBinaryOperator:
    let b = expression.vBinaryOperator
    if b.operator != boConcatenate:
      raiseAssert "invalid constant operator made it to code generation"
    let left = self.constantExpression(context, b.left[])
    let right = self.constantExpression(context, b.right[])
    docvec(left, spacePlusSpaceDocument, right)
  of coRecordUpdate:
    raiseAssert "record updates should not reach code generation"
  of coTodo:
    raiseAssert "todo constants should not reach code generation"
  of coInvalid:
    raiseAssert "invalid constants should not reach code generation"

proc guardConstantExpression(self: ExprGenerator, expression: TypedConstant): Document =
  case expression.kind
  of coTuple:
    var docs: seq[Document]
    for e in expression.vTuple.elements: docs.add self.guardConstantExpression(e)
    array(docs)
  of coRecord:
    let r = expression.vRecord
    if r.typ.isBool and r.name == "True": trueLowercaseDocument
    elif r.typ.isBool and r.name == "False": falseLowercaseDocument
    elif r.typ.isNilType: undefinedDocument
    else: self.constantExpression(cxGuard, expression)
  of coBitArray:
    self.constantBitArray(expression.vBitArray.segments, cxGuard)
  of coVar:
    self.localVar(expression.vVar.name).toDoc
  of coInt, coFloat, coString, coList, coRecordUpdate, coBinaryOperator, coTodo, coInvalid:
    self.constantExpression(cxGuard, expression)

proc guardExpression(self: ExprGenerator, guard: TypedClauseGuard): Document

proc singletonVariantGuardEquality(self: ExprGenerator, left, right: TypedClauseGuard,
    shouldBeEqual: bool): Option[Document] =
  if right.kind != cgConstant:
    return none(Document)
  let c = right.vConstant
  if c.kind == coRecord and c.vRecord.recordConstructor.isSome and
      c.vRecord.recordConstructor.get[].variant.kind == vcRecord and
      c.vRecord.recordConstructor.get[].variant.vRecord.arity == 0:
    let leftDoc = self.guardExpression(left)
    let module =
      if c.vRecord.module.isSome: some(c.vRecord.module.get[0]) else: none(string)
    some(self.singletonEqual(leftDoc, module, c.vRecord.name, shouldBeEqual,
      c.vRecord.recordConstructor.get[].variant.vRecord.name, right.typ))
  elif c.kind == coList and c.vList.tail.isNone and c.vList.elements.len == 0:
    let leftDoc = self.guardExpression(left)
    self.tracker.listEmptyClassUsed = true
    some(self.singletonEqual(leftDoc, none(string), "$Empty", shouldBeEqual, "Empty",
      right.typ))
  else:
    none(Document)

proc wrappedGuard(self: ExprGenerator, guard: TypedClauseGuard): Document =
  case guard.kind
  of cgInvalid: raiseAssert "invalid guard made it to code generation"
  of cgVar, cgTupleIndex, cgConstant, cgNot, cgFieldAccess, cgBlock:
    self.guardExpression(guard)
  of cgBinaryOperator, cgModuleSelect:
    docvec(openParenDocument, self.guardExpression(guard), closeParenDocument)

proc guardExpression(self: ExprGenerator, guard: TypedClauseGuard): Document =
  case guard.kind
  of cgInvalid: raiseAssert "invalid guard made it to code generation"
  of cgBlock:
    self.guardExpression(guard.vBlock.value[]).surround(openParenDocument, closeParenDocument)
  of cgBinaryOperator:
    let b = guard.vBinaryOperator
    let left = b.left[]
    let right = b.right[]
    var operator: Document
    case b.operator
    of boEq, boNotEq:
      if isJsScalar(left.typ):
        operator =
          if b.operator == boEq: tripleEqualDocument else: exclamationMarkDoubleEqualDocument
      else:
        let shouldBeEqual = b.operator == boEq
        # Handle singleton equality optimization for guards
        let doc = self.singletonVariantGuardEquality(left, right, shouldBeEqual)
        if doc.isSome:
          return doc.get
        let doc2 = self.singletonVariantGuardEquality(right, left, shouldBeEqual)
        if doc2.isSome:
          return doc2.get
        let leftDoc = self.guardExpression(left)
        let rightDoc = self.guardExpression(right)
        return self.preludeEqualCall(shouldBeEqual, leftDoc, rightDoc)
    of boGtFloat, boGtInt: operator = gtIntDocument
    of boGtEqFloat, boGtEqInt: operator = gtEqIntDocument
    of boLtFloat, boLtInt: operator = ltIntDocument
    of boLtEqFloat, boLtEqInt: operator = ltEqIntDocument
    of boAddFloat, boAddInt, boConcatenate: operator = addIntDocument
    of boSubFloat, boSubInt: operator = subIntDocument
    of boMultFloat, boMultInt: operator = multIntDocument
    of boDivFloat:
      self.tracker.floatDivisionUsed = true
      let l = self.guardExpression(left)
      let r = self.guardExpression(right)
      return docvec(divideFloatDocument, wrapArguments([l, r]))
    of boDivInt:
      self.tracker.intDivisionUsed = true
      let l = self.guardExpression(left)
      let r = self.guardExpression(right)
      return docvec(divideIntDocument, wrapArguments([l, r]))
    of boRemainderInt:
      self.tracker.intRemainderUsed = true
      let l = self.guardExpression(left)
      let r = self.guardExpression(right)
      return docvec(camelCaseRemainderIntDocument, wrapArguments([l, r]))
    of boAnd: operator = andDocument
    of boOr: operator = orDocument
    let leftDocument = self.wrappedGuard(left)
    let rightDocument = self.wrappedGuard(right)
    docvec(leftDocument, spaceDocument, operator, spaceDocument, rightDocument)
  of cgVar: self.localVar(guard.vVar.name).toDoc
  of cgTupleIndex:
    docvec(self.guardExpression(guard.vTupleIndex.tupl[]), openSquareDocument,
      $guard.vTupleIndex.index, closeSquareDocument)
  of cgFieldAccess:
    docvec(self.guardExpression(guard.vFieldAccess.container[]), dotDocument,
      maybeEscapeProperty(guard.vFieldAccess.label))
  of cgModuleSelect:
    docvec(dollarDocument, guard.vModuleSelect.moduleAlias, dotDocument,
      guard.vModuleSelect.label)
  of cgNot:
    docvec(exclamationMarkDocument, self.guardExpression(guard.vNot.expression[]))
  of cgConstant: self.guardConstantExpression(guard.vConstant)

proc guard(self: ExprGenerator, guard: TypedClauseGuard): Document =
  if guard.kind == cgBinaryOperator and guard.vBinaryOperator.operator == boOr:
    docvec(openParenDocument, self.guardExpression(guard), closeParenDocument)
  else:
    self.guardExpression(guard)
