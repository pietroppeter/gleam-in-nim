## port-of: compiler-core/src/erlang.rs
## port-status: conformant
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2018 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/erlang.rs.

## The Erlang code generator: a typed module in, Erlang out, through one of
## the two builders of `erlang_generation.nim` (the source text, or the
## abstract format in bytes).
##
## Upstream's generator is generic over the `ErlangBuilder` trait; here every
## proc is generic over the builder `B`. Upstream's lifetimes (`&'a TypedExpr`)
## are plain parameters: Nim passes a large object by reference anyway.
## `Generator` and `FunctionGenerator` are `ref` objects, because upstream
## lends `&mut` of them to the pattern generator (`erlang/pattern.nim`).

import std/[algorithm, options, sequtils, sets, strutils, tables]
from std/unicode import Rune, runeAt, toUTF8, size
import pkg/bigints
import ./[ast, build, erlang_generation, reinterpret, rust_enum, src_span, strings, typ]
import ./parse/literals
import ./typ/module_interface

export erlang_generation

include ./erlang/echo

type TypedModule = Module[ModuleInterface, TypedDefinitions]
  ## Not yet named anywhere else in the port.

type
  RuntimeError[M, C] = object
    ## This is an open runtime error to which more fields can still be added.
    errorMap: M
      ## This is the map that is going to be thrown by the `erlang:error` call.
    erlangErrorCall: C
      ## This is the call to `erlang:error` that will throw the error, with the
      ## map as an argument.

  RuntimeErrorKind = enum
    ## Represents all the different kind of runtime errors that Gleam can raise.
    reTodo
    rePanic
    reAssert
    reLetAssert

  EchoPrintedValueKind = enum
    epPipeStep
      ## We're printing the result of a pipeline step: `name` was given to the
      ## variable holding the value we have to print.
    epExpression
      ## We're printing any arbitrary expression.

  EchoPrintedValue = object
    case kind: EchoPrintedValueKind
    of epPipeStep: name: string
    of epExpression: value: TypedExpr

  FunctionCallKind = enum
    ## This describes how an expression that is used in a Gleam's function call
    ## should be called in the Erlang generated code.
    fcCall
      ## We're calling a function from the given module.
      ## It might be the same module we're generating code for, so the
      ## qualification might not be needed at all; remember to check that!
      ##
      ## ```erl
      ## io:println("wibble")
      ## ```
    fcDirectCall
      ## The expression is not a module level function and can be called directly
      ## like thie:
      ##
      ## ```erl
      ## SomeVariable("wibble"),
      ## fun() -> nil end().
      ## ```
    fcBuildRecord
      ## This is actually not a call but rather needs to build a tuple with the
      ## given tag.
      ## This is needed for records: those are function calls in Gleam, but
      ## simple tuples on the Erlang side.

  FunctionCall = object
    case kind: FunctionCallKind
    of fcCall:
      module: string
      name: string
    of fcDirectCall: discard
    of fcBuildRecord:
      recordName: string

  Generator* = ref object
    ## This is a structure used to generate code for an Erlang module.
    module: Borrowed[TypedModule]
      ## The module for which we're currently generating Erlang code.
    lineNumbers: Borrowed[LineNumbers]
    moduleSourcePath: string
      ## The relative source path to the module that's gonna be used in error
      ## messages in the generated Erlang code.
    echoUsed: bool
      ## Wether `echo` has been used in this module, we're gonna need to know
      ## this in order to add the code needed by the pretty printing.

  FunctionGenerator* = ref object
    ## This is a generator that takes care of generating the code for a single
    ## function, taking care of things like the scope, variable renaming, and
    ## generating the function's attributes and statements.
    functionName: string
      ## The name of the function we're generating code for.
    moduleGenerator: Generator
      ## A reference to the module generator, this is needed to take care of some
      ## global state shared by all the functions.
    variableNames: Table[SrcSpan, string]
      ## This maps from variable origin in the Gleam code to the name it was
      ## assigned to it in the generated Erlang code.
      ##
      ## Erlang doesn't allow shadowing existing variables, so it's not always
      ## the case that a variable named `wibble` in Gleam is going to correspond
      ## to the Erlang `Wibble` variable. For example:
      ##
      ## ```gleam
      ## let a = 1
      ## let a = a + 1
      ## ```
      ##
      ## In Erlang this would become:
      ##
      ## ```erl
      ## A = 1,
      ## A@1 = A + 1,
      ## ```
      ##
      ## So variables might need renaming.
      ## Whenever we find a variable usage in Gleam we have to check "what is
      ## the name that was given to the variable that comes from this location?"
      ## Only then we'll know what's the correct name to use for it.
    generatedVariables: int
      ## This keeps track of the number of generated variables that have already
      ## been generated in the current function.
      ## For example if this is `2` it means we've already generated:
      ##
      ## ```erl
      ## _value
      ## _value@1
      ## _value@2
      ## ```
      ##
      ## We need this to make sure that every time we generate a new generated
      ## variable it has a unique name not shadowing anything else.
    takenNames: Table[string, int]
      ## This keeps track of all the names that are taken for the current
      ## function and can't be used when defining new variables.
      ## For example if this is `hash_map![("wibble", 2), ("wobble", 1)]`
      ## this means that all of these variables have already been defined
      ## somewhere in the current function:
      ##
      ## ```erl
      ## Wibble = ...,
      ## Wibble@1 = ...,
      ## Wibble@2 = ...,
      ##
      ## Wobble = ...,
      ## Wobble@1 = ...,
      ## ```
      ##
      ## This is handy whenever we run into a new variable assignment and have to
      ## generate a new name for it in Erlang.

func defaultErrorMessage(self: RuntimeErrorKind): string =
  case self
  of rePanic: "`panic` expression evaluated."
  of reAssert: "Assertion failed."
  of reLetAssert: "Pattern match failed, no pattern matched the value."
  of reTodo: "`todo` expression evaluated. This code has not yet been implemented."

type
  AssertedExpressionKind = enum
    ## This describes the kind of expression we're asserting against.
    aeLiteral
      ## The expression being asserted against is a literal value. For example:
      ##
      ## ```gleam
      ## assert True && wibble
      ## //     ^^^^ This is a literal value.
      ## ```
    aeExpression
      ## The expression being asserted against is anything but a literal, well
      ## known, value.
    aeUnevaluated
      ## The expression being asserted against has not been evaluated yet,
      ## because of some short circuiting behaviour.

  AssertedExpressionRuntimeValueKind = enum
    arKnownBool
      ## We can tell that the asserted value must be a known bool.
      ## That's because we know wether the assertion failed (it must be false),
      ## or not (it must be true).
    arVariable
      ## The asserted value was bound to a generated variable with the given
      ## name, and we can reference it using that name.
    arExpression
      ## The asserted value is an expression we need to inline in the error.

  AssertedExpressionRuntimeValue = object
    ## This is telling us what the runtime value of some asserted value is.
    ## Used to produce the code for such value in runtime errors if an assert
    ## fails.
    case kind: AssertedExpressionRuntimeValueKind
    of arKnownBool: knownBool: bool
    of arVariable: variable: string
    of arExpression: expression: TypedExpr

  AssertionExpression = object
    ## This represents an expression that appears in an expression, either because
    ## it is part of some larger expression (like a binop: `assert a && b`, or a
    ## call `assert wibble(wobble)`), or because it is being matched against
    ## directly (like `assert wibble`).
    kind: AssertedExpressionKind
      ## This tells us the kind of expression we're dealing with: wether that's a
      ## literal, an expression that can't be known at compile time, or if it
      ## hasn't been evaluated at all!
    runtimeValue: Option[AssertedExpressionRuntimeValue]
      ## If the expression has been evaluated, this is going to tell us how we
      ## can reference its value.
    location: SrcSpan
      ## This is the location pointing to where in the Gleam source code this
      ## expression comes from.

func fromExpression(_: typedesc[AssertionExpression], expression: TypedExpr): AssertionExpression =
  AssertionExpression(
    runtimeValue: some(AssertedExpressionRuntimeValue(kind: arExpression, expression: expression)),
    kind: if expression.isLiteral: aeLiteral else: aeExpression,
    location: expression.location,
  )

func wasUnevaluated(self: AssertionExpression): AssertionExpression =
  result = self
  result.kind = aeUnevaluated
  result.runtimeValue = none(AssertedExpressionRuntimeValue)

func evaluatedToBool(self: AssertionExpression, value: bool): AssertionExpression =
  result = self
  result.runtimeValue = some(AssertedExpressionRuntimeValue(kind: arKnownBool, knownBool: value))

func fromGeneratedVariable(
    _: typedesc[AssertionExpression], name: string, originalExpression: TypedExpr
): AssertionExpression =
  AssertionExpression(
    runtimeValue: some(AssertedExpressionRuntimeValue(kind: arVariable, variable: name)),
    kind: if originalExpression.isLiteral: aeLiteral else: aeExpression,
    location: originalExpression.location,
  )

func variableName(name: string): string =
  ## The first character upper cased (`char::to_uppercase`, which is Unicode's).
  if name.len == 0:
    return ""
  let first = name.runeAt(0)
  unicode.toUpper(first).toUTF8 & name[first.size .. ^1]

func idToTypeVarStr(id: uint64): string =
  ## When rendering a type variable to an Erlang type spec we need all type
  ## variables with the same id to end up with the same name in the generated
  ## Erlang.
  ## This function converts a usize into base 26 A-Z for this purpose.
  if id < 26:
    return $char(id mod 26 + 65)
  var name: seq[char]
  var lastChar = id
  while lastChar >= 26:
    name.add char(lastChar mod 26 + 65)
    lastChar = lastChar div 26
  name.add char(lastChar mod 26 + 64)
  for i in countdown(name.high, 0):
    result.add name[i]

func isErlangReservedWord*(name: string): bool =
  name in ["!", "receive", "bnot", "div", "rem", "band", "bor", "bxor", "bsl", "bsr",
    "not", "and", "or", "xor", "orelse", "andalso", "when", "end", "fun", "try",
    "catch", "after", "begin", "let", "query", "cond", "if", "of", "case",
    "maybe", "else"]

func isErlangStandardLibraryModule*(name: string): bool =
  ## Includes shell_default & user_default which are looked for by the erlang shell
  name in ["array", "base64", "beam_lib", "binary", "c", "calendar", "dets", "dict",
    "digraph", "digraph_utils", "epp", "erl_anno", "erl_eval", "erl_expand_records",
    "erl_id_trans", "erl_internal", "erl_lint", "erl_parse", "erl_pp", "erl_scan",
    "erl_tar", "ets", "file_sorter", "filelib", "filename", "gb_sets", "gb_trees",
    "gen_event", "gen_fsm", "gen_server", "gen_statem", "io", "io_lib", "lists",
    "log_mf_h", "maps", "math", "ms_transform", "orddict", "ordsets", "pool",
    "proc_lib", "proplists", "qlc", "queue", "rand", "random", "re", "sets",
    "shell", "shell_default", "shell_docs", "slave", "sofs", "string", "supervisor",
    "supervisor_bridge", "sys", "timer", "unicode", "uri_string", "user_default",
    "win32reg", "zip"]

func escapeErlangExistingName*(name: string): string =
  ## Includes the functions that are autogenerated by Erlang itself
  if name == "module_info": "moduleInfo" else: name

type
  AliasedLiteralKind = enum
    alString
    alInt
    alFloat

  AliasedLiteral = object
    ## This is used to hold data about string prefix pattern with an alias like:
    ## `"a" as letter <> _` (see `erlang/pattern.nim`).
    location: SrcSpan
      ## The location of the name given to the alias:
      ##
      ## ```gleam
      ## "a" as letter <> _
      ## //     ^^^^^^ This span here
      ## ```
    case kind: AliasedLiteralKind
    of alString: stringValue: string
      ## This is the content of the literal string.
    of alInt: intValue: BigInt
      ## The value of the literal int being aliased.
    of alFloat: floatValue: LiteralFloatValue
      ## The value of the literal float being aliased.

# -- Free helpers of the function generator ------------------------------------

type
  HowToDivideKind = enum
    hdPlainErlangDivision
      ## Means we can divide two expression by just doing `One / Other`.
    hdReplaceWithZero
      ## The entire division can be safely replaced with a literal `0`.
    hdEvaluateLeftAndReturnZero
      ## This means the left hand side could have side effects, but then we're
      ## dividing it by zero, so we can just ignore its result and directly
      ## return 0.
    hdMatchOnRight
      ## This means we have to pattern match on the right hand side to make
      ## sure that it is not zero, otherwise we'll have to return zero, or the
      ## division operation would result in an exception.

  HowToDivide = object
    case kind: HowToDivideKind
    of hdMatchOnRight: isLeftHandSidePure: bool
    of hdPlainErlangDivision, hdReplaceWithZero, hdEvaluateLeftAndReturnZero: discard

func howToDivide(left, right: TypedExpr): HowToDivide =
  if right.isNonZeroCompileTimeNumber:
    # Right can't be zero, so it's safe to just divide!
    HowToDivide(kind: hdPlainErlangDivision)
  elif left.isPureValueConstructor:
    if right.isZeroCompileTimeNumber:
      # Left has no side effects and `right` is `0`, so we can just
      # replace the result with zero!
      HowToDivide(kind: hdReplaceWithZero)
    else:
      # Left has no side effects, but `right` could still be zero at
      # runtime, we need to match on it.
      HowToDivide(kind: hdMatchOnRight, isLeftHandSidePure: true)
  else:
    # Left can have side effects, but the right hand side is zero!
    # In that case we have to evaluate `left`, but then we can directly
    # return 0.
    if right.isZeroCompileTimeNumber:
      HowToDivide(kind: hdEvaluateLeftAndReturnZero)
    else:
      # Otherwise we'll have to make sure things are evaluated in the
      # correct order.
      HowToDivide(kind: hdMatchOnRight, isLeftHandSidePure: false)

func constantProducesLiteralString(constant: Constant[Type]): bool =
  ## This returns true if the given constant is going to be compiled to a
  ## single literal Erlang string.
  ## This is not only true for literal Gleam strings like `"abc"`, but also for
  ## variables referencing string constants (as those are inlined)
  case constant.kind
  of coString: true
  of coVar:
    template constructor: untyped = constant.vVar.constructor
    if constructor.isSome and constructor.get.variant.kind == vcModuleConstant:
      constantProducesLiteralString(constructor.get.variant.vModuleConstant.literal)
    else:
      false
  else: false

