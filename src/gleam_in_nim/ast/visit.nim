## port-of: compiler-core/src/ast/visit.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2024 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/ast/visit.rs.

## AST traversal routines, which upstream took from
## [`syn::visit`](https://docs.rs/syn/latest/syn/visit/index.html).
##
## Each method of `Visit` can be overridden to customize the behaviour when
## visiting the corresponding type of AST node. By default, every method
## recursively visits the substructure of the node by using the right visitor
## method.
##
## # Example
##
## Suppose we would like to collect all function names in a module, we can do
## the following:
##
## ```nim
## type FnCollector = ref object of Visit
##   functions: seq[string]
##
## method visitTypedFunction(v: FnCollector, fun: TypedFunction) =
##   if fun.name.isSome:
##     v.functions.add fun.name.get[1]
##
##   # Use the default behaviour to visit any nested functions
##   procCall Visit(v).visitTypedFunction(fun)
##
## let collector = FnCollector()
## # This will walk the AST and collect all functions
## collector.visitTypedModule(definitions)
## ```
##
## How this differs from the Rust (decision 0011):
##
## - `Visit` is upstream a trait whose methods have default bodies; here it is
##   an object to inherit from, and each trait method is a Nim `method`.
## - Upstream each default body calls a free function of the same name
##   (`visit::visit_typed_function`), which an override calls to keep walking.
##   Here the default body is the walk, and an override calls it with
##   `procCall Visit(v).visitTypedFunction(fun)`.
## - Upstream a method for a variant takes the variant's fields one by one
##   (`visit_typed_expr_int(location, type_, value, int_value)`); here it takes
##   the object that holds them (`visitTypedExprInt(node: TypedExprInt)`).
## - `visitTypedModule` takes the module's `TypedDefinitions`, the one field
##   upstream reads: `TypedModule` comes with the `types` step.
## - Upstream a visitor may keep `&'ast` references to the nodes it met. A Nim
##   visitor that keeps a node keeps a copy.

import ../ast

type Visit* = ref object of RootObj
  ## What a visitor inherits from: every method walks on, none does anything
  ## else.

