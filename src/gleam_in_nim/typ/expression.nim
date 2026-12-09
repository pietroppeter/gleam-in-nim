## port-of: compiler-core/src/type_/expression.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/type_/expression.rs.

## The expression typer: it walks the untyped tree of a function body and
## gives every expression a type, unifying as it goes.
##
## The types of upstream's file that the syntax tree holds (`Implementations`,
## `Purity`, `CallKind`, `ArgumentKind`, `ComparisonOutcome`) are in
## `expression_in_tree.nim`, included by `ast.nim` (decision 0013), with
## `FunctionDefinition`, which the pattern typer needs too.
##
## Step `infer-core` ports the expression core: literals, variables,
## functions, calls, `let`, blocks, operators, tuples and lists. The branches
## that belong to later steps of the roadmap stop with `raiseAssert` and the
## name of their step, so a program that reaches one says where it is.
##
## Errors follow the porting guide: a proc that returns `Result<T, Error>`
## upstream raises `TypeFailure` (in `typ/error.nim`) here, and the procs that
## look at the result upstream catch it.

import std/[algorithm, math, options, sets, strutils, tables]
import pkg/bigints
import ../[ast, bit_array, build, exhaustiveness, reference, reference_tracker, rust_debug, reinterpret, rust_enum, src_span]
import ../hexpm/version
import ../parse
import ../parse/literals
import ../analyse/name
import ../typ
import ./[environment, error, fields, hydrator, pattern]
import ../exhaustiveness/missing_patterns

const StdlibPackageName = "gleam_stdlib" ## upstream's `STDLIB_PACKAGE_NAME`

# -- The typer -----------------------------------------------------------------

type
  ExprTyper* = object
    environment*: Environment
    minimumRequiredVersion*: Version
      ## The minimum Gleam version required to compile the typed expression.
    previousPanics*: bool
      ## This is set to true if the previous expression that has been typed is
      ## determined to always panic.
      ## For example when typing a literal `panic`, this flag will be set to true.
      ## The same goes, for example, if the branches of a case expression all
      ## panic.
    alreadyWarnedForUnreachableCode*: bool
      ## This is used to track if we've already warned for unreachable code.
      ## After emitting the first unreachable code warning we never emit another
      ## one to avoid flooding with repetitive warnings.
    implementations*: Implementations
    purity*: Purity
    currentFunctionDefinition*: FunctionDefinition
    hydrator*: Hydrator ## Type hydrator for creating types from annotations
    problems*: ref Problems
      ## Accumulated errors and warnings found while typing the expression.
      ## Upstream a `&mut Problems` borrowed from the caller.

  ValueUsageKind* = enum
    vuCall
    vuOther

  ValueUsageCall* = object of StructVariant
    arity*: int

  ValueUsage* = object
    ## Upstream in `type_.rs`, used only by the typers.
    case kind*: ValueUsageKind
    of vuCall: vCall*: ValueUsageCall
      ## Used as `function(..)`, `Record(..)`, `left |> right` or `left |> right(..)`
    of vuOther: discard ## Used as `variable`

  ReferenceRegistrationKind = enum
    rrRegister
    rrDoNotRegister
    rrVariableArgument

  ReferenceRegistrationVariableArgument = object of StructVariant
    calledFunction: string
      ## The name of the function being called, the function is defined in
      ## the current module.
    argumentIndex: int
      ## The position where the variable is being passed as an argument.

  ReferenceRegistration = object
    case kind: ReferenceRegistrationKind
    of rrRegister, rrDoNotRegister: discard
    of rrVariableArgument:
      vVariableArgument: ReferenceRegistrationVariableArgument
        ## A special case that happens if we're registering references for
        ## a variable call argument being passed to a function defined in the
        ## current module.

  FunctionTypeMatch* = object
    expectedArguments*: seq[Type]
      ## The types the arguments of the function are expected to have.
    expectedReturn*: Type ## The return type the function is expected to have.
    missingArguments*: int ## How many arguments are missing from the function call.
    ignoredLabelledArguments*: seq[IgnoredLabelledArgument]
      ## A list of the labelled arguments that were not provided to the function call.

  IgnoredLabelledArgument* = object
    label*: Option[string]
    location*: SrcSpan
    implicit*: Option[ImplicitCallArgOrigin]
    labelLocation*: Option[SrcSpan]
      ## The location of the label, captured before the argument's value is
      ## discarded: the synthetic replacement value spans the whole argument,
      ## so it can no longer tell the label and the value apart.
    syntax*: LabelSyntax
      ## The syntax of the label, captured before the argument's value is
      ## discarded for the same reason as `labelLocation`.

  StaticComparison = enum
    scCertainlyEqual
      ## When we can statically tell that two values are going to be exactly the
      ## same.
    scCertainlyDifferent
      ## When we can statically tell that two values are not going to be the
      ## same.
    scCantTell ## When it's impossible to statically tell if two values are the same.

func isTrustedPureModule(environment: Environment): bool

proc newExprTyper*(
    environment: Environment, definition: FunctionDefinition, problems: ref Problems
): ExprTyper =
  var hydrator = newHydrator()

  let implementations = Implementations(
    # We start assuming the function is pure Gleam and narrow it down
    # if we run into functions/constants that have only external
    # implementations for some of the targets.
    gleam: definition.hasBody,
    canRunOnErlang: definition.hasBody or definition.hasErlangExternal,
    canRunOnJavascript: definition.hasBody or definition.hasJavascriptExternal,
    usesErlangExternals: definition.hasErlangExternal,
    usesJavascriptExternals: definition.hasJavascriptExternal,
  )

  let usesExternals =
    case environment.target
    of tgErlang: implementations.usesErlangExternals
    of tgJavaScript: implementations.usesJavascriptExternals

  let purity =
    if isTrustedPureModule(environment):
      # The standard library uses a lot of FFI, but as we are the
      # maintainers we know that it can be trusted to be pure.
      puTrustedPure
    elif usesExternals:
      puImpure
    else:
      puPure

  hydrator.permitHoles(true)
  ExprTyper(
    hydrator: hydrator,
    previousPanics: false,
    alreadyWarnedForUnreachableCode: false,
    environment: environment,
    implementations: implementations,
    purity: purity,
    currentFunctionDefinition: definition,
    minimumRequiredVersion: Version.new(0, 1, 0),
    problems: problems,
  )

# Upstream's `in_new_scope`, `value_in_new_scope`, `expr_in_new_scope` and
# `scoped` take a closure; here they are templates around the body.

template scoped(self: var ExprTyper, wasSuccessful, body: untyped): untyped =
  ## Runs `body` in a new scope. `wasSuccessful` is evaluated after it, with
  ## `it` naming the body's value.
  # Create new scope
  let environmentResetData = self.environment.openNewScope()
  let hydratorResetData = self.hydrator.openNewScope()
  # Process the scope
  let it {.inject.} = body
  let ok = wasSuccessful
  # Close scope, discarding any scope local state
  self.environment.closeScope(environmentResetData, ok, self.problems[])
  self.hydrator.closeScope(hydratorResetData)
  it

template inNewScope(self: var ExprTyper, body: untyped): untyped =
  ## The body may fail: then the scope is closed as unsuccessful and the
  ## failure goes on.
  let environmentResetData = self.environment.openNewScope()
  let hydratorResetData = self.hydrator.openNewScope()
  var failure: ref TypeFailure = nil
  var res: typeof(body)
  try:
    res = body
  except TypeFailure as e:
    failure = e
  self.environment.closeScope(environmentResetData, failure.isNil, self.problems[])
  self.hydrator.closeScope(hydratorResetData)
  if not failure.isNil:
    raise failure
  res

template valueInNewScope(self: var ExprTyper, body: untyped): untyped =
  self.scoped(true, body)

template exprInNewScope(self: var ExprTyper, body: untyped): TypedExpr =
  self.scoped(not it.isInvalid, body)

proc typeFromAst*(self: var ExprTyper, ast: TypeAst): Type =
  ## Raises `TypeFailure`.
  self.hydrator.typeFromAst(ast, self.environment, self.problems[])

proc instantiate*(self: var ExprTyper, t: Type, ids: var Table[uint64, Type]): Type =
  self.environment.instantiate(t, ids, self.hydrator)

proc instantiate(self: var ExprTyper, t: Type): Type =
  ## `instantiate(t, &mut hashmap![])`
  var ids = initTable[uint64, Type]()
  self.instantiate(t, ids)

proc newUnboundVar*(self: var ExprTyper): Type =
  self.environment.newUnboundVar()

# The procs of the typer call each other in every order.
proc inferOrError*(self: var ExprTyper, expr: UntypedExpr): TypedExpr
proc infer*(self: var ExprTyper, expression: UntypedExpr): TypedExpr
proc inferAndUnify*(self: var ExprTyper, expression: UntypedExpr, typ: Type): TypedExpr
proc inferStatements*(
  self: var ExprTyper, untyped: seq[UntypedStatement]
): seq[TypedStatement]
proc inferPipeline(self: var ExprTyper, expressions: seq[UntypedExpr]): TypedExpr
proc inferTodo(
  self: var ExprTyper, location: SrcSpan, kind: TodoKind, message: Option[ref UntypedExpr]
): TypedExpr
proc inferPanic(
  self: var ExprTyper, location: SrcSpan, message: Option[ref UntypedExpr]
): TypedExpr
proc inferEcho(
  self: var ExprTyper,
  location: SrcSpan,
  keywordEnd: int,
  expression: Option[ref UntypedExpr],
  message: Option[ref UntypedExpr],
): TypedExpr
proc inferVar(
  self: var ExprTyper,
  name: string,
  location: SrcSpan,
  valueUsage: ValueUsage,
  registerReference: ReferenceRegistration,
): TypedExpr
proc inferBlock(
  self: var ExprTyper, statements: seq[UntypedStatement], location: SrcSpan
): TypedExpr
proc inferTuple(self: var ExprTyper, elements: seq[UntypedExpr], location: SrcSpan): TypedExpr
proc inferFn(
  self: var ExprTyper,
  arguments: seq[UntypedArg],
  expectedArguments: openArray[Type],
  body: seq[UntypedStatement],
  kind: FunctionLiteralKind,
  returnAnnotation: Option[TypeAst],
  location: SrcSpan,
): TypedExpr
proc inferCase(
  self: var ExprTyper,
  subjects: seq[UntypedExpr],
  clauses: Option[seq[UntypedClause]],
  location: SrcSpan,
): TypedExpr
proc inferList(
  self: var ExprTyper,
  elements: seq[UntypedExpr],
  tail: Option[ref UntypedExpr],
  location: SrcSpan,
): TypedExpr
proc inferCall(
  self: var ExprTyper,
  fun: UntypedExpr,
  arguments: seq[CallArg[UntypedExpr]],
  location: SrcSpan,
  openParenthesis: Option[int],
  kind: CallKind,
): TypedExpr
proc inferBinop(
  self: var ExprTyper,
  operator: BinOp,
  operatorStart: int,
  left, right: UntypedExpr,
  location: SrcSpan,
): TypedExpr
proc inferFieldAccess(
  self: var ExprTyper,
  container: UntypedExpr,
  location: SrcSpan,
  label: string,
  labelLocation: SrcSpan,
  usage: FieldAccessUsage,
): TypedExpr
proc inferTupleIndex(
  self: var ExprTyper, tupl: UntypedExpr, index: uint64, location: SrcSpan
): TypedExpr
proc inferBitArray(
  self: var ExprTyper, segments: seq[UntypedExprBitArraySegment], location: SrcSpan
): TypedExpr
proc inferRecordUpdate(
  self: var ExprTyper,
  constructor: UntypedExpr,
  record: RecordBeingUpdated[UntypedExpr],
  arguments: seq[UntypedRecordUpdateArg],
  location: SrcSpan,
  spreadStart: int,
): TypedExpr
proc inferNegateBool(self: var ExprTyper, location: SrcSpan, value: UntypedExpr): TypedExpr
proc inferNegateInt(self: var ExprTyper, location: SrcSpan, value: UntypedExpr): TypedExpr
proc inferUse(
  self: var ExprTyper,
  use: UntypedUse,
  sequenceLocation: SrcSpan,
  followingExpressions: openArray[UntypedStatement],
): TypedStatement
proc inferAssignment(self: var ExprTyper, assignment: UntypedAssignment): TypedAssignment
proc inferAssert(self: var ExprTyper, assert: UntypedAssert): TypedAssert
proc doInferFn*(
  self: var ExprTyper,
  functionName: Option[string],
  arguments: seq[UntypedArg],
  expectedArguments: openArray[Type],
  body: seq[UntypedStatement],
  returnAnnotation: Option[TypeAst],
): (seq[TypedArg], seq[TypedStatement])
proc doInferCall*(
  self: var ExprTyper,
  fun: UntypedExpr,
  arguments: seq[CallArg[UntypedExpr]],
  location: SrcSpan,
  kind: CallKind,
): (TypedExpr, seq[TypedCallArg], Type)
proc inferModuleAccess*(
  self: var ExprTyper, moduleAlias: string, label: string, moduleLocation: SrcSpan,
  selectLocation: SrcSpan): TypedExpr
proc inferKnownRecordExpressionAccess(
  self: var ExprTyper, record: TypedExpr, label: string, location: SrcSpan,
  labelLocation: SrcSpan, fieldStart: int, usage: FieldAccessUsage): TypedExpr
proc inferKnownRecordAccess*(
  self: var ExprTyper, recordType: Type, recordLocation: SrcSpan, usage: FieldAccessUsage,
  location: SrcSpan, label: string): RecordAccessor
proc unknownFieldError*(
  self: ExprTyper, fields: seq[string], recordType: Type, location: SrcSpan, label: string,
  usage: FieldAccessUsage): Error
proc registerValueConstructorReference(
  self: var ExprTyper, referencedName: string, valueVariant: ValueConstructorVariant,
  location: SrcSpan, kind: ReferenceKind)
proc trackFeatureUsage*(self: var ExprTyper, featureKind: FeatureKind, location: SrcSpan)
proc warnForUnreachableCode*(
  self: var ExprTyper, location: SrcSpan, panicPosition: PanicPosition
)

proc inferOrError*(self: var ExprTyper, expr: UntypedExpr): TypedExpr =
  ## Raises `TypeFailure`.
  if self.previousPanics:
    self.warnForUnreachableCode(expr.location, pnpPreviousExpression)

  case expr.kind
  of ueTodo:
    let v = expr.vTodo
    self.inferTodo(v.location, v.kind, v.message)

  of uePanic:
    let v = expr.vPanic
    self.inferPanic(v.location, v.message)

  of ueEcho:
    let v = expr.vEcho
    self.inferEcho(v.location, v.keywordEnd, v.expression, v.message)

  of ueVar:
    let v = expr.vVar
    self.inferVar(v.name, v.location, variant(ValueUsage, vu, Other),
      ReferenceRegistration(kind: rrRegister))

  of ueInt:
    let v = expr.vInt
    if self.environment.target == tgJavaScript and
        not self.currentFunctionDefinition.hasJavascriptExternal:
      checkJavascriptIntSafety(v.intValue, v.location, self.problems[])
    variant(TypedExpr, te, Int, location = v.location, value = v.value,
      intValue = v.intValue, typ = intType())

  of ueBlock:
    let v = expr.vBlock
    self.inferBlock(v.statements, v.location)

  of ueTuple:
    let v = expr.vTuple
    self.inferTuple(v.elements, v.location)

  of ueFloat:
    let v = expr.vFloat
    checkFloatSafety(v.floatValue, v.location, self.problems[])
    variant(TypedExpr, te, Float, location = v.location, value = v.value,
      floatValue = v.floatValue, typ = floatType())

  of ueString:
    let v = expr.vString
    variant(TypedExpr, te, String, location = v.location, value = v.value,
      typ = stringType())

  of uePipeline:
    self.inferPipeline(expr.vPipeline.expressions)

  of ueFn:
    let v = expr.vFn
    self.inferFn(v.arguments, [], v.body, v.kind, v.returnAnnotation, v.location)

  of ueCase:
    let v = expr.vCase
    self.inferCase(v.subjects, v.clauses, v.location)

  of ueList:
    let v = expr.vList
    self.inferList(v.elements, v.tail, v.location)

  of ueCall:
    let v = expr.vCall
    self.inferCall(v.fun[], v.arguments, v.location, some(v.openParenthesis),
      CallKind(kind: ckFunction))

  of ueBinOp:
    let v = expr.vBinOp
    self.inferBinop(v.operator, v.operatorStart, v.left[], v.right[], v.location)

  of ueFieldAccess:
    let v = expr.vFieldAccess
    self.inferFieldAccess(v.container[], v.location, v.label, v.labelLocation, fauOther)

  of ueTupleIndex:
    let v = expr.vTupleIndex
    self.inferTupleIndex(v.tupl[], v.index, v.location)

  of ueBitArray:
    let v = expr.vBitArray
    self.inferBitArray(v.segments, v.location)

  of ueRecordUpdate:
    let v = expr.vRecordUpdate
    self.inferRecordUpdate(v.constructor[], v.record, v.arguments, v.location, v.spreadStart)

  of ueNegateBool:
    let v = expr.vNegateBool
    self.inferNegateBool(v.location, v.value[])

  of ueNegateInt:
    let v = expr.vNegateInt
    self.inferNegateInt(v.location, v.value[])