func producesLiteralString(value: TypedExpr): bool =
  case value.kind
  of teString: true
  # Constants are inlined on the Erlang target, so we need to check if
  # those produce literal strings too!
  of teModuleSelect:
    value.vModuleSelect.constructor.kind == mvConstant and
      constantProducesLiteralString(value.vModuleSelect.constructor.vConstant.literal)
  of teVar:
    value.vVar.constructor.variant.kind == vcModuleConstant and
      constantProducesLiteralString(value.vVar.constructor.variant.vModuleConstant.literal)
  of teBlock:
    template statements: untyped = value.vBlock.statements
    statements.len == 1 and statements[0].kind == stExpression and
      producesLiteralString(statements[0].vExpression)
  else: false

func guardProducesLiteralString(guard: TypedClauseGuard): bool =
  ## This returns true if the given guard is going to be compiled to a
  ## single literal Erlang string.
  case guard.kind
  of cgBlock: guardProducesLiteralString(guard.vBlock.value[])
  of cgModuleSelect: constantProducesLiteralString(guard.vModuleSelect.literal)
  of cgConstant: constantProducesLiteralString(guard.vConstant)
  of cgBinaryOperator, cgNot, cgVar, cgTupleIndex, cgFieldAccess, cgInvalid: false

func escapeAtomString*(value: string): string =
  if isErlangReservedWord(value):
    # Escape because of keyword collision
    "'" & value & "'"
  elif value.len > 0 and value[0] in {'a'..'z'} and
      value.allCharsInSet({'a'..'z', '0'..'9', '_', '@'}):
    value
  else:
    # Escape because of characters contained
    "'" & value & "'"

type
  ExpressionSegmentStringEncodingKind = enum
    esUtf8, esUtf16, esUtf32

  ExpressionSegmentStringEncoding = object
    kind: ExpressionSegmentStringEncodingKind
    endiannes: ast.Endianness ## Only for `esUtf16` and `esUtf32`.

func expressionSegmentStringEncoding(
    segment: TypedExprBitArraySegment): Option[ExpressionSegmentStringEncoding] =
  template endiannes: untyped = segment.endianness
  for option in segment.options:
    case option.kind
    of baUtf8: return some(ExpressionSegmentStringEncoding(kind: esUtf8))
    of baUtf16: return some(ExpressionSegmentStringEncoding(kind: esUtf16, endiannes: endiannes))
    of baUtf32: return some(ExpressionSegmentStringEncoding(kind: esUtf32, endiannes: endiannes))
    else: discard
  none(ExpressionSegmentStringEncoding)

func needsBeginEndWrapping(expression: TypedExpr): bool =
  case expression.kind
  # Record updates are 1 expression if there's no assignment, multiple
  # otherwise.
  of teRecordUpdate: expression.vRecordUpdate.updatedRecordAssignedName.isSome
  # Pipelines are always multiple assignments.
  of tePipeline: true
  # Binary operations that require division might have to be turned into
  # multiple statements!
  of teBinOp:
    template binop: untyped = expression.vBinOp
    if binop.operator notin {boDivFloat, boDivInt, boRemainderInt}:
      return false
    let how = howToDivide(binop.left[], binop.right[])
    case how.kind
    # In these cases we'll have to generate two statements: a variable
    # assignment for the left hand side, and one to return the value!
    of hdMatchOnRight: not how.isLeftHandSidePure
    of hdEvaluateLeftAndReturnZero: true
    # Here we just generate a single statement.
    of hdPlainErlangDivision, hdReplaceWithZero: false
  else: false

type

  PatternGenerator = ref object
    ## This is used to generate the code for a pattern (`erlang/pattern.nim`).
    ## Most Gleam patterns can be translated to Erlang in a pretty
    ## straightforward way but there's notable exceptions that require some
    ## extra bookeping, this helps with that.
    generator: FunctionGenerator
    variablesToAddLater: Table[string, AliasedLiteral]
      ## Not all Gleam patterns can be cleanly (or efficiently!) translated to
      ## Erlang ones: `"a" as letter <> _` and `<<1 as number, _:bits>>`
      ## match on the literal value, and the variable is defined later in the
      ## case branch. This maps the name of those Gleam variables to their
      ## constant value and position.

const zero = initBigInt(0)

func isNegative(value: BigInt): bool = value < zero

proc newPatternGenerator(generator: FunctionGenerator): PatternGenerator
proc pattern[B](self: PatternGenerator, builder: var B, pattern: TypedPattern)

# -- The function generator ----------------------------------------------------

proc expression[B](self: FunctionGenerator, builder: var B, expression: TypedExpr)
proc statementSequence[B](self: FunctionGenerator, builder: var B,
    statements: openArray[TypedStatement])
proc maybeBlockExpr[B](self: FunctionGenerator, builder: var B, expression: TypedExpr)
proc letAssign[B](self: FunctionGenerator, builder: var B, location: SrcSpan,
    value: TypedExpr, pattern: TypedPattern)
proc letAssert[B](self: FunctionGenerator, builder: var B, value: TypedExpr,
    pattern: TypedPattern, message: Option[TypedExpr], location: SrcSpan,
    followingStatements: openArray[TypedStatement])
proc assertStatement[B](self: FunctionGenerator, builder: var B, assert: TypedAssert)
proc echoExpression[B](self: FunctionGenerator, builder: var B, echoLocation: SrcSpan,
    message: Option[TypedExpr], printedValue: EchoPrintedValue)
proc tupleIndex[B](self: FunctionGenerator, builder: var B, location: SrcSpan,
    tupl: TypedExpr, index: uint64)
proc variable[B](self: FunctionGenerator, builder: var B, variableLocation: SrcSpan,
    name: string, constructor: ValueConstructor)
proc call[B](self: FunctionGenerator, builder: var B, location: SrcSpan, fun: TypedExpr,
    arguments: openArray[TypedCallArg])
proc callInAssert[B](self: FunctionGenerator, builder: var B, location: SrcSpan,
    fun: TypedExpr, arguments: openArray[AssertionExpression])
proc caseExpression[B](self: FunctionGenerator, builder: var B, location: SrcSpan,
    subjects: openArray[TypedExpr], clauses: openArray[TypedClause])
proc inlinedConstant[B](self: FunctionGenerator, builder: var B, constant: TypedConstant)
proc bitArraySegmentSpecifiers[B, Value](self: FunctionGenerator, builder: var B,
    segment: BitArraySegment[Value, Type])
proc clauseGuard[B](self: FunctionGenerator, builder: var B, guard: TypedClauseGuard,
    variablesToAddLater: Table[string, AliasedLiteral])
proc binaryOperator[B](self: FunctionGenerator, builder: var B, location: SrcSpan,
    operator: BinOp, left, right: TypedExpr)
proc bitArrayExpressionSegment[B](self: FunctionGenerator, builder: var B,
    segment: TypedExprBitArraySegment)
proc recordBuilderAnonymousFunction[B](self: FunctionGenerator, builder: var B,
    location: SrcSpan, name: string, arity: int)
proc patternAssignments[B](self: FunctionGenerator, builder: var B,
    variablesToAddLater: Table[string, AliasedLiteral])
proc pipeline[B](self: FunctionGenerator, builder: var B,
    firstValue: TypedPipelineAssignment,
    assignments: openArray[(TypedPipelineAssignment, PipelineAssignmentKind)],
    final: TypedExpr)
proc functionSpecAttribute[B](self: FunctionGenerator, builder: var B, functionName: string,
    argumentTypes: seq[Type], returnType: Type)
proc functionDocAttribute[B](self: FunctionGenerator, builder: var B,
    functionPublicity: Publicity, documentation: Option[string])
proc moduleFunction[B](self: FunctionGenerator, builder: var B, function: TypedFunction)
proc startRuntimeError[B](self: FunctionGenerator, builder: var B, errorKind: RuntimeErrorKind,
    location: SrcSpan, message: Option[TypedExpr]): RuntimeError[typeof(builder.startMap(location)),
    typeof(builder.startRemoteCall(location, ErlangModuleName.erlang, "error"))]
proc endRuntimeError[B, M, C](self: FunctionGenerator, builder: var B,
    runtimeError: RuntimeError[M, C])
proc runtimeValue[B](self: FunctionGenerator, builder: var B, expression: AssertionExpression)
proc assertionExpressionMap[B](self: FunctionGenerator, builder: var B,
    assertionLocation: SrcSpan, expression: AssertionExpression)
proc assertBinaryOperatorError[B](self: FunctionGenerator, builder: var B, operator: BinOp,
    left, right: AssertionExpression, message: Option[TypedExpr], location: SrcSpan)
proc assertExpressionError[B](self: FunctionGenerator, builder: var B,
    expression: AssertionExpression, message: Option[TypedExpr], location: SrcSpan)
proc assertCallError[B](self: FunctionGenerator, builder: var B, call: TypedExpr,
    arguments: openArray[AssertionExpression], message: Option[TypedExpr], location: SrcSpan)
proc assertAnd[B](self: FunctionGenerator, builder: var B, left, right: TypedExpr,
    message: Option[TypedExpr], location: SrcSpan)
proc assertOr[B](self: FunctionGenerator, builder: var B, left, right: TypedExpr,
    message: Option[TypedExpr], location: SrcSpan)
proc buildRecord[B](self: FunctionGenerator, builder: var B, location: SrcSpan,
    recordName: string, arguments: openArray[TypedCallArg])
proc clauseBranch[B](self: FunctionGenerator, builder: var B,
    patterns: seq[TypedPattern], clause: TypedClause)
proc bitArrayConstantSegment[B](self: FunctionGenerator, builder: var B,
    segment: TypedConstantBitArraySegment)
proc constantStringConcatenate[B](self: FunctionGenerator, builder: var B,
    location: SrcSpan, left, right: TypedConstant)
proc stringConcatenateArgument[B](self: FunctionGenerator, builder: var B, value: TypedExpr)
proc stringConcatenate[B](self: FunctionGenerator, builder: var B, location: SrcSpan,
    left, right: TypedExpr)
proc floatDivision[B](self: FunctionGenerator, builder: var B, divisionLocation: SrcSpan,
    left, right: TypedExpr)
proc intDivision[B](self: FunctionGenerator, builder: var B, divisionLocation: SrcSpan,
    left, right: TypedExpr, op: string)
proc bitArrayExpressionSegmentSize[B](self: FunctionGenerator, builder: var B,
    segment: TypedExprBitArraySegment)
proc clauseGuardTupleIndex[B](self: FunctionGenerator, builder: var B, location: SrcSpan,
    tupl: TypedClauseGuard, index: uint64)
proc clauseGuardStringConcatenateArgument[B](self: FunctionGenerator, builder: var B,
    guard: TypedClauseGuard, assignments: Table[string, AliasedLiteral])
proc clauseGuardStringConcatenate[B](self: FunctionGenerator, builder: var B,
    location: SrcSpan, left, right: TypedClauseGuard,
    assignments: Table[string, AliasedLiteral])

proc newFunctionGenerator(function: TypedFunction, moduleGenerator: Generator): FunctionGenerator =
  if function.name.isNone:
    raiseAssert "Module functions should have a name"
  FunctionGenerator(functionName: function.name.get[1], moduleGenerator: moduleGenerator)

proc localVarName(self: FunctionGenerator, variableOrigin: SrcSpan): string =
  ## Given a variable name this returns a document with the name used to
  ## reference such variable (names can change if a variable were to shadow
  ## something with the same name!).
  ##
  ## ## Panics
  ## This will panic if the variable is not in scope as that is most likely
  ## the result of a bug in the compiler.
  if variableOrigin notin self.variableNames:
    raiseAssert "variable not in scope"
  self.variableNames[variableOrigin]

proc newErlangVariable(self: FunctionGenerator, name: string, location: SrcSpan): string =
  ## Assigns a name to this new variable making sure it's not shadowing any
  ## existing one.
  ##
  ## - `name` is the name of the variable as defined in the Gleam source code
  ## - `location` is where that variable comes from, and it is used to then
  ##   get this newly generated name back.
  let next = if name in self.takenNames: self.takenNames[name] + 1 else: 0
  self.takenNames[name] = next
  let erlangName =
    if next == 0: variableName(name)
    else: variableName(name) & "@" & $next
  self.variableNames[location] = erlangName
  erlangName

proc newGeneratedVariable(self: FunctionGenerator): string =
  ## Sometimes during code generation we might need to create new variables
  ## that were not accounted for during analysis.
  ## Those variables don't really have an origin in the source code and are
  ## usually generated and immediately used.
  ##
  ## The generated name is guaranteed to always be unique for the given
  ## function.
  result =
    if self.generatedVariables == 0: "_value"
    else: "_value@" & $self.generatedVariables
  self.generatedVariables += 1

proc functionArgumentsNames(
    self: FunctionGenerator, arguments: openArray[TypedArg], isExternal: bool
): seq[(SrcSpan, string)] =
  ## Given a function, this will return the names of the arguments to be used
  ## in this function's definition. This will also update the current scope
  ## to add those names to the available local variables.
  ##
  ## When the function is external we need to be careful with discarded
  ## arguments: _all_ of the function arguments are always used in an
  ## external function, regardless of them being discarded in Gleam, and an
  ## argument made of just underscores would be a syntax error in the
  ## generated call. So in this case we use a generated name.
  for argument in arguments:
    template names: untyped = argument.names
    case names.kind
    of agDiscard, agLabelledDiscard:
      let location =
        if names.kind == agDiscard: names.vDiscard.location
        else: names.vLabelledDiscard.nameLocation
      if isExternal:
        result.add (location, self.newGeneratedVariable())
      else:
        result.add (location, "_")
    of agNamed:
      result.add (names.vNamed.location,
        self.newErlangVariable(names.vNamed.name, names.vNamed.location))
    of agNamedLabelled:
      result.add (names.vNamedLabelled.nameLocation,
        self.newErlangVariable(names.vNamedLabelled.name, names.vNamedLabelled.nameLocation))

# -- Types ---------------------------------------------------------------------

proc typeVarIds(typ: Type, ids: var Table[uint64, uint64])

proc collectTypeVarUsages(ids: Table[uint64, uint64], types: openArray[Type]): Table[uint64, uint64] =
  ## A TypeVar can either be rendered as an actual type variable such as `A` or `B`,
  ## or it can be rendered as `any()` depending on how many usages it has. If it
  ## has only 1 usage it is an `any()` type. If it has more than 1 usage it is a
  ## type variable. This function gathers usages for this determination.
  ##
  ##   Examples:
  ##     fn(a) -> String       // `a` is `any()`
  ##     fn() -> Result(a, b)  // `a` and `b` are `any()`
  ##     fn(a) -> a            // `a` is a type var
  ##
  ## Upstream has two of these, one for borrowed types and one for owned
  ## ones (`collect_ref_type_var_usages`); here they are the same.
  result = ids
  for typ in types:
    typeVarIds(typ, result)