# Every method is declared before the bodies: they call each other.
method visitTypedModule*(v: Visit, definitions: TypedDefinitions) {.base.}
method visitTypedFunction*(v: Visit, fun: TypedFunction) {.base.}
method visitTypedModuleConstant*(v: Visit, constant: TypedModuleConstant) {.base.}
method visitTypedCustomType*(v: Visit, customType: TypedCustomType) {.base.}
method visitTypedTypeAlias*(v: Visit, typeAlias: TypedTypeAlias) {.base.}
method visitTypedImport*(v: Visit, `import`: TypedImport) {.base.}
method visitTypedExpr*(v: Visit, expr: TypedExpr) {.base.}
method visitTypedExprEcho*(v: Visit, node: TypedExprEcho) {.base.}
method visitTypedExprInt*(v: Visit, node: TypedExprInt) {.base.}
method visitTypedExprFloat*(v: Visit, node: TypedExprFloat) {.base.}
method visitTypedExprString*(v: Visit, node: TypedExprString) {.base.}
method visitTypedExprBlock*(v: Visit, node: TypedExprBlock) {.base.}
method visitTypedExprPipeline*(v: Visit, node: TypedExprPipeline) {.base.}
method visitTypedExprVar*(v: Visit, node: TypedExprVar) {.base.}
method visitTypedExprFn*(v: Visit, node: TypedExprFn) {.base.}
method visitTypedExprList*(v: Visit, node: TypedExprList) {.base.}
method visitTypedExprCall*(v: Visit, node: TypedExprCall) {.base.}
method visitTypedExprBinOp*(v: Visit, node: TypedExprBinOp) {.base.}
method visitTypedExprCase*(v: Visit, node: TypedExprCase) {.base.}
method visitTypedExprRecordAccess*(v: Visit, node: TypedExprRecordAccess) {.base.}
method visitTypedExprModuleSelect*(v: Visit, node: TypedExprModuleSelect) {.base.}
method visitTypedExprTuple*(v: Visit, node: TypedExprTuple) {.base.}
method visitTypedExprTupleIndex*(v: Visit, node: TypedExprTupleIndex) {.base.}
method visitTypedExprTodo*(v: Visit, node: TypedExprTodo) {.base.}
method visitTypedExprPanic*(v: Visit, node: TypedExprPanic) {.base.}
method visitTypedExprBitArray*(v: Visit, node: TypedExprBitArray) {.base.}
method visitTypedExprRecordUpdate*(v: Visit, node: TypedExprRecordUpdate) {.base.}
method visitTypedExprNegateBool*(v: Visit, node: TypedExprNegateBool) {.base.}
method visitTypedExprNegateInt*(v: Visit, node: TypedExprNegateInt) {.base.}
method visitTypedExprInvalid*(v: Visit, node: TypedExprInvalid) {.base.}
method visitTypedStatement*(v: Visit, statement: TypedStatement) {.base.}
method visitTypedAssignment*(v: Visit, assignment: TypedAssignment) {.base.}
method visitTypedUse*(v: Visit, use: TypedUse) {.base.}
method visitTypedAssert*(v: Visit, assert: TypedAssert) {.base.}
method visitTypedPipelineAssignment*(v: Visit, assignment: TypedPipelineAssignment) {.base.}
method visitTypedCallArg*(v: Visit, arg: TypedCallArg) {.base.}
method visitTypedClause*(v: Visit, clause: TypedClause) {.base.}
method visitTypedClauseGuard*(v: Visit, guard: TypedClauseGuard) {.base.}
method visitTypedClauseGuardBinOp*(v: Visit, node: ClauseGuardBinaryOperator[Type]) {.base.}
method visitTypedClauseGuardVar*(v: Visit, node: ClauseGuardVar[Type]) {.base.}
method visitTypedClauseGuardTupleIndex*(v: Visit, node: ClauseGuardTupleIndex[Type]) {.base.}
method visitTypedClauseGuardFieldAccess*(v: Visit, node: ClauseGuardFieldAccess[Type]) {.base.}
method visitTypedClauseGuardModuleSelect*(
  v: Visit, node: ClauseGuardModuleSelect[Type]
) {.base.}

method visitTypedExprBitArraySegment*(v: Visit, segment: TypedExprBitArraySegment) {.base.}
method visitTypedBitArrayOption*(v: Visit, option: BitArrayOption[TypedExpr]) {.base.}
method visitTypedPattern*(v: Visit, pattern: TypedPattern) {.base.}
method visitTypedPatternInt*(v: Visit, node: PatternInt) {.base.}
method visitTypedPatternFloat*(v: Visit, node: PatternFloat) {.base.}
method visitTypedPatternString*(v: Visit, node: PatternString) {.base.}
method visitTypedPatternVariable*(v: Visit, node: PatternVariable[Type]) {.base.}
method visitTypedPatternBitArraySize*(v: Visit, size: TypedBitArraySize) {.base.}
method visitTypedBitArraySizeInt*(v: Visit, node: BitArraySizeInt) {.base.}
method visitTypedBitArraySizeVariable*(v: Visit, node: BitArraySizeVariable[Type]) {.base.}
method visitTypedPatternAssign*(v: Visit, node: PatternAssign[Type]) {.base.}
method visitTypedPatternDiscard*(v: Visit, node: PatternDiscard[Type]) {.base.}
method visitTypedPatternList*(v: Visit, node: PatternList[Type]) {.base.}
method visitTypedPatternConstructor*(v: Visit, node: PatternConstructorFields[Type]) {.base.}
method visitTypedPatternCallArg*(v: Visit, arg: CallArg[TypedPattern]) {.base.}
method visitTypedPatternTuple*(v: Visit, node: PatternTuple[Type]) {.base.}
method visitTypedPatternBitArray*(v: Visit, node: PatternBitArray[Type]) {.base.}
method visitTypedPatternBitArrayOption*(v: Visit, option: BitArrayOption[TypedPattern]) {.base.}
method visitTypedPatternStringPrefix*(v: Visit, node: PatternStringPrefix) {.base.}
method visitTypedPatternInvalid*(v: Visit, node: PatternInvalid[Type]) {.base.}
method visitTypeAst*(v: Visit, node: TypeAst, inferredType: Option[Type]) {.base.}
method visitTypeAstConstructor*(
  v: Visit, node: TypeAstConstructor, inferredArgumentsTypes: Option[seq[Type]]
) {.base.}