proc inferTodo(
    self: var ExprTyper, location: SrcSpan, kind: TodoKind, message: Option[ref UntypedExpr]
): TypedExpr =
  # Type the todo as whatever it would need to be to type check.
  let typ = self.newUnboundVar()

  # Emit a warning that there is a todo in the code.
  let warningLocation =
    case kind.kind
    of tdKeyword, tdIncompleteUse, tdEmptyBlock: location
    of tdEmptyFunction: kind.vEmptyFunction.functionLocation
  self.problems[].warning variant(Warning, wa, Todo,
    kind = kind,
    location = warningLocation,
    typ = typ,
    names = box(self.environment.names))

  self.purity = puImpure

  var typedMessage = none(ref TypedExpr)
  if message.isSome:
    typedMessage = some(box(self.inferAndUnify(message.get[], stringType())))
  variant(TypedExpr, te, Todo, location = location, typ = typ, message = typedMessage,
    kind = kind)

proc inferPanic(
    self: var ExprTyper, location: SrcSpan, message: Option[ref UntypedExpr]
): TypedExpr =
  let typ = self.newUnboundVar()
  self.purity = puImpure

  var typedMessage = none(ref TypedExpr)
  if message.isSome:
    typedMessage = some(box(self.inferAndUnify(message.get[], stringType())))
  self.previousPanics = true
  variant(TypedExpr, te, Panic, location = location, typ = typ, message = typedMessage)

proc errorExpr(self: var ExprTyper, location: SrcSpan): TypedExpr =
  ## Helper to create a new error expr.
  variant(TypedExpr, te, Invalid, location = location, typ = self.newUnboundVar(),
    extraInformation = none(InvalidExpression))

proc errorExprWithInformation(
    self: var ExprTyper, location: SrcSpan, extraInformation: Option[InvalidExpression]
): TypedExpr =
  variant(TypedExpr, te, Invalid, location = location, typ = self.newUnboundVar(),
    extraInformation = extraInformation)

proc inferEcho(
    self: var ExprTyper,
    location: SrcSpan,
    keywordEnd: int,
    expression: Option[ref UntypedExpr],
    message: Option[ref UntypedExpr],
): TypedExpr =
  self.environment.echoFound = true
  self.purity = puImpure

  var typedExpression: TypedExpr
  if expression.isSome:
    typedExpression = self.infer(expression.get[])
    if self.previousPanics:
      self.warnForUnreachableCode(location, pnpEchoExpression)
  else:
    let location = SrcSpan(start: location.start, stop: keywordEnd)
    self.problems[].error variant(Error, er, EchoWithNoFollowingExpression,
      location = location)
    typedExpression = self.errorExpr(location)

  let typ = typedExpression.typ
  var typedMessage = none(ref TypedExpr)
  if message.isSome:
    typedMessage = some(box(self.inferAndUnify(message.get[], stringType())))
  variant(TypedExpr, te, Echo,
    location = location,
    typ = typ,
    expression = some(box(typedExpression)),
    message = typedMessage)

proc warnForUnreachableCode*(
    self: var ExprTyper, location: SrcSpan, panicPosition: PanicPosition
) =
  # We don't want to warn twice for unreachable code inside the same
  # block, so we have to keep track if we've already emitted a warning of
  # this kind.
  if not self.alreadyWarnedForUnreachableCode:
    self.alreadyWarnedForUnreachableCode = true
    self.problems[].warning variant(Warning, wa, UnreachableCodeAfterPanic,
      location = location, panicPosition = panicPosition)

proc expressionDiscarded(self: var ExprTyper, discarded: TypedExpr) =
  ## Emit a warning if the given expressions should not be discarded.
  ## e.g. because it's a literal (why was it made in the first place?)
  ## e.g. because it's of the `Result` type (errors should be handled)
  if discarded.isLiteral:
    self.problems[].warning variant(Warning, wa, UnusedLiteral,
      location = discarded.location)
  elif discarded.typ.isResult:
    self.problems[].warning variant(Warning, wa, ImplicitlyDiscardedResult,
      location = discarded.location)
  elif discarded.isPureValueConstructor:
    self.problems[].warning variant(Warning, wa, UnusedValue,
      location = discarded.location)

proc inferIterStatements(
    self: var ExprTyper, location: SrcSpan, untyped: seq[UntypedStatement]
): seq[TypedStatement] =
  # Upstream takes an iterator and its count; here the statements are a
  # `seq` and `i` walks it.
  let count = untyped.len
  var statements = newSeqOfCap[TypedStatement](count)
  var i = 0
  while i < untyped.len:
    let index = i
    template statement: untyped = untyped[index]  # `let` would copy it
    inc i

    case statement.kind
    of stUse:
      # Upstream hands the use the rest of the iterator: a view, not a copy.
      let typedUse = self.inferUse(
        statement.vUse, location, untyped.toOpenArray(i, untyped.high))
      statements.add typedUse
      break # Inferring the use has consumed the rest of the exprs
    of stExpression:
      let location = statement.vExpression.location
      var expression: TypedExpr
      try:
        expression = self.inferOrError(statement.vExpression)
      except TypeFailure as failure:
        self.problems[].error(failure.error)
        expression = self.errorExpr(location)

      # This isn't the final expression in the sequence, so call the
      # `expression_discarded` function to see if anything is being
      # discarded that we think shouldn't be.
      if i < count:
        self.expressionDiscarded(expression)
      statements.add Statement[Type, TypedExpr](kind: stExpression, vExpression: expression)
    of stAssignment:
      let assignment = self.inferAssignment(statement.vAssignment[])
      statements.add Statement[Type, TypedExpr](kind: stAssignment, vAssignment: box(assignment))
    of stAssert:
      let assert = self.inferAssert(statement.vAssert)
      statements.add Statement[Type, TypedExpr](kind: stAssert, vAssert: assert)

  doAssert statements.len > 0, "empty sequence"
  statements

proc inferStatements*(
    self: var ExprTyper, untyped: seq[UntypedStatement]
): seq[TypedStatement] =
  ## `untyped` is upstream a `Vec1`: never empty.
  let location = initSrcSpan(untyped[0].location.start, untyped[^1].location.stop)
  self.inferIterStatements(location, untyped)

# -- Negations -----------------------------------------------------------------

proc inferMultipleNegateBool(
    self: var ExprTyper,
    startingLocation: SrcSpan,
    negations: int,
    location: SrcSpan,
    value: UntypedExpr,
): TypedExpr =
  # If we're typing a double negation we just keep going increasing the
  # number of consecutive negations, inferring the wrapped value.
  if value.kind == ueNegateBool:
    let inner = value.vNegateBool
    return variant(TypedExpr, te, NegateBool,
      location = location,
      value = box(self.inferMultipleNegateBool(
        startingLocation, negations + 1, inner.location, inner.value[])))

  # We know the last value can't be a bool negation if we're here, so
  # we're ready to produce a typed value!
  let value = self.infer(value)
  let error = unify(boolType(), value.typ)
  if error.isSome:
    self.problems[].error(convertUnifyError(error.get, value.location))

  # If there's more than a single negation we can raise a warning
  # highlighting the unneded ones. How many negations are highlighted
  # depends if they're an even or odd number:
  #
  # ```gleam
  # !!True   // all negations are superfluous.
  # !!!True  // we can remove all but one negation.
  # ```
  if negations > 1:
    let location =
      if negations mod 2 == 0:
        SrcSpan(start: startingLocation.start, stop: location.start + 1)
      else:
        SrcSpan(start: startingLocation.start, stop: location.start)

    self.problems[].warning variant(Warning, wa, UnnecessaryDoubleBoolNegation,
      location = location)

  variant(TypedExpr, te, NegateBool, location = location, value = box(value))

proc inferNegateBool(self: var ExprTyper, location: SrcSpan, value: UntypedExpr): TypedExpr =
  self.inferMultipleNegateBool(location, 1, location, value)

proc inferMultipleNegateInt(
    self: var ExprTyper,
    startingLocation: SrcSpan,
    negations: int,
    location: SrcSpan,
    value: UntypedExpr,
): TypedExpr =
  var negations = negations
  # If we're typing a double negation we just keep going increasing the
  # number of consecutive negations, inferring the wrapped value.
  if value.kind == ueNegateInt:
    let inner = value.vNegateInt
    return variant(TypedExpr, te, NegateInt,
      location = location,
      value = box(self.inferMultipleNegateInt(
        startingLocation, negations + 1, inner.location, inner.value[])))

  # We know the last value can't be an int negation, so we're ready to
  # produce a typed value!
  let value = self.infer(value)
  let error = unify(intType(), value.typ)
  if error.isSome:
    self.problems[].error(convertUnifyError(error.get, value.location))

  # This is used to emit a warning in case there's multiple negations.
  var stop = location.start

  # There's one special case where the final integer being typed might be
  # negated as well, in that case we need to update the number of
  # consecutive negations.
  if value.kind == teInt and value.vInt.value.startsWith('-'):
    negations += 1
    stop = value.vInt.location.start

  # If there's more than a single negation we can raise a warning
  # highlighting the unneded ones. How many negations are highlighted
  # depends if they're an even or odd number:
  #
  # ```gleam
  # --1   // all negations are superfluous.
  # ---1  // we can remove all but one negation.
  # ```
  if negations > 1:
    let location =
      if negations mod 2 == 0:
        SrcSpan(start: startingLocation.start, stop: stop + 1)
      else:
        SrcSpan(start: startingLocation.start, stop: stop)

    self.problems[].warning variant(Warning, wa, UnnecessaryDoubleIntNegation,
      location = location)

  variant(TypedExpr, te, NegateInt, location = location, value = box(value))

proc inferNegateInt(self: var ExprTyper, location: SrcSpan, value: UntypedExpr): TypedExpr =
  self.inferMultipleNegateInt(location, 1, location, value)

# -- Functions -----------------------------------------------------------------

proc inferFn(
    self: var ExprTyper,
    arguments: seq[UntypedArg],
    expectedArguments: openArray[Type],
    body: seq[UntypedStatement],
    kind: FunctionLiteralKind,
    returnAnnotation: Option[TypeAst],
    location: SrcSpan,
): TypedExpr =
  for argument in arguments:
    checkArgumentNames(argument.names, self.problems[])

  let alreadyWarnedForUnreachableCode = self.alreadyWarnedForUnreachableCode
  self.alreadyWarnedForUnreachableCode = false
  self.previousPanics = false

  let outerPurity = self.purity

  # If an anonymous function can panic, that doesn't mean that the outer
  # function can too, so we track the purity separately. For example, in
  # this code:
  #
  # ```gleam
  # pub fn divide_partial(dividend: Int) {
  #   fn(divisor) {
  #     case divisor {
  #       0 -> panic as "Cannot divide by 0"
  #       _ -> dividend / divisor
  #     }
  #   }
  # }
  # ```
  #
  # Although the `divide_partial` function uses the `panic` keyword, it is
  # actually pure. Only the anonymous function that it constructs is impure;
  # constructing and returning it does not have any side effects, so there is
  # no way for a call to `divide_partial` to produce any side effects.
  self.purity = puPure

  var typedArguments: seq[TypedArg]
  var typedBody: seq[TypedStatement]
  try:
    (typedArguments, typedBody) =
      self.doInferFn(none(string), arguments, expectedArguments, body, returnAnnotation)
  except TypeFailure as failure:
    self.problems[].error(failure.error)
    return self.errorExpr(location)

  var argumentsTypes: seq[Type]
  for a in typedArguments:
    argumentsTypes.add a.typ
  let typ = fnType(argumentsTypes, typedBody[^1].typ)

  # Defining an anonymous function never panics.
  self.alreadyWarnedForUnreachableCode = alreadyWarnedForUnreachableCode
  self.previousPanics = false

  let functionPurity = self.purity
  self.purity = outerPurity

  variant(TypedExpr, te, Fn,
    location = location,
    typ = typ,
    kind = kind,
    arguments = typedArguments,
    body = typedBody,
    returnAnnotation = returnAnnotation,
    purity = functionPurity)

proc inferArg(self: var ExprTyper, arg: UntypedArg, expected: Option[Type]): TypedArg =
  ## Raises `TypeFailure`.
  let names = arg.names
  let annotation = arg.annotation
  let location = arg.location
  let typ =
    if annotation.isSome: self.typeFromAst(annotation.get)
    else: self.newUnboundVar()

  case names.kind
  of agNamed, agNamedLabelled:
    discard
  of agDiscard:
    self.environment.discardedNames[names.vDiscard.name] = location
  of agLabelledDiscard:
    self.environment.discardedNames[names.vLabelledDiscard.name] = location

  # If we know the expected type of the argument from its contextual
  # usage then unify the newly constructed type with the expected type.
  # We do this here because then there is more type information for the
  # function being type checked, resulting in better type errors and the
  # record field access syntax working.
  if expected.isSome:
    let error = unify(expected.get, typ)
    if error.isSome:
      fail convertUnifyError(error.get, location)

  Arg[Type](names: names, location: location, annotation: annotation, typ: typ)

# -- Calls ---------------------------------------------------------------------

proc inferCall(
    self: var ExprTyper,
    fun: UntypedExpr,
    arguments: seq[CallArg[UntypedExpr]],
    location: SrcSpan,
    openParenthesis: Option[int],
    kind: CallKind,
): TypedExpr =
  let (fun, arguments, typ) = self.doInferCall(fun, arguments, location, kind)

  # One common mistake is to think that the syntax for adding a message
  # to a `todo` or a `panic` exception is to `todo("...")`, but really
  # this does nothing as the `todo` or `panic` throws the exception
  # before it gets to the function call `("...")`.
  # If we find code doing this then emit a warning.
  var todopanic = none((SrcSpan, TodoOrPanic))
  case fun.kind
  of teTodo: todopanic = some((location, topTodo))
  of tePanic: todopanic = some((location, topPanic))
  of teInt, teFloat, teString, teBlock, tePipeline, teVar, teFn, teList, teCall, teBinOp,
      teCase, teRecordAccess, tePositionalAccess, teModuleSelect, teTuple, teTupleIndex,
      teEcho, teBitArray, teRecordUpdate, teNegateBool, teNegateInt, teInvalid:
    discard
  if todopanic.isSome:
    let (location, kind) = todopanic.get
    let argumentsLocation =
      if arguments.len > 0:
        some(SrcSpan(start: arguments[0].location.start, stop: arguments[^1].location.stop))
      else:
        none(SrcSpan)
    self.problems[].warning variant(Warning, wa, TodoOrPanicUsedAsFunction,
      kind = kind,
      location = location,
      argumentsLocation = argumentsLocation,
      arguments = arguments.len)

  self.purity = self.purity.merge(fun.calledFunctionPurity)

  variant(TypedExpr, te, Call,
    location = location,
    typ = typ,
    arguments = arguments,
    openParenthesis = openParenthesis,
    fun = box(fun))

# -- Lists and tuples ----------------------------------------------------------

proc inferList(
    self: var ExprTyper,
    elements: seq[UntypedExpr],
    tail: Option[ref UntypedExpr],
    location: SrcSpan,
): TypedExpr =
  let elementType = self.newUnboundVar()
  # Type check each elements
  var inferredElements = newSeqOfCap[TypedExpr](elements.len)
  for element in elements:
    let element = self.infer(element)
    let error = unify(elementType, element.typ)
    if error.isSome:
      self.problems[].error(convertUnifyError(error.get.listElementMismatch, element.location))
    inferredElements.add element

  # Type check the ..tail, if there is one
  let typ = listType(elementType)
  var typedTail = none(ref TypedExpr)
  if tail.isSome:
    let tail = self.infer(tail.get[])
    # Ensure the tail has the same type as the preceding elements
    let error = unify(typ, tail.typ)
    if error.isSome:
      self.problems[].error(convertUnifyError(error.get.listTailMismatch, tail.location))
    typedTail = some(box(tail))

  variant(TypedExpr, te, List,
    location = location, typ = typ, elements = inferredElements, tail = typedTail)

proc inferTuple(self: var ExprTyper, elements: seq[UntypedExpr], location: SrcSpan): TypedExpr =
  var typedElements: seq[TypedExpr]
  var types: seq[Type]
  for element in elements:
    typedElements.add self.infer(element)
  for element in typedElements:
    types.add element.typ
  variant(TypedExpr, te, Tuple, location = location, elements = typedElements,
    typ = tupleType(types))

# -- Variables -----------------------------------------------------------------

proc doInferValueConstructor(
  self: var ExprTyper,
  module: Option[(string, SrcSpan)],
  name: string,
  location: SrcSpan,
  valueUsage: ValueUsage,
  registerReference: ReferenceRegistration,
): ValueConstructor
proc narrowImplementations(
  self: var ExprTyper, location: SrcSpan, valueVariant: ValueConstructorVariant
)

proc inferVar(
    self: var ExprTyper,
    name: string,
    location: SrcSpan,
    valueUsage: ValueUsage,
    registerReference: ReferenceRegistration,
): TypedExpr =
  ## Raises `TypeFailure`.
  let constructor = self.doInferValueConstructor(
    none((string, SrcSpan)), name, location, valueUsage, registerReference)
  self.narrowImplementations(location, constructor.variant)
  variant(TypedExpr, te, Var, constructor = constructor, location = location, name = name)