proc resultTypeVarIds(ids: var Table[uint64, uint64], argOk, argErr: Type) =
  var okIds: Table[uint64, uint64]
  typeVarIds(argOk, okIds)
  var errIds: Table[uint64, uint64]
  typeVarIds(argErr, errIds)
  var resultCounts = okIds
  for id, count in errIds:
    if id in resultCounts:
      if resultCounts[id] < count:
        resultCounts[id] = count
    else:
      resultCounts[id] = count
  for id, count in resultCounts:
    ids.mgetOrPut(id, 0) += count

proc typeVarIds(typ: Type, ids: var Table[uint64, uint64]) =
  case typ.kind
  of tpVar:
    template variable: untyped = typ.vVar.typ
    case variable.kind
    of tvGeneric: ids.mgetOrPut(variable.vGeneric.id, 0) += 1
    of tvUnbound: ids.mgetOrPut(variable.vUnbound.id, 0) += 1
    of tvLink: typeVarIds(variable.vLink.typ, ids)
  of tpNamed:
    template named: untyped = typ.vNamed
    if named.arguments.len == 2 and isPreludeModule(named.module) and named.name == "Result":
      resultTypeVarIds(ids, named.arguments[0], named.arguments[1])
    else:
      for argument in named.arguments:
        typeVarIds(argument, ids)
  of tpFn:
    for argument in typ.vFn.arguments:
      typeVarIds(argument, ids)
    typeVarIds(typ.vFn.returns, ids)
  of tpTuple:
    for element in typ.vTuple.elements:
      typeVarIds(element, ids)

func erlSafeTypeName(name: string): string =
  if name in ["any", "arity", "atom", "binary", "bitstring", "boolean", "byte", "char",
      "dynamic", "float", "function", "identifier", "integer", "iodata", "iolist", "list",
      "map", "maybe_improper_list", "mfa", "module", "neg_integer", "nil", "no_return",
      "node", "non_neg_integer", "none", "nonempty_improper_list", "nonempty_list",
      "nonempty_string", "number", "pid", "port", "pos_integer", "record", "reference",
      "string", "term", "timeout", "tuple"]:
    name & "_"
  else:
    name

type TypeGenerator = object
  varAsAny: bool
    ## If this is true, all types that are generic or unbound are going to be
    ## treated as `any()`.
  varUsages: Option[Table[uint64, uint64]]
    ## A TypeVar can either be rendered as an actual type variable such as `A`
    ## or `B`, or it can be rendered as `any()` depending on how many times it
    ## is used.
    ## If it is only ever used once, it is an `any()` type.
    ## If it has more than 1 usage it is a regular type variable.
    ##
    ## If present, this is a map telling us from generic variable id, to number
    ## of times that variable is used.
  currentModule: string

func newTypeGenerator(currentModule: string): TypeGenerator =
  TypeGenerator(currentModule: currentModule)

func withVarUsages(self: TypeGenerator, varUsages: Table[uint64, uint64]): TypeGenerator =
  ## Records the how type variables are used in order to correctly print
  ## the type
  result = self
  result.varUsages = some(varUsages)

func varAsAny(self: TypeGenerator): TypeGenerator =
  ## Print any type variable as `any()` rather than a generic type (like `A`,
  ## `B`, ...).
  result = self
  result.varAsAny = true

proc typeVariable[B](self: TypeGenerator, builder: var B, typ: TypeVar)
proc preludeType[B](self: TypeGenerator, builder: var B, name: string, arguments: seq[Type])
proc namedType[B](self: TypeGenerator, builder: var B, module, name: string,
    arguments: seq[Type])

proc genType[B](self: TypeGenerator, builder: var B, typ: Type) =
  ## Upstream `TypeGenerator::type_`.
  case typ.kind
  of tpVar: self.typeVariable(builder, typ.vVar.typ)
  of tpNamed:
    template named: untyped = typ.vNamed
    if isPreludeModule(named.module):
      self.preludeType(builder, named.name, named.arguments)
    else:
      self.namedType(builder, named.module, named.name, named.arguments)
  of tpFn:
    var functionType = builder.startFunctionType()
    for argument in typ.vFn.arguments:
      self.genType(builder, argument)
    let returnType = builder.endFunctionTypeArguments(functionType)
    self.genType(builder, typ.vFn.returns)
    builder.endFunctionType(returnType)
  of tpTuple:
    let tupl = builder.startTupleType()
    for element in typ.vTuple.elements:
      self.genType(builder, element)
    builder.endTupleType(tupl)

func typeVariableIsUsedExactlyOnce(self: TypeGenerator, id: uint64): bool =
  ## Given a type variable id, this returns true if the `var_usages` field
  ## is set and the variable is used exactly once.
  self.varUsages.isSome and self.varUsages.get.getOrDefault(id, 0) == 1

proc typeVariable[B](self: TypeGenerator, builder: var B, typ: TypeVar) =
  case typ.kind
  of tvLink: self.genType(builder, typ.vLink.typ)
  of tvGeneric, tvUnbound:
    let id = if typ.kind == tvGeneric: typ.vGeneric.id else: typ.vUnbound.id
    if self.varAsAny or self.typeVariableIsUsedExactlyOnce(id):
      let any = builder.startBuiltInNamedType(ErlangBuiltInType.Any)
      builder.endNamedType(any)
    else:
      builder.typeVariable(idToTypeVarStr(id))

proc preludeType[B](self: TypeGenerator, builder: var B, name: string, arguments: seq[Type]) =
  case name
  of "Nil": builder.literalAtomType("nil")
  of "Int", "UtfCodepoint":
    let integer = builder.startBuiltInNamedType(ErlangBuiltInType.Integer)
    builder.endNamedType(integer)
  of "String":
    let str = builder.startBuiltInNamedType(ErlangBuiltInType.Binary)
    builder.endNamedType(str)
  of "Bool":
    let boolean = builder.startBuiltInNamedType(ErlangBuiltInType.Boolean)
    builder.endNamedType(boolean)
  of "Float":
    let float = builder.startBuiltInNamedType(ErlangBuiltInType.Float)
    builder.endNamedType(float)
  of "BitArray":
    let bitstring = builder.startBuiltInNamedType(ErlangBuiltInType.Bitstring)
    builder.endNamedType(bitstring)
  of "List":
    let list = builder.startBuiltInNamedType(ErlangBuiltInType.List)
    if arguments.len == 0:
      raiseAssert "prelude type list with no argument"
    self.genType(builder, arguments[0])
    builder.endNamedType(list)
  of "Result":
    if arguments.len != 2:
      raiseAssert "result type with no ok and err types"
    let union = builder.startUnionType()
    let ok = builder.startTupleType()
    builder.literalAtomType("ok")
    self.genType(builder, arguments[0])
    builder.endTupleType(ok)
    let error = builder.startTupleType()
    builder.literalAtomType("error")
    self.genType(builder, arguments[1])
    builder.endTupleType(error)
    builder.endUnionType(union)
  else:
    # Getting here should mean we either forgot a built-in type or there is a
    # compiler error
    raiseAssert name & " is not a prelude type."

proc namedType[B](self: TypeGenerator, builder: var B, module, name: string,
    arguments: seq[Type]) =
  let name = erlSafeTypeName(toSnakeCase(name))
  if self.currentModule == module:
    let typ = builder.startCustomNamedType(name)
    for argument in arguments:
      self.genType(builder, argument)
    builder.endNamedType(typ)
  else:
    let typ = builder.startRemoteNamedType(newErlangModuleName(module), name)
    for argument in arguments:
      self.genType(builder, argument)
    builder.endRemoteNamedType(typ)

proc findReferencedPrivateFunctions(constant: TypedConstant, alreadyFound: var HashSet[string]) =
  case constant.kind
  of coTodo: raiseAssert "todo constants should not reach code generation"
  of coInvalid: raiseAssert "invalid constants should not reach code generation"
  of coRecordUpdate: raiseAssert "record updates should not reach code generation"
  of coInt, coFloat, coString, coBitArray: discard
  of coVar:
    template constructor: untyped = constant.vVar.constructor
    if constructor.isSome and constructor.get.typ.kind == tpFn:
      alreadyFound.incl constant.vVar.name
  of coRecord:
    if constant.vRecord.arguments.isSome:
      for argument in constant.vRecord.arguments.get:
        findReferencedPrivateFunctions(argument.value, alreadyFound)
  of coBinaryOperator:
    findReferencedPrivateFunctions(constant.vBinaryOperator.left[], alreadyFound)
    findReferencedPrivateFunctions(constant.vBinaryOperator.right[], alreadyFound)
  of coTuple:
    for element in constant.vTuple.elements:
      findReferencedPrivateFunctions(element, alreadyFound)
  of coList:
    for element in constant.vList.elements:
      findReferencedPrivateFunctions(element, alreadyFound)
    if constant.vList.tail.isSome:
      findReferencedPrivateFunctions(constant.vList.tail.get[], alreadyFound)

proc findPrivateFunctionsReferencedInImportableConstants(module: TypedModule): HashSet[string] =
  for constant in module.definitions.constants:
    if constant.publicity.isImportable:
      findReferencedPrivateFunctions(constant.value[], result)

proc phantomTypeVariables(customType: TypedCustomType): seq[string] =
  ## Given a custom type, this will return a vector with the names of all the
  ## phantom type varaibles that it has. The names returned are the names we can
  ## use in Erlang!

  # We first find all the variables that appear in the type definition
  # itself: any of those that isn't used by any of the constructors is going
  # to be a phantom type variable.
  var definitionTypeVariables = collectTypeVarUsages(initTable[uint64, uint64](),
    customType.typedParameters)

  # So we need to gather all the type variables referenced by all the
  # constructors.
  var constructorsTypeVariables: Table[uint64, uint64]
  for constructor in customType.constructors:
    constructorsTypeVariables = collectTypeVarUsages(constructorsTypeVariables,
      constructor.arguments.mapIt(it.typ))

  # The phantom ones are the ones in the definition that are not referenced
  # by any constructor:
  for usedTypeVariable in constructorsTypeVariables.keys:
    definitionTypeVariables.del usedTypeVariable

  for id in definitionTypeVariables.keys:
    result.add idToTypeVarStr(id)
  result.sort(system.cmp[string])

proc typeParameterName(typ: Type): string =
  ## Given a custom type's type parameter (that is expected to be generic or
  ## unbound), this will return the name the corresponding type variable should
  ## have in the generated Erlang code.
  ##
  ## If the type passed is not generic this will panic!
  if typ.kind != tpVar:
    raiseAssert "non generic type as type parameter"
  template variable: untyped = typ.vVar.typ
  case variable.kind
  of tvUnbound: idToTypeVarStr(variable.vUnbound.id)
  of tvGeneric: idToTypeVarStr(variable.vGeneric.id)
  of tvLink: typeParameterName(variable.vLink.typ)

proc functionExport(function: TypedFunction, overriddenPublicity: HashSet[string]): Option[(string, int)] =
  ## If the given function should be exported from the current Erlang module then
  ## this function will return its name and arity to be used when exporting it.
  ## For example: `pub fn wibble(a, b)` will produce `Some(("wibble", 2))`, so
  ## we can export `wibble/2`.
  if function.name.isNone:
    raiseAssert "module function with no name"
  let name = function.name.get[1]

  # If the function is not implemented for this target, don't attempt to
  # export it.
  if not function.implementations.supports(tgErlang):
    return none((string, int))

  # If the function is not importable and it's publicity has not been
  # overridden, don't attempt to export it.
  if not function.publicity.isImportable and name notin overriddenPublicity:
    return none((string, int))

  some((escapeErlangExistingName(name), function.arguments.len))

proc typeExport(customType: TypedCustomType): (string, int) =
  ## Given a custom type this returns the name it should be used to export it and
  ## its arity. For example: `pub type Wibble(a, b)` will produce `("wibble", 2)`,
  ## so we can export `wibble/2`.
  (erlSafeTypeName(toSnakeCase(customType.name)), customType.typedParameters.len)

# -- The module generator ------------------------------------------------------


proc newGenerator*(module: TypedModule, lineNumbers: LineNumbers, moduleRoot: string): Generator =
  ## The arguments must outlive the generator: it keeps their addresses, as
  ## upstream borrows them.
  template srcPath: untyped = module.typeInfo.srcPath
  var relative = srcPath
  # `Utf8Path::strip_prefix`: whole components only.
  let root = moduleRoot.strip(leading = false, chars = {'/'})
  if srcPath == root:
    relative = ""
  elif srcPath.startsWith(root & "/"):
    relative = srcPath[root.len + 1 .. ^1]
  Generator(
    module: borrow(module),
    moduleSourcePath: relative.replace("\\", "\\\\"),
    lineNumbers: borrow(lineNumbers),
    echoUsed: false,
  )

proc moduleDocumentation[B](self: Generator, builder: var B) =
  if self.module.typeInfo.isInternal:
    # The module is internal so we need to add a `-moduledoc(false).`
    # attribute to make sure its documentation is hidden.
    builder.moduledocAttribute(docFalse())
  elif self.module.documentation.len == 0:
    # The module is not internal, but it has no docs.
    # We don't have to do anything.
    discard
  else:
    # The module has some documentation that we're going to include
    # with a `-moduledoc` attribute.
    builder.moduledocAttribute(docString(self.module.documentation.join("\n")))

proc constructorType[B](self: Generator, builder: var B, constructor: RecordConstructor[Type]) =
  ## Given a constructor this generates its type. For example:
  ##
  ## ```gleam
  ## Wibble(Int, String)
  ## ```
  ##
  ## Would be turned into:
  ##
  ## ```erl
  ## {wibble, integer(), binary()}.
  ## ```
  let constructorAtom = toSnakeCase(constructor.name)
  if constructor.arguments.len == 0:
    # A constructor with no fields becomes a regular atom on the Erlang
    # target.
    builder.literalAtomType(constructorAtom)
  else:
    # Othwerwise, it is a tuple tagged with the atom with the
    # constructor name.
    let generator = newTypeGenerator(self.module.name)
    let tupl = builder.startTupleType()
    builder.literalAtomType(constructorAtom)
    for argument in constructor.arguments:
      generator.genType(builder, argument.typ)
    builder.endTupleType(tupl)

proc phantomType[B](self: Generator, builder: var B, phantomTypeVariables: seq[string]) =
  ## Given a list of phantom type variabes, this generates a type using all
  ## of those.
  ##
  ## Erlang doesn't allow having phantom type variables in type annotations,
  ## so whenever there's any we need to manually add a type that uses them to
  ## make sure we get no errors:
  ## `-type wibble(A) :: {wibble, A} | {gleam_phantom, Phantom}.`
  let phantomTuple = builder.startTupleType()
  builder.literalAtomType("gleam_phantom")
  for phantomTypeVariable in phantomTypeVariables:
    builder.typeVariable(phantomTypeVariable)
  builder.endTupleType(phantomTuple)