method visitTypeAstFn*(
  v: Visit, node: TypeAstFn, argumentsTypes: Option[seq[Type]], returnType: Option[Type]
) {.base.}

method visitTypeAstVar*(v: Visit, node: TypeAstVar) {.base.}
method visitTypeAstTuple*(
  v: Visit, node: TypeAstTuple, elementsTypes: Option[seq[Type]]
) {.base.}

method visitTypeAstHole*(v: Visit, node: TypeAstHole, typ: Option[Type]) {.base.}
method visitTypedConstant*(v: Visit, constant: TypedConstant) {.base.}
method visitTypedConstantTodo*(v: Visit, node: ConstantTodo[Type]) {.base.}
method visitTypedConstantInt*(v: Visit, node: ConstantInt) {.base.}
method visitTypedConstantFloat*(v: Visit, node: ConstantFloat) {.base.}
method visitTypedConstantString*(v: Visit, node: ConstantString) {.base.}
method visitTypedConstantTuple*(v: Visit, node: ConstantTuple[Type]) {.base.}
method visitTypedConstantList*(v: Visit, node: ConstantList[Type]) {.base.}
method visitTypedConstantRecord*(v: Visit, node: ConstantRecord[Type]) {.base.}
method visitTypedConstantRecordUpdate*(v: Visit, node: ConstantRecordUpdate[Type]) {.base.}
method visitTypedConstantBitArray*(v: Visit, node: ConstantBitArray[Type]) {.base.}
method visitTypedConstantVar*(v: Visit, node: ConstantVar[Type]) {.base.}
method visitTypedConstantBinaryOperator*(
  v: Visit, node: ConstantBinaryOperator[Type]
) {.base.}

method visitTypedConstantInvalid*(v: Visit, node: ConstantInvalid[Type]) {.base.}

# -- Constants (upstream has these first) -------------------------------------

method visitTypedConstantInvalid*(v: Visit, node: ConstantInvalid[Type]) =
  # No further traversal needed for constant invalid
  discard

method visitTypedConstantBinaryOperator*(v: Visit, node: ConstantBinaryOperator[Type]) =
  v.visitTypedConstant(node.left[])
  v.visitTypedConstant(node.right[])

method visitTypedConstantVar*(v: Visit, node: ConstantVar[Type]) =
  # No further traversal needed for constant vars
  discard

method visitTypedConstantBitArray*(v: Visit, node: ConstantBitArray[Type]) =
  # TODO
  discard

method visitTypedConstantRecord*(v: Visit, node: ConstantRecord[Type]) =
  if node.arguments.isSome:
    for argument in node.arguments.get:
      v.visitTypedConstant(argument.value)

method visitTypedConstantRecordUpdate*(v: Visit, node: ConstantRecordUpdate[Type]) =
  v.visitTypedConstant(node.record.base[])
  for argument in node.arguments:
    v.visitTypedConstant(argument.value)

method visitTypedConstantList*(v: Visit, node: ConstantList[Type]) =
  for element in node.elements:
    v.visitTypedConstant(element)
  if node.tail.isSome:
    v.visitTypedConstant(node.tail.get[])

method visitTypedConstantTuple*(v: Visit, node: ConstantTuple[Type]) =
  for element in node.elements:
    v.visitTypedConstant(element)

method visitTypedConstantString*(v: Visit, node: ConstantString) =
  # No further traversal needed for constant strings
  discard