proc narrowImplementations(
    self: var ExprTyper, location: SrcSpan, valueVariant: ValueConstructorVariant
) =
  ## Raises `TypeFailure`.
  let variantImplementations =
    case valueVariant.kind
    of vcModuleConstant: valueVariant.vModuleConstant.implementations
    of vcModuleFn: valueVariant.vModuleFn.implementations
    of vcRecord, vcLocalVariable: return

  self.implementations.updateFromUse(variantImplementations, self.currentFunctionDefinition)

  if self.environment.targetSupport.isEnforced and
      # If the value used doesn't have an implementation that can be used
      # for the current target...
      not variantImplementations.supports(self.environment.target) and
      # ... and there is not an external implementation for it
      not self.currentFunctionDefinition.hasExternalForTarget(self.environment.target):
    fail variant(Error, er, UnsupportedExpressionTarget,
      target = self.environment.target, location = location)

proc unknownModuleError(
    self: ExprTyper, moduleAlias, label: string, moduleLocation: SrcSpan): Error =
  variant(Error, er, UnknownModule,
    name = moduleAlias,
    location = moduleLocation,
    suggestions = self.environment.suggestModules(
      moduleAlias, variant(Imported, im, Value, label)))

proc inferFieldAccess(
    self: var ExprTyper,
    container: UntypedExpr,
    location: SrcSpan,
    label: string,
    labelLocation: SrcSpan,
    usage: FieldAccessUsage,
): TypedExpr =
  ## Attempts to infer a record access. If the attempt fails, then will fallback to attempting to infer a module access.
  ## If both fail, then the error from the record access will be used.
  ##
  ## `location` is the span of the entire field access (`wibble.wobble`),
  ## `labelLocation` the span of the selection label (`.wobble`).
  let containerLocation = container.location

  # Computes a potential module access. This will be used if a record access can't be used.
  # Computes both the inferred access and if it shadows a variable.
  # Upstream a `Result`: here `moduleAccess` or `moduleAccessError`.
  var hasModuleAccess = false
  var moduleAccess: TypedExpr
  var moduleAccessError: Option[Error]
  var moduleShadowed = false
  var moduleUnknown = false
  if container.kind == ueVar:
    let name = container.vVar.name
    hasModuleAccess = true
    if name notin self.environment.importedModules:
      # Not a module: the `UnknownModule` error (and its suggestions, a walk of
      # every importable module) is built below only if it is used.
      moduleUnknown = true
    else:
      try:
        moduleAccess = self.inferModuleAccess(name, label, containerLocation, labelLocation)
      except TypeFailure as failure:
        moduleAccessError = some(failure.error)
    # Returns the result and if it shadows an existing variable in scope
    moduleShadowed = name in self.environment.scope

  var record: TypedExpr
  var recordError: Option[Error]
  try:
    record =
      if container.kind == ueVar:
        # If the left-hand-side of the record access is a variable, this might actually be
        # module access. In that case, we only want to register a reference to the variable
        # if we actually referencing it in the record access.
        let v = container.vVar
        self.inferVar(v.name, v.location, variant(ValueUsage, vu, Other),
          ReferenceRegistration(kind: rrDoNotRegister))
      else:
        self.inferOrError(container)
  except TypeFailure as failure:
    recordError = some(failure.error)

  var recordAccess: TypedExpr
  var recordAccessError = recordError
  if recordError.isNone:
    try:
      recordAccess = self.inferKnownRecordExpressionAccess(
        record, label, location, labelLocation, containerLocation.start, usage)
    except TypeFailure as failure:
      recordAccessError = some(failure.error)

  if recordAccessError.isNone:
    # Record access is valid
    if recordAccess.kind == teRecordAccess:
      let access = recordAccess.vRecordAccess
      # The programmer wrote `record.label`, so register a
      # reference to the field for the language server.
      let named = access.record[].typ.namedTypeName
      if named.isSome:
        let (typeModule, typeName) = named.get
        self.environment.references.registerLabelReference(
          variant(LabelOwner, lo, Record, module = typeModule, name = typeName),
          access.label, labelLocation, lsLonghand)
      # If this is actually record access and not module access,
      # and we didn't register the variable reference earlier, we
      # register it now.
      if access.record[].kind == teVar:
        let v = access.record[].vVar
        self.registerValueConstructorReference(
          v.name, v.constructor.variant, v.location, variant(ReferenceKind, rk, Unqualified))
    return recordAccess

  if hasModuleAccess and not moduleUnknown and moduleAccessError.isNone and
      moduleAccess.kind == teModuleSelect:
    # Record access is invalid but module access is valid
    let m = moduleAccess.vModuleSelect
    # We only register the reference here, if we know that this is a module access.
    # Otherwise we would register module access even if we are actually accessing
    # the field on a record
    let moduleLocation =
      SrcSpan(start: m.location.start, stop: m.location.start + m.moduleAlias.len)
    self.environment.references.registerValueReference(
      m.moduleName, m.label, m.label, SrcSpan(start: m.fieldStart, stop: m.location.stop),
      variant(ReferenceKind, rk, Qualified,
        moduleAlias = m.moduleAlias, moduleLocation = moduleLocation))
    return moduleAccess

  if hasModuleAccess and (moduleUnknown or moduleAccessError.isSome) and not moduleShadowed:
    let error =
      if moduleUnknown:
        self.unknownModuleError(container.vVar.name, label, containerLocation)
      else:
        moduleAccessError.get
    if error.kind == erUnknownModuleValue:
      # If module access failed because the module exists but that module does not export
      # the referenced value, we return extra information about the invalid module select,
      # so that we have information about the attempted module select and can use it, for
      # example, in the "Generate function" code action to support other modules.
      let e = error.vUnknownModuleValue
      self.problems[].error(error)
      return variant(TypedExpr, te, Invalid,
        location = e.location,
        typ = self.newUnboundVar(),
        extraInformation = some(variant(InvalidExpression, ie, ModuleSelect,
          moduleName = e.moduleName, label = e.name)))
    # If module access failed for some other reason, and no local variable shadows the
    # module, we just return an invalid expression.
    self.problems[].error(error)
    return variant(TypedExpr, te, Invalid,
      location = location, typ = self.newUnboundVar(), extraInformation = none(InvalidExpression))

  # In any other case use the record access for the error
  self.problems[].error(recordAccessError.get)
  if recordError.isNone:
    # If the record is valid then use a placeholder access
    # This allows autocomplete to know a record access is being attempted
    # Even if the access is not valid
    variant(TypedExpr, te, RecordAccess,
      location = location,
      fieldStart = containerLocation.start,
      typ = self.newUnboundVar(),
      label = "",
      index = high(uint64),
      record = box(record),
      documentation = none(string))
  else:
    variant(TypedExpr, te, Invalid,
      location = location, typ = self.newUnboundVar(), extraInformation = none(InvalidExpression))

proc inferModuleAccess*(
    self: var ExprTyper,
    moduleAlias: string,
    label: string,
    moduleLocation: SrcSpan,
    selectLocation: SrcSpan,
): TypedExpr =
  ## `moduleAlias` is the name of the module coming before the `.`: for
  ## example in `result.try` it's `result`. Raises `TypeFailure`.
  let location = moduleLocation.merge(selectLocation)

  if moduleAlias notin self.environment.importedModules:
    fail self.unknownModuleError(moduleAlias, label, moduleLocation)
  template module: untyped = self.environment.importedModule(moduleAlias)  # no copy

  var constructor: ValueConstructor
  if label in module.values and module.values[label].publicity.isImportable:
    constructor = module.values[label]
  elif label in module.values and self.environment.currentPackage == module.package:
    # If the value belongs to current package, but isn't importable,
    # then we produce error message about usage of private value.
    fail variant(Error, er, PrivateValueUse,
      location = selectLocation, name = label, moduleName = module.name)
  else:
    # Otherwise, the value either doesn't exist or is from another
    # module, where we do not want to expose information, we produce
    # error message about usage of unknown value.
    fail variant(Error, er, UnknownModuleValue,
      location = selectLocation,
      name = label,
      moduleName = module.name,
      valueConstructors = module.publicValueNames(),
      typeWithSameName = module.getImportableType(label).isSome,
      context = mvuUnqualifiedImport)

  # Emit a warning if the value being used is deprecated.
  if constructor.deprecation.kind == dpDeprecated:
    self.problems[].warning variant(Warning, wa, DeprecatedItem,
      location = selectLocation,
      message = constructor.deprecation.vDeprecated.message,
      layer = laValue)

  self.environment.references.registerModuleReferenceByAlias(moduleAlias)

  let moduleName = module.name
  let typ = self.instantiate(constructor.typ)

  self.narrowImplementations(selectLocation, constructor.variant)

  let moduleConstructor =
    case constructor.variant.kind
    of vcModuleFn:
      let f = constructor.variant.vModuleFn
      constructor.variant.toModuleValueConstructor(typ, f.module, f.name)
    of vcLocalVariable, vcModuleConstant, vcRecord:
      constructor.variant.toModuleValueConstructor(typ, moduleName, label)

  variant(TypedExpr, te, ModuleSelect,
    location = location,
    fieldStart = selectLocation.start,
    label = label,
    typ = typ,
    moduleName = moduleName,
    moduleAlias = moduleAlias,
    constructor = moduleConstructor)

proc inferKnownRecordExpressionAccess(
    self: var ExprTyper,
    record: TypedExpr,
    label: string,
    location: SrcSpan,
    labelLocation: SrcSpan,
    fieldStart: int,
    usage: FieldAccessUsage,
): TypedExpr =
  ## Raises `TypeFailure`.
  let accessor = self.inferKnownRecordAccess(
    record.typ, record.location, usage, labelLocation, label)
  variant(TypedExpr, te, RecordAccess,
    record = box(record),
    label = accessor.label,
    fieldStart = fieldStart,
    index = accessor.index,
    location = location,
    typ = accessor.typ,
    documentation = accessor.documentation)

proc inferRecordAccessWith(
    self: var ExprTyper,
    accessorsMap: AccessorsMap,
    inferredVariant: Option[int],
    recordType: Type,
    recordLocation: SrcSpan,
    usage: FieldAccessUsage,
    location: SrcSpan,
    label: string,
): RecordAccessor =
  ## The second half of `inferKnownRecordAccess`, once the type's accessors
  ## are found. Upstream holds them as an `Option<&AccessorsMap>`; a Nim
  ## `Option[AccessorsMap]` would copy every accessor of the type, so the
  ## map is passed down instead.
  template unknownField(fields: seq[string]): Error =
    self.unknownFieldError(fields, recordType, location, label, usage)

  template variantAccessors: untyped = accessorsMap.accessorsForVariant(inferredVariant)  # no copy

  if label notin variantAccessors:
    var fields: seq[string]
    for key in variantAccessors.keys: fields.add key
    fail unknownField(fields)
  let found = variantAccessors[label]

  let accessorRecordType = accessorsMap.typ

  # If the accessor isn't shared across variants, this requires variant inference
  if label notin accessorsMap.sharedAccessors:
    case usage
    of fauMethodCall, fauOther:
      self.trackFeatureUsage(fkRecordAccessVariantInference, location)
    of fauRecordUpdate:
      # This feature for record updates should be tracked in
      # `infer_record_update`, so we don't track it here as it would lead
      # to a duplicate warning with a confusing message.
      discard

  var typeVars: Table[uint64, Type]
  let instantiatedRecordType = self.instantiate(accessorRecordType, typeVars)
  let typ = self.instantiate(found.typ, typeVars)
  let error = unify(instantiatedRecordType, recordType)
  if error.isSome:
    fail convertUnifyError(error.get, recordLocation)
  RecordAccessor(index: found.index, label: found.label, typ: typ,
    documentation: found.documentation)

proc inferKnownRecordAccess*(
    self: var ExprTyper,
    recordType: Type,
    recordLocation: SrcSpan,
    usage: FieldAccessUsage,
    location: SrcSpan,
    label: string,
): RecordAccessor =
  ## Raises `TypeFailure`.
  if recordType.isUnbound:
    fail variant(Error, er, RecordAccessUnknownType, location = recordLocation)

  template unknownField(fields: seq[string]): Error =
    self.unknownFieldError(fields, recordType, location, label, usage)

  let collapsed = collapseLinks(recordType)
  case collapsed.kind
  of tpNamed:
    let n = collapsed.vNamed
    if n.module == self.environment.currentModule:
      # A type in the current module which may have fields
      if n.name in self.environment.accessors:
        return self.inferRecordAccessWith(self.environment.accessors[n.name],
          n.inferredVariant, recordType, recordLocation, usage, location, label)
    else:
      # A type in another module which may have fields
      if n.module in self.environment.importableModules:
        template module: untyped = self.environment.importableModules[n.module]  # no copy
        if n.name in module.accessors:
          template accessorsMap: untyped =  # no copy
            self.environment.importableModules[n.module].accessors[n.name]
          if accessorsMap.publicity.isImportable or n.module == self.environment.currentModule:
            return self.inferRecordAccessWith(accessorsMap,
              n.inferredVariant, recordType, recordLocation, usage, location, label)
  of tpFn, tpVar, tpTuple:
    # Non-named types do not have fields
    discard
  fail unknownField(newSeq[string]())

proc unknownFieldError*(
    self: ExprTyper,
    fields: seq[string],
    recordType: Type,
    location: SrcSpan,
    label: string,
    usage: FieldAccessUsage,
): Error =
  template error(which: UnknownField): Error =
    variant(Error, er, UnknownRecordField,
      usage = usage,
      typ = recordType,
      location = location,
      label = label,
      fields = fields,
      unknownField = which)

  if recordType.kind != tpNamed:
    return error(ufNoFields)
  let n = recordType.vNamed

  let allFields = self.environment.getTypeVariantsFields(n.module, n.name)

  if allFields.len == 0:
    return error(ufNoFields)

  if label notin allFields:
    return error(ufTrulyUnknown)

  # If we know the variant, the field must exist on a different
  # variant from the one we have inferred.
  if n.inferredVariant.isSome:
    error(ufAppearsInAnImpossibleVariant)
  else:
    error(ufAppearsInAVariant)

proc inferTupleIndex(
    self: var ExprTyper, tupl: UntypedExpr, index: uint64, location: SrcSpan
): TypedExpr =
  ## Raises `TypeFailure`.
  if tupl.kind == ueTupleIndex:
    self.trackFeatureUsage(fkNestedTupleAccess, location)

  let tupl = self.inferOrError(tupl)
  let collapsed = collapseLinks(tupl.typ)
  case collapsed.kind
  of tpTuple:
    let elements = collapsed.vTuple.elements
    if index >= elements.len.uint64:
      fail variant(Error, er, OutOfBoundsTupleIndex,
        location = SrcSpan(start: tupl.location.stop, stop: location.stop),
        index = index,
        size = elements.len)
    let typ = elements[index.int]
    variant(TypedExpr, te, TupleIndex,
      location = location, index = index, tupl = box(tupl), typ = typ)
  elif collapsed.isUnbound:
    fail variant(Error, er, NotATupleUnbound, location = tupl.location)
  else:
    fail variant(Error, er, NotATuple, location = tupl.location, given = tupl.typ)

proc finishBitSegment*[TypedValue](
    self: var ExprTyper,
    value: TypedValue,
    options: seq[BitArrayOption[TypedValue]],
    location: SrcSpan,
): BitArraySegment[TypedValue, Type] =
  ## The second half of upstream's `infer_bit_segment`, once the value and the
  ## options are typed: the type the options give the segment, and the checks
  ## on it. Upstream takes a closure to type the value and the options, which
  ## each caller here does before calling this. Raises `TypeFailure`.
  let typ =
    try:
      typeOptionsForValue(options, self.environment.target)
    except BitArrayFailure as failure:
      fail variant(Error, er, BitArraySegmentError,
        error = failure.error, location = failure.location)

  # Track usage of the unaligned bit arrays feature on JavaScript so that
  # warnings can be emitted if the Gleam version constraint is too low
  if self.environment.target == tgJavaScript and
      not self.currentFunctionDefinition.hasJavascriptExternal:
    for option in options:
      if option.kind == baSize:
        var usingUnalignedBitArray = false

        if typ.isInt:
          let size = option.vSize.value[].asIntLiteral
          if size.isSome and size.get mod 8.initBigInt != 0.initBigInt:
            usingUnalignedBitArray = true
        elif typ.isBitArray:
          usingUnalignedBitArray = true

        if usingUnalignedBitArray:
          self.trackFeatureUsage(fkJavaScriptUnalignedBitArray, option.vSize.location)
          break

  let error = unify(typ, value.typ)
  if error.isSome:
    fail convertUnifyError(error.get, value.location)

  let segment = BitArraySegment[TypedValue, Type](
    location: location,
    typ: typ,
    value: box(value),
    options: options,
  )

  let truncation = segment.checkForTruncatedValue
  if truncation.isSome:
    self.problems[].warning variant(Warning, wa, BitArraySegmentTruncatedValue,
      location = location, truncation = truncation.get)

  segment