proc typeDefinition[B](self: Generator, builder: var B, customType: TypedCustomType) =
  let name = erlSafeTypeName(toSnakeCase(customType.name))

  # We start the type spec.
  let typeSpec = builder.startTypeSpec(customType.opaque, name,
    customType.typedParameters.mapIt(typeParameterName(it)))

  # Now we need to generate the type definition.
  # Erlang doesn't allow to have phantom type variables, so if there's
  # any type variable that is not used we will need to add one variant to
  # the resulting type that is using all those phantom variables to avoid
  # errors!
  let phantomTypeVariables = phantomTypeVariables(customType)
  let hasPhantomTypeVariables = phantomTypeVariables.len > 0
  template constructors: untyped = customType.constructors
  if constructors.len == 0 and customType.externalErlang.isSome:
    # This is an external type with an annotation telling us what type
    # it corresponds to in Erlang.
    # In that case all type variables are phantom type variables!
    let (module, typeName, _) = customType.externalErlang.get
    let typ = builder.startRemoteNamedType(newErlangModuleName(module), typeName)
    for typeVariable in phantomTypeVariables:
      builder.typeVariable(typeVariable)
    builder.endRemoteNamedType(typ)
  elif constructors.len == 0 and not hasPhantomTypeVariables:
    # This is an external type with no external annotation and no
    # phantom type variables. It is just `any()`.
    let any = builder.startBuiltInNamedType(ErlangBuiltInType.Any)
    builder.endNamedType(any)
  elif constructors.len == 0:
    # This is an external type with no external annotation and some
    # phantom type variables, we need to add an alternative to use
    # them: `any() | {gleam_phantom, A, B, ...}`
    let union = builder.startUnionType()
    let any = builder.startBuiltInNamedType(ErlangBuiltInType.Any)
    builder.endNamedType(any)
    self.phantomType(builder, phantomTypeVariables)
    builder.endUnionType(union)
  elif constructors.len == 1 and not hasPhantomTypeVariables:
    # This is an external type with a single constructor, no need to
    # make it a union.
    self.constructorType(builder, constructors[0])
  else:
    # This is an external type with multiple constructors, we have to
    # turn it into a union!
    let union = builder.startUnionType()
    for constructor in constructors:
      self.constructorType(builder, constructor)
    if hasPhantomTypeVariables:
      self.phantomType(builder, phantomTypeVariables)
    builder.endUnionType(union)

  builder.endTypeSpec(typeSpec)

proc generateModule[B](self: Generator, builder: var B) =
  ## Upstream `Generator::module`.
  builder.moduleDeclaration(newErlangModuleName(self.module.name))

  # We need to know which private functions are referenced in importable
  # constants so that we can export them anyway in the generated Erlang.
  # This is because otherwise when the constant is used in another module it
  # would result in an error as it tries to reference this private function.
  let overriddenPublicity = findPrivateFunctionsReferencedInImportableConstants(self.module[])

  # We add a `-compile` attribute at the top of each module to instruct
  # the Erlang compiler.
  builder.compileAttribute(["no_auto_import", "nowarn_ignored", "nowarn_unused_vars",
    "nowarn_unused_function", "nowarn_nomatch", "inline"])

  # We then need to add an `-export` attribute for all the module's
  # public functions.
  var exported: seq[(string, int)]
  for function in self.module.definitions.functions:
    let exportedFunction = functionExport(function, overriddenPublicity)
    if exportedFunction.isSome:
      exported.add exportedFunction.get
  builder.exportAttribute(exported)
  # We do the same but with types.
  builder.exportTypeAttribute(self.module.definitions.customTypes.mapIt(typeExport(it)))

  # We also add a `-module_doc` comment at the beginning of the module
  # with its documentation.
  self.moduleDocumentation(builder)

  # We add a `-file` attribute a the top of the module to set the file
  # for all functions coming after this.
  builder.moduleFileAttribute(self.moduleSourcePath)

  # Then we generate `-type` definitions for the module's types.
  for customType in self.module.definitions.customTypes:
    self.typeDefinition(builder, customType)

  # And finally generate all the functions that the module defined.
  for function in self.module.definitions.functions:
    newFunctionGenerator(function, self).moduleFunction(builder, function)

  # If echo is needed in this module we also have to add the echo
  # functions.
  if self.echoUsed:
    echoWithHelpers(builder)

proc module*[B](builder: sink B, module: TypedModule, lineNumbers: LineNumbers,
    root: string): auto =
  ## Generates the Erlang of a typed module with the given builder, and
  ## returns the builder's output.
  var builder = builder
  let generator = newGenerator(module, lineNumbers, root)
  generator.generateModule(builder)
  builder.intoOutput()

# -- Functions -----------------------------------------------------------------

proc functionSpecAttribute[B](self: FunctionGenerator, builder: var B, functionName: string,
    argumentTypes: seq[Type], returnType: Type) =
  ## This generates the `-spec` attribute for a function with the given name.

  # We start by getting all the type variable usages from this function,
  # both in the argument types and return type.
  let moduleName = self.moduleGenerator.module.name
  let varUsages = collectTypeVarUsages(initTable[uint64, uint64](), argumentTypes & @[returnType])
  let generator = newTypeGenerator(moduleName).withVarUsages(varUsages)

  # We can then start generating the function spec.
  let spec = builder.startFunctionSpec(functionName, argumentTypes.len)
  let functionType = builder.startFunctionType()
  for argument in argumentTypes:
    generator.genType(builder, argument)
  let returns = builder.endFunctionTypeArguments(functionType)
  generator.genType(builder, returnType)
  builder.endFunctionType(returns)
  builder.endFunctionSpec(spec)

proc functionDocAttribute[B](self: FunctionGenerator, builder: var B,
    functionPublicity: Publicity, documentation: Option[string]) =
  # If a function is marked as internal or comes from an internal module
  # we want to hide its documentation in the Erlang shell!
  # So the doc directive will look like this: `-doc(false).`
  let isInternal =
    self.moduleGenerator.module.typeInfo.isInternal or functionPublicity.isInternal
  if isInternal:
    builder.docAttribute(docFalse())
  elif documentation.isSome and documentation.get.len > 0:
    builder.docAttribute(docString(documentation.get))

proc moduleFunction[B](self: FunctionGenerator, builder: var B, function: TypedFunction) =
  ## Generates code for an Erlang module function. This might generate
  ## nothing at all! For example if the function is unused, or if the
  ## function is a private Erlang external (in which case, it would be
  ## inlined instead).

  # We don't generate any code for unused functions.
  if function.location.start in self.moduleGenerator.module.unusedDefinitionPositions:
    return

  # Private external functions don't need to render anything, the
  # underlying Erlang implementation is used directly at the call site.
  if function.externalErlang.isSome and function.publicity.isPrivate:
    return

  # If the function has no suitable Erlang implementation then there is
  # nothing to generate for it.
  if not function.implementations.supports(tgErlang):
    return

  let functionName = escapeErlangExistingName(self.functionName)

  # Then we add the function's documentation and type annotation.
  self.functionSpecAttribute(builder, functionName, function.arguments.mapIt(it.typ),
    function.returnType)
  self.functionDocAttribute(builder, function.publicity,
    if function.documentation.isSome: some(function.documentation.get[1]) else: none(string))

  # Finally we start generating code for the function itself, how we do
  # it depends if the function is external or not.
  let arity = function.arguments.len
  template functionFullLocation: untyped = function.fullLocation
  if function.externalErlang.isNone:
    # If the function is not external we generate the code for all of
    # its statements.
    let arguments = self.functionArgumentsNames(function.arguments, false)
    let openFunction = builder.startFunction(functionFullLocation, functionName, arity, arguments)
    self.statementSequence(builder, function.body)
    builder.endFunction(openFunction)
  else:
    # An external function consists of just a remote call being
    # passed all of the function's arguments.
    let (module, externalFunctionName, _) = function.externalErlang.get
    let arguments = self.functionArgumentsNames(function.arguments, true)
    let openFunction = builder.startFunction(functionFullLocation, functionName, arity, arguments)
    let call = builder.startRemoteCall(functionFullLocation, newErlangModuleName(module),
      externalFunctionName)
    for (argumentLocation, argument) in arguments:
      builder.variable(argumentLocation, argument)
    builder.endCall(call)
    builder.endFunction(openFunction)

proc statementSequence[B](self: FunctionGenerator, builder: var B,
    statements: openArray[TypedStatement]) =
  # We go over each statement one by one and produce the code they need.
  for i in 0 ..< statements.len:
    template statement: untyped = statements[i]
    case statement.kind
    of stExpression: self.expression(builder, statement.vExpression)
    of stUse: self.expression(builder, statement.vUse.call[])
    of stAssert: self.assertStatement(builder, statement.vAssert)
    of stAssignment:
      template assignment: untyped = statement.vAssignment
      case assignment.kind.kind
      of akLet, akGenerated:
        self.letAssign(builder, assignment.location, assignment.value, assignment.pattern)
      of akAssert:
        # Let asserts are slightly different from everything else:
        # A let assert is compiled to a case expression where we
        # have two branches: the remaining statements go under the first.
        # So in case we find a let assert we need to break out of
        # this cycle and pass it all the remaining statements so
        # that it can put those under the correct branch of the
        # case expression it's going to produce.
        template kind: untyped = assignment.kind.vAssert
        self.letAssert(builder, assignment.value, assignment.pattern, kind.message,
          kind.location, statements.toOpenArray(i + 1, statements.high))
        return

proc expression[B](self: FunctionGenerator, builder: var B, expression: TypedExpr) =
  case expression.kind
  #
  # Simple scalar values, and blocks.
  #
  of teInt: builder.intExpression(expression.vInt.location, expression.vInt.intValue)
  of teFloat:
    builder.floatExpression(expression.vFloat.location, expression.vFloat.floatValue.value)
  of teString: builder.stringExpression(expression.vString.location, expression.vString.value)
  of teVar:
    template v: untyped = expression.vVar
    self.variable(builder, v.location, v.name, v.constructor)
  of teBlock:
    template statements: untyped = expression.vBlock.statements
    # If the block has a single expression we don't bother wrapping
    # it in an additional `begin ... end` block.
    # It's going to be added only if strictly needed.
    if statements.len == 1 and statements[0].kind == stExpression:
      self.maybeBlockExpr(builder, statements[0].vExpression)
    else:
      let blck = builder.startBlock(expression.vBlock.location)
      self.statementSequence(builder, statements)
      builder.endBlock(blck)

  #
  # Operators.
  #
  of teNegateBool:
    builder.unaryOperator(expression.vNegateBool.location, "not")
    self.maybeBlockExpr(builder, expression.vNegateBool.value[])
  of teNegateInt:
    builder.unaryOperator(expression.vNegateInt.location, "-")
    self.maybeBlockExpr(builder, expression.vNegateInt.value[])
  of teBinOp:
    template b: untyped = expression.vBinOp
    self.binaryOperator(builder, b.location, b.operator, b.left[], b.right[])

  #
  # BitArrays, Lists, and Tuples.
  #
  of teBitArray:
    let bitArray = builder.startBitArray(expression.vBitArray.location)
    for segment in expression.vBitArray.segments:
      self.bitArrayExpressionSegment(builder, segment)
    builder.endBitArray(bitArray)
  of teList:
    template list: untyped = expression.vList
    # We generate all the items of the list as cons cells.
    for element in list.elements:
      builder.consList(element.location)
      self.maybeBlockExpr(builder, element)
    # Finally we close the list with the tail, or an empty list
    # (so that we're sure we're building proper Erlang lists).
    if list.tail.isSome:
      self.maybeBlockExpr(builder, list.tail.get[])
    else:
      builder.emptyList(SrcSpan(start: list.location.stop, stop: list.location.stop))
  of teTuple:
    let tupl = builder.startTuple(expression.vTuple.location)
    for element in expression.vTuple.elements:
      self.maybeBlockExpr(builder, element)
    builder.endTuple(tupl)

  #
  # Accessing data inside tuples, and records.
  # They're all tuple accesses at the end of the day!
  #
  of teTupleIndex:
    template t: untyped = expression.vTupleIndex
    self.tupleIndex(builder, t.location, t.tupl[], t.index)
  of teRecordAccess:
    template r: untyped = expression.vRecordAccess
    self.tupleIndex(builder, r.location, r.record[], r.index + 1)
  of tePositionalAccess:
    template r: untyped = expression.vPositionalAccess
    self.tupleIndex(builder, r.location, r.record[], r.index + 1)

  #
  # Records and record updates, module selects.
  #
  of teModuleSelect:
    template select: untyped = expression.vModuleSelect
    let constructor = select.constructor
    case constructor.kind
    of mvRecord:
      template record: untyped = constructor.vRecord
      if record.arity == 0:
        builder.atomExpression(select.location, toSnakeCase(record.name))
      else:
        self.recordBuilderAnonymousFunction(builder, select.location, record.name, record.arity)
    of mvFn:
      template fn: untyped = constructor.vFn
      let (module, name) =
        if fn.externalErlang.isSome: fn.externalErlang.get
        else: (fn.module, fn.name)
      let typ = collapseLinks(select.typ)
      case typ.kind
      of tpFn:
        builder.functionReference(select.location, some(newErlangModuleName(module)),
          escapeErlangExistingName(name), typ.vFn.arguments.len)
      of tpNamed, tpVar, tpTuple:
        let call = builder.startRemoteCall(select.location, newErlangModuleName(module),
          escapeErlangExistingName(name))
        builder.endCall(call)
    of mvConstant:
      self.inlinedConstant(builder, constructor.vConstant.literal)
  of teRecordUpdate:
    template update: untyped = expression.vRecordUpdate
    # If the record value itself needs to be bound to a variable
    # before the update, we define it.
    if update.updatedRecordAssignedName.isSome:
      builder.matchOperator(update.location)
      builder.variablePattern(update.location, self.newErlangVariable(
        update.updatedRecordAssignedName.get, update.updatedRecord[].location))
      self.maybeBlockExpr(builder, update.updatedRecord[])
    # Then a record update is simply a call!
    self.call(builder, update.location, update.constructor[], update.arguments)

  #
  # All kinds of anonymous functions.
  #
  of teFn:
    template fn: untyped = expression.vFn
    let outerScope = self.takenNames
    let argumentNames = self.functionArgumentsNames(fn.arguments, false)
    let function = builder.startAnonymousFunction(fn.location, argumentNames)
    self.statementSequence(builder, fn.body)
    builder.endFunction(function)
    self.takenNames = outerScope

  #
  # Calling functions.
  #
  of teCall:
    template c: untyped = expression.vCall
    self.call(builder, c.location, c.fun[], c.arguments)
  of tePipeline:
    template p: untyped = expression.vPipeline
    self.pipeline(builder, p.firstValue, p.assignments, p.final[])

  #
  # Todo, panic, and echo.
  #
  of teTodo:
    template t: untyped = expression.vTodo
    let error = self.startRuntimeError(builder, reTodo, t.location,
      if t.message.isSome: some(t.message.get[]) else: none(TypedExpr))
    self.endRuntimeError(builder, error)
  of tePanic:
    template p: untyped = expression.vPanic
    let error = self.startRuntimeError(builder, rePanic, p.location,
      if p.message.isSome: some(p.message.get[]) else: none(TypedExpr))
    self.endRuntimeError(builder, error)
  of teEcho:
    template e: untyped = expression.vEcho
    if e.expression.isNone:
      raiseAssert "echo with no expression outside of pipe"
    self.echoExpression(builder, e.location,
      if e.message.isSome: some(e.message.get[]) else: none(TypedExpr),
      EchoPrintedValue(kind: epExpression, value: e.expression.get[]))

  #
  # Control flow.
  #
  of teCase:
    template c: untyped = expression.vCase
    self.caseExpression(builder, c.location, c.subjects, c.clauses)

  #
  # Something went wrong!
  #
  of teInvalid:
    raiseAssert "invalid expressions should not reach code generation"