method visitTypedConstantFloat*(v: Visit, node: ConstantFloat) =
  # No further traversal needed for constant floats
  discard

method visitTypedConstantInt*(v: Visit, node: ConstantInt) =
  # No further traversal needed for constant ints
  discard

method visitTypedConstantTodo*(v: Visit, node: ConstantTodo[Type]) =
  # No further traversal needed for constant todos
  discard

# -- Modules and definitions ---------------------------------------------------

method visitTypedModule*(v: Visit, definitions: TypedDefinitions) =
  for `import` in definitions.imports:
    v.visitTypedImport(`import`)
  for constant in definitions.constants:
    v.visitTypedModuleConstant(constant)
  for customType in definitions.customTypes:
    v.visitTypedCustomType(customType)
  for typeAlias in definitions.typeAliases:
    v.visitTypedTypeAlias(typeAlias)
  for function in definitions.functions:
    v.visitTypedFunction(function)

method visitTypedFunction*(v: Visit, fun: TypedFunction) =
  for argument in fun.arguments:
    if argument.annotation.isSome:
      v.visitTypeAst(argument.annotation.get, some(argument.typ))
  if fun.returnAnnotation.isSome:
    v.visitTypeAst(fun.returnAnnotation.get, some(fun.returnType))
  for statement in fun.body:
    v.visitTypedStatement(statement)

# -- Type annotations ------------------------------------------------------------

method visitTypeAst*(v: Visit, node: TypeAst, inferredType: Option[Type]) =
  case node.kind
  of tyConstructor:
    v.visitTypeAstConstructor(
      node.vConstructor,
      if inferredType.isSome: inferredType.get.constructorTypes else: none(seq[Type]),
    )
  of tyFn:
    let types =
      if inferredType.isSome:
        inferredType.get.fnTypes
      else:
        none((seq[Type], Type))
    if types.isSome:
      v.visitTypeAstFn(node.vFn, some(types.get[0]), some(types.get[1]))
    else:
      v.visitTypeAstFn(node.vFn, none(seq[Type]), none(Type))
  of tyVar:
    v.visitTypeAstVar(node.vVar)
  of tyTuple:
    let elementsTypes =
      if inferredType.isSome and inferredType.get.kind == tpTuple:
        some(inferredType.get.vTuple.elements)
      else:
        none(seq[Type])
    v.visitTypeAstTuple(node.vTuple, elementsTypes)
  of tyHole:
    v.visitTypeAstHole(node.vHole, inferredType)

func nth(types: Option[seq[Type]], index: int): Option[Type] =
  ## Not upstream: its `types.as_ref().and_then(|types| types.get(i)).cloned()`.
  if types.isSome and index < types.get.len:
    some(types.get[index])
  else:
    none(Type)

method visitTypeAstConstructor*(
    v: Visit, node: TypeAstConstructor, inferredArgumentsTypes: Option[seq[Type]]
) =
  for i, argument in node.arguments:
    v.visitTypeAst(argument, inferredArgumentsTypes.nth(i))

method visitTypeAstFn*(
    v: Visit, node: TypeAstFn, argumentsTypes: Option[seq[Type]], returnType: Option[Type]
) =
  for i, argument in node.arguments:
    v.visitTypeAst(argument, argumentsTypes.nth(i))
  v.visitTypeAst(node.returns[], returnType)

method visitTypeAstVar*(v: Visit, node: TypeAstVar) =
  # No further traversal needed for variables
  discard

method visitTypeAstTuple*(v: Visit, node: TypeAstTuple, elementsTypes: Option[seq[Type]]) =
  for i, element in node.elements:
    v.visitTypeAst(element, elementsTypes.nth(i))

method visitTypeAstHole*(v: Visit, node: TypeAstHole, typ: Option[Type]) =
  # No further traversal needed for holes
  discard

method visitTypedModuleConstant*(v: Visit, constant: TypedModuleConstant) =
  if constant.annotation.isSome:
    v.visitTypeAst(constant.annotation.get, some(constant.typ))
  v.visitTypedConstant(constant.value[])