proc inferBitSegment(
    self: var ExprTyper,
    value: UntypedExpr,
    options: seq[BitArrayOption[UntypedExpr]],
    location: SrcSpan,
): TypedExprBitArraySegment =
  ## `infer_bit_segment` with `|env, expr| env.infer_or_error(expr)`. Raises
  ## `TypeFailure`.
  let value = self.inferOrError(value)
  var typedOptions: seq[BitArrayOption[TypedExpr]]
  for option in options:
    var size = none(TypedExpr)
    if option.kind == baSize:
      let typedValue = self.inferOrError(option.vSize.value[])
      let error = unify(intType(), typedValue.typ)
      if error.isSome:
        fail convertUnifyError(error.get, typedValue.location)
      size = some(typedValue)
    typedOptions.add option.withTypedSize(size)
  self.finishBitSegment(value, typedOptions, location)

proc checkSegmentSizeExpression(self: var ExprTyper, options: seq[BitArrayOption[TypedExpr]]) =
  ## Checks if one of the options is a size option using an expression.
  ## This needs to be tracked as it was introduced in Gleam 1.12.0.
  var sizeValue = none(TypedExpr)
  for option in options:
    if option.kind == baSize:
      sizeValue = some(option.vSize.value[])
      break
  if sizeValue.isNone:
    return

  let size = sizeValue.get
  case size.kind
  # Ints and vars were always allowed from the start
  of teInt, teVar:
    discard
  # Blocks and binops were added in Gleam 1.12.0!
  of teBlock:
    self.trackFeatureUsage(fkExpressionInSegmentSize, size.vBlock.location)
  of teBinOp:
    self.trackFeatureUsage(fkExpressionInSegmentSize, size.vBinOp.location)
  # None of these are currently supported... for now!
  of teFloat, teString, tePipeline, teFn, teList, teCall, teCase, teRecordAccess,
      tePositionalAccess, teModuleSelect, teTuple, teTupleIndex, teTodo, tePanic, teEcho,
      teBitArray, teRecordUpdate, teNegateBool, teNegateInt, teInvalid:
    discard

proc inferBitArray(
    self: var ExprTyper, segments: seq[UntypedExprBitArraySegment], location: SrcSpan
): TypedExpr =
  ## Raises `TypeFailure`.
  var typedSegments: seq[TypedExprBitArraySegment]
  for segment in segments:
    var options = segment.options
    # If the segment doesn't have an explicit type option we add a default
    # one ourselves if the pattern is unambiguous: literal strings are
    # implicitly considered utf-8 encoded strings, while floats are
    # implicitly given the float type option.
    if not segment.hasTypeOption:
      case segment.value[].kind
      of ueString:
        self.trackFeatureUsage(fkUnannotatedUtf8StringSegment, segment.value[].vString.location)
        options.add BitArrayOption[UntypedExpr](kind: baUtf8,
          vUtf8: BitArrayOptionLocation(location: SrcSpan()))
      of ueFloat:
        self.trackFeatureUsage(fkUnannotatedFloatSegment, segment.value[].vFloat.location)
        options.add BitArrayOption[UntypedExpr](kind: baFloat,
          vFloat: BitArrayOptionLocation(location: SrcSpan()))
      else:
        discard

    let typed = self.inferBitSegment(segment.value[], options, segment.location)
    # If we could successfully infer the segment we need to
    # check if it's `size` option uses any feature that has to
    # be tracked!
    self.checkSegmentSizeExpression(typed.options)
    typedSegments.add typed

  variant(TypedExpr, te, BitArray,
    location = location, segments = typedSegments, typ = bitArrayType())

proc infer*(self: var ExprTyper, expression: UntypedExpr): TypedExpr =
  let location = expression.location
  try:
    self.inferOrError(expression)
  except TypeFailure as failure:
    let error = failure.error
    let information =
      if error.kind == erUnknownVariable:
        some(variant(InvalidExpression, ie, UnknownVariable, name = error.vUnknownVariable.name))
      else:
        none(InvalidExpression)

    self.problems[].error(error)
    self.errorExprWithInformation(location, information)

proc inferAndUnify*(self: var ExprTyper, expression: UntypedExpr, typ: Type): TypedExpr =
  ## Infers the type of the given function and tries to unify it with the
  ## given type, recording any unification error that might take place.
  ## The typed expression is returned in any case.
  let expression = self.infer(expression)
  let error = unify(typ, expression.typ)
  if error.isSome:
    self.problems[].error(convertUnifyError(error.get, expression.location))
  expression

# -- Binary operators ----------------------------------------------------------

proc staticCompare(one, other: TypedExpr): StaticComparison
func getEmptyListCheckKind(binop: BinOp, left, right: TypedExpr): Option[EmptyListCheckKind]

proc checkForInefficientEmptyListCheck(
    self: var ExprTyper, binop: BinOp, left, right: TypedExpr, location: SrcSpan
) =
  ## Checks for inefficient usage of `list.length` for checking for the empty list.
  ##
  ## If we find one of these usages, emit a warning to use comparison with empty list instead.
  # Look for a call expression as either of the binary operands.
  let fun =
    if left.kind == teCall: left.vCall.fun
    elif right.kind == teCall: right.vCall.fun
    else: return

  # Extract the module information from the call expression.
  if fun[].kind != teModuleSelect:
    return
  let moduleName = fun[].vModuleSelect.moduleName
  let moduleAlias = fun[].vModuleSelect.moduleAlias
  let label = fun[].vModuleSelect.label

  # Check if we have a `list.length` call from `gleam/list`.
  if moduleName != "gleam/list" or label != "length":
    return

  # Resolve the module against the imported modules we have available.
  if moduleAlias notin self.environment.importedModules:
    return
  template listModule: untyped = self.environment.importedModule(moduleAlias)  # no copy

  # Check that we're actually using `list.length` from the standard library.
  if listModule.package != StdlibPackageName:
    return

  # Check the kind of the empty list check so we know whether to recommend
  # `== []` or `!= []` syntax as a replacement.
  let kind = getEmptyListCheckKind(binop, left, right)
  if kind.isNone:
    return

  # If we've gotten this far, go ahead and emit the warning.
  self.problems[].warning variant(Warning, wa, InefficientEmptyListCheck,
    location = location, kind = kind.get)

proc checkForRedundantComparison(
    self: var ExprTyper, binop: BinOp, left, right: TypedExpr, location: SrcSpan
) =
  var outcome: ComparisonOutcome
  if binop == boEq:
    case staticCompare(left, right)
    of scCertainlyEqual: outcome = cmoAlwaysSucceeds
    of scCertainlyDifferent: outcome = cmoAlwaysFails
    of scCantTell: return
  elif binop == boNotEq:
    case staticCompare(left, right)
    of scCertainlyEqual: outcome = cmoAlwaysFails
    of scCertainlyDifferent: outcome = cmoAlwaysSucceeds
    of scCantTell: return
  # We special handle int literals as there's other comparisons we
  # might want to perform
  elif left.kind == teInt and right.kind == teInt:
    let n = left.vInt.intValue
    let m = right.vInt.intValue
    template pick(cond: bool): ComparisonOutcome =
      (if cond: cmoAlwaysSucceeds else: cmoAlwaysFails)
    case binop
    of boLtInt: outcome = pick(n < m)
    of boLtEqInt: outcome = pick(n <= m)
    of boGtInt: outcome = pick(n > m)
    of boGtEqInt: outcome = pick(n >= m)
    of boAnd, boOr, boEq, boNotEq, boLtFloat, boLtEqFloat, boGtEqFloat, boGtFloat,
        boAddInt, boAddFloat, boSubInt, boSubFloat, boMultInt, boMultFloat, boDivInt,
        boDivFloat, boRemainderInt, boConcatenate:
      return
  elif left.kind == teFloat and right.kind == teFloat:
    # Upstream compares `LiteralFloatValue`s, which compare their `f64`s.
    let n = left.vFloat.floatValue.value
    let m = right.vFloat.floatValue.value
    template pick(cond: bool): ComparisonOutcome =
      (if cond: cmoAlwaysSucceeds else: cmoAlwaysFails)
    case binop
    of boLtFloat: outcome = pick(n < m)
    of boLtEqFloat: outcome = pick(n <= m)
    of boGtFloat: outcome = pick(n > m)
    of boGtEqFloat: outcome = pick(n >= m)
    of boAnd, boOr, boEq, boNotEq, boLtInt, boLtEqInt, boGtEqInt, boGtInt, boAddInt,
        boAddFloat, boSubInt, boSubFloat, boMultInt, boMultFloat, boDivInt, boDivFloat,
        boRemainderInt, boConcatenate:
      return
  else:
    return

  self.problems[].warning variant(Warning, wa, RedundantComparison,
    location = location, outcome = outcome)

proc inferBinop(
    self: var ExprTyper,
    operator: BinOp,
    operatorStart: int,
    left, right: UntypedExpr,
    location: SrcSpan,
): TypedExpr =
  var inputType, outputType: Type
  case operator
  of boEq, boNotEq:
    let left = self.infer(left)
    let right = self.infer(right)
    let error = unify(left.typ, right.typ)
    if error.isSome:
      self.problems[].error(convertUnifyError(error.get, right.location))
    else:
      # We only want to warn for redundant comparisons if it
      # makes sense to compare the two values.
      # That is, their types should match!
      self.checkForRedundantComparison(operator, left, right, location)

    self.checkForInefficientEmptyListCheck(operator, left, right, location)

    return variant(TypedExpr, te, BinOp,
      location = location,
      operator = operator,
      operatorStart = operatorStart,
      typ = boolType(),
      left = box(left),
      right = box(right))
  of boAnd, boOr: (inputType, outputType) = (boolType(), boolType())
  of boLtInt, boLtEqInt, boGtEqInt, boGtInt: (inputType, outputType) = (intType(), boolType())
  of boLtFloat, boLtEqFloat, boGtEqFloat, boGtFloat:
    (inputType, outputType) = (floatType(), boolType())
  of boAddInt, boSubInt, boMultInt, boDivInt, boRemainderInt:
    (inputType, outputType) = (intType(), intType())
  of boAddFloat, boSubFloat, boMultFloat, boDivFloat:
    (inputType, outputType) = (floatType(), floatType())
  of boConcatenate: (inputType, outputType) = (stringType(), stringType())

  let left = self.infer(left)
  let right = self.infer(right)
  let unifyLeft = unify(inputType, left.typ)
  let unifyRight = unify(inputType, right.typ)

  if unifyLeft.isNone and unifyRight.isNone:
    # We only want to warn for redundant comparisons if it makes sense
    # to compare the two values. That is, their types should match!
    self.checkForRedundantComparison(operator, left, right, location)

  # There's some common cases in which we can provide nicer error messages:
  # - if we're using a float operator on int values
  # - if we're using an int operator on float values
  # - if we're using `+` on strings
  let operatorLocation = initSrcSpan(operatorStart, operatorStart + operator.size)
  if operator.isFloatOperator and left.typ.isInt and right.typ.isInt:
    self.problems[].error variant(Error, er, FloatOperatorOnInts,
      operator = operator, location = operatorLocation)
  elif operator.isIntOperator and left.typ.isFloat and right.typ.isFloat:
    self.problems[].error variant(Error, er, IntOperatorOnFloats,
      operator = operator, location = operatorLocation)
  elif operator == boAddInt and left.typ.isString and right.typ.isString:
    self.problems[].error variant(Error, er, StringConcatenationWithAddInt,
      location = operatorLocation)
  else:
    # In all other cases we just report an error for each of the operands.
    if unifyLeft.isSome:
      self.problems[].error(
        unifyLeft.get.operatorSituation(operator).intoError(left.typeDefiningLocation))
    if unifyRight.isSome:
      self.problems[].error(
        unifyRight.get.operatorSituation(operator).intoError(right.typeDefiningLocation))

  self.checkForInefficientEmptyListCheck(operator, left, right, location)

  variant(TypedExpr, te, BinOp,
    location = location,
    operator = operator,
    operatorStart = operatorStart,
    typ = outputType,
    left = box(left),
    right = box(right))

# -- Assignments and assertions ------------------------------------------------

proc checkLetExhaustiveness(
  self: ExprTyper, location: SrcSpan, subject: Type, pattern: TypedPattern
): (CompileCaseResult, Option[Error])

proc inferAssignmentKind(
    self: var ExprTyper, kind: AssignmentKind[UntypedExpr]
): AssignmentKind[TypedExpr] =
  case kind.kind
  of akLet: variant(AssignmentKind[TypedExpr], ak, Let)
  of akGenerated: variant(AssignmentKind[TypedExpr], ak, Generated)
  of akAssert:
    let v = kind.vAssert
    self.purity = puImpure
    var message = none(TypedExpr)
    if v.message.isSome:
      self.trackFeatureUsage(fkLetAssertWithMessage, v.message.get.location)
      message = some(self.inferAndUnify(v.message.get, stringType()))
    variant(AssignmentKind[TypedExpr], ak, Assert,
      location = v.location,
      message = message,
      assertKeywordStart = v.assertKeywordStart)

proc inferAssignment(self: var ExprTyper, assignment: UntypedAssignment): TypedAssignment =
  let location = assignment.location
  let annotation = assignment.annotation
  let value = self.exprInNewScope(self.infer(assignment.value))
  let typ = value.typ
  let kind = self.inferAssignmentKind(assignment.kind)

  # Ensure the pattern matches the type of the value
  var patternTyper = newPatternTyper(
    self.environment,
    self.currentFunctionDefinition,
    self.hydrator,
    self.problems,
    ppLetAssignment,
  )

  let pattern = patternTyper.inferSinglePattern(assignment.pattern, value)

  let minimumRequiredVersion = patternTyper.minimumRequiredVersion
  if minimumRequiredVersion > self.minimumRequiredVersion:
    self.minimumRequiredVersion = minimumRequiredVersion

  let patternTypecheckedSuccessfully = not patternTyper.errorEncountered

  # Check that any type annotation is accurate.
  if annotation.isSome:
    try:
      let annotatedType = self.instantiate(self.typeFromAst(annotation.get))
      let error = unify(annotatedType, typ)
      if error.isSome:
        self.problems[].error(convertUnifyError(error.get, value.typeDefiningLocation))
    except TypeFailure as failure:
      self.problems[].error(failure.error)

  # The exhaustiveness checker expects patterns to be valid and to type check;
  # if they are invalid, it will crash. Therefore, if any errors were found
  # when type checking the pattern, we don't perform the exhaustiveness check.
  if not patternTypecheckedSuccessfully:
    return Assignment[Type, TypedExpr](
      location: location,
      annotation: annotation,
      kind: kind,
      compiledCase: CompiledCase.failure(),
      pattern: pattern,
      value: value,
    )

  let (output, notExhaustiveError) =
    self.checkLetExhaustiveness(location, value.typ, pattern)

  case kind.kind
  of akLet, akGenerated:
    # The pattern is exhaustive in a let assignment, there's no problem here.
    # If the pattern is not exhaustive and we're not asserting we want to
    # report the error!
    if notExhaustiveError.isSome:
      self.problems[].error(notExhaustiveError.get)
  of akAssert:
    if notExhaustiveError.isNone:
      # If we're asserting but the pattern already covers all cases then the
      # `assert` is redundant and can be safely removed.
      self.problems[].warning variant(Warning, wa, RedundantAssertAssignment,
        location = initSrcSpan(kind.vAssert.assertKeywordStart, kind.vAssert.location.stop))
    else:
      # Otherwise, if the pattern is never reachable (through variant inference),
      # we can warn the user about this.
      # There is only one pattern to match, so it is index 0
      let reachability = output.isReachable(0, 0)
      if reachability.kind == reaUnreachable:
        let reason = reachability.vUnreachable
        case reason.kind
        of uprImpossibleVariant:
          self.problems[].warning variant(Warning, wa, AssertAssignmentOnImpossiblePattern,
            location = pattern.location,
            reason = variant(AssertImpossiblePattern, aip, InferredVariant))
        of uprImpossibleSegments:
          self.problems[].warning variant(Warning, wa, AssertAssignmentOnImpossiblePattern,
            location = pattern.location,
            reason = variant(AssertImpossiblePattern, aip, ImpossibleSegments,
              segments = reason.vImpossibleSegments))
        of uprDuplicatePattern:
          # A duplicate pattern warning should not happen, since there is only one pattern.
          discard

  Assignment[Type, TypedExpr](
    location: location,
    annotation: annotation,
    kind: kind,
    compiledCase: output.compiledCase,
    pattern: pattern,
    value: value,
  )

proc inferAssert(self: var ExprTyper, assert: UntypedAssert): TypedAssert =
  let location = assert.location
  let valueLocation = assert.value.location

  let value = self.infer(assert.value)

  self.purity = puImpure

  if value.isKnownBool:
    self.problems[].warning variant(Warning, wa, AssertLiteralBool, location = valueLocation)

  let error = unify(boolType(), value.typ)
  if error.isSome:
    self.problems[].error(convertUnifyError(error.get, valueLocation))

  var message = none(TypedExpr)
  if assert.message.isSome:
    message = some(self.inferAndUnify(assert.message.get, stringType()))
  self.trackFeatureUsage(fkBoolAssert, location)

  Assert[TypedExpr](location: location, value: value, message: message)