proc echoExpression[B](self: FunctionGenerator, builder: var B, echoLocation: SrcSpan,
    message: Option[TypedExpr], printedValue: EchoPrintedValue) =
  ## Upstream `FunctionGenerator::echo`.
  self.moduleGenerator.echoUsed = true

  let call = builder.startCall(echoLocation)
  builder.atomExpression(echoLocation, "echo")
  let arguments = builder.endCalledExpression(call)

  # Echo has 4 arguments: the expression to print...
  case printedValue.kind
  of epPipeStep: builder.variable(echoLocation, printedValue.name)
  of epExpression: self.maybeBlockExpr(builder, printedValue.value)
  # ...the message to print (or nil if there's no message)...
  if message.isSome:
    self.maybeBlockExpr(builder, message.get)
  else:
    builder.atomExpression(echoLocation, "nil")

  # ...the filepath of this module...
  builder.stringExpression(echoLocation, self.moduleGenerator.moduleSourcePath)

  # ...and the line number of the expression.
  builder.intExpression(echoLocation,
    initBigInt(self.moduleGenerator.lineNumbers[].lineNumber(echoLocation.start)))

  builder.endCall(arguments)

proc startRuntimeError[B](self: FunctionGenerator, builder: var B, errorKind: RuntimeErrorKind,
    location: SrcSpan, message: Option[TypedExpr]): RuntimeError[typeof(builder.startMap(location)),
    typeof(builder.startRemoteCall(location, ErlangModuleName.erlang, "error"))] =
  ## This starts a call to `erlang:error` with a map representing a Gleam
  ## runtime error of the given kind.
  ## Some fields are mandatory and always added, but if you need to add more
  ## fields you can still do so by calling `builder.mapField()`.
  ##
  ## After you're done generating those additional fields remember you _must_
  ## call `endRuntimeError` before generating any other piece of code!
  let call = builder.startRemoteCall(location, ErlangModuleName.erlang, "error")
  let map = builder.startMap(location)

  builder.mapField(location)
  builder.atomExpression(location, "gleam_error")
  builder.atomExpression(location,
    case errorKind
    of reTodo: "todo"
    of rePanic: "panic"
    of reAssert: "assert"
    of reLetAssert: "let_assert")

  builder.mapField(location)
  builder.atomExpression(location, "message")
  if message.isSome:
    self.maybeBlockExpr(builder, message.get)
  else:
    builder.stringExpression(location, errorKind.defaultErrorMessage)

  builder.mapField(location)
  builder.atomExpression(location, "file")
  builder.stringExpression(location, self.moduleGenerator.moduleSourcePath)

  builder.mapField(location)
  builder.atomExpression(location, "module")
  builder.stringExpression(location, self.moduleGenerator.module.name)

  builder.mapField(location)
  builder.atomExpression(location, "function")
  builder.stringExpression(location, self.functionName)

  builder.mapField(location)
  builder.atomExpression(location, "line")
  builder.intExpression(location,
    initBigInt(self.moduleGenerator.lineNumbers[].lineNumber(location.start)))

  RuntimeError[typeof(map), typeof(call)](errorMap: map, erlangErrorCall: call)

proc endRuntimeError[B, M, C](self: FunctionGenerator, builder: var B,
    runtimeError: RuntimeError[M, C]) =
  ## This closes an open runtime error.
  builder.endMap(runtimeError.errorMap)
  builder.endCall(runtimeError.erlangErrorCall)

proc maybeBlockExpr[B](self: FunctionGenerator, builder: var B, expression: TypedExpr) =
  if needsBeginEndWrapping(expression):
    let blck = builder.startBlock(expression.location)
    self.expression(builder, expression)
    builder.endBlock(blck)
  else:
    self.expression(builder, expression)

proc letAssign[B](self: FunctionGenerator, builder: var B, location: SrcSpan,
    value: TypedExpr, pattern: TypedPattern) =
  ## Upstream `FunctionGenerator::let_`.
  builder.matchOperator(location)
  newPatternGenerator(self).pattern(builder, pattern)
  self.maybeBlockExpr(builder, value)

proc letAssert[B](self: FunctionGenerator, builder: var B, value: TypedExpr,
    pattern: TypedPattern, message: Option[TypedExpr], location: SrcSpan,
    followingStatements: openArray[TypedStatement]) =
  # If the pattern will never fail, like a tuple or a simple variable, we
  # simply treat it as if it were a `let` assignment.
  if pattern.alwaysMatches:
    self.letAssign(builder, location, value, pattern)
    self.statementSequence(builder, followingStatements)
    return

  # Otherwise we turn the let assert into a case expression with two
  # branches: one for the asserted pattern, and one catch all to throw an
  # exception in case the pattern doesn't match.
  let cas = builder.startCase(location)
  self.maybeBlockExpr(builder, value)
  let branches = builder.endCaseSubject(cas)

  # This is the first branch for when the asserted pattern matches: it's
  # going to run all the remaining statements in its body.
  if followingStatements.len > 0:
    # If there's statements after this let assert we want to generate
    # them.
    let clause = builder.startCaseClause(location)
    let generator = newPatternGenerator(self)
    generator.pattern(builder, pattern)
    let guards = builder.endClausePattern(clause)
    let body = builder.endClauseGuards(guards)
    self.patternAssignments(builder, generator.variablesToAddLater)
    self.statementSequence(builder, followingStatements)
    builder.endClauseBody(body)
  else:
    # If there's no statements following the let assert, that means
    # that it's the last statement in the block and we need to return
    # the value being matched on:
    #
    # ```erl
    # case MatchedValue of
    #   [_, A | _] = _value -> _value;
    #   _ -> erlang:error(...)
    # end
    # ```
    let clause = builder.startCaseClause(location)
    let matchedValueName = self.newGeneratedVariable()
    builder.matchPattern(location)
    let generator = newPatternGenerator(self)
    generator.pattern(builder, pattern)
    builder.variablePattern(location, matchedValueName)
    let guards = builder.endClausePattern(clause)
    let body = builder.endClauseGuards(guards)
    builder.variable(location, matchedValueName)
    builder.endClauseBody(body)

  # This is the catch all branch to throw an error otherwise.
  let clause = builder.startCaseClause(location)
  let valueName = self.newGeneratedVariable()
  builder.variablePattern(location, valueName)
  let guards = builder.endClausePattern(clause)
  let body = builder.endClauseGuards(guards)
  let error = self.startRuntimeError(builder, reLetAssert, location, message)

  # We want to add some additional fields to the error map:
  builder.mapField(location)
  builder.atomExpression(location, "value")
  builder.variable(location, valueName)

  builder.mapField(location)
  builder.atomExpression(location, "start")
  builder.intExpression(location, initBigInt(location.start))

  builder.mapField(location)
  builder.atomExpression(location, "end")
  builder.intExpression(location, initBigInt(value.location.stop))

  builder.mapField(location)
  builder.atomExpression(location, "pattern_start")
  builder.intExpression(location, initBigInt(pattern.location.start))

  builder.mapField(location)
  builder.atomExpression(location, "pattern_end")
  builder.intExpression(location, initBigInt(pattern.location.stop))

  self.endRuntimeError(builder, error)
  builder.endClauseBody(body)

  builder.endCase(branches)

proc pipeline[B](self: FunctionGenerator, builder: var B,
    firstValue: TypedPipelineAssignment,
    assignments: openArray[(TypedPipelineAssignment, PipelineAssignmentKind)],
    final: TypedExpr) =
  # A pipeline is desugared as a sequence of assignments:
  #
  # ```erl
  # Step1 = fun()
  # Step2 = fun(Step1)
  # Step3 = fun(Step2)
  # % ...
  # ```
  #
  # So we need to keep around the name the prevopis pipeline step had
  # to pass it as an argument to the following call. This is what this
  # variable is for.
  var previousStepVariableName = none(string)
  var steps = @[firstValue]
  for (assignment, _) in assignments:
    steps.add assignment
  for assignment in steps:
    # A pipeline step always ends up assigned to a variable.
    # So we start by generating `_pipe = ...`, followed by the
    # expression.
    builder.matchOperator(assignment.location)
    let name = self.newErlangVariable(assignment.name, assignment.location)
    builder.variablePattern(assignment.location, name)

    # In case of a pipe we need to manually pass the previous step to
    # echo as an argument.
    template value: untyped = assignment.value[]
    if value.kind == teEcho and value.vEcho.expression.isNone:
      if previousStepVariableName.isNone:
        raiseAssert "echo with no previous step in a pipe"
      self.echoExpression(builder, value.vEcho.location,
        if value.vEcho.message.isSome: some(value.vEcho.message.get[]) else: none(TypedExpr),
        EchoPrintedValue(kind: epPipeStep, name: previousStepVariableName.get))
    else:
      self.maybeBlockExpr(builder, value)
      previousStepVariableName = some(name)

  # We also need to do the same thing for the final step of the pipeline.
  # It's slightly different compared to the other ones so we have to do
  # that separately.
  if final.kind == teEcho and final.vEcho.expression.isNone:
    if previousStepVariableName.isNone:
      raiseAssert "echo with no previous step in a pipe"
    self.echoExpression(builder, final.vEcho.location,
      if final.vEcho.message.isSome: some(final.vEcho.message.get[]) else: none(TypedExpr),
      EchoPrintedValue(kind: epPipeStep, name: previousStepVariableName.get))
  else:
    self.expression(builder, final)

proc runtimeValue[B](self: FunctionGenerator, builder: var B, expression: AssertionExpression) =
  ## This takes a value that is in an assertion (and might have been bound
  ## to a variable somewhere) and produces the code that will reference
  ## such value.
  if expression.runtimeValue.isNone:
    raiseAssert "trying to reference unevaluated assert value"
  let value = expression.runtimeValue.get
  case value.kind
  of arKnownBool:
    builder.atomExpression(expression.location, if value.knownBool: "true" else: "false")
  of arVariable: builder.variable(expression.location, value.variable)
  of arExpression: self.maybeBlockExpr(builder, value.expression)

proc assertionExpressionMap[B](self: FunctionGenerator, builder: var B,
    assertionLocation: SrcSpan, expression: AssertionExpression) =
  ## Given an expression being asserted on. This generates the code for an
  ## Erlang map that describes it: with a field for its kind, its value, and
  ## its location in the source code.
  let map = builder.startMap(assertionLocation)

  builder.mapField(assertionLocation)
  builder.atomExpression(assertionLocation, "kind")
  builder.atomExpression(assertionLocation,
    case expression.kind
    of aeLiteral: "literal"
    of aeExpression: "expression"
    of aeUnevaluated: "unevaluated")

  if expression.runtimeValue.isSome:
    builder.mapField(assertionLocation)
    builder.atomExpression(assertionLocation, "value")
    self.runtimeValue(builder, expression)

  builder.mapField(assertionLocation)
  builder.atomExpression(assertionLocation, "start")
  builder.intExpression(assertionLocation, initBigInt(expression.location.start))

  builder.mapField(assertionLocation)
  builder.atomExpression(assertionLocation, "end")
  builder.intExpression(assertionLocation, initBigInt(expression.location.stop))

  builder.endMap(map)

proc assertBinaryOperatorError[B](self: FunctionGenerator, builder: var B, operator: BinOp,
    left, right: AssertionExpression, message: Option[TypedExpr], location: SrcSpan) =
  ## This generates the code that throws a runtime error whan an `assert`
  ## that is checking the result of a binary operator fails.
  let error = self.startRuntimeError(builder, reAssert, location, message)

  builder.mapField(location)
  builder.atomExpression(location, "kind")
  builder.atomExpression(location, "binary_operator")

  builder.mapField(location)
  builder.atomExpression(location, "operator")
  builder.atomExpression(location, operator.name)

  builder.mapField(location)
  builder.atomExpression(location, "left")
  self.assertionExpressionMap(builder, location, left)

  builder.mapField(location)
  builder.atomExpression(location, "right")
  self.assertionExpressionMap(builder, location, right)

  builder.mapField(location)
  builder.atomExpression(location, "start")
  builder.intExpression(location, initBigInt(location.start))

  builder.mapField(location)
  builder.atomExpression(location, "end")
  builder.intExpression(location, initBigInt(right.location.stop))

  builder.mapField(location)
  builder.atomExpression(location, "expression_start")
  builder.intExpression(location, initBigInt(left.location.start))

  self.endRuntimeError(builder, error)

proc assertExpressionError[B](self: FunctionGenerator, builder: var B,
    expression: AssertionExpression, message: Option[TypedExpr], location: SrcSpan) =
  ## This generates the code that throws a runtime error whan an `assert`
  ## that is checking the result of an arbitrary expression fails.
  let error = self.startRuntimeError(builder, reAssert, location, message)

  builder.mapField(location)
  builder.atomExpression(location, "kind")
  builder.atomExpression(location, "expression")

  # If assert fails on an expression's result then we know it must have
  # evaluated to false!
  builder.mapField(location)
  builder.atomExpression(location, "expression")
  self.assertionExpressionMap(builder, location, expression)

  builder.mapField(location)
  builder.atomExpression(location, "start")
  builder.intExpression(location, initBigInt(location.start))

  builder.mapField(location)
  builder.atomExpression(location, "end")
  builder.intExpression(location, initBigInt(expression.location.stop))

  builder.mapField(location)
  builder.atomExpression(location, "expression_start")
  builder.intExpression(location, initBigInt(expression.location.start))

  self.endRuntimeError(builder, error)