method visitTypedConstant*(v: Visit, constant: TypedConstant) =
  case constant.kind
  of coTodo: v.visitTypedConstantTodo(constant.vTodo)
  of coInt: v.visitTypedConstantInt(constant.vInt)
  of coFloat: v.visitTypedConstantFloat(constant.vFloat)
  of coString: v.visitTypedConstantString(constant.vString)
  of coTuple: v.visitTypedConstantTuple(constant.vTuple)
  of coList: v.visitTypedConstantList(constant.vList)
  of coRecord: v.visitTypedConstantRecord(constant.vRecord)
  of coRecordUpdate: v.visitTypedConstantRecordUpdate(constant.vRecordUpdate)
  of coBitArray: v.visitTypedConstantBitArray(constant.vBitArray)
  of coVar: v.visitTypedConstantVar(constant.vVar)
  of coBinaryOperator: v.visitTypedConstantBinaryOperator(constant.vBinaryOperator)
  of coInvalid: v.visitTypedConstantInvalid(constant.vInvalid)

method visitTypedCustomType*(v: Visit, customType: TypedCustomType) =
  for record in customType.constructors:
    for argument in record.arguments:
      v.visitTypeAst(argument.ast, some(argument.typ))

method visitTypedTypeAlias*(v: Visit, typeAlias: TypedTypeAlias) =
  v.visitTypeAst(typeAlias.typeAst, some(typeAlias.typ))

method visitTypedImport*(v: Visit, `import`: TypedImport) =
  discard

# -- Expressions -------------------------------------------------------------------

method visitTypedExpr*(v: Visit, expr: TypedExpr) =
  case expr.kind
  of teInt: v.visitTypedExprInt(expr.vInt)
  of teFloat: v.visitTypedExprFloat(expr.vFloat)
  of teString: v.visitTypedExprString(expr.vString)
  of teBlock: v.visitTypedExprBlock(expr.vBlock)
  of tePipeline: v.visitTypedExprPipeline(expr.vPipeline)
  of teVar: v.visitTypedExprVar(expr.vVar)
  of teFn: v.visitTypedExprFn(expr.vFn)
  of teList: v.visitTypedExprList(expr.vList)
  of teCall: v.visitTypedExprCall(expr.vCall)
  of teBinOp: v.visitTypedExprBinOp(expr.vBinOp)
  of teCase: v.visitTypedExprCase(expr.vCase)
  of teRecordAccess: v.visitTypedExprRecordAccess(expr.vRecordAccess)
  of teModuleSelect: v.visitTypedExprModuleSelect(expr.vModuleSelect)
  of teTuple: v.visitTypedExprTuple(expr.vTuple)
  of teTupleIndex: v.visitTypedExprTupleIndex(expr.vTupleIndex)
  of teTodo: v.visitTypedExprTodo(expr.vTodo)
  of tePanic: v.visitTypedExprPanic(expr.vPanic)
  of teBitArray: v.visitTypedExprBitArray(expr.vBitArray)
  of teRecordUpdate: v.visitTypedExprRecordUpdate(expr.vRecordUpdate)
  of teNegateBool: v.visitTypedExprNegateBool(expr.vNegateBool)
  of teNegateInt: v.visitTypedExprNegateInt(expr.vNegateInt)
  of teInvalid: v.visitTypedExprInvalid(expr.vInvalid)
  of teEcho: v.visitTypedExprEcho(expr.vEcho)
  of tePositionalAccess: discard

method visitTypedExprInt*(v: Visit, node: TypedExprInt) =
  discard

method visitTypedExprFloat*(v: Visit, node: TypedExprFloat) =
  discard

method visitTypedExprString*(v: Visit, node: TypedExprString) =
  discard

method visitTypedExprBlock*(v: Visit, node: TypedExprBlock) =
  for statement in node.statements:
    v.visitTypedStatement(statement)

method visitTypedExprPipeline*(v: Visit, node: TypedExprPipeline) =
  v.visitTypedPipelineAssignment(node.firstValue)
  for assignment in node.assignments:
    v.visitTypedPipelineAssignment(assignment[0])

  v.visitTypedExpr(node.final[])