proc checkCaseExhaustiveness(
  self: var ExprTyper, location: SrcSpan, subjectTypes: seq[Type], clauses: seq[TypedClause]
): CompiledCase

func checkSubjectForRedundantMatch(subject: TypedExpr, caseUsedLikeIf: bool): Option[Warning]

proc inferClausePattern(
    self: var ExprTyper,
    pattern: UntypedMultiPattern,
    alternatives: seq[UntypedMultiPattern],
    subjects: seq[TypedExpr],
    location: SrcSpan,
): (seq[TypedPattern], seq[seq[TypedPattern]], bool) =
  var patternTyper = newPatternTyper(
    self.environment,
    self.currentFunctionDefinition,
    self.hydrator,
    self.problems,
    ppCaseClause,
  )

  let typedPattern = patternTyper.inferMultiPattern(pattern, subjects)

  # Each case clause has one or more patterns that may match the
  # subject in order for the clause to be selected, so we must type
  # check every pattern.
  var typedAlternatives = newSeqOfCap[seq[TypedPattern]](alternatives.len)
  for m in alternatives:
    typedAlternatives.add patternTyper.inferAlternativeMultiPattern(m, subjects, location)

  let minimumRequiredVersion = patternTyper.minimumRequiredVersion
  if minimumRequiredVersion > self.minimumRequiredVersion:
    self.minimumRequiredVersion = minimumRequiredVersion

  (typedPattern, typedAlternatives, patternTyper.errorEncountered)

proc inferOptionalClauseGuard(
    self: var ExprTyper, guard: Option[UntypedClauseGuard]
): Option[TypedClauseGuard]

proc inferClause(
    self: var ExprTyper, clause: UntypedClause, subjects: seq[TypedExpr]
): (TypedClause, bool) =
  ## Returns a tuple with the typed clause and a bool that is true if an error
  ## was encountered while typing the clause patterns.
  let location = clause.location
  self.valueInNewScope:
    let (typedPattern, typedAlternatives, errorEncountered) = self.inferClausePattern(
      clause.pattern, clause.alternativePatterns, subjects, location)

    let guard = self.inferOptionalClauseGuard(clause.guard)
    let then = self.infer(clause.then)
    let typedClause = Clause[TypedExpr, Type](
      location: location,
      pattern: typedPattern,
      alternativePatterns: typedAlternatives,
      guard: guard,
      then: then,
    )
    (typedClause, errorEncountered)

proc inferCase(
    self: var ExprTyper,
    subjects: seq[UntypedExpr],
    clauses: Option[seq[UntypedClause]],
    location: SrcSpan,
): TypedExpr =
  let subjectsCount = subjects.len
  var typedSubjects = newSeqOfCap[TypedExpr](subjectsCount)
  var subjectTypes = newSeqOfCap[Type](subjectsCount)

  let returnType = self.newUnboundVar()

  self.previousPanics = false
  var anySubjectPanics = false
  for subject in subjects:
    let subject = self.exprInNewScope(self.infer(subject))
    anySubjectPanics = anySubjectPanics or self.previousPanics
    subjectTypes.add subject.typ
    typedSubjects.add subject

  if clauses.isNone:
    self.problems[].error variant(Error, er, MissingCaseBody, location = location)
    return variant(TypedExpr, te, Case,
      location = location,
      typ = returnType,
      compiledCase = CompiledCase.failure(),
      subjects = typedSubjects,
      clauses = newSeq[TypedClause]())
  template clauseList: untyped = clauses.get  # `let` would copy every clause

  var typedClauses = newSeqOfCap[TypedClause](clauseList.len)
  var hasAGuard = false
  var allPatternsAreDiscards = true
  # NOTE: if there are 0 clauses then there are 0 panics
  var allClausesPanic = clauseList.len > 0
  var patternsTypecheckedSuccessfully = true

  for clause in clauseList:
    hasAGuard = hasAGuard or clause.guard.isSome
    var allDiscards = true
    for pattern in clause.pattern:
      if not pattern.isDiscard:
        allDiscards = false
    allPatternsAreDiscards = allPatternsAreDiscards and allDiscards

    self.previousPanics = false
    let (typedClause, errorTypingPatterns) = self.inferClause(clause, typedSubjects)
    if errorTypingPatterns:
      patternsTypecheckedSuccessfully = false
    allClausesPanic = allClausesPanic and self.previousPanics

    let error = unify(returnType, typedClause.then.typ)
    if error.isSome:
      self.problems[].error(
        error.get
          .caseClauseMismatch(typedClause.location)
          .intoError(typedClause.then.typeDefiningLocation))
    typedClauses.add typedClause

  self.previousPanics = allClausesPanic or anySubjectPanics

  # The exhaustiveness checker expects patterns to be valid and to type check;
  # if they are invalid, it will crash. Therefore, if any errors were found
  # when type checking the pattern, we don't perform the exhaustiveness check.
  let compiledCase =
    if patternsTypecheckedSuccessfully:
      self.checkCaseExhaustiveness(location, subjectTypes, typedClauses)
    else:
      CompiledCase.failure()

  # We track if the case expression is used like an if: that is all its
  # patterns are discarded and there's at least a guard. For example:
  # ```gleam
  # case True {
  #   _ if condition -> todo
  #   _ if other_condition -> todo
  #   _ -> todo
  # }
  # ```
  # This is the only case were it actually makes sense to match on a
  # constant value so when checking, we won't emit warnings for matching
  # on a literal value in this case.
  let caseUsedLikeIf = allPatternsAreDiscards and hasAGuard
  for subject in typedSubjects:
    let warning = checkSubjectForRedundantMatch(subject, caseUsedLikeIf)
    if warning.isSome:
      self.problems[].warning(warning.get)

  variant(TypedExpr, te, Case,
    location = location,
    compiledCase = compiledCase,
    typ = returnType,
    subjects = typedSubjects,
    clauses = typedClauses)

type RecordUpdateVariant = object
  ## Upstream borrows the field map (`&'a FieldMap`); a copy here.
  arguments: seq[Type]
  returnType: Type
  fieldMap: FieldMap

func argType(self: RecordUpdateVariant, index: int): Type =
  doAssert index < self.arguments.len,
    "Failed to get record argument type after successfully inferring that field"
  self.arguments[index]

func hasField(self: RecordUpdateVariant, label: string): bool =
  label in self.fieldMap.fields

func fieldNames(self: RecordUpdateVariant): seq[string] =
  for key in self.fieldMap.fields.keys: result.add key

proc inferRecordUpdateVariant(
    self: var ExprTyper,
    constructor: TypedExpr,
    valueConstructor: ValueConstructor,
    record: TypedExpr,
): RecordUpdateVariant

proc inferRecordUpdateArguments(
    self: var ExprTyper,
    updateVariant: RecordUpdateVariant,
    record: TypedExpr,
    arguments: seq[UntypedRecordUpdateArg],
    location: SrcSpan,
    spreadLocation: SrcSpan,
): seq[TypedCallArg]

proc inferRecordUpdate(
    self: var ExprTyper,
    constructor: UntypedExpr,
    record: RecordBeingUpdated[UntypedExpr],
    arguments: seq[UntypedRecordUpdateArg],
    location: SrcSpan,
    spreadStart: int,
): TypedExpr =
  ## Raises `TypeFailure`.
  # infer the constructor being used
  let typedConstructor = self.inferOrError(constructor)
  var module: Option[(string, SrcSpan)]
  var name: string
  case typedConstructor.kind
  of teModuleSelect:
    let m = typedConstructor.vModuleSelect
    module = some((m.moduleAlias, m.location))
    name = m.label
  of teVar:
    name = typedConstructor.vVar.name
  of teInt, teFloat, teString, teBlock, tePipeline, teFn, teList, teCall, teBinOp,
      teCase, teRecordAccess, tePositionalAccess, teTuple, teTupleIndex, teTodo, tePanic,
      teEcho, teBitArray, teRecordUpdate, teNegateBool, teNegateInt, teInvalid:
    fail variant(Error, er, RecordUpdateInvalidConstructor,
      location = typedConstructor.location)

  let valueConstructor =
    try:
      self.environment.getValueConstructor(
        if module.isSome: some(module.get[0]) else: none(string), name)
    except UnknownValueConstructorFailure as failure:
      fail convertGetValueConstructorError(failure.error, location,
        if module.isSome: some(module.get[1]) else: none(SrcSpan))

  # infer the record being updated
  let spreadLocation = record.location
  let record = self.infer(record.base[])
  let recordLocation = record.location
  let recordType = record.typ

  # infer the fields of the variant we want to update
  let updateVariant = self.inferRecordUpdateVariant(typedConstructor, valueConstructor, record)

  # The `infer_record_update_arguments` function wants as an argument the
  # expression representing the variable that the fields will refer to
  # when built.
  var updatedRecordAssignedName: Option[string]
  var recordVar: TypedExpr
  if record.isVar:
    # If the record is a var we can reference it directly!
    recordVar = record
  else:
    # Otherwise we'll have to assign the record to a generated variable
    # and then reference it multiple times.
    # So we create a new variable from scratch to assign the record to.
    updatedRecordAssignedName = some(RECORD_UPDATE_VARIABLE)
    recordVar = variant(TypedExpr, te, Var,
      location = recordLocation,
      constructor = ValueConstructor(
        publicity: Publicity(kind: pbPrivate),
        deprecation: Deprecation(kind: dpNotDeprecated),
        typ: recordType,
        variant: variant(ValueConstructorVariant, vc, LocalVariable,
          location = recordLocation, origin = VariableOrigin.generated)),
      name = RECORD_UPDATE_VARIABLE)

  let typedArguments = self.inferRecordUpdateArguments(
    updateVariant, recordVar, arguments, location, spreadLocation)

  variant(TypedExpr, te, RecordUpdate,
    location = location,
    spreadStart = spreadStart,
    typ = updateVariant.returnType,
    updatedRecord = box(record),
    updatedRecordAssignedName = updatedRecordAssignedName,
    constructor = box(typedConstructor),
    arguments = typedArguments)

proc inferRecordUpdateArguments(
    self: var ExprTyper,
    updateVariant: RecordUpdateVariant,
    record: TypedExpr,
    arguments: seq[UntypedRecordUpdateArg],
    location: SrcSpan,
    spreadLocation: SrcSpan,
): seq[TypedCallArg] =
  ## Raises `TypeFailure`.
  let recordLocation = record.location
  let recordType = record.typ
  let returnType = updateVariant.returnType

  # We clone the fields to remove all explicitly mentioned fields in the
  # record update.
  var fields = updateVariant.fieldMap.fields

  # We go over all arguments used in the record update and infer those.
  var explicitArguments: seq[(int, TypedCallArg)]
  for argument in arguments:
    let label = argument.label
    let argLocation = argument.location
    let value = self.infer(argument.value)
    if argument.usesLabelShorthand:
      self.trackFeatureUsage(fkLabelShorthandSyntax, argLocation)

    var index: int
    if fields.pop(label, index):
      # If the variant has the given field, we need to check it's
      # inferred type is correct.
      # If an error happens we record it, but don't early return.
      # We still want to accumulate errors for all field to come!
      let error = unify(updateVariant.argType(index), value.typ)
      if error.isSome:
        self.problems[].error(convertUnifyError(error.get, argLocation))

      let named = returnType.namedTypeName
      if named.isSome:
        let (typeModule, typeName) = named.get
        self.environment.references.registerLabelReference(
          variant(LabelOwner, lo, Record, module = typeModule, name = typeName),
          label, argument.labelLocation, argument.labelSyntax)

      explicitArguments.add (index, TypedCallArg(
        label: some(label), location: argLocation, value: value,
        implicit: none(ImplicitCallArgOrigin)))
    elif updateVariant.hasField(label):
      # The variant has this field but it was already removed in a
      # previous iteration. This means we've found a duplicate field!
      self.problems[].error variant(Error, er, DuplicateArgument,
        location = argLocation, label = label)
    else:
      # Otherwise, it's just an unknown field!
      self.problems[].error self.unknownFieldError(
        updateVariant.fieldNames, recordType, argLocation, label, fauRecordUpdate)

  # Generate the remaining copied arguments, making sure they unify with
  # our return type.
  proc convertIncompatibleFieldsError(error: UnifyError, field: RecordField): Error =
    case error.kind
    of uniCouldNotUnify:
      let e = error.vCouldNotUnify
      variant(Error, er, UnsafeRecordUpdate,
        location = recordLocation,
        reason = variant(UnsafeRecordUpdateReason, uru, IncompatibleFieldTypes,
          constructedVariant = returnType,
          recordVariant = recordType,
          expectedFieldType = e.expected,
          recordFieldType = e.given,
          field = field))
    of uniExtraVarInAlternativePattern, uniMissingVarInAlternativePattern,
        uniDuplicateVarInPattern, uniRecursiveType:
      convertUnifyError(error, recordLocation)

  let indicesToLabels = updateVariant.fieldMap.indicesToLabels
  var implicitArguments: seq[(int, TypedCallArg)]

  for index in 0 ..< updateVariant.fieldMap.arity:
    if index in indicesToLabels:
      let label = indicesToLabels[index]
      if label notin fields:
        continue

      let recordAccess = self.inferKnownRecordExpressionAccess(
        record, label, recordLocation, recordLocation, recordLocation.start,
        fauRecordUpdate)

      let error = unify(updateVariant.argType(index), recordAccess.typ)
      if error.isSome:
        fail convertIncompatibleFieldsError(error.get, RecordField(kind: rfLabelled, vLabelled: label))

      implicitArguments.add (index, TypedCallArg(
        location: recordLocation, label: some(label), value: recordAccess,
        implicit: some(icRecordUpdate)))
    else:
      var found: Option[(Type, seq[Type])]
      let collapsed = collapseLinks(record.typ)
      case collapsed.kind
      of tpNamed:
        let n = collapsed.vNamed
        # For record updates we must know the variant of the record, so if the
        # variant has not been inferred, that means there must only be one.
        let inferredVariant = n.inferredVariant.get(0)
        if n.module == self.environment.currentModule:
          # A type in the current module
          if n.name in self.environment.accessors:
            template accessorsMap: untyped = self.environment.accessors[n.name]  # no copy
            let positional = accessorsMap.positionalAccessors(inferredVariant)
            if positional.isSome:
              found = some((accessorsMap.typ, positional.get))
        else:
          # A type in another module
          if n.module in self.environment.importableModules:
            template module: untyped = self.environment.importableModules[n.module]  # no copy
            if n.name in module.accessors:
              template accessorsMap: untyped = self.environment.importableModules[n.module].accessors[n.name]  # no copy
              if accessorsMap.publicity.isImportable or n.module == self.environment.currentModule:
                let positional = accessorsMap.positionalAccessors(inferredVariant)
                if positional.isSome:
                  found = some((accessorsMap.typ, positional.get))
      of tpFn, tpVar, tpTuple:
        raiseAssert "Type has already checked to be valid"
      doAssert found.isSome, "Variant has already checked to be valid"
      let (accessorType, positionalFields) = found.get

      # Positional fields must always be defined before any labelled fields.
      # As such, we expect that field indices 0..(positional_fields.length)
      # all correspond to positional fields. If this is not the case, then the
      # user currently has a mistake in the definition of their custom type.
      #
      # However, we do not want to show an error here, because it would be
      # confusing for the programmer. They can already see the error at the type
      # definition site.
      if index >= positionalFields.len:
        continue
      var typ = positionalFields[index]

      var typeVars: Table[uint64, Type]
      let instantiatedAccessor = self.instantiate(accessorType, typeVars)
      typ = self.instantiate(typ, typeVars)
      var error = unify(instantiatedAccessor, recordType)
      if error.isSome:
        fail convertIncompatibleFieldsError(error.get, RecordField(kind: rfUnlabelled, vUnlabelled: index))

      let recordAccess = variant(TypedExpr, te, PositionalAccess,
        record = box(record),
        index = index.uint64,
        location = recordLocation,
        typ = typ)

      error = unify(updateVariant.argType(index), typ)
      if error.isSome:
        fail convertIncompatibleFieldsError(error.get, RecordField(kind: rfUnlabelled, vUnlabelled: index))

      implicitArguments.add (index, TypedCallArg(
        location: recordLocation, label: none(string), value: recordAccess,
        implicit: some(icRecordUpdate)))

  if arguments.len == 0:
    self.problems[].warning variant(Warning, wa, NoFieldsRecordUpdate, location = location)

  if implicitArguments.len == 0:
    self.problems[].warning variant(Warning, wa, AllFieldsRecordUpdate,
      location = location,
      recordLocation = SrcSpan(
        start: spreadLocation.start,
        stop: if arguments.len > 0: arguments[0].location.start else: spreadLocation.stop))

  var all = explicitArguments & implicitArguments
  # `sorted_by_key` is stable, and so is Nim's `sort`.
  all.sort(proc (a, b: (int, TypedCallArg)): int = cmp(a[0], b[0]))
  for (_, value) in all:
    result.add value