proc assertCallError[B](self: FunctionGenerator, builder: var B, call: TypedExpr,
    arguments: openArray[AssertionExpression], message: Option[TypedExpr], location: SrcSpan) =
  let error = self.startRuntimeError(builder, reAssert, location, message)

  builder.mapField(location)
  builder.atomExpression(location, "kind")
  builder.atomExpression(location, "function_call")

  builder.mapField(location)
  builder.atomExpression(location, "arguments")
  for argument in arguments:
    builder.consList(location)
    self.assertionExpressionMap(builder, location, argument)
  builder.emptyList(location)

  builder.mapField(location)
  builder.atomExpression(location, "start")
  builder.intExpression(location, initBigInt(location.start))

  builder.mapField(location)
  builder.atomExpression(location, "end")
  builder.intExpression(location, initBigInt(call.location.stop))

  builder.mapField(location)
  builder.atomExpression(location, "expression_start")
  builder.intExpression(location, initBigInt(call.location.start))

  self.endRuntimeError(builder, error)

template trueAndFalseClauses(builder, location: untyped, onTrue, onFalse: untyped) =
  ## Not upstream, which writes these lines out each time: a clause `true`
  ## and a clause `false`.
  block:
    let clause = builder.startCaseClause(location)
    builder.atomPattern(location, "true")
    let guards = builder.endClausePattern(clause)
    let body = builder.endClauseGuards(guards)
    onTrue
    builder.endClauseBody(body)
  block:
    let clause = builder.startCaseClause(location)
    builder.atomPattern(location, "false")
    let guards = builder.endClausePattern(clause)
    let body = builder.endClauseGuards(guards)
    onFalse
    builder.endClauseBody(body)

proc assertAnd[B](self: FunctionGenerator, builder: var B, left, right: TypedExpr,
    message: Option[TypedExpr], location: SrcSpan) =
  ## In Gleam, the `&&` operator is short-circuiting, meaning that we can't
  ## pre-evaluate both sides of it, and use them in the exception that is
  ## thrown.
  ## Instead, we need to implement this short-circuiting logic ourself.
  ##
  ## The generated code then looks something like this:
  ## ```erlang
  ## case expr1 of
  ##   true -> case expr2 of
  ##     true -> true;
  ##     false -> <throw exception>
  ##   end;
  ##   false -> <throw exception>
  ## end
  ## ```
  let cas = builder.startCase(location)
  self.maybeBlockExpr(builder, left)
  let branches = builder.endCaseSubject(cas)

  trueAndFalseClauses(builder, location):
    # In case the first expression is true, we get to evaluate the second
    # one as well, then we will be able to tell if the assertion failed or
    # not!
    let inner = builder.startCase(location)
    self.maybeBlockExpr(builder, right)
    let innerBranches = builder.endCaseSubject(inner)
    trueAndFalseClauses(builder, location):
      # If it's true the assertion succeded! We can return `nil`.
      builder.atomExpression(location, "nil")
    do:
      # If it's false the assertion failed! The left hand side was true
      # but this one evaluated to false :(
      self.assertBinaryOperatorError(builder, boAnd,
        AssertionExpression.fromExpression(left).evaluatedToBool(true),
        AssertionExpression.fromExpression(right).evaluatedToBool(false),
        message, location)
    builder.endCase(innerBranches)
  do:
    # In case the first expression is false, we want to fail fast. We are
    # short circuiting without evaluating the right hand side!
    self.assertBinaryOperatorError(builder, boAnd,
      AssertionExpression.fromExpression(left).evaluatedToBool(false),
      AssertionExpression.fromExpression(right).wasUnevaluated(),
      message, location)

  builder.endCase(branches)

proc assertOr[B](self: FunctionGenerator, builder: var B, left, right: TypedExpr,
    message: Option[TypedExpr], location: SrcSpan) =
  ## Similar to `&&`, `||` is also short-circuiting in Gleam. However, if `||`
  ## short-circuits, that's because the first expression evaluated to `true`,
  ## meaning the whole assertion succeeds. This allows us to directly use Erlang's
  ## `orelse` operator as the subject of the `case` expression.
  let cas = builder.startCase(location)
  builder.binaryOperator(location, "orelse")
  self.maybeBlockExpr(builder, left)
  self.maybeBlockExpr(builder, right)
  let branches = builder.endCaseSubject(cas)

  trueAndFalseClauses(builder, location):
    builder.atomExpression(location, "nil")
  do:
    # But if it fails we know that both sides of the assertion resulted in
    # a false value. In that case we throw an error.
    self.assertBinaryOperatorError(builder, boOr,
      AssertionExpression.fromExpression(left).evaluatedToBool(false),
      AssertionExpression.fromExpression(right).evaluatedToBool(false),
      message, location)

  builder.endCase(branches)

proc assertStatement[B](self: FunctionGenerator, builder: var B, assert: TypedAssert) =
  ## Upstream `FunctionGenerator::assert`.
  let value {.cursor.} = assert.value
  template location: untyped = assert.location
  template message: untyped = assert.message

  case value.kind
  of teBinOp:
    # We're asserting on a binary operator. We want to show the result
    # of each side in the error that is produced.
    # So we will bind the two sides of the operator to variables and
    # shove them in the error map too!
    template binop: untyped = value.vBinOp
    let erlangOperator =
      case binop.operator
      # Writing asserts on binops requires some extra care, check
      # out their docs!
      of boAnd:
        self.assertAnd(builder, binop.left[], binop.right[], message, location)
        return
      of boOr:
        self.assertOr(builder, binop.left[], binop.right[], message, location)
        return
      of boEq: "=:="
      of boNotEq: "/="
      of boLtInt, boLtFloat: "<"
      of boLtEqInt, boLtEqFloat: "=<"
      of boGtInt, boGtFloat: ">"
      of boGtEqInt, boGtEqFloat: ">="
      else:
        raiseAssert "Non-boolean operators cannot appear here in well-typed code"

    # If the left or right hand side are not simple variables we'll
    # need to first assign those to generated variables and keep
    # track of those names.
    var sides: array[2, AssertionExpression]
    for i, sideRef in [binop.left, binop.right]:
      template side: untyped = sideRef[]
      sides[i] =
        if not side.isVar:
          let name = self.newGeneratedVariable()
          builder.matchOperator(side.location)
          builder.variablePattern(side.location, name)
          self.maybeBlockExpr(builder, side)
          AssertionExpression.fromGeneratedVariable(name, side)
        else:
          AssertionExpression.fromExpression(side)

    let cas = builder.startCase(location)

    # Then we need to apply the operator. If any of the two sides
    # has been bound to a variable we can use that name directly!
    builder.binaryOperator(binop.location, erlangOperator)
    self.runtimeValue(builder, sides[0])
    self.runtimeValue(builder, sides[1])
    let branches = builder.endCaseSubject(cas)

    trueAndFalseClauses(builder, location):
      # If the operator evaluates to true the assertion succeeded.
      # We can just return nil.
      builder.atomExpression(location, "nil")
    do:
      # Otherwise we want to throw a runtime error!
      self.assertBinaryOperatorError(builder, binop.operator, sides[0], sides[1], message,
        location)

    builder.endCase(branches)

  of teCall:
    # When asserting on a call, we want to include the values of
    # each argument in the assertion error in case of failure.
    # This means we first have to evaluate each argument and bind
    # it to a variable so that we can later reference them from the
    # error message without evaluating each argument twice!
    template c: untyped = value.vCall
    var callArguments: seq[AssertionExpression]
    for argument in c.arguments:
      callArguments.add(
        if not argument.value.isVar:
          let name = self.newGeneratedVariable()
          builder.matchOperator(argument.location)
          builder.variablePattern(argument.location, name)
          self.maybeBlockExpr(builder, argument.value)
          AssertionExpression.fromGeneratedVariable(name, argument.value)
        else:
          AssertionExpression.fromExpression(argument.value))

    let cas = builder.startCase(location)
    self.callInAssert(builder, c.location, c.fun[], callArguments)
    let branches = builder.endCaseSubject(cas)

    trueAndFalseClauses(builder, location):
      builder.atomExpression(location, "nil")
    do:
      self.assertCallError(builder, value, callArguments, message, location)

    builder.endCase(branches)

  else:
    let cas = builder.startCase(location)
    self.maybeBlockExpr(builder, value)
    let branches = builder.endCaseSubject(cas)

    trueAndFalseClauses(builder, location):
      # If the expression evaluates to true the assertion succeeded.
      # We can just return nil.
      builder.atomExpression(location, "nil")
    do:
      # Otherwise we want to throw a runtime error!
      self.assertExpressionError(builder,
        AssertionExpression.fromExpression(value).evaluatedToBool(false), message, location)

    builder.endCase(branches)

proc tupleIndex[B](self: FunctionGenerator, builder: var B, location: SrcSpan,
    tupl: TypedExpr, index: uint64) =
  let call = builder.startRemoteCall(location, ErlangModuleName.erlang, "element")
  builder.intExpression(location, initBigInt(index + 1))
  self.maybeBlockExpr(builder, tupl)
  builder.endCall(call)

# -- Variables and calls -------------------------------------------------------

func moduleFnTarget(fn: ValueConstructorVariantModuleFn): (string, string) =
  ## `ModuleFn { external_erlang: Some((module, name)), .. } | ModuleFn { module, name, .. }`
  if fn.externalErlang.isSome: fn.externalErlang.get else: (fn.module, fn.name)

func howToCall(function: TypedExpr): FunctionCall =
  case function.kind
  of teModuleSelect:
    template constructor: untyped = function.vModuleSelect.constructor
    case constructor.kind
    of mvRecord:
      # This is a record constructor from the current module: on the
      # Erlang side we have to build a tagged tuple.
      FunctionCall(kind: fcBuildRecord, recordName: constructor.vRecord.name)
    of mvFn:
      # Notice how whenever we have a function that has an Erlang
      # external definition we will always directly call that and not go
      # through the Gleam function. This enables the Erlang compiler to
      # further optimise those calls.
      template fn: untyped = constructor.vFn
      let (module, name) = if fn.externalErlang.isSome: fn.externalErlang.get
                           else: (fn.module, fn.name)
      FunctionCall(kind: fcCall, module: module, name: name)
    of mvConstant:
      FunctionCall(kind: fcDirectCall)
  of teVar:
    # We're calling a variable as a function.
    let variant = function.vVar.constructor.variant
    case variant.kind
    of vcRecord:
      # The variable is the constructor for a record.
      # That's a tagged tuple.
      FunctionCall(kind: fcBuildRecord, recordName: variant.vRecord.name)
    of vcModuleFn:
      # The variable is a module function, we can call that as usual
      # just like we did for `TypedExpr::ModuleSelect`.
      let (module, name) = moduleFnTarget(variant.vModuleFn)
      FunctionCall(kind: fcCall, module: module, name: name)
    of vcLocalVariable:
      # The variable is a variable defined inside the function, we
      # can call it directly.
      FunctionCall(kind: fcDirectCall)
    of vcModuleConstant:
      # The variable is a module constant, if it refers to a module
      # function we want to call it directly.
      template literal: untyped = variant.vModuleConstant.literal
      if literal.kind == coVar and literal.vVar.constructor.isSome and
          literal.vVar.constructor.get.variant.kind == vcModuleFn:
        let (module, name) = moduleFnTarget(literal.vVar.constructor.get.variant.vModuleFn)
        FunctionCall(kind: fcCall, module: module, name: name)
      else:
        FunctionCall(kind: fcDirectCall)
  else:
    FunctionCall(kind: fcDirectCall)

proc variable[B](self: FunctionGenerator, builder: var B, variableLocation: SrcSpan,
    name: string, constructor: ValueConstructor) =
  ## Upstream `FunctionGenerator::var`.
  let variant = constructor.variant
  case variant.kind
  of vcRecord:
    template recordName: untyped = variant.vRecord.name
    case constructor.typ.kind
    of tpNamed, tpVar, tpTuple:
      # We have a variable referencing a record: we are either
      # referencing a record constructor function, or building a
      # record that has no fields.
      builder.atomExpression(variableLocation, toSnakeCase(recordName))
    of tpFn:
      self.recordBuilderAnonymousFunction(builder, variableLocation, recordName,
        constructor.typ.vFn.arguments.len)
  of vcLocalVariable:
    builder.variable(variableLocation, self.localVarName(variant.vLocalVariable.location))
  of vcModuleConstant:
    self.inlinedConstant(builder, variant.vModuleConstant.literal)
  of vcModuleFn:
    template fn: untyped = variant.vModuleFn
    if fn.externalErlang.isSome:
      let (module, externalName) = fn.externalErlang.get
      let name = escapeErlangExistingName(externalName)
      if module == self.moduleGenerator.module.name:
        builder.functionReference(variableLocation, none(ErlangModuleName), name, fn.arity)
      else:
        builder.functionReference(variableLocation, some(newErlangModuleName(module)), name,
          fn.arity)
    elif fn.module == self.moduleGenerator.module.name:
      builder.functionReference(variableLocation, none(ErlangModuleName),
        escapeErlangExistingName(name), fn.arity)
    else:
      builder.functionReference(variableLocation, some(newErlangModuleName(fn.module)),
        escapeErlangExistingName(fn.name), fn.arity)

proc buildRecord[B](self: FunctionGenerator, builder: var B, location: SrcSpan,
    recordName: string, arguments: openArray[TypedCallArg]) =
  ## Given a Gleam record name and the arguments it's called with, this
  ## generates the code to build such record.
  ## For example: `Wibble(1, 2)` would result in a tuple like this:
  ## `{wibble, 1, 2}`.
  if arguments.len == 0:
    builder.atomExpression(location, toSnakeCase(recordName))
  else:
    let tupl = builder.startTuple(location)
    builder.atomExpression(location, toSnakeCase(recordName))
    for argument in arguments:
      self.maybeBlockExpr(builder, argument.value)
    builder.endTuple(tupl)

template startCalled(self, builder, callLocation, fun, calledModule, calledName: untyped): untyped =
  ## The start of a call to a module function: remote if the function is in
  ## another module (shared by `call` and `callInAssert` upstream, written out
  ## in both).
  if calledModule != self.moduleGenerator.module.name:
    builder.startRemoteCall(callLocation, newErlangModuleName(calledModule),
      escapeErlangExistingName(calledName))
  else:
    let call = builder.startCall(callLocation)
    builder.atomExpression(fun.location, escapeErlangExistingName(calledName))
    builder.endCalledExpression(call)

