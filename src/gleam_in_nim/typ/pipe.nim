## port-of: compiler-core/src/type_/pipe.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/type_/pipe.rs.

## The pipe typer: `a |> b(c) |> d` is typed as a series of assignments to the
## variable `_pipe`, each step a call that takes the previous value.
##
## This file is included by `expression.nim` (it is not a module of its own):
## the pipe typer and the expression typer call each other, and Nim modules
## cannot import each other. Upstream's `PipeTyper` borrows the `ExprTyper`;
## here it holds a pointer to it.

type
  PipeTyper = object
    size: int
    argumentType: Type
    argumentLocation: SrcSpan
    location: SrcSpan
    firstValue: TypedPipelineAssignment
    assignments: seq[(TypedPipelineAssignment, PipelineAssignmentKind)]
    exprTyper: ptr ExprTyper

proc newPipelineAssignment(
    exprTyper: var ExprTyper, expression: TypedExpr, location: SrcSpan
): TypedPipelineAssignment =
  # Insert the variable for use in type checking the rest of the pipeline
  exprTyper.environment.insertLocalVariable(
    PIPE_VARIABLE, location, VariableOrigin.generated(), expression.typ)
  TypedPipelineAssignment(location: location, name: PIPE_VARIABLE, value: box(expression))

proc newPipeTyper(
    exprTyper: var ExprTyper, size: int, first: TypedExpr, stop: int
): PipeTyper =
  let firstType = first.typ
  let firstLocation = first.location
  let firstValue = newPipelineAssignment(exprTyper, first, firstLocation)
  PipeTyper(
    size: size,
    exprTyper: addr exprTyper,
    argumentType: firstType,
    argumentLocation: firstLocation,
    location: SrcSpan(start: firstLocation.start, stop: stop),
    assignments: newSeqOfCap[(TypedPipelineAssignment, PipelineAssignmentKind)](size),
    firstValue: firstValue,
  )

template typer(self: PipeTyper): var ExprTyper = self.exprTyper[]

proc typedLeftHandValueVariable(self: PipeTyper): TypedExpr =
  ## Create a variable that can be used to refer to the value on the left
  ## hand side of the pipe
  variant(TypedExpr, te, Var,
    location = self.argumentLocation,
    name = PIPE_VARIABLE,
    constructor = localVariable(
      self.argumentLocation, VariableOrigin.generated(), self.argumentType))

proc untypedLeftHandValueVariable(self: PipeTyper): UntypedExpr =
  ## Create a variable that can be used to refer to the value on the left
  ## hand side of the pipe
  variant(UntypedExpr, ue, Var, location = self.argumentLocation, name = PIPE_VARIABLE)

proc typedLeftHandValueVariableCallArgument(self: PipeTyper): CallArg[TypedExpr] =
  ## Create a call argument that can be used to refer to the value on the
  ## left hand side of the pipe
  CallArg[TypedExpr](
    label: none(string),
    location: self.argumentLocation,
    value: self.typedLeftHandValueVariable(),
    # This argument is given implicitly by the pipe, not explicitly by
    # the programmer.
    implicit: some(icPipe),
  )

proc untypedLeftHandValueVariableCallArgument(self: PipeTyper): CallArg[UntypedExpr] =
  ## Create a call argument that can be used to refer to the value on the
  ## left hand side of the pipe
  CallArg[UntypedExpr](
    label: none(string),
    location: self.argumentLocation,
    value: self.untypedLeftHandValueVariable(),
    # This argument is given implicitly by the pipe, not explicitly by
    # the programmer.
    implicit: some(icPipe),
  )

proc pushAssignment(
    self: var PipeTyper, expression: TypedExpr, callLocation: SrcSpan,
    kind: PipelineAssignmentKind,
) =
  ## Push an assignment for the value on the left hand side of the pipe
  self.argumentType = expression.typ
  self.argumentLocation = expression.location
  let assignment = newPipelineAssignment(self.typer, expression, callLocation)
  self.assignments.add((assignment, kind))

proc inferApplyToCallPipe(
    self: var PipeTyper, function: TypedExpr, arguments: seq[CallArg[UntypedExpr]],
    location: SrcSpan,
): TypedExpr =
  ## Attempt to infer a |> b(..c) as b(..c)(a)
  let (function1, arguments1, typ1) = self.typer.doInferCallWithKnownFun(
    function, arguments, location, CallKind(kind: ckFunction))
  let function2 = variant(TypedExpr, te, Call,
    location = location,
    typ = typ1,
    arguments = arguments1,
    fun = box(function1),
    openParenthesis = none(int))
  let arguments2 = @[self.untypedLeftHandValueVariableCallArgument()]
  # TODO: use `.with_unify_error_situation(UnifyErrorSituation::PipeTypeMismatch)`
  # This will require the typing of the arguments to be lifted up out of
  # the function below. If it is not we don't know if the error comes
  # from incorrect usage of the pipe or if it originates from the
  # argument expressions.
  let (function3, arguments3, typ3) = self.typer.doInferCallWithKnownFun(
    function2, arguments2, location, CallKind(kind: ckFunction))
  variant(TypedExpr, te, Call,
    location = location,
    typ = typ3,
    arguments = arguments3,
    fun = box(function3),
    openParenthesis = none(int))