proc inferRecordUpdateVariant(
    self: var ExprTyper,
    constructor: TypedExpr,
    valueConstructor: ValueConstructor,
    record: TypedExpr,
): RecordUpdateVariant =
  ## Raises `TypeFailure`.
  let recordType = record.typ
  # The record constructor needs to be a function.
  let constructorType = constructor.typ
  if constructorType.kind != tpFn:
    fail variant(Error, er, RecordUpdateInvalidConstructor, location = constructor.location)
  let argumentsTypes = constructorType.vFn.arguments
  let returnType = constructorType.vFn.returns

  # It must be a record with a field map for us to be able to update it
  var fieldMap: FieldMap
  var variantsCount, variantIndex: int
  var name: string
  case valueConstructor.variant.kind
  of vcRecord:
    let r = valueConstructor.variant.vRecord
    if r.fieldMap.isNone:
      fail variant(Error, er, RecordUpdateVariantWithNoFields, location = constructor.location)
    fieldMap = r.fieldMap.get
    variantsCount = r.variantsCount
    variantIndex = r.variantIndex
    name = r.name
  of vcLocalVariable, vcModuleConstant, vcModuleFn:
    fail variant(Error, er, RecordUpdateInvalidConstructor, location = constructor.location)

  # Check that the record type unifies with the return type of the
  # constructor, and is not some unrelated other type.
  # This should not affect our returned type, so we instantiate a new
  # copy of the generic return type for our value constructor.
  if valueConstructor.typ.kind != tpFn:
    fail variant(Error, er, RecordUpdateInvalidConstructor, location = constructor.location)
  let returnTypeCopy = self.instantiate(valueConstructor.typ.vFn.returns)

  let error = unify(returnTypeCopy, recordType)
  if error.isSome:
    fail convertUnifyError(error.get, record.location)

  let recordIndex = recordType.customTypeInferredVariant
  # Updating a record with only one variant is always safe
  if variantsCount == 1:
    return RecordUpdateVariant(arguments: argumentsTypes, returnType: returnType, fieldMap: fieldMap)

  # if we know the record that is being spread, and it does match the one
  # being constructed, we can safely perform this record update due to
  # variant inference.
  if recordIndex.isSome and recordIndex.get == variantIndex:
    self.trackFeatureUsage(fkRecordUpdateVariantInference, record.location)
    return RecordUpdateVariant(arguments: argumentsTypes, returnType: returnType, fieldMap: fieldMap)

  # We definitely know that we can't do this record update safely.
  #
  # If we know the variant of the value being spread, and it doesn't
  # match the one being constructed, we can tell the user that it's
  # always wrong.
  if recordIndex.isSome:
    doAssert recordType.kind == tpNamed and recordType.vNamed.inferredVariant.isSome,
      "Spread type must be named and with an index"
    let n = recordType.vNamed
    let spreadVariant = self.environment.typeVariantName(n.module, n.name, n.inferredVariant.get)
    doAssert spreadVariant.isSome, "Spread type must exist and variant must be valid"
    fail variant(Error, er, UnsafeRecordUpdate,
      location = record.location,
      reason = variant(UnsafeRecordUpdateReason, uru, WrongVariant,
        constructedVariant = name, spreadVariant = spreadVariant.get))

  # If we don't have information about the variant being spread, we tell
  # the user that it's not safe to update it as it could be any variant.
  fail variant(Error, er, UnsafeRecordUpdate,
    location = record.location,
    reason = variant(UnsafeRecordUpdateReason, uru, UnknownVariant, constructedVariant = name))

type
  UseCall = object
    function: ref UntypedExpr
    arguments: seq[CallArg[UntypedExpr]]

  UseAssignments = object
    functionArguments: seq[UntypedArg]
      ## With sugar
      ## ```gleam
      ## use Box(x) = ...
      ## ```
      ## Without sugar
      ## ```gleam
      ## fn(_use1) { let Box(x) = _use1 }
      ## // ^^^^^ The function arguments
      ## ```
    bodyAssignments: seq[UntypedStatement]
      ## With sugar
      ## ```gleam
      ## use Box(x) = ...
      ## ```
      ## Without sugar
      ## ```gleam
      ## fn(_use1) { let Box(x) = _use1 }
      ## //          ^^^^^^^^^^^^^^^^^^ The body assignments
      ## ```

proc getUseExpressionCall(call: UntypedExpr): UseCall =
  # Ensure that the use's call is of the right structure. i.e. it is a
  # call to a function.
  if call.kind == ueCall:
    UseCall(arguments: call.vCall.arguments, function: call.vCall.fun)
  else:
    UseCall(function: box(call), arguments: @[])

proc useAssignmentsFromUseExpression(
    sugarAssignments: seq[UntypedUseAssignment]
): UseAssignments =
  ## Upstream `UseAssignments::from_use_expression`.
  for index, assignment in sugarAssignments:
    let location = assignment.location
    let pattern = assignment.pattern
    let annotation = assignment.annotation
    case pattern.kind
    of paDiscard:
      # For discards we add a discard function arguments.
      result.functionArguments.add UntypedArg(
        location: location,
        names: variant(ArgNames, ag, Discard, name = pattern.vDiscard.name,
          location = location),
        annotation: annotation)

    of paVariable:
      # For simple patterns of a single variable we add a regular
      # function argument.
      result.functionArguments.add UntypedArg(
        location: location,
        annotation: annotation,
        names: variant(ArgNames, ag, Named, name = pattern.vVariable.name,
          location = location))

    of paInt, paFloat, paString, paBitArraySize, paAssign, paList, paConstructor, paTuple,
        paBitArray, paStringPrefix, paInvalid:
      # For more complex patterns we add a function argument and also
      # an assignment in the function body to handle the pattern.
      let name = USE_ASSIGNMENT_VARIABLE & $index
      result.functionArguments.add UntypedArg(
        location: location,
        names: variant(ArgNames, ag, Named, name = name, location = location),
        annotation: none(TypeAst))
      let assignment = UntypedAssignment(
        location: location,
        pattern: pattern,
        annotation: annotation,
        compiledCase: CompiledCase.failure(),
        kind: AssignmentKind[UntypedExpr](kind: akGenerated),
        value: variant(UntypedExpr, ue, Var, location = location, name = name))
      result.bodyAssignments.add UntypedStatement(
        kind: stAssignment, vAssignment: box(assignment))

proc extractTypedUseCallAssignments(
    call: TypedExpr, assignmentsCount: int
): seq[TypedUseAssignment] =
  # A use call function has the use callback as its last argument, the
  # assignments will be the first statements in its body.
  let callArguments = call.callArguments
  if callArguments.isNone or callArguments.get.len == 0:
    return @[]
  let useCallbackBody = callArguments.get[^1].value.fnExpressionBody
  if useCallbackBody.isNone:
    return @[]

  # Once we get a hold of the callback function body we take out the first
  # `assignments_count` statements and turn those into typed
  # `UseAssignments`.
  #
  # Note how we can't just `.expect` them to be a `Statement::Assignment`
  # because in case of type errors those might be invalid expressions and we
  # don't want to crash the compiler in that case!
  template body: untyped = useCallbackBody.get
  for i in 0 ..< min(assignmentsCount, body.len):
    template statement: untyped = body[i]
    case statement.kind
    of stExpression, stUse, stAssert:
      return @[]
    of stAssignment:
      let assignment = statement.vAssignment
      result.add TypedUseAssignment(
        location: assignment.location,
        pattern: assignment.pattern,
        annotation: assignment.annotation)

proc inferUse(
    self: var ExprTyper,
    use: UntypedUse,
    sequenceLocation: SrcSpan,
    followingExpressions: openArray[UntypedStatement],
): TypedStatement =
  let useCallLocation = use.call[].location
  var call = getUseExpressionCall(use.call[])
  let assignments = useAssignmentsFromUseExpression(use.assignments)

  let assignmentsCount = assignments.bodyAssignments.len
  var statements = assignments.bodyAssignments

  if followingExpressions.len == 0:
    let todo = UntypedStatement(kind: stExpression,
      vExpression: variant(UntypedExpr, ue, Todo,
        location = use.location,
        message = none(ref UntypedExpr),
        kind = TodoKind(kind: tdIncompleteUse)))
    statements.add todo
  else:
    statements.add followingExpressions

  # We need this to report good error messages in case there's a type error
  # in use. We consider `use` to be the last statement of a block since
  # it consumes everything that comes below it and returns a single value.
  # (Upstream `find_or_last(is_use)`.)
  var lastStatementLocation = statements[^1].location
  for statement in statements:
    if statement.isUse:
      lastStatementLocation = statement.location
      break

  let first = statements[0].location

  # Collect the following expressions into a function to be passed as a
  # callback to the use's call function.
  let callback = variant(UntypedExpr, ue, Fn,
    arguments = assignments.functionArguments,
    location = SrcSpan(start: first.start, stop: sequenceLocation.stop),
    endOfHeadByteIndex = sequenceLocation.stop,
    returnAnnotation = none(TypeAst),
    kind = variant(FunctionLiteralKind, fl, Use, location = use.location),
    body = statements)

  # Add this new callback function to the arguments to function call
  call.arguments.add CallArg[UntypedExpr](
    label: none(string),
    location: SrcSpan(start: first.start, stop: sequenceLocation.stop),
    value: callback,
    # This argument is implicitly given by Gleam's use syntax so we
    # mark it as such.
    implicit: some(icUse))

  let callLocation = SrcSpan(start: use.location.start, stop: sequenceLocation.stop)

  # Upstream grows the stack with `stacker` here, so that many chained `use`
  # expressions do not overflow it (gleam-lang/gleam#4287).

  # We need this in the case where `call.function` has a special call path depending
  # on the type such as `UntypedExpr::Var`. In these cases, `infer_call` does not call
  # `infer_or_error`. `infer_or_error` is responsible for registering warnings about
  # unreachable code and thus, warnings about unreachable code are not registered.
  if self.previousPanics:
    self.warnForUnreachableCode(callLocation, pnpPreviousExpression)

  let typedCall = self.inferCall(
    call.function[],
    call.arguments,
    callLocation,
    none(int),
    variant(CallKind, ck, Use,
      callLocation = useCallLocation,
      assignmentsLocation = use.assignmentsLocation,
      lastStatementLocation = lastStatementLocation))

  # After typing the call we know that the last argument must be an
  # anonymous function and the first assignments in its body are the
  # typed assignments on the left hand side of a `use`.
  let typedAssignments = extractTypedUseCallAssignments(typedCall, assignmentsCount)

  TypedStatement(kind: stUse, vUse: Use[Type, TypedExpr](
    call: box(typedCall),
    location: use.location,
    rightHandSideLocation: use.rightHandSideLocation,
    assignmentsLocation: use.assignmentsLocation,
    assignments: typedAssignments))

# -- Value constructors --------------------------------------------------------

proc reportNameError(
    self: var ExprTyper, name: string, location: SrcSpan, valueUsage: ValueUsage
): Error =
  # First try to see if this is a module alias:
  # `import gleam/io`
  # `io.debug(io)`
  # Show nice error message for this case.
  if name in self.environment.importedModules:
    variant(Error, er, ModuleAliasUsedAsName, location = location, name = name)
  else:
    let possibleModules =
      case valueUsage.kind
      # This is a function call, we need to suggest a public
      # value which is a function with the correct arity
      of vuCall:
        self.environment.getPossibleModulesWithFunction(name, valueUsage.vCall.arity)
      # This is a reference to a variable, we need to suggest
      # a public value of any type
      of vuOther:
        self.environment.getPossibleModulesWithValue(name)

    let discarded = "_" & name
    variant(Error, er, UnknownVariable,
      location = location,
      name = name,
      variables = self.environment.localValueNames(),
      discardedLocation =
        (if discarded in self.environment.discardedNames:
          some(self.environment.discardedNames[discarded])
        else:
          none(SrcSpan)),
      typeWithNameInScope = name in self.environment.moduleTypes,
      possibleModules = possibleModules)

proc checkRecursiveArgumentUsage(
    self: var ExprTyper,
    name: string,
    valueVariant: ValueConstructorVariant,
    registerReference: ReferenceRegistration,
) =
  # If we are registering references for a call argument
  if registerReference.kind != rrVariableArgument:
    return
  let calledFunction = registerReference.vVariableArgument.calledFunction
  let argumentIndex = registerReference.vVariableArgument.argumentIndex

  # If the passed argument is a function's parameter.
  if valueVariant.kind != vcLocalVariable:
    return
  let origin = valueVariant.vLocalVariable.origin

  if origin.declaration.kind != vdFunctionParameter:
    return
  let declarationFunction = origin.declaration.vFunctionParameter.functionName
  let declarationIndex = origin.declaration.vFunctionParameter.index

  # If the called function is the same where the argument is defined,
  # and the argument is passed unchanged.
  if declarationFunction == some(calledFunction) and declarationIndex == argumentIndex:
    self.environment.incrementRecursiveUsage(name)

proc registerValueConstructorReference(
    self: var ExprTyper,
    referencedName: string,
    valueVariant: ValueConstructorVariant,
    location: SrcSpan,
    kind: ReferenceKind,
) =
  var module, valueName: string
  case valueVariant.kind
  of vcModuleFn:
    (module, valueName) = (valueVariant.vModuleFn.module, valueVariant.vModuleFn.name)
  of vcRecord:
    (module, valueName) = (valueVariant.vRecord.module, valueVariant.vRecord.name)
  of vcModuleConstant:
    (module, valueName) = (valueVariant.vModuleConstant.module, valueVariant.vModuleConstant.name)
  of vcLocalVariable:
    self.environment.incrementUsage(referencedName)
    return

  if referencedName in self.environment.unqualifiedImportedNames and
      self.environment.unqualifiedImportedNames[referencedName].hasAlias:
    self.environment.references.registerValueReference(
      module, valueName, referencedName, location, variant(ReferenceKind, rk, Alias))
  else:
    self.environment.references.registerValueReference(
      module, valueName, referencedName, location, kind)

proc doInferValueConstructor(
    self: var ExprTyper,
    module: Option[(string, SrcSpan)],
    name: string,
    location: SrcSpan,
    valueUsage: ValueUsage,
    registerReference: ReferenceRegistration,
): ValueConstructor =
  ## Raises `TypeFailure`.
  # Upstream clones the constructor it finds; here each part is copied once,
  # straight from the scope or the module (a `ValueConstructor` holds strings
  # and tables, so every copy of a whole one costs).
  var publicity: Publicity
  var valueVariant: ValueConstructorVariant
  var typ: Type
  var deprecation: Deprecation
  template takeParts(found: untyped) =
    publicity = found.publicity
    valueVariant = found.variant
    typ = found.typ
    deprecation = found.deprecation
  if module.isNone:
    # Look in the current scope for a binding with this name
    if name notin self.environment.scope:
      fail self.reportNameError(name, location, valueUsage)
    takeParts(self.environment.scope[name])
  else:
    # Look in an imported module for a binding with this name
    let (moduleName, moduleLocation) = module.get
    if moduleName notin self.environment.importedModules:
      fail variant(Error, er, UnknownModule,
        location = moduleLocation,
        name = moduleName,
        suggestions = self.environment.suggestModules(
          moduleName, variant(Imported, im, Value, name)))
    template importedModule: untyped = self.environment.importedModule(moduleName)  # no copy

    self.environment.references.registerModuleReferenceByAlias(moduleName)

    if name notin importedModule.values:
      fail variant(Error, er, UnknownModuleValue,
        location = location,
        moduleName = moduleName,
        name = name,
        valueConstructors = importedModule.publicValueNames(),
        typeWithSameName = importedModule.getImportableType(name).isSome,
        context = mvuModuleAccess)
    takeParts(importedModule.values[name])

  self.checkRecursiveArgumentUsage(name, valueVariant, registerReference)

  # Emit a warning if the value being used is deprecated.
  if deprecation.kind == dpDeprecated:
    self.problems[].warning variant(Warning, wa, DeprecatedItem,
      location = location,
      message = deprecation.vDeprecated.message,
      layer = laValue)

  self.narrowImplementations(location, valueVariant)

  case registerReference.kind
  of rrDoNotRegister:
    discard
  of rrRegister, rrVariableArgument:
    let kind =
      if module.isSome:
        variant(ReferenceKind, rk, Qualified,
          moduleAlias = module.get[0], moduleLocation = module.get[1])
      else:
        variant(ReferenceKind, rk, Unqualified)
    self.registerValueConstructorReference(name, valueVariant, location, kind)

  # Instantiate generic variables into unbound variables for this usage
  let instantiated = self.instantiate(typ)
  ValueConstructor(
    publicity: publicity, deprecation: deprecation, variant: valueVariant, typ: instantiated)

# -- Calls, continued ----------------------------------------------------------

proc inferValueConstructor*(
    self: var ExprTyper,
    module: Option[(string, SrcSpan)],
    name: string,
    location: SrcSpan,
    valueUsage: ValueUsage,
): ValueConstructor =
  ## Raises `TypeFailure`.
  self.doInferValueConstructor(
    module, name, location, valueUsage, ReferenceRegistration(kind: rrRegister))