method visitTypedPipelineAssignment*(v: Visit, assignment: TypedPipelineAssignment) =
  v.visitTypedExpr(assignment.value[])

method visitTypedExprVar*(v: Visit, node: TypedExprVar) =
  discard

method visitTypedExprFn*(v: Visit, node: TypedExprFn) =
  for argument in node.arguments:
    if argument.annotation.isSome:
      v.visitTypeAst(argument.annotation.get, some(argument.typ))

  if node.returnAnnotation.isSome:
    let types = node.typ.fnTypes
    v.visitTypeAst(
      node.returnAnnotation.get, if types.isSome: some(types.get[1]) else: none(Type)
    )

  for statement in node.body:
    v.visitTypedStatement(statement)

method visitTypedExprList*(v: Visit, node: TypedExprList) =
  for element in node.elements:
    v.visitTypedExpr(element)

  if node.tail.isSome:
    v.visitTypedExpr(node.tail.get[])

method visitTypedExprCall*(v: Visit, node: TypedExprCall) =
  v.visitTypedExpr(node.fun[])
  for argument in node.arguments:
    v.visitTypedCallArg(argument)

method visitTypedExprBinOp*(v: Visit, node: TypedExprBinOp) =
  v.visitTypedExpr(node.left[])
  v.visitTypedExpr(node.right[])

method visitTypedExprCase*(v: Visit, node: TypedExprCase) =
  for subject in node.subjects:
    v.visitTypedExpr(subject)

  for clause in node.clauses:
    v.visitTypedClause(clause)

method visitTypedExprRecordAccess*(v: Visit, node: TypedExprRecordAccess) =
  v.visitTypedExpr(node.record[])

method visitTypedExprModuleSelect*(v: Visit, node: TypedExprModuleSelect) =
  discard

method visitTypedExprTuple*(v: Visit, node: TypedExprTuple) =
  for element in node.elements:
    v.visitTypedExpr(element)

method visitTypedExprTupleIndex*(v: Visit, node: TypedExprTupleIndex) =
  v.visitTypedExpr(node.tupl[])

method visitTypedExprTodo*(v: Visit, node: TypedExprTodo) =
  if node.message.isSome:
    v.visitTypedExpr(node.message.get[])

method visitTypedExprEcho*(v: Visit, node: TypedExprEcho) =
  if node.expression.isSome:
    v.visitTypedExpr(node.expression.get[])
  if node.message.isSome:
    v.visitTypedExpr(node.message.get[])

method visitTypedExprPanic*(v: Visit, node: TypedExprPanic) =
  if node.message.isSome:
    v.visitTypedExpr(node.message.get[])

method visitTypedExprBitArray*(v: Visit, node: TypedExprBitArray) =
  for segment in node.segments:
    v.visitTypedExprBitArraySegment(segment)

method visitTypedExprRecordUpdate*(v: Visit, node: TypedExprRecordUpdate) =
  v.visitTypedExpr(node.constructor[])
  v.visitTypedExpr(node.updatedRecord[])
  for argument in node.arguments:
    v.visitTypedCallArg(argument)

method visitTypedExprNegateBool*(v: Visit, node: TypedExprNegateBool) =
  v.visitTypedExpr(node.value[])

method visitTypedExprNegateInt*(v: Visit, node: TypedExprNegateInt) =
  v.visitTypedExpr(node.value[])

# -- Statements --------------------------------------------------------------------

method visitTypedStatement*(v: Visit, statement: TypedStatement) =
  case statement.kind
  of stExpression: v.visitTypedExpr(statement.vExpression)
  of stAssignment: v.visitTypedAssignment(statement.vAssignment[])
  of stUse: v.visitTypedUse(statement.vUse)
  of stAssert: v.visitTypedAssert(statement.vAssert)