proc inferInsertPipe(
    self: var PipeTyper, function: TypedExpr, arguments: seq[CallArg[UntypedExpr]],
    location: SrcSpan,
): TypedExpr =
  ## Attempt to infer a |> b(c) as b(a, c)
  var arguments = arguments
  arguments.insert(self.untypedLeftHandValueVariableCallArgument(), 0)
  # TODO: use `.with_unify_error_situation(UnifyErrorSituation::PipeTypeMismatch)`
  # This will require the typing of the arguments to be lifted up out of
  # the function below. If it is not we don't know if the error comes
  # from incorrect usage of the pipe or if it originates from the
  # argument expressions.
  let (fun, typedArguments, typ) = self.typer.doInferCallWithKnownFun(
    function, arguments, location, CallKind(kind: ckFunction))
  variant(TypedExpr, te, Call,
    location = location,
    typ = typ,
    arguments = typedArguments,
    fun = box(fun),
    openParenthesis = none(int))

proc inferCalled(self: var PipeTyper, function: UntypedExpr, arity: int): TypedExpr =
  case function.kind
  of ueVar:
    # If the function is used as a variable, then we can suggest values
    # from imported modules with the same name and same arity.
    self.typer.inferCalledVar(function.vVar.name, function.vVar.location, arity)
  of ueInt, ueFloat, ueString, ueBlock, ueFn, ueList, ueCall, ueBinOp, uePipeline, ueCase,
      ueFieldAccess, ueTuple, ueTupleIndex, ueTodo, uePanic, ueEcho, ueBitArray,
      ueRecordUpdate, ueNegateBool, ueNegateInt:
    self.typer.infer(function)

proc checkIfPipeTypeMismatch(self: PipeTyper, error: UnifyError): bool =
  var expected, given: Type
  case error.kind
  of uniCouldNotUnify:
    expected = error.vCouldNotUnify.expected
    given = error.vCouldNotUnify.given
  of uniExtraVarInAlternativePattern, uniMissingVarInAlternativePattern,
      uniDuplicateVarInPattern, uniRecursiveType:
    return false

  # Upstream matches `Type::Fn` on the types themselves: a variable linked
  # to a function is not looked through.
  if expected.kind == tpFn and given.kind == tpFn and
      expected.vFn.arguments.len == given.vFn.arguments.len:
    let a = expected.vFn.arguments
    let b = given.vFn.arguments
    if a.len > 0 and b.len > 0:
      return unify(a[0], b[0]).isSome
  false

proc inferApplyPipe(self: var PipeTyper, function: UntypedExpr): TypedExpr =
  ## Attempt to infer a |> b as b(a)
  ## b is the `function` argument.
  let functionLocation = function.location
  let function = self.inferCalled(function, 1)

  self.typer.purity = self.typer.purity.merge(function.calledFunctionPurity)

  let returnType = self.typer.newUnboundVar()
  # Ensure that the function accepts one argument of the correct type
  let unificationResult = unify(function.typ, fnType(@[self.argumentType], returnType))
  if unificationResult.isSome:
    let error = unificationResult.get
    let typeError =
      if self.checkIfPipeTypeMismatch(error):
        convertUnifyError(error, function.location)
          .withUnifyErrorSituation(UnifyErrorSituation(kind: uesPipeTypeMismatch))
      else:
        convertUnifyError(flipUnifyError(error), function.location)
    self.typer.problems[].error(typeError)

  variant(TypedExpr, te, Call,
    location = functionLocation,
    typ = returnType,
    fun = box(function),
    arguments = @[self.typedLeftHandValueVariableCallArgument()],
    openParenthesis = none(int))

proc warnIfCallFirstArgumentIsHole(self: var PipeTyper, call: UntypedExpr) =
  if call.kind == ueFn and call.vFn.kind.isCapture and
      call.vFn.body[0].kind == stExpression and
      call.vFn.body[0].vExpression.kind == ueCall:
    let arguments = call.vFn.body[0].vExpression.vCall.arguments
    # If the first argument is labelled, we don't warn the user
    # as they might be intentionally adding it to provide more
    # information about exactly which argument is being piped into.
    if arguments.len >= 1 and arguments[0].isCaptureHole and arguments[0].label.isNone:
      self.typer.problems[].warning variant(Warning, wa, RedundantPipeFunctionCapture,
        location = arguments[0].location)