proc getFieldMap(self: var ExprTyper, constructor: TypedExpr): Borrowed[FieldMap] =
  ## Raises `UnknownValueConstructorFailure` (upstream's
  ## `Err(UnknownValueConstructorError)`), from `getValueConstructor`.
  ## Upstream's `Option<&FieldMap>`: here `nil` for `None`, and a borrow into
  ## the scope or the module, not a copy of the constructor and its map.
  var module = none(string)
  var name: string
  case constructor.kind
  of teModuleSelect:
    module = some(constructor.vModuleSelect.moduleAlias)
    name = constructor.vModuleSelect.label
  of teVar:
    name = constructor.vVar.name
  of teInt, teFloat, teString, teBlock, tePipeline, teFn, teList, teCall, teBinOp, teCase,
      teRecordAccess, tePositionalAccess, teTuple, teTupleIndex, teTodo, tePanic, teEcho,
      teBitArray, teRecordUpdate, teNegateBool, teNegateInt, teInvalid:
    return nil

  template borrowFieldMap(found: untyped): Borrowed[FieldMap] =
    case found.variant.kind
    of vcModuleFn:
      if found.variant.vModuleFn.fieldMap.isSome: borrow(found.variant.vModuleFn.fieldMap.get)
      else: nil
    of vcRecord:
      if found.variant.vRecord.fieldMap.isSome: borrow(found.variant.vRecord.fieldMap.get)
      else: nil
    of vcLocalVariable, vcModuleConstant: nil

  # The lookups of `getValueConstructor`, without its copy.
  if module.isNone:
    if name in self.environment.scope:
      return borrowFieldMap(self.environment.scope[name])
  else:
    let moduleName = module.get
    if moduleName in self.environment.importedModules:
      template values: untyped = self.environment.importedModule(moduleName).values
      if name in values and values[name].publicity.isImportable:
        self.environment.references.registerModuleReferenceByAlias(moduleName)
        return borrowFieldMap(values[name])
  # Anything else is an error: `getValueConstructor` raises it.
  discard self.environment.getValueConstructor(module, name)
  raiseAssert "getValueConstructor found a value the lookups above did not"

proc inferCalledVar*(
    self: var ExprTyper, name: string, location: SrcSpan, arity: int
): TypedExpr =
  ## Return the type of a called variable.
  ##
  ## This function is used everywhere we try to infer the type of a variable
  ## that is called such as function calls, records constructor, use
  ## expression and pipelines.
  try:
    self.inferVar(name, location, variant(ValueUsage, vu, Call, arity = arity),
      ReferenceRegistration(kind: rrRegister))
  except TypeFailure as failure:
    let error = failure.error
    let information =
      if error.kind == erUnknownVariable:
        some(variant(InvalidExpression, ie, UnknownVariable, name = error.vUnknownVariable.name))
      else:
        none(InvalidExpression)

    self.problems[].error(error)
    self.errorExprWithInformation(location, information)

proc inferFnWithCallContext(
    self: var ExprTyper,
    arguments: seq[UntypedArg],
    callArguments: seq[CallArg[UntypedExpr]],
    body: seq[UntypedStatement],
    kind: FunctionLiteralKind,
    returnAnnotation: Option[TypeAst],
    location: SrcSpan,
): TypedExpr =
  # The pass below speculatively infers the call arguments to discover
  # their types, which are used to type any unannotated parameters of
  # the function literal being called. The arguments are then inferred
  # in `do_infer_call_with_known_fun`, so any diagnostics recorded here
  # would be reported twice, compounding to 2^N copies for N nested
  # `use`s. To prevent that we discard any problems this pass records
  # and restore the inference state, so the real pass behaves as if this
  # one never ran.
  # https://github.com/gleam-lang/gleam/issues/3899
  let problemsBeforeSpeculation = move(self.problems[])
  self.problems[] = initProblems()
  let previousPanics = self.previousPanics
  let alreadyWarnedForUnreachableCode = self.alreadyWarnedForUnreachableCode
  let purity = self.purity

  var typedCallArguments: seq[Type]
  for argument in callArguments:
    let typed =
      try:
        self.inferOrError(argument.value)
      except TypeFailure:
        self.errorExpr(location)
    typedCallArguments.add typed.typ

  self.problems[] = problemsBeforeSpeculation
  self.previousPanics = previousPanics
  self.alreadyWarnedForUnreachableCode = alreadyWarnedForUnreachableCode
  self.purity = purity

  self.inferFn(arguments, typedCallArguments, body, kind, returnAnnotation, location)

proc faultTolerantMatchFunctionType*[A](
    self: var ExprTyper,
    hasLabelledArityError: bool,
    callKind: CallKind,
    constructorType: Type,
    calledLocation: SrcSpan, ## The span of the called element
    fullLocation: SrcSpan, ## The full span of the function call
    arguments: seq[CallArg[A]],
): FunctionTypeMatch =
  # We start by matching the function type. If there's no error we're good
  # to go, we can immediately return the inferred types.
  let error =
    try:
      let (expectedArguments, expectedReturn) =
        matchFunType(constructorType, arguments.len, self.environment)
      return FunctionTypeMatch(
        expectedArguments: expectedArguments,
        expectedReturn: expectedReturn,
        missingArguments: 0,
        ignoredLabelledArguments: @[],
      )
    except MatchFunTypeFailure as failure:
      failure.error

  let convertedError = convertNotFunError(error, calledLocation, fullLocation, callKind)

  case error.kind
  # If the error is caused by the called thing not being a function
  # then there isn't much to do, there's no further expectation on
  # the function types.
  of mftNotFn:
    self.problems[].error(convertedError)
    FunctionTypeMatch(
      expectedArguments: @[],
      expectedReturn: self.newUnboundVar(),
      missingArguments: 0,
      ignoredLabelledArguments: @[],
    )

  # If the function was valid but had the wrong number of arguments
  # passed that's when we want to try and recover!
  # We will have to continue analysing the arguments that were
  # passed.
  of mftIncorrectArity:
    let v = error.vIncorrectArity
    let missingArguments = max(v.expected - v.given, 0)

    # If the function has labels then arity issues will already
    # be handled by the field map so we can ignore them here.
    if not hasLabelledArityError:
      self.problems[].error(convertedError)
      return FunctionTypeMatch(
        expectedArguments: v.arguments,
        expectedReturn: v.returnType,
        missingArguments: missingArguments,
        ignoredLabelledArguments: @[],
      )

    # Since arity errors with labels cause incorrect ordering, we
    # can't type check the labelled arguments here.
    var argumentsToKeep = arguments.len
    for i, arg in arguments:
      if arg.label.isSome:
        argumentsToKeep = i
        break
    let keptArguments = v.arguments[0 ..< min(argumentsToKeep, v.arguments.len)]
    var ignoredLabelledArguments: seq[IgnoredLabelledArgument]
    var skipping = true
    for argument in arguments:
      if skipping and argument.label.isNone:
        continue
      skipping = false
      ignoredLabelledArguments.add IgnoredLabelledArgument(
        label: argument.label,
        location: argument.location,
        implicit: argument.implicit,
        labelLocation: argument.labelLocation,
        syntax: argument.labelSyntax,
      )

    FunctionTypeMatch(
      expectedArguments: keptArguments,
      expectedReturn: v.returnType,
      missingArguments: missingArguments,
      ignoredLabelledArguments: ignoredLabelledArguments,
    )

proc inferVariableCallArg(
    self: var ExprTyper,
    calledFunction: TypedExpr,
    argumentName: string,
    argumentLocation: SrcSpan,
    argumentIndex: int,
): TypedExpr =
  # If the called function is a function defined in this same module we
  # pass it along to the `infer_var` function so that we can check if the
  # argument is being passed recursively to the function that is defining
  # it.
  let references =
    if calledFunction.kind == teVar and
        calledFunction.vVar.constructor.variant.kind == vcModuleFn and
        calledFunction.vVar.constructor.variant.vModuleFn.module ==
          self.environment.currentModule:
      variant(ReferenceRegistration, rr, VariableArgument,
        calledFunction = calledFunction.vVar.constructor.variant.vModuleFn.name,
        argumentIndex = argumentIndex)
    else:
      ReferenceRegistration(kind: rrRegister)

  try:
    self.inferVar(argumentName, argumentLocation, variant(ValueUsage, vu, Other), references)
  except TypeFailure as failure:
    self.problems[].error(failure.error)
    self.errorExprWithInformation(argumentLocation,
      some(variant(InvalidExpression, ie, UnknownVariable, name = argumentName)))

proc inferCallArgument(
    self: var ExprTyper,
    calledFunction: TypedExpr,
    argument: UntypedExpr,
    argumentIndex: int,
    typ: Type,
    kind: ArgumentKind,
): TypedExpr =
  let typ = collapseLinks(typ)
  let value =
    # If the argument is expected to be a function and we are passed a
    # function literal with the correct number of arguments then we
    # have special handling of this argument, passing in information
    # about what the expected arguments are. This extra information
    # when type checking the function body means that the
    # `record.field` access syntax can be used, and improves error
    # messages.
    if typ.kind == tpFn and argument.kind == ueFn and
        typ.vFn.arguments.len == argument.vFn.arguments.len:
      let f = argument.vFn
      self.inferFn(f.arguments, typ.vFn.arguments, f.body, f.kind, f.returnAnnotation,
        f.location)

    # If the argument is a regular var then we want to add some extra
    # checks. The value will be inferred regularly, but we also want to
    # see if this is an argument that is being passed recursively to
    # the same function that defined it!
    elif argument.kind == ueVar:
      self.inferVariableCallArg(calledFunction, argument.vVar.name, argument.vVar.location,
        argumentIndex)

    # Otherwise just perform normal type inference.
    else:
      self.infer(argument)

  let error = unify(typ, value.typ)
  if error.isSome:
    self.problems[].error(convertUnifyCallError(error.get, value.location, kind))

  value

proc doInferCallWithKnownFun*(
    self: var ExprTyper,
    fun: sink TypedExpr,  # returned: moved, not copied
    arguments: seq[CallArg[UntypedExpr]],
    location: SrcSpan,
    kind: CallKind,
): (TypedExpr, seq[TypedCallArg], Type) =
  var arguments = arguments
  var labelledArityError = false

  # Check to see if the function accepts labelled arguments
  try:
    let fieldMap =
      try:
        self.getFieldMap(fun)
      except UnknownValueConstructorFailure as failure:
        fail convertGetValueConstructorError(failure.error, location, none(SrcSpan))
    if fieldMap != nil:
      # The fun has a field map so labelled arguments may be
      # present and need to be reordered.
      fieldMap[].reorder(arguments, location, iacFunction)
    # The fun or constructor has no field map and so we error
    # if arguments have been labelled.
    # There's an exception to this rule: if the function itself
    # doesn't exist (that is it's an `Invalid` expression), then
    # we don't want to error on any labels that might have been
    # used as it would be quite noisy. Once the function is
    # known to be a valid function we can make sure that there's
    # no labelled arguments if it doesn't actually have a field map.
    elif fun.isInvalid:
      discard
    elif fun.isRecordConstructorFunction:
      assertNoLabelledArguments(arguments, ulaRecordConstructorArgument)
    else:
      assertNoLabelledArguments(arguments, ulaFunctionParameter)
  except TypeFailure as failure:
    if failure.error.kind == erIncorrectArity:
      labelledArityError = true
    self.problems[].error(failure.error)

  # Extract the type of the fun, ensuring it actually is a function
  let functionTypeMatch = self.faultTolerantMatchFunctionType(
    labelledArityError, kind, fun.typ, fun.location, location, arguments)
  var argumentsTypes = functionTypeMatch.expectedArguments
  let returnType = functionTypeMatch.expectedReturn
  let missingArguments = functionTypeMatch.missingArguments
  let ignoredLabelledArguments = functionTypeMatch.ignoredLabelledArguments

  # When typing the function's arguments we don't care if the previous
  # expression panics or not because we want to provide a specialised
  # error message for this particular case.
  # So we set `previous_panics` to false to avoid raising any
  # unnecessarily generic warning.
  self.previousPanics = false

  # Now if we had a mismatched arity error and we're typing a use call,
  # we want to insert all the missing arguments before the callback
  # argument that is implicitly passed by the compiler.
  # This way we can provide better argument hints for incomplete use
  # expressions.
  if kind.kind == ckUse and arguments.len > 0:
    let last = arguments.pop()
    for _ in 0 ..< missingArguments:
      arguments.add CallArg[UntypedExpr](
        label: none(string),
        location: location,
        value: variant(UntypedExpr, ue, Panic,
          # We intentionally give this an empty span since it
          # is an implicit argument being passed by the compiler
          # that doesn't appear in the source code.
          location = SrcSpan(start: last.location.start, stop: last.location.start),
          message = none(ref UntypedExpr)),
        implicit: some(icIncorrectArityUse),
      )
    arguments.add last

  # Ensure that the given args have the correct types
  let argumentsCount = argumentsTypes.len
  var typedArguments: seq[TypedCallArg]
  for argumentIndex in 0 ..< min(argumentsTypes.len, arguments.len):
    let typ = argumentsTypes[argumentIndex]
    template arg: untyped = arguments[argumentIndex]  # `let` would copy it
    if arg.usesLabelShorthand:
      self.trackFeatureUsage(fkLabelShorthandSyntax, arg.location)

    # If we're typing a `use` call then the last argument is the
    # use callback and we want to treat it differently to report
    # better errors.
    let argumentKind =
      if kind.kind == ckUse and argumentIndex == argumentsCount - 1:
        variant(ArgumentKind, agk, UseCallback,
          functionLocation = kind.vUse.callLocation,
          assignmentsLocation = kind.vUse.assignmentsLocation,
          lastStatementLocation = kind.vUse.lastStatementLocation)
      else:
        ArgumentKind(kind: agkRegular)

    # We don't want to emit a warning for unreachable function call if the
    # function being called is itself `panic`, for that we emit a more
    # specialised warning.
    if self.previousPanics and not fun.isPanic:
      self.warnForUnreachableCode(arg.value.location, pnpPreviousFunctionArgument)

    let value = self.inferCallArgument(fun, arg.value, argumentIndex, typ, argumentKind)

    typedArguments.add CallArg[TypedExpr](
      label: arg.label, value: value, implicit: arg.implicit, location: arg.location)

  let labelOwner =
    if fun.isRecordConstructorFunction:
      let named = returnType.namedTypeName
      if named.isSome:
        some(variant(LabelOwner, lo, Record, module = named.get[0], name = named.get[1]))
      else:
        none(LabelOwner)
    else:
      let named = fun.moduleFunctionName
      if named.isSome:
        some(variant(LabelOwner, lo, Function, module = named.get[0], name = named.get[1]))
      else:
        none(LabelOwner)

  # Register a reference to each labelled argument so the language server
  # can offer go-to-definition, find-references and rename on record
  # fields and function argument labels. We do this before adding back
  # the ignored arguments below, as those are synthetic placeholders
  # without a real value: their labels are registered using the locations
  # captured before the values were discarded.
  if labelOwner.isSome:
    for argument in typedArguments:
      let labelLocation = argument.labelLocation
      if argument.label.isSome and labelLocation.isSome:
        self.environment.references.registerLabelReference(
          labelOwner.get, argument.label.get, labelLocation.get, argument.labelSyntax)

    for argument in ignoredLabelledArguments:
      if argument.label.isSome and argument.labelLocation.isSome and
          argument.implicit.isNone:
        self.environment.references.registerLabelReference(
          labelOwner.get, argument.label.get, argument.labelLocation.get, argument.syntax)

  # Now if we had supplied less arguments than required and some of those
  # were labelled, in the previous step we would have got rid of those
  # _before_ typing.
  # That is because we can only reliably type positional arguments in
  # case of mismatched arity, as labelled arguments cannot be reordered.
  #
  # So now what we want to do is add back those labelled arguments to
  # make sure the LS can still see that those were explicitly supplied.
  for ignored in ignoredLabelledArguments:
    typedArguments.add CallArg[TypedExpr](
      label: ignored.label,
      value: variant(TypedExpr, te, Invalid,
        location = ignored.location,
        typ = self.newUnboundVar(),
        extraInformation = none(InvalidExpression)),
      implicit: ignored.implicit,
      location: ignored.location,
    )

  # We don't want to emit a warning for unreachable function call if the
  # function being called is itself `panic`, for that we emit a more
  # specialised warning.
  if self.previousPanics and not fun.isPanic:
    self.warnForUnreachableCode(fun.location, pnpLastFunctionArgument)

  (fun, typedArguments, returnType)

proc doInferCall*(
    self: var ExprTyper,
    fun: UntypedExpr,
    arguments: seq[CallArg[UntypedExpr]],
    location: SrcSpan,
    kind: CallKind,
): (TypedExpr, seq[TypedCallArg], Type) =
  let typedFun =
    case fun.kind
    of ueVar:
      self.inferCalledVar(fun.vVar.name, fun.vVar.location, arguments.len)

    of ueFieldAccess:
      let v = fun.vFieldAccess
      self.inferFieldAccess(v.container[], v.location, v.label, v.labelLocation,
        fauMethodCall)

    of ueFn:
      let v = fun.vFn
      if v.arguments.len == arguments.len:
        self.inferFnWithCallContext(v.arguments, arguments, v.body, v.kind,
          v.returnAnnotation, v.location)
      else:
        self.infer(fun)

    of ueInt, ueFloat, ueString, ueBlock, ueList, ueCall, ueBinOp, uePipeline, ueCase,
        ueTuple, ueTupleIndex, ueTodo, uePanic, ueEcho, ueBitArray, ueRecordUpdate,
        ueNegateBool, ueNegateInt:
      self.infer(fun)

  self.doInferCallWithKnownFun(typedFun, arguments, location, kind)