method visitTypedAssignment*(v: Visit, assignment: TypedAssignment) =
  if assignment.annotation.isSome:
    v.visitTypeAst(assignment.annotation.get, some(assignment.typ))
  v.visitTypedExpr(assignment.value)
  v.visitTypedPattern(assignment.pattern)

method visitTypedUse*(v: Visit, use: TypedUse) =
  v.visitTypedExpr(use.call[])
  # TODO: We should also visit the typed patterns!!

method visitTypedAssert*(v: Visit, assert: TypedAssert) =
  v.visitTypedExpr(assert.value)
  if assert.message.isSome:
    v.visitTypedExpr(assert.message.get)

method visitTypedCallArg*(v: Visit, arg: TypedCallArg) =
  v.visitTypedExpr(arg.value)

# -- Clauses and guards ------------------------------------------------------------

method visitTypedClause*(v: Visit, clause: TypedClause) =
  for pattern in clause.pattern:
    v.visitTypedPattern(pattern)
  for patterns in clause.alternativePatterns:
    for pattern in patterns:
      v.visitTypedPattern(pattern)
  if clause.guard.isSome:
    v.visitTypedClauseGuard(clause.guard.get)
  v.visitTypedExpr(clause.then)

method visitTypedClauseGuard*(v: Visit, guard: TypedClauseGuard) =
  case guard.kind
  of cgBinaryOperator: v.visitTypedClauseGuardBinOp(guard.vBinaryOperator)
  of cgBlock: v.visitTypedClauseGuard(guard.vBlock.value[])
  of cgNot: v.visitTypedClauseGuard(guard.vNot.expression[])
  of cgVar: v.visitTypedClauseGuardVar(guard.vVar)
  of cgTupleIndex: v.visitTypedClauseGuardTupleIndex(guard.vTupleIndex)
  of cgFieldAccess: v.visitTypedClauseGuardFieldAccess(guard.vFieldAccess)
  of cgModuleSelect: v.visitTypedClauseGuardModuleSelect(guard.vModuleSelect)
  of cgConstant: v.visitTypedConstant(guard.vConstant)
  of cgInvalid: discard

method visitTypedClauseGuardBinOp*(v: Visit, node: ClauseGuardBinaryOperator[Type]) =
  v.visitTypedClauseGuard(node.left[])
  v.visitTypedClauseGuard(node.right[])

method visitTypedClauseGuardVar*(v: Visit, node: ClauseGuardVar[Type]) =
  discard

method visitTypedClauseGuardTupleIndex*(v: Visit, node: ClauseGuardTupleIndex[Type]) =
  v.visitTypedClauseGuard(node.tupl[])

method visitTypedClauseGuardFieldAccess*(v: Visit, node: ClauseGuardFieldAccess[Type]) =
  v.visitTypedClauseGuard(node.container[])

method visitTypedClauseGuardModuleSelect*(v: Visit, node: ClauseGuardModuleSelect[Type]) =
  discard

# -- Bit arrays ------------------------------------------------------------------------

method visitTypedExprBitArraySegment*(v: Visit, segment: TypedExprBitArraySegment) =
  v.visitTypedExpr(segment.value[])
  for option in segment.options:
    v.visitTypedBitArrayOption(option)

method visitTypedBitArrayOption*(v: Visit, option: BitArrayOption[TypedExpr]) =
  case option.kind
  of baBytes, baInt, baFloat, baBits, baUtf8, baUtf16, baUtf32, baUtf8Codepoint,
      baUtf16Codepoint, baUtf32Codepoint, baSigned, baUnsigned, baBig, baLittle, baNative:
    discard # TODO
  of baSize:
    v.visitTypedExpr(option.vSize.value[])
  of baUnit:
    discard # TODO

# -- Patterns --------------------------------------------------------------------------