proc call[B](self: FunctionGenerator, builder: var B, location: SrcSpan, fun: TypedExpr,
    arguments: openArray[TypedCallArg]) =
  let how = howToCall(fun)
  case how.kind
  of fcBuildRecord:
    # If we're building a record then we want to just output a
    # tagged tuple, there's no function call at all!
    self.buildRecord(builder, location, how.recordName, arguments)
  of fcCall:
    # If we're calling some module function like `io.println`, `main`,
    # `list.map` then we can call the function using its name (and
    # module name if it comes from a different module).
    let call = startCalled(self, builder, location, fun, how.module, how.name)
    for argument in arguments:
      self.maybeBlockExpr(builder, argument.value)
    builder.endCall(call)
  of fcDirectCall:
    # If we're calling anything else (like an anonymous function, or
    # the result of another function call) we generate its code and
    # call that result directly.
    let call = builder.startCall(location)
    self.maybeBlockExpr(builder, fun)
    let arguments2 = builder.endCalledExpression(call)
    for argument in arguments:
      self.maybeBlockExpr(builder, argument.value)
    builder.endCall(arguments2)

proc callInAssert[B](self: FunctionGenerator, builder: var B, location: SrcSpan,
    fun: TypedExpr, arguments: openArray[AssertionExpression]) =
  ## This generates the code for a call that happens in an `assert`.
  ## For example: `assert wibble.wobble(a, b)`.
  ##
  ## This is a function separate from the regular `self.call` since the call
  ## arguments are not just TypedExpressions but values that might have been
  ## bound to variables in previous statements.
  let how = howToCall(fun)
  case how.kind
  of fcBuildRecord:
    # What comes after `assert` has to produce a boolean, so type
    # checking should make it impossible to build a record here.
    raiseAssert "type checking should make it impossible to call a record in an assert"
  of fcCall:
    let call = startCalled(self, builder, location, fun, how.module, how.name)
    for argument in arguments:
      self.runtimeValue(builder, argument)
    builder.endCall(call)
  of fcDirectCall:
    let call = builder.startCall(location)
    self.maybeBlockExpr(builder, fun)
    let arguments2 = builder.endCalledExpression(call)
    for argument in arguments:
      self.runtimeValue(builder, argument)
    builder.endCall(arguments2)

# -- Case ----------------------------------------------------------------------


proc clauseBranch[B](self: FunctionGenerator, builder: var B,
    patterns: seq[TypedPattern], clause: TypedClause) =
  ## Given a pattern and the branch it belongs to this generates an Erlang
  ## case clause for that pattern.
  let clausePattern = builder.startCaseClause(clause.location)

  # We start by generating the case clause pattern. If we're matching on
  # multiple subjects (and so patterns has more that a single item) those
  # are gonna be wrapped in a tuple pattern.
  # That's how we match on multiple things on the Erlang target.
  let patternGenerator = newPatternGenerator(self)
  if patterns.len == 1:
    patternGenerator.pattern(builder, patterns[0])
  else:
    let first = if patterns.len > 0: patterns[0].location else: clause.location
    let last = if patterns.len > 0: patterns[^1].location else: clause.location
    let tupl = builder.startTuplePattern(first.merge(last))
    for pattern in patterns:
      patternGenerator.pattern(builder, pattern)
    builder.endTuplePattern(tupl)

  let variablesToAddLater = patternGenerator.variablesToAddLater

  let clauseGuards = builder.endClausePattern(clausePattern)
  if clause.guard.isSome:
    let guardEnder = builder.startClauseGuard()
    self.clauseGuard(builder, clause.guard.get, variablesToAddLater)
    builder.endClauseGuard(guardEnder)

  # Finally we can generate the clause body. If the clause is
  # followed by a single block then we want it to be a statements
  # sequence (and not wrapped in a begin ... end block as we usually
  # would when generating code for a block expression).
  let clauseBody = builder.endClauseGuards(clauseGuards)
  self.patternAssignments(builder, variablesToAddLater)
  if clause.then.kind == teBlock:
    self.statementSequence(builder, clause.then.vBlock.statements)
  else:
    self.expression(builder, clause.then)
  builder.endClauseBody(clauseBody)

proc caseExpression[B](self: FunctionGenerator, builder: var B, location: SrcSpan,
    subjects: openArray[TypedExpr], clauses: openArray[TypedClause]) =
  ## Upstream `FunctionGenerator::case`.
  let cas = builder.startCase(location)

  # If there's more than a single subject we will need to wrap those in a
  # tuple and start matching on tuple patterns. That's because Erlang
  # doesn't support matching on multiple subjects like Gleam.
  if subjects.len == 1:
    self.maybeBlockExpr(builder, subjects[0])
  else:
    let first = if subjects.len > 0: subjects[0].location else: location
    let last = if subjects.len > 0: subjects[^1].location else: location
    let tupl = builder.startTuple(first.merge(last))
    for subject in subjects:
      self.maybeBlockExpr(builder, subject)
    builder.endTuple(tupl)
  let branches = builder.endCaseSubject(cas)

  for clause in clauses:
    let takenNamesBeforeClause = self.takenNames
    self.clauseBranch(builder, clause.pattern, clause)

    # Erlang doesn't support alternative patterns so we're gonna have
    # to turn those into separate branches!
    # Since those are going to have the exact same body we don't want
    # it to use different updated variable names.
    # So they should have the same scope that existed before generating
    # the first clause branch.
    for pattern in clause.alternativePatterns:
      self.takenNames = takenNamesBeforeClause
      self.clauseBranch(builder, pattern, clause)

  builder.endCase(branches)

proc recordBuilderAnonymousFunction[B](self: FunctionGenerator, builder: var B,
    location: SrcSpan, name: string, arity: int) =
  var arguments: seq[string]
  for _ in 0 ..< arity:
    arguments.add self.newGeneratedVariable()

  let function = builder.startAnonymousFunction(location, arguments.mapIt((location, it)))

  if arguments.len == 0:
    builder.atomExpression(location, toSnakeCase(name))
  else:
    let tupl = builder.startTuple(location)
    builder.atomExpression(location, toSnakeCase(name))
    for argument in arguments:
      builder.variable(location, argument)
    builder.endTuple(tupl)

  builder.endFunction(function)

proc patternAssignments[B](self: FunctionGenerator, builder: var B,
    variablesToAddLater: Table[string, AliasedLiteral]) =
  ## After generating a pattern we might have to generate additional variable
  ## bindings in the body following a clause pattern.
  ## This adds those variable to the current body.
  var names: seq[string]
  for name in variablesToAddLater.keys:
    names.add name
  names.sort(system.cmp[string])

  for gleamName in names:
    let value = variablesToAddLater[gleamName]
    template location: untyped = value.location
    builder.matchOperator(location)
    builder.variablePattern(location, self.newErlangVariable(gleamName, location))
    case value.kind
    of alString: builder.stringExpression(location, value.stringValue)
    of alFloat: builder.floatExpression(location, value.floatValue.value)
    of alInt: builder.intExpression(location, value.intValue)

proc recordDefinition*(recordName: string, fields: openArray[(SrcSpan, string, Type)]): string =
  var builder = ErlangSourceBuilder()
  let attribute = builder.startRecordAttribute(toSnakeCase(recordName))
  let typePrinter = newTypeGenerator("").varAsAny()
  for (fieldLocation, fieldName, fieldType) in fields:
    builder.recordField()
    builder.atomExpression(fieldLocation, fieldName)
    typePrinter.genType(builder, fieldType)
  builder.endRecordAttribute(attribute)
  builder.intoOutput()

# -- Constants -----------------------------------------------------------------

proc bitArraySegmentSpecifiers[B, Value](self: FunctionGenerator, builder: var B,
    segment: BitArraySegment[Value, Type]) =
  var specifiers: seq[BitArraySegmentSpecifier]
  for option in segment.options:
    case option.kind
    of baUtf8, baUtf8Codepoint: specifiers.add specifier(spUtf8)
    of baUtf16, baUtf16Codepoint: specifiers.add specifier(spUtf16)
    of baUtf32, baUtf32Codepoint: specifiers.add specifier(spUtf32)
    of baInt: specifiers.add specifier(spInteger)
    of baFloat: specifiers.add specifier(spFloat)
    of baBytes: specifiers.add specifier(spBinary)
    of baBits: specifiers.add specifier(spBitstring)
    of baSigned: specifiers.add specifier(spSigned)
    of baUnsigned: specifiers.add specifier(spUnsigned)
    of baBig: specifiers.add specifier(spBig)
    of baLittle: specifiers.add specifier(spLittle)
    of baNative: specifiers.add specifier(spNative)
    of baUnit: specifiers.add unitSpecifier(option.vUnit.value)
    of baSize: discard
  builder.bitArraySegmentSpecifiers(specifiers)

proc bitArrayConstantSegment[B](self: FunctionGenerator, builder: var B,
    segment: TypedConstantBitArraySegment) =
  builder.bitArraySegment(segment.location)
  self.inlinedConstant(builder, segment.value[])
  template size: untyped = segment.size
  if size.isNone:
    builder.bitArraySegmentDefaultSize()
  elif size.get[].kind == coInt and size.get[].vInt.intValue.isNegative:
    builder.intExpression(size.get[].vInt.location, zero)
  else:
    self.inlinedConstant(builder, size.get[])
  self.bitArraySegmentSpecifiers(builder, segment)

proc constantStringConcatenate[B](self: FunctionGenerator, builder: var B,
    location: SrcSpan, left, right: TypedConstant) =
  var items = @[left, right]
  let bitArray = builder.startBitArray(location)
  while items.len > 0:
    template segment: untyped = items[0]
    items.delete(0)
    # When concatenating constant strings we flatten out all
    # strings that are being concatenated: so that
    # `"a" <> "b" <> "c"` becomes a single bitstring like this:
    # `<<~"a", ~"b", ~"c">>` rather than nested bitstrings:
    # `<<<<~"a", ~"b">>/binary, ~"c">>`.
    # If we find a string concatenation we push its separate items
    # to be printed next!
    if segment.kind == coBinaryOperator and segment.vBinaryOperator.operator == boConcatenate:
      items.insert(segment.vBinaryOperator.right[], 0)
      items.insert(segment.vBinaryOperator.left[], 0)
      continue
    # When concatenating constant strings we want all constant
    # variables to also be fully expanded, so that if we have
    #
    # ```gleam
    # const a = "one"
    # const b = a <> "two"
    # ```
    #
    # Any use of b will be replaced with `<<~"one", ~"two">>`.
    if segment.kind == coVar and segment.vVar.constructor.isSome and
        segment.vVar.constructor.get.variant.kind == vcModuleConstant:
      items.insert(segment.vVar.constructor.get.variant.vModuleConstant.literal, 0)
      continue

    builder.bitArraySegment(segment.location)
    self.inlinedConstant(builder, segment)
    builder.bitArraySegmentDefaultSize()
    builder.bitArraySegmentSpecifiers([specifier(spUtf8)])
  builder.endBitArray(bitArray)

proc inlinedConstant[B](self: FunctionGenerator, builder: var B, constant: TypedConstant) =
  case constant.kind
  of coInt: builder.intExpression(constant.vInt.location, constant.vInt.intValue)
  of coFloat: builder.floatExpression(constant.vFloat.location, constant.vFloat.floatValue.value)
  of coString: builder.stringExpression(constant.vString.location, constant.vString.value)
  of coVar:
    template v: untyped = constant.vVar
    if v.constructor.isNone:
      raiseAssert "This is guaranteed to hold a value."
    self.variable(builder, v.location, v.name, v.constructor.get[])

  of coTuple:
    let tupl = builder.startTuple(constant.vTuple.location)
    for element in constant.vTuple.elements:
      self.inlinedConstant(builder, element)
    builder.endTuple(tupl)

  of coList:
    template list: untyped = constant.vList
    let ending = SrcSpan(start: list.location.stop, stop: list.location.stop)
    for element in list.elements:
      builder.consList(element.location)
      self.inlinedConstant(builder, element)
    if list.tail.isNone:
      # If there's no tail we simply add an empty list cell to
      # end the cons list.
      builder.emptyList(ending)
    else:
      let tail = list.tail.get[]
      template listElements: untyped = tail.listElements
      if listElements.isNone:
        # If there's a tail and we don't statically know the
        # elements it's made of, we add it as a regular Erlang
        # tail and it will be `[1, 2 | Tail]`.
        self.inlinedConstant(builder, tail)
      else:
        # But if we can tell it has some fixed amount of
        # constant elements, then those are inlined too!
        for element in listElements.get:
          builder.consList(element.location)
          self.inlinedConstant(builder, element)
        builder.emptyList(ending)

  of coBitArray:
    let bitArray = builder.startBitArray(constant.vBitArray.location)
    for segment in constant.vBitArray.segments:
      self.bitArrayConstantSegment(builder, segment)
    builder.endBitArray(bitArray)

  of coRecord:
    template record: untyped = constant.vRecord
    let tag = constant.constantRecordTag
    if tag.isNone:
      raiseAssert "record without inferred constructor made it to code generation"
    template location: untyped = record.location
    if record.arguments.isSome:
      # This is a regular record call, we're building a record as
      # usual as a tagged tuple.
      let tupl = builder.startTuple(location)
      builder.atomExpression(location, toSnakeCase(tag.get))
      for argument in record.arguments.get:
        self.inlinedConstant(builder, argument.value)
      builder.endTuple(tupl)
    else:
      # Otherwise we are either referencing a record constructor
      # function, or building a record that has no fields.
      let typ = collapseLinks(record.typ)
      case typ.kind
      of tpNamed, tpVar, tpTuple:
        builder.atomExpression(location, toSnakeCase(tag.get))
      of tpFn:
        self.recordBuilderAnonymousFunction(builder, location, tag.get,
          typ.vFn.arguments.len)

  of coBinaryOperator:
    template binop: untyped = constant.vBinaryOperator
    if binop.operator == boConcatenate:
      self.constantStringConcatenate(builder, binop.location, binop.left[], binop.right[])
    else:
      raiseAssert "invalid constant binop made it to code generation"

  of coRecordUpdate: raiseAssert "record updates should not reach code generation"
  of coTodo: raiseAssert "todo constants should not reach code generation"
  of coInvalid: raiseAssert "invalid constants should not reach code generation"

# -- Operators -----------------------------------------------------------------

proc stringConcatenateArgument[B](self: FunctionGenerator, builder: var B, value: TypedExpr) =
  # String concatenation is basically building a bit array with two
  # elements. Anything is going to be simply added as a `/binary` segment
  # with one exception: if we're dealing with a literal string that needs
  # the `/utf8` specifier instead!
  # In both cases the size is alwaus automatic, so we generate the
  # `default` atom.
  builder.bitArraySegment(value.location)
  self.maybeBlockExpr(builder, value)
  builder.bitArraySegmentDefaultSize()
  if producesLiteralString(value):
    builder.bitArraySegmentSpecifiers([specifier(spUtf8)])
  else:
    builder.bitArraySegmentSpecifiers([specifier(spBinary)])