# -- Function bodies -----------------------------------------------------------

proc inferFnWithKnownTypes*(
    self: var ExprTyper,
    functionName: Option[string],
    arguments: seq[TypedArg],
    body: seq[UntypedStatement],
    returnType: Option[Type],
): (seq[TypedArg], seq[TypedStatement]) =
  ## Raises `TypeFailure`.
  # If a function has an empty body then it doesn't have a pure gleam
  # implementation.
  if body.len == 0:
    self.implementations.gleam = false

  self.inNewScope:
    block:
      # Used to track if any argument names are used more than once
      var argumentNames = initHashSet[string]()

      for argumentIndex, argument in arguments:
        var name: string
        var location: SrcSpan
        case argument.names.kind
        of agNamed:
          (name, location) = (argument.names.vNamed.name, argument.names.vNamed.location)
        of agNamedLabelled:
          (name, location) =
            (argument.names.vNamedLabelled.name, argument.names.vNamedLabelled.nameLocation)
        of agDiscard, agLabelledDiscard:
          continue

        # Check that this name has not already been used for
        # another argument
        if argumentNames.containsOrIncl(name):
          fail variant(Error, er, ArgumentNameAlreadyUsed,
            location = argument.location, name = name)

        let syntax =
          if name == CAPTURE_VARIABLE:
            VariableSyntax(kind: vsGenerated)
          else:
            variant(VariableSyntax, vs, Variable, name)

        let origin = VariableOrigin(
          syntax: syntax,
          declaration: variant(VariableDeclaration, vd, FunctionParameter,
            functionName = functionName, index = argumentIndex),
        )

        # Insert a variable for the argument into the environment
        self.environment.insertLocalVariable(name, location, origin, argument.typ)

        if body.len > 0:
          # Register the variable in the usage tracker so that we
          # can identify if it is unused
          self.environment.initUsage(name, origin, location, self.problems[])

      if body.len > 0:
        var typedBody = self.inferStatements(body)

        # Check that any return type is accurate.
        if returnType.isSome:
          let error = unify(returnType.get, typedBody[^1].typ)
          if error.isSome:
            let error = error.get.returnAnnotationMismatch.intoError(
              typedBody[^1].typeDefiningLocation)
            self.problems[].error(error)

            # If the return type doesn't match with the annotation we
            # add a new expression to the end of the function to match
            # the annotated type and allow type inference to keep
            # going.
            let stop = typedBody[^1].location.stop
            typedBody.add Statement[Type, TypedExpr](kind: stExpression,
              vExpression: variant(TypedExpr, te, Invalid,
                # This is deliberately an empty span since this
                # placeholder expression is implicitly inserted by the
                # compiler and doesn't actually appear in the source
                # code.
                location = SrcSpan(start: stop, stop: stop),
                typ = self.newUnboundVar(),
                extraInformation = none(InvalidExpression)))

        (arguments, typedBody)
      else:
        (arguments, newSeq[TypedStatement]())

proc doInferFn*(
    self: var ExprTyper,
    functionName: Option[string],
    arguments: seq[UntypedArg],
    expectedArguments: openArray[Type],
    body: seq[UntypedStatement],
    returnAnnotation: Option[TypeAst],
): (seq[TypedArg], seq[TypedStatement]) =
  ## Raises `TypeFailure`.
  # Construct an initial type for each argument of the function- either an unbound
  # type variable or a type provided by an annotation.
  var typedArguments: seq[TypedArg]
  for i, argument in arguments:
    let expected = if i < expectedArguments.len: some(expectedArguments[i]) else: none(Type)
    typedArguments.add self.inferArg(argument, expected)

  let returnType =
    if returnAnnotation.isSome: some(self.typeFromAst(returnAnnotation.get))
    else: none(Type)

  let (resultArguments, resultBody) =
    self.inferFnWithKnownTypes(functionName, typedArguments, body, returnType)
  doAssert resultBody.len > 0, "body guaranteed to have at least one statement"
  (resultArguments, resultBody)

proc inferBlock(
    self: var ExprTyper, statements: seq[UntypedStatement], location: SrcSpan
): TypedExpr =
  self.exprInNewScope:
    variant(TypedExpr, te, Block,
      statements = self.inferStatements(statements), location = location)

proc checkLetExhaustiveness(
    self: ExprTyper, location: SrcSpan, subject: Type, pattern: TypedPattern
): (CompileCaseResult, Option[Error]) =
  ## Returns no error if the let is exhaustive, returns an `InexhaustiveLetAssignment`
  ## error if the given pattern doesn't cover all possible cases.
  var caseToCompile = newCaseToCompile([subject])
  caseToCompile.addPattern(pattern)
  let output = caseToCompile.compile(self.environment)

  # Error for missing clauses that would cause a crash
  let error =
    if output.diagnostics.missing:
      some(variant(Error, er, InexhaustiveLetAssignment,
        location = location, missing = output.missingPatterns(self.environment)))
    else:
      none(Error)

  (output, error)

proc checkCaseExhaustiveness(
    self: var ExprTyper, location: SrcSpan, subjectTypes: seq[Type], clauses: seq[TypedClause]
): CompiledCase =
  var caseToCompile = newCaseToCompile(subjectTypes)
  for clause in clauses:
    caseToCompile.addClause(clause)
  let output = caseToCompile.compile(self.environment)

  # Error for missing clauses that would cause a crash
  if output.diagnostics.missing:
    self.problems[].error variant(Error, er, InexhaustiveCaseExpression,
      location = location, missing = output.missingPatterns(self.environment))

  # Emit warnings for unreachable patterns
  for clauseIndex, clause in clauses:
    var multiPatterns = @[clause.pattern]
    multiPatterns.add clause.alternativePatterns
    for patternIndex, multiPattern in multiPatterns:
      let reachability = output.isReachable(clauseIndex, patternIndex)
      case reachability.kind
      of reaReachable:
        discard
      of reaUnreachable:
        doAssert multiPattern.len > 0, "All case expressions match at least one subject"
        let first = multiPattern[0]
        let last = multiPattern[^1]
        let location = initSrcSpan(first.location.start, last.location.stop)
        self.problems[].warning variant(Warning, wa, UnreachableCasePattern,
          location = location, reason = reachability.vUnreachable)

  output.compiledCase

proc trackFeatureUsage*(self: var ExprTyper, featureKind: FeatureKind, location: SrcSpan) =
  let minimumRequiredVersion = featureKind.requiredVersion

  # Then if the required version is not in the specified version for the
  # range we emit a warning highlighting the usage of the feature.
  if self.environment.gleamVersion.isSome:
    let lowestAllowedVersion = self.environment.gleamVersion.get.lowestVersion
    # There is a version in the specified range that is lower than
    # the one required by this feature! This means that the
    # specified range is wrong and would allow someone to run a
    # compiler that is too old to know of this feature.
    if lowestAllowedVersion.isSome and minimumRequiredVersion > lowestAllowedVersion.get:
      self.problems[].warning variant(Warning, wa, FeatureRequiresHigherGleamVersion,
        location = location,
        featureKind = featureKind,
        minimumRequiredVersion = minimumRequiredVersion,
        wrongfullyAllowedVersion = lowestAllowedVersion.get)

  if minimumRequiredVersion > self.minimumRequiredVersion:
    self.minimumRequiredVersion = minimumRequiredVersion

# -- Free functions ------------------------------------------------------------

func isTrustedPureModule(environment: Environment): bool =
  ## Returns `true` if the current module is one that the Gleam core team
  ## maintains and we know it to be pure.
  ## Used in purity tracking.
  if environment.currentPackage != StdlibPackageName:
    return false

  # The gleam/io module has side effects
  if environment.currentModule == "gleam/io":
    return false

  # Test and dev modules may have side effects
  environment.origin == orSrc

func getEmptyListCheckKind(binop: BinOp, left, right: TypedExpr): Option[EmptyListCheckKind] =
  ## Returns the kind of an empty list check.
  ##
  ## Based on the binary operator being used and the position of the operands we
  ## can categorize an empty list check in one of two ways:
  ##   - Checking for the empty list
  ##   - Checking for a non-empty list
  # For `==` and `!=` we don't care which side each of the operands are on.
  if (right.kind == teInt or left.kind == teInt) and (binop == boEq or binop == boNotEq):
    let value = if right.kind == teInt: right.vInt.value else: left.vInt.value
    if binop == boEq and value in ["0", "-0"]: some(elcEmpty)
    elif binop == boNotEq and value in ["0", "-0"]: some(elcNonEmpty)
    else: none(EmptyListCheckKind)
  elif right.kind == teInt:
    let value = right.vInt.value
    if (binop == boLtEqInt and value in ["0", "-0"]) or (binop == boLtInt and value == "1"):
      some(elcEmpty)
    elif binop == boGtInt and value in ["0", "-0"]:
      some(elcNonEmpty)
    else:
      none(EmptyListCheckKind)
  elif left.kind == teInt:
    let value = left.vInt.value
    if (binop in {boGtEqInt, boLtInt} and value in ["0", "-0"]) or
        (binop == boGtInt and value == "1"):
      some(elcNonEmpty)
    else:
      none(EmptyListCheckKind)
  else:
    none(EmptyListCheckKind)

proc staticCompareEach(ones, others: seq[TypedExpr]): StaticComparison =
  ## The loop that upstream writes out for lists and tuples: it stops at the
  ## first pair certainly different, and goes on after one it cannot tell.
  result = scCertainlyEqual
  for i in 0 ..< min(ones.len, others.len):
    case staticCompare(ones[i], others[i])
    of scCertainlyEqual: discard
    of scCertainlyDifferent: return scCertainlyDifferent
    of scCantTell: result = scCantTell

proc staticCompare(one, other: TypedExpr): StaticComparison =
  if one.isRecordConstructorFunction and other.isRecordConstructorFunction:
    return scCantTell

  if one.kind == teVar and other.kind == teVar:
    let variantOne = one.vVar.constructor.variant
    let variantOther = other.vVar.constructor.variant
    if one.vVar.name == other.vVar.name and (
        (variantOne.kind == vcLocalVariable and variantOther.kind == vcLocalVariable) or
        (variantOne.kind == vcModuleConstant and variantOther.kind == vcModuleConstant) or
        (variantOne.kind == vcRecord and variantOther.kind == vcRecord)):
      return scCertainlyEqual
    if variantOne.kind == vcRecord and variantOther.kind == vcRecord and
        variantOne.vRecord.variantIndex != variantOther.vRecord.variantIndex:
      return scCertainlyDifferent
    return scCantTell

  if one.kind == teInt and other.kind == teInt:
    return
      if one.vInt.intValue == other.vInt.intValue: scCertainlyEqual
      else: scCertainlyDifferent

  if one.kind == teFloat and other.kind == teFloat:
    let n = one.vFloat.floatValue
    let m = other.vFloat.floatValue
    if n == m:
      # In Erlang, -0.0 =:= 0.0 will return False.
      # This is because starting from OTP 27,
      # the behavior of zero comparison changes.
      # This removes the redundant comparison warning,
      # as n == m already detects ±0.0 == ±0.0, so if we have
      # alternating signs, then we do not send any guarantee of equality.
      #
      # https://erlangforums.com/t/in-erlang-otp-27-0-0-will-no-longer-be-exactly-equal-to-0-0/2586
      return
        if n.value.signbit != m.value.signbit: scCantTell
        else: scCertainlyEqual
    else:
      return scCertainlyDifferent

  if one.kind == teString and other.kind == teString:
    return
      if one.vString.value == other.vString.value: scCertainlyEqual
      else: scCertainlyDifferent

  if one.kind == teNegateInt and other.kind == teNegateInt:
    return staticCompare(one.vNegateInt.value[], other.vNegateInt.value[])
  if one.kind == teNegateBool and other.kind == teNegateBool:
    return staticCompare(one.vNegateBool.value[], other.vNegateBool.value[])

  if one.kind == teList and other.kind == teList:
    let tailOne = one.vList.tail
    let tailOther = other.vList.tail
    if tailOne.isSome and tailOther.isSome:
      case staticCompare(tailOne.get[], tailOther.get[])
      of scCertainlyDifferent: return scCertainlyDifferent
      of scCantTell: return scCantTell
      of scCertainlyEqual: discard
    elif tailOne.isSome != tailOther.isSome:
      return scCantTell

    # If we can tell the two lists have a different number of items
    # then we know it's never going to match.
    if one.vList.elements.len != other.vList.elements.len:
      return scCertainlyDifferent

    return staticCompareEach(one.vList.elements, other.vList.elements)

  if one.kind == teTuple and other.kind == teTuple:
    return staticCompareEach(one.vTuple.elements, other.vTuple.elements)

  if one.kind == teModuleSelect and other.kind == teModuleSelect:
    return
      # Upstream's derived `PartialEq` on `ModuleValueConstructor`: two
      # values are equal when they print the same (the tree has no `==`).
      if one.vModuleSelect.moduleName == other.vModuleSelect.moduleName and
          debugRepr(one.vModuleSelect.constructor) ==
            debugRepr(other.vModuleSelect.constructor):
        scCertainlyEqual
      else:
        scCantTell

  if one.kind == teCall and other.kind == teCall:
    let indexOne = one.vCall.fun[].variantIndex
    let indexOther = other.vCall.fun[].variantIndex
    # Both have to be literal record builders, otherwise we can't really tell
    # anything at compile time!
    if indexOne.isNone or indexOther.isNone:
      return scCantTell
    # If they're both literal record builders and are building different
    # variants, then we know they'll always be different.
    if indexOne.get != indexOther.get:
      return scCertainlyDifferent
    # Otherwise we need to check their arguments pairwise: upstream does not
    # stop at a pair it cannot tell, since a later pair might be certainly
    # different.
    result = scCertainlyEqual
    let argumentsOne = one.vCall.arguments
    let argumentsOther = other.vCall.arguments
    for i in 0 ..< min(argumentsOne.len, argumentsOther.len):
      case staticCompare(argumentsOne[i].value, argumentsOther[i].value)
      of scCertainlyEqual: discard
      of scCertainlyDifferent: return scCertainlyDifferent
      of scCantTell: result = scCantTell
    return

  # If we're building two variants with a different index then we can
  # tell for sure they're going to be different.
  let variantOne = one.variantIndex
  let variantOther = other.variantIndex
  if variantOne.isSome and variantOther.isSome and variantOne.get != variantOther.get:
    return scCertainlyDifferent

  if one.kind == teRecordAccess and other.kind == teRecordAccess:
    return
      if staticCompare(one.vRecordAccess.record[], other.vRecordAccess.record[]) ==
          scCertainlyEqual and one.vRecordAccess.index == other.vRecordAccess.index:
        scCertainlyEqual
      else:
        scCantTell

  # TODO: For complex expressions we just give up, maybe in future we
  # could be smarter and perform further comparisons but it sounds like
  # there's no huge value in this.
  scCantTell

func checkSubjectForRedundantMatch(subject: TypedExpr, caseUsedLikeIf: bool): Option[Warning] =
  case subject.kind
  of teTuple:
    if subject.vTuple.elements.len > 0:
      return some(variant(Warning, wa, CaseMatchOnLiteralCollection,
        kind = lckTuple, location = subject.location))
  of teList:
    if subject.vList.elements.len > 0 or subject.vList.tail.isSome:
      return some(variant(Warning, wa, CaseMatchOnLiteralCollection,
        kind = lckList, location = subject.location))
  of teBitArray:
    # We don't want a warning when matching on literal bit arrays
    # because it can make sense to do it; for example if one is
    # matching on segments that do not align with the segments used
    # for construction.
    if subject.vBitArray.segments.len > 0:
      return none(Warning)
  else:
    discard

  let arity = subject.recordConstructorArity
  if arity.isSome:
    if arity.get == 0:
      # We make sure to not emit warnings if the case is being used like an
      # if expression:
      # ```gleam
      # case True {
      #   _ if condition -> todo
      #   _ if other_condition -> todo
      #   _ -> todo
      # }
      # ```
      if not caseUsedLikeIf:
        some(variant(Warning, wa, CaseMatchOnLiteralValue, location = subject.location))
      else:
        none(Warning)
    else:
      some(variant(Warning, wa, CaseMatchOnLiteralCollection,
        kind = lckRecord, location = subject.location))
  elif subject.isLiteral and not caseUsedLikeIf:
    some(variant(Warning, wa, CaseMatchOnLiteralValue, location = subject.location))
  else:
    none(Warning)

# -- Constants and guards ------------------------------------------------------

include ./constant
include ./guard

proc inferOptionalClauseGuard(
    self: var ExprTyper, guard: Option[UntypedClauseGuard]
): Option[TypedClauseGuard] =
  # If there is a guard we type check it and assert that it is of type
  # Bool.
  if guard.isNone:
    return none(TypedClauseGuard)
  var guardTyper = GuardTyper(typer: addr self)
  let guard = guardTyper.infer(guard.get)
  let error = unify(boolType(), guard.typ)
  if error.isSome:
    self.problems[].error(convertUnifyError(error.get, guard.location))
  some(guard)

# -- Pipelines (upstream `type_/pipe.rs`) --------------------------------------

include ./pipe