proc inferEachExpression(
    self: var PipeTyper, expressions: seq[UntypedExpr]
): (TypedExpr, PipelineAssignmentKind) =
  var final = none((TypedExpr, PipelineAssignmentKind))

  for i, call in expressions:
    let stepLocation = call.location

    if self.typer.previousPanics:
      self.typer.warnForUnreachableCode(call.location, pnpPreviousExpression)

    self.warnIfCallFirstArgumentIsHole(call)

    var kind: PipelineAssignmentKind
    var typedCall: TypedExpr
    case call.kind
    of ueFn:
      let location = call.vFn.location
      let (fun, arguments, returnType) = self.typer.doInferCall(
        call,
        @[self.untypedLeftHandValueVariableCallArgument()],
        location,
        CallKind(kind: ckFunction))

      self.typer.purity = self.typer.purity.merge(fun.calledFunctionPurity)

      kind =
        case call.vFn.kind.kind
        of flCapture:
          variant(PipelineAssignmentKind, pk, Hole, hole = call.vFn.kind.vCapture.hole)
        of flAnonymous, flUse:
          PipelineAssignmentKind(kind: pkFunctionCall)

      typedCall = variant(TypedExpr, te, Call,
        location = location,
        arguments = arguments,
        typ = returnType,
        fun = box(fun),
        openParenthesis = none(int))

    of ueCall:
      # left |> right(..args)
      #         ^^^^^ This is `fun`
      let v = call.vCall
      let fun = self.inferCalled(v.fun[], v.arguments.len + 1)

      let fnTypes = fun.typ.fnTypes
      if fnTypes.isSome and fnTypes.get[0].len == v.arguments.len:
        # Rewrite as right(..args)(left)

        # We are calling the return value of another function.
        # Without lifting purity tracking into the type system,
        # we have no idea whether it's pure or not!
        self.typer.purity = self.typer.purity.merge(puUnknown)

        # This syntax is deprecated.
        self.typer.problems[].warning variant(Warning, wa, PipeIntoCallWhichReturnsFunction,
          location = v.location)

        kind = PipelineAssignmentKind(kind: pkFunctionCall)
        typedCall = self.inferApplyToCallPipe(fun, v.arguments, v.location)
      else:
        # Rewrite as right(left, ..args)
        self.typer.purity = self.typer.purity.merge(fun.calledFunctionPurity)
        let secondArgument =
          if v.arguments.len > 0: some(v.arguments[0].location) else: none(SrcSpan)
        kind = variant(PipelineAssignmentKind, pk, FirstArgument,
          secondArgument = secondArgument)
        typedCall = self.inferInsertPipe(fun, v.arguments, v.location)

    of ueEcho:
      let v = call.vEcho
      if v.expression.isNone:
        self.typer.environment.echoFound = true
        self.typer.purity = puImpure
        # An echo that is not followed by an expression that is
        # used as a pipeline's step is just like the identity
        # function.
        # So it gets the type of the value coming from the previous
        # step of the pipeline.
        var message = none(ref TypedExpr)
        if v.message.isSome:
          message = some(box(self.typer.inferAndUnify(v.message.get[], stringType())))
        kind = PipelineAssignmentKind(kind: pkEcho)
        typedCall = variant(TypedExpr, te, Echo,
          location = v.location,
          expression = none(ref TypedExpr),
          typ = self.argumentType,
          message = message)
      else:
        kind = PipelineAssignmentKind(kind: pkFunctionCall)
        typedCall = self.inferApplyPipe(call)

    # right(left)
    of ueInt, ueFloat, ueString, ueBlock, ueVar, ueList, ueBinOp, uePipeline, ueCase,
        ueFieldAccess, ueTuple, ueTupleIndex, ueTodo, uePanic, ueBitArray, ueRecordUpdate,
        ueNegateBool, ueNegateInt:
      kind = PipelineAssignmentKind(kind: pkFunctionCall)
      typedCall = self.inferApplyPipe(call)

    if i + 2 == self.size:
      final = some((typedCall, kind))
    else:
      self.pushAssignment(typedCall, stepLocation, kind)

  doAssert final.isSome, "Empty pipeline in typer"
  final.get

proc inferExpressions(self: var PipeTyper, expressions: seq[UntypedExpr]): TypedExpr =
  let (final, finallyKind) = self.inferEachExpression(expressions)
  let assignments = move self.assignments
  variant(TypedExpr, te, Pipeline,
    location = self.location,
    firstValue = self.firstValue,
    assignments = assignments,
    final = box(final),
    finallyKind = finallyKind)

proc runPipeTyper(exprTyper: var ExprTyper, expressions: seq[UntypedExpr]): TypedExpr =
  let size = expressions.len
  let stop = expressions[^1].location.stop
  let first = exprTyper.infer(expressions[0])

  var pipeTyper = newPipeTyper(exprTyper, size, first, stop)
  pipeTyper.inferExpressions(expressions[1 .. ^1])

proc inferPipeline(self: var ExprTyper, expressions: seq[UntypedExpr]): TypedExpr =
  ## Upstream `PipeTyper::infer(expr_typer, expressions)`.
  # The scope is reset as pipelines are rewritten into a series of
  # assignments, and we don't want these variables to leak out of the
  # pipeline.
  let mark = self.environment.scope.mark
  result = runPipeTyper(self, expressions)
  self.environment.scope.rollback(mark)