proc stringConcatenate[B](self: FunctionGenerator, builder: var B, location: SrcSpan,
    left, right: TypedExpr) =
  let bitArray = builder.startBitArray(location)
  self.stringConcatenateArgument(builder, left)
  self.stringConcatenateArgument(builder, right)
  builder.endBitArray(bitArray)

proc floatDivision[B](self: FunctionGenerator, builder: var B, divisionLocation: SrcSpan,
    left, right: TypedExpr) =
  let how = howToDivide(left, right)
  case how.kind
  of hdReplaceWithZero: builder.floatExpression(divisionLocation, 0.0)
  of hdEvaluateLeftAndReturnZero:
    # We first evaluate the left hand side, and ignore its return
    # value, and then we return zero directly!
    self.maybeBlockExpr(builder, left)
    builder.floatExpression(divisionLocation, 0.0)
  of hdPlainErlangDivision:
    builder.binaryOperator(divisionLocation, "/")
    self.maybeBlockExpr(builder, left)
    self.maybeBlockExpr(builder, right)
  of hdMatchOnRight:
    # We first have to evaluate the left hand side, and store its
    # result in a variable to use later.
    var leftName = none(string)
    if not how.isLeftHandSidePure:
      let name = self.newGeneratedVariable()
      builder.matchOperator(left.location)
      builder.variablePattern(left.location, name)
      self.maybeBlockExpr(builder, left)
      leftName = some(name)

    let cas = builder.startCase(divisionLocation)
    self.maybeBlockExpr(builder, right)
    let branches = builder.endCaseSubject(cas)

    # +0.0 -> +0.0
    block:
      let clause = builder.startCaseClause(divisionLocation)
      builder.floatPattern(right.location, 0.0)
      let guards = builder.endClausePattern(clause)
      let body = builder.endClauseGuards(guards)
      builder.floatExpression(right.location, 0.0)
      builder.endClauseBody(body)

    # -0.0 -> -0.0
    block:
      let clause = builder.startCaseClause(divisionLocation)
      builder.floatPattern(right.location, -0.0)
      let guards = builder.endClausePattern(clause)
      let body = builder.endClauseGuards(guards)
      builder.floatExpression(right.location, -0.0)
      builder.endClauseBody(body)

    # _value -> left / _value
    let denominator = self.newGeneratedVariable()
    let clause = builder.startCaseClause(divisionLocation)
    builder.variablePattern(right.location, denominator)
    let guards = builder.endClausePattern(clause)
    let body = builder.endClauseGuards(guards)
    builder.binaryOperator(divisionLocation, "/")
    # If we had bound the left hand side to a variabe we just
    # reference it, otherwise we will generate the code for the
    # numerator.
    if leftName.isSome:
      builder.variable(left.location, leftName.get)
    else:
      self.maybeBlockExpr(builder, left)
    builder.variable(right.location, denominator)
    builder.endClauseBody(body)

    builder.endCase(branches)

proc intDivision[B](self: FunctionGenerator, builder: var B, divisionLocation: SrcSpan,
    left, right: TypedExpr, op: string) =
  let how = howToDivide(left, right)
  case how.kind
  of hdReplaceWithZero: builder.intExpression(divisionLocation, zero)
  of hdEvaluateLeftAndReturnZero:
    # We first evaluate the left hand side, and ignore its return
    # value, and then we return zero directly!
    self.maybeBlockExpr(builder, left)
    builder.intExpression(divisionLocation, zero)
  of hdPlainErlangDivision:
    builder.binaryOperator(divisionLocation, op)
    self.maybeBlockExpr(builder, left)
    self.maybeBlockExpr(builder, right)
  of hdMatchOnRight:
    # If the left hand side is not a pure expression we will have
    # to evaluate it before the right hand side of the expression.
    # So we assign it to a generated variable that we will then
    # reference in the case expression's body.
    var leftName = none(string)
    if not how.isLeftHandSidePure:
      let name = self.newGeneratedVariable()
      builder.matchOperator(left.location)
      builder.variablePattern(left.location, name)
      self.maybeBlockExpr(builder, left)
      leftName = some(name)

    let cas = builder.startCase(divisionLocation)
    self.maybeBlockExpr(builder, right)
    let branches = builder.endCaseSubject(cas)

    # 0 -> 0
    block:
      let clause = builder.startCaseClause(divisionLocation)
      builder.intPattern(right.location, zero)
      let guards = builder.endClausePattern(clause)
      let body = builder.endClauseGuards(guards)
      builder.intExpression(right.location, zero)
      builder.endClauseBody(body)

    # _value -> left div _value
    let denominator = self.newGeneratedVariable()
    let clause = builder.startCaseClause(divisionLocation)
    builder.variablePattern(right.location, denominator)
    let guards = builder.endClausePattern(clause)
    let body = builder.endClauseGuards(guards)
    builder.binaryOperator(divisionLocation, op)
    if leftName.isSome:
      builder.variable(left.location, leftName.get)
    else:
      self.maybeBlockExpr(builder, left)
    builder.variable(right.location, denominator)
    builder.endClauseBody(body)

    builder.endCase(branches)

proc binaryOperator[B](self: FunctionGenerator, builder: var B, location: SrcSpan,
    operator: BinOp, left, right: TypedExpr) =
  let erlangOperator =
    case operator
    of boAnd: "andalso"
    of boOr: "orelse"
    of boLtInt, boLtFloat: "<"
    of boLtEqInt, boLtEqFloat: "=<"
    of boEq: "=:="
    of boNotEq: "/="
    of boGtInt, boGtFloat: ">"
    of boGtEqInt, boGtEqFloat: ">="
    of boAddInt, boAddFloat: "+"
    of boSubInt, boSubFloat: "-"
    of boMultInt, boMultFloat: "*"
    # Division needs some extra case, in Gleam dividing by 0 results
    # in 0; while in Erlang that's an exception.
    of boDivFloat:
      self.floatDivision(builder, location, left, right)
      return
    of boDivInt:
      self.intDivision(builder, location, left, right, "div")
      return
    of boRemainderInt:
      self.intDivision(builder, location, left, right, "rem")
      return
    # String concatenation is not a binop at all! It's just building a
    # bit array.
    of boConcatenate:
      self.stringConcatenate(builder, location, left, right)
      return
  builder.binaryOperator(location, erlangOperator)
  self.maybeBlockExpr(builder, left)
  self.maybeBlockExpr(builder, right)

# -- Bit arrays ----------------------------------------------------------------

proc bitArrayExpressionSegmentSize[B](self: FunctionGenerator, builder: var B,
    segment: TypedExprBitArraySegment) =
  ## This generates the code that will produce the size expression of a bit
  ## array segment.
  template size: untyped = segment.size
  if size.isNone:
    builder.bitArraySegmentDefaultSize()
    return
  let size2 = size.get[]
  # Sizes need some care: in Erlang, having a negative segment size
  # results in a runtime error. We can't do that in Gleam! So any
  # negative value must be turned to zero instead:
  if size2.kind == teInt:
    if size2.vInt.intValue.isNegative:
      builder.intExpression(size2.vInt.location, zero)
    else:
      builder.intExpression(size2.vInt.location, size2.vInt.intValue)
  else:
    let call = builder.startRemoteCall(size2.location, ErlangModuleName.erlang, "max")
    builder.intExpression(size2.location, zero)
    self.maybeBlockExpr(builder, size2)
    builder.endCall(call)

proc bitArrayExpressionSegment[B](self: FunctionGenerator, builder: var B,
    segment: TypedExprBitArraySegment) =
  ## This is used to print segments of a bit array expression.
  # Gleam supports the `utf8`, `utf16` and `utf32` options for all string
  # values, not only literals, while Erlang only accepts them on literals.
  # `utf8` becomes `/binary` (strings already are utf8 binaries), `utf16`
  # and `utf32` a call to `unicode:characters_to_binary`.
  let encoding =
    if segment.typ.isString and not producesLiteralString(segment.value[]):
      expressionSegmentStringEncoding(segment)
    else:
      none(ExpressionSegmentStringEncoding)
  if encoding.isSome:
    let size =
      case encoding.get.kind
      of esUtf16: 16
      of esUtf32: 32
      of esUtf8:
        # Gleam strings are utf8 encoded binaries, so we just need
        # to add the binary option and we can call it a day.
        builder.bitArraySegment(segment.location)
        self.maybeBlockExpr(builder, segment.value[])
        builder.bitArraySegmentDefaultSize()
        builder.bitArraySegmentSpecifiers([specifier(spBinary)])
        return

    builder.bitArraySegment(segment.location)

    # For utf16 and utf32 we need an explicit conversion using Erlang's
    # `unicode:characters_to_binary`. The segment value will be
    # something like this:
    # ```erl
    # unicode:characters_to_binary(<segment_value>, utf8, {utf16, big})
    # ```
    let call = builder.startRemoteCall(segment.location, ErlangModuleName.unicode,
      "characters_to_binary")
    self.maybeBlockExpr(builder, segment.value[])
    builder.atomExpression(segment.location, "utf8")
    let tupl = builder.startTuple(segment.location)
    builder.atomExpression(segment.location, "utf" & $size)
    case encoding.get.endiannes
    of enBig: builder.atomExpression(segment.location, "big")
    of enLittle: builder.atomExpression(segment.location, "little")
    builder.endTuple(tupl)
    builder.endCall(call)

    builder.bitArraySegmentDefaultSize()
    builder.bitArraySegmentSpecifiers([specifier(spBinary)])
  else:
    # If the bit array segment doesn't need any special handling we use the
    # regular printing functions to format its value and options.
    builder.bitArraySegment(segment.location)
    self.maybeBlockExpr(builder, segment.value[])
    self.bitArrayExpressionSegmentSize(builder, segment)
    self.bitArraySegmentSpecifiers(builder, segment)

# -- Guards --------------------------------------------------------------------

proc clauseGuardTupleIndex[B](self: FunctionGenerator, builder: var B, location: SrcSpan,
    tupl: TypedClauseGuard, index: uint64) =
  let call = builder.startRemoteCall(location, ErlangModuleName.erlang, "element")
  builder.intExpression(location, initBigInt(index + 1))
  self.clauseGuard(builder, tupl, initTable[string, AliasedLiteral]())
  builder.endCall(call)

proc clauseGuardStringConcatenateArgument[B](self: FunctionGenerator, builder: var B,
    guard: TypedClauseGuard, assignments: Table[string, AliasedLiteral]) =
  builder.bitArraySegment(guard.location)
  self.clauseGuard(builder, guard, assignments)
  builder.bitArraySegmentDefaultSize()
  if guardProducesLiteralString(guard):
    builder.bitArraySegmentSpecifiers([specifier(spUtf8)])
  else:
    builder.bitArraySegmentSpecifiers([specifier(spBinary)])

proc clauseGuardStringConcatenate[B](self: FunctionGenerator, builder: var B,
    location: SrcSpan, left, right: TypedClauseGuard,
    assignments: Table[string, AliasedLiteral]) =
  let bitArray = builder.startBitArray(location)
  self.clauseGuardStringConcatenateArgument(builder, left, assignments)
  self.clauseGuardStringConcatenateArgument(builder, right, assignments)
  builder.endBitArray(bitArray)

proc clauseGuard[B](self: FunctionGenerator, builder: var B, guard: TypedClauseGuard,
    variablesToAddLater: Table[string, AliasedLiteral]) =
  let assignments = variablesToAddLater
  case guard.kind
  of cgInvalid: raiseAssert "invalid guard made it to code generation"
  of cgModuleSelect: self.inlinedConstant(builder, guard.vModuleSelect.literal)
  of cgConstant: self.inlinedConstant(builder, guard.vConstant)
  of cgBlock: self.clauseGuard(builder, guard.vBlock.value[], assignments)
  of cgTupleIndex:
    template t: untyped = guard.vTupleIndex
    self.clauseGuardTupleIndex(builder, t.location, t.tupl[], t.index)
  of cgFieldAccess:
    template f: untyped = guard.vFieldAccess
    if f.index.isNone:
      raiseAssert "Unable to find index"
    self.clauseGuardTupleIndex(builder, f.container[].location.merge(f.labelLocation),
      f.container[], f.index.get + 1)
  of cgNot:
    builder.unaryOperator(guard.vNot.location, "not")
    self.clauseGuard(builder, guard.vNot.expression[], assignments)
  of cgBinaryOperator:
    template b: untyped = guard.vBinaryOperator
    let operator =
      case b.operator
      of boOr: "orelse"
      of boAnd: "andalso"
      of boEq: "=:="
      of boNotEq: "=/="
      of boGtInt, boGtFloat: ">"
      of boGtEqInt, boGtEqFloat: ">="
      of boLtInt, boLtFloat: "<"
      of boLtEqInt, boLtEqFloat: "=<"
      of boAddInt, boAddFloat: "+"
      of boSubInt, boSubFloat: "-"
      of boMultInt, boMultFloat: "*"
      of boDivFloat: "/"
      of boDivInt: "div"
      of boRemainderInt: "rem"
      of boConcatenate:
        self.clauseGuardStringConcatenate(builder, b.location, b.left[], b.right[],
          assignments)
        return
    builder.binaryOperator(b.location, operator)
    self.clauseGuard(builder, b.left[], assignments)
    self.clauseGuard(builder, b.right[], assignments)
  of cgVar:
    # Only local variables are supported and the typer ensures that all
    # ClauseGuard::Vars are local variables.
    # If we're referencing a variable introduced by an alias pattern
    # we need to replace it with its actual literal value: in the
    # generated code the variable is only defined later, so just
    # referencing its name would result in an error.
    template v: untyped = guard.vVar
    if v.name in assignments:
      let value = assignments[v.name]
      case value.kind
      of alString: builder.stringExpression(v.location, value.stringValue)
      of alInt: builder.intExpression(v.location, value.intValue)
      of alFloat: builder.floatExpression(v.location, value.floatValue.value)
    else:
      builder.variable(v.location, self.localVarName(v.definitionLocation))

# -- Records -------------------------------------------------------------------

proc records*(module: TypedModule): seq[(string, string)] =
  for customType in module.definitions.customTypes:
    if not customType.publicity.isPublic or
        customType.location.start in module.unusedDefinitionPositions:
      continue
    for constructor in customType.constructors:
      if constructor.arguments.len == 0: continue
      var fields: seq[(SrcSpan, string, Type)]
      var allLabelled = true
      for argument in constructor.arguments:
        if argument.label.isNone:
          allLabelled = false
          break
        fields.add (argument.location, argument.label.get[1], argument.typ)
      if allLabelled:
        result.add (constructor.name, recordDefinition(constructor.name, fields))

include ./erlang/pattern