method visitTypedPattern*(v: Visit, pattern: TypedPattern) =
  case pattern.kind
  of paInt: v.visitTypedPatternInt(pattern.vInt)
  of paFloat: v.visitTypedPatternFloat(pattern.vFloat)
  of paString: v.visitTypedPatternString(pattern.vString)
  of paVariable: v.visitTypedPatternVariable(pattern.vVariable)
  of paBitArraySize: v.visitTypedPatternBitArraySize(pattern.vBitArraySize)
  of paAssign: v.visitTypedPatternAssign(pattern.vAssign)
  of paDiscard: v.visitTypedPatternDiscard(pattern.vDiscard)
  of paList: v.visitTypedPatternList(pattern.vList)
  of paConstructor: v.visitTypedPatternConstructor(pattern.vConstructor)
  of paTuple: v.visitTypedPatternTuple(pattern.vTuple)
  of paBitArray: v.visitTypedPatternBitArray(pattern.vBitArray)
  of paStringPrefix: v.visitTypedPatternStringPrefix(pattern.vStringPrefix)
  of paInvalid: v.visitTypedPatternInvalid(pattern.vInvalid)

method visitTypedPatternInt*(v: Visit, node: PatternInt) =
  discard

method visitTypedPatternFloat*(v: Visit, node: PatternFloat) =
  discard

method visitTypedPatternString*(v: Visit, node: PatternString) =
  discard

method visitTypedPatternVariable*(v: Visit, node: PatternVariable[Type]) =
  discard

method visitTypedPatternBitArraySize*(v: Visit, size: TypedBitArraySize) =
  case size.kind
  of bsInt:
    v.visitTypedBitArraySizeInt(size.vInt)
  of bsVariable:
    v.visitTypedBitArraySizeVariable(size.vVariable)
  of bsBinaryOperator:
    v.visitTypedPatternBitArraySize(size.vBinaryOperator.left[])
    v.visitTypedPatternBitArraySize(size.vBinaryOperator.right[])
  of bsBlock:
    v.visitTypedPatternBitArraySize(size.vBlock.inner[])

method visitTypedBitArraySizeInt*(v: Visit, node: BitArraySizeInt) =
  discard

method visitTypedBitArraySizeVariable*(v: Visit, node: BitArraySizeVariable[Type]) =
  discard

method visitTypedPatternAssign*(v: Visit, node: PatternAssign[Type]) =
  v.visitTypedPattern(node.pattern[])

method visitTypedPatternDiscard*(v: Visit, node: PatternDiscard[Type]) =
  discard

method visitTypedPatternList*(v: Visit, node: PatternList[Type]) =
  for element in node.elements:
    v.visitTypedPattern(element)
  if node.tail.isSome:
    v.visitTypedPattern(node.tail.get.pattern)

method visitTypedPatternConstructor*(v: Visit, node: PatternConstructorFields[Type]) =
  for argument in node.arguments:
    v.visitTypedPatternCallArg(argument)

method visitTypedPatternCallArg*(v: Visit, arg: CallArg[TypedPattern]) =
  v.visitTypedPattern(arg.value)

method visitTypedPatternTuple*(v: Visit, node: PatternTuple[Type]) =
  for element in node.elements:
    v.visitTypedPattern(element)

method visitTypedPatternBitArray*(v: Visit, node: PatternBitArray[Type]) =
  for segment in node.segments:
    v.visitTypedPattern(segment.value[])
    for option in segment.options:
      v.visitTypedPatternBitArrayOption(option)

method visitTypedPatternBitArrayOption*(v: Visit, option: BitArrayOption[TypedPattern]) =
  case option.kind
  of baBytes, baInt, baFloat, baBits, baUtf8, baUtf16, baUtf32, baUtf8Codepoint,
      baUtf16Codepoint, baUtf32Codepoint, baSigned, baUnsigned, baBig, baLittle, baNative:
    discard # TODO
  of baSize:
    v.visitTypedPattern(option.vSize.value[])
  of baUnit:
    discard # TODO

method visitTypedPatternStringPrefix*(v: Visit, node: PatternStringPrefix) =
  discard

method visitTypedPatternInvalid*(v: Visit, node: PatternInvalid[Type]) =
  discard

method visitTypedExprInvalid*(v: Visit, node: TypedExprInvalid) =
  discard
