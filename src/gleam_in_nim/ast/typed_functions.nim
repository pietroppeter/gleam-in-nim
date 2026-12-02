## port-part-of: compiler-core/src/ast/typed.rs
## (`impl TypedExpr`, without `find_node` and `find_statement`, which wait for the language server)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/ast/typed.rs.

## What upstream implements for `TypedExpr`, in upstream order. The types are
## in `ast/typed.nim`; this file is included by `ast.nim` at its end, after
## the functions of statements, patterns and clauses that it calls.
##
## Upstream's `match` lists every variant where a function answers `false` or
## `None`, so that a new variant does not compile until someone decides. Here
## those are an `else`: with one object per variant, most of these functions
## are an `if` on the `kind`.

func isRecordLiteral*(self: TypedExpr): bool
func calledFunctionPurity*(self: TypedExpr): Purity

func isPrintln*(self: TypedExpr): bool =
  if self.kind != teCall or self.vCall.arguments.len != 1:
    return false
  let fun = self.vCall.fun[]
  fun.kind == teModuleSelect and fun.vModuleSelect.label == "println" and
    fun.vModuleSelect.moduleName == "gleam/io"

func isNonZeroCompileTimeNumber*(self: TypedExpr): bool =
  case self.kind
  of teInt:
    self.vInt.intValue != initBigInt(0)
  of teFloat:
    self.vFloat.floatValue.value != 0.0
  else:
    false

func isZeroCompileTimeNumber*(self: TypedExpr): bool =
  case self.kind
  of teInt:
    self.vInt.intValue == initBigInt(0)
  of teFloat:
    self.vFloat.floatValue.value == 0.0
  else:
    false

func location*(self: TypedExpr): SrcSpan =
  case self.kind
  of teFn: self.vFn.location
  of teInt: self.vInt.location
  of teVar: self.vVar.location
  of teTodo: self.vTodo.location
  of teEcho: self.vEcho.location
  of teCase: self.vCase.location
  of teCall: self.vCall.location
  of teList: self.vList.location
  of teFloat: self.vFloat.location
  of teBinOp: self.vBinOp.location
  of teTuple: self.vTuple.location
  of tePanic: self.vPanic.location
  of teBlock: self.vBlock.location
  of teString: self.vString.location
  of teNegateBool: self.vNegateBool.location
  of teNegateInt: self.vNegateInt.location
  of tePipeline: self.vPipeline.location
  of teBitArray: self.vBitArray.location
  of teTupleIndex: self.vTupleIndex.location
  of teModuleSelect: self.vModuleSelect.location
  of teRecordAccess: self.vRecordAccess.location
  of tePositionalAccess: self.vPositionalAccess.location
  of teRecordUpdate: self.vRecordUpdate.location
  of teInvalid: self.vInvalid.location

func typeDefiningLocation*(self: TypedExpr): SrcSpan =
  case self.kind
  of teBlock:
    self.vBlock.statements[^1].location
  else:
    self.location

func definitionLocation*(self: TypedExpr): Option[DefinitionLocation] =
  case self.kind
  of teFn, teInt, teList, teCall, teCase, teTodo, teEcho, tePanic, teBinOp, teFloat,
      teTuple, teNegateBool, teNegateInt, teString, teBlock, tePipeline, teBitArray,
      teTupleIndex, teRecordAccess, tePositionalAccess, teInvalid:
    none(DefinitionLocation)
  of teRecordUpdate:
    # TODO: test
    # TODO: definition
    none(DefinitionLocation)
  of teModuleSelect:
    # TODO: test
    some(
      DefinitionLocation(
        module: some(self.vModuleSelect.moduleName),
        span: self.vModuleSelect.constructor.location,
      )
    )
  of teVar:
    # TODO: test
    some(self.vVar.constructor.definitionLocation)

func typ*(self: TypedExpr): Type =
  case self.kind
  of teNegateBool: boolType()
  of teNegateInt: self.vNegateInt.value[].typ
  of teVar: self.vVar.constructor.typ
  of teFn: self.vFn.typ
  of teInt: self.vInt.typ
  of teTodo: self.vTodo.typ
  of teEcho: self.vEcho.typ
  of teCase: self.vCase.typ
  of teList: self.vList.typ
  of teCall: self.vCall.typ
  of teFloat: self.vFloat.typ
  of tePanic: self.vPanic.typ
  of teBinOp: self.vBinOp.typ
  of teTuple: self.vTuple.typ
  of teString: self.vString.typ
  of teBitArray: self.vBitArray.typ
  of teTupleIndex: self.vTupleIndex.typ
  of teModuleSelect: self.vModuleSelect.typ
  of teRecordAccess: self.vRecordAccess.typ
  of tePositionalAccess: self.vPositionalAccess.typ
  of teRecordUpdate: self.vRecordUpdate.typ
  of teInvalid: self.vInvalid.typ
  of tePipeline: self.vPipeline.final[].typ
  of teBlock: self.vBlock.statements[^1].typ

func isLiteral*(self: TypedExpr): bool =
  case self.kind
  of teInt, teFloat, teString:
    true
  of teList:
    for value in self.vList.elements:
      if not value.isLiteral:
        return false
    true
  of teTuple:
    for value in self.vTuple.elements:
      if not value.isLiteral:
        return false
    true
  of teBitArray:
    for segment in self.vBitArray.segments:
      if not segment.value[].isLiteral:
        return false
    true
  of teCall:
    # Calls are literals if they are records and all the arguemnts are also literals.
    if not self.vCall.fun[].isRecordLiteral:
      return false
    for argument in self.vCall.arguments:
      if not argument.value.isLiteral:
        return false
    true
  of teVar:
    # Variables are literals if they are record constructors that take no arguments.
    self.vVar.constructor.variant.kind == vcRecord and
      self.vVar.constructor.variant.vRecord.arity == 0
  else:
    false

func isKnownBool*(self: TypedExpr): bool =
  if self.kind == teBinOp and self.vBinOp.operator.isBoolOperator:
    self.vBinOp.left[].isKnownBool and self.vBinOp.right[].isKnownBool
  elif self.kind == teNegateBool:
    self.vNegateBool.value[].isKnownBool
  else:
    self.isLiteral

func isLiteralString*(self: TypedExpr): bool =
  self.kind == teString

func isVar*(self: TypedExpr): bool =
  ## Returns `true` if the typed expr is `Var`.
  self.kind == teVar

func getDocumentation*(self: TypedExpr): Option[string] =
  case self.kind
  of teVar: self.vVar.constructor.getDocumentation
  of teModuleSelect: self.vModuleSelect.constructor.getDocumentation
  of teRecordAccess: self.vRecordAccess.documentation
  else: none(string)

func isCase*(self: TypedExpr): bool =
  ## Returns `true` if the typed expr is `Case`.
  self.kind == teCase

func isPipeline*(self: TypedExpr): bool =
  ## Returns `true` if the typed expr is `Pipeline`.
  self.kind == tePipeline

func isPureValueConstructor*(self: TypedExpr): bool =
  ## Returns true if this function is guaranteed to not have any side
  ## effects.
  case self.kind
  of teInt, teFloat, teString, teList, teTuple, teBitArray, teVar, teBinOp,
      teRecordAccess, tePositionalAccess, teTupleIndex, teRecordUpdate, teFn:
    true
  of teNegateBool:
    self.vNegateBool.value[].isPureValueConstructor
  of teNegateInt:
    self.vNegateInt.value[].isPureValueConstructor
  of teModuleSelect:
    # Just selecting a value from a module never has any effects. The
    # selected thing might be a function but it has no side effects as
    # long as it's not called!
    true
  of tePipeline:
    # A pipeline is a pure value constructor if all of its steps are
    # pure.
    if not self.vPipeline.firstValue.value[].isPureValueConstructor:
      return false
    for assignment in self.vPipeline.assignments:
      if not assignment[0].value[].isPureValueConstructor:
        return false
    self.vPipeline.final[].isPureValueConstructor
  of teCall:
    # A function is a pure value constructor if it is a record builder,
    # or the called function is understood to be pure. Also all of its
    # arguments must be pure value constructors!
    if not (self.vCall.fun[].isRecordLiteral or self.vCall.fun[].calledFunctionPurity.isPure):
      return false
    for argument in self.vCall.arguments:
      if not argument.value.isPureValueConstructor:
        return false
    true
  of teBlock:
    # A block is pure if all the statements it's made of are pure.
    # For example `{ True 1 }`
    for statement in self.vBlock.statements:
      if not statement.isPureValueConstructor:
        return false
    true
  of teCase:
    # A case is pure if its subject and all its branches are.
    # For example:
    # ```gleam
    # case 1 + 1 {
    #   0 -> 1
    #   _ -> 2
    # }
    # ```
    for subject in self.vCase.subjects:
      if not subject.isPureValueConstructor:
        return false
    for clause in self.vCase.clauses:
      if not clause.then.isPureValueConstructor:
        return false
    true
  of teTodo, tePanic, teEcho, teInvalid:
    # `panic`, `todo`, and placeholders are never considered pure value
    # constructors, we don't want to raise a warning for an unused
    # value if it's one of those.
    false

func calledFunctionPurity*(self: TypedExpr): Purity =
  ## Returns the purity of the left hand side of a function call. For example:
  ##
  ## ```gleam
  ## io.println("Hello, world!")
  ## ```
  ##
  ## Here, the left hand side is `io.println`, which is an impure function,
  ## so we would return `Purity::Impure`.
  ##
  ## This does not check whether an expression is pure on its own; for that
  ## see `is_pure_value_constructor`.
  case self.kind
  of teVar:
    self.vVar.constructor.calledFunctionPurity
  of teModuleSelect:
    self.vModuleSelect.constructor.calledFunctionPurity
  of teFn:
    self.vFn.purity
  of teBlock, tePipeline, teCall, teCase, teRecordAccess, teTupleIndex, teEcho:
    # While we can infer the purity of some of these expressions, such
    # as `Case`, in this example:
    #  ```gleam
    # case x {
    #   True -> io.println
    #   False -> function.identity
    # }("Hello")
    # ```
    #
    # This kind of code is rare in real Gleam applications, and as this
    # system is just used for warnings, it is unlikely that supporting
    # them will provide any significant benefit to developer experience,
    # so we just return `Unknown` for simplicity.
    puUnknown
  of teInt, teFloat, teString, teList, teBinOp, teTuple, teTodo, tePanic, teBitArray,
      teRecordUpdate, teNegateBool, teNegateInt, tePositionalAccess, teInvalid:
    # The following expressions are all invalid on the left hand side
    # of a call expression: `10()` is not valid Gleam. Therefore, we
    # don't really care about any of these as they shouldn't appear in
    # well typed Gleam code, and so we can just return `Unknown`.
    puUnknown

func isRecordLiteral*(self: TypedExpr): bool =
  ## Returns true if the value is a literal record builder like
  ## `Wibble(1, 2)`, `module.Wobble("a")`
  case self.kind
  of teCall:
    self.vCall.fun[].isRecordLiteral
  of teVar:
    self.vVar.constructor.variant.isRecord
  of teModuleSelect:
    self.vModuleSelect.constructor.kind == mvRecord
  else:
    false

func isRecordConstructorFunction*(self: TypedExpr): bool =
  ## Returns true if the expression is a record constructor function/record constructor
  ## with non-zero arity.
  if self.kind == teVar and self.vVar.constructor.variant.kind == vcRecord:
    self.vVar.constructor.variant.vRecord.arity > 0
  elif self.kind == teModuleSelect and self.vModuleSelect.constructor.kind == mvRecord:
    self.vModuleSelect.constructor.vRecord.arity > 0
  else:
    false

func moduleFunctionName*(self: TypedExpr): Option[(string, string)] =
  ## Returns the name of the module and the function, if this is a well-defined (named)
  ## function.
  if self.kind == teVar and self.vVar.constructor.variant.kind == vcModuleFn:
    let function = self.vVar.constructor.variant.vModuleFn
    some((function.module, function.name))
  elif self.kind == teModuleSelect and self.vModuleSelect.constructor.kind == mvFn:
    let function = self.vModuleSelect.constructor.vFn
    some((function.module, function.name))
  else:
    none((string, string))

func recordConstructorVariantName*(self: TypedExpr): Option[string] =
  ## If this expression is a record constructor function with non-zero
  ## arity, returns the name of the variant it constructs.
  if self.kind == teVar and self.vVar.constructor.variant.kind == vcRecord and
      self.vVar.constructor.variant.vRecord.arity > 0:
    some(self.vVar.constructor.variant.vRecord.name)
  elif self.kind == teModuleSelect and self.vModuleSelect.constructor.kind == mvRecord and
      self.vModuleSelect.constructor.vRecord.arity > 0:
    some(self.vModuleSelect.constructor.vRecord.name)
  else:
    none(string)

func variantIndex*(self: TypedExpr): Option[int] =
  ## If the given expression is a literal record builder, this will return
  ## index of the variant being built.
  if self.kind == teCall:
    self.vCall.fun[].variantIndex
  elif self.kind == teVar and self.vVar.constructor.variant.kind == vcRecord:
    some(self.vVar.constructor.variant.vRecord.variantIndex)
  elif self.kind == teModuleSelect and self.vModuleSelect.constructor.kind == mvRecord:
    some(self.vModuleSelect.constructor.vRecord.variantIndex)
  else:
    none(int)

func recordConstructorArity*(self: TypedExpr): Option[int] =
  ## If `self` is a record constructor, returns the number of arguments it
  ## needs to be called. Otherwise, returns `None`.
  if self.kind == teCall:
    self.vCall.fun[].recordConstructorArity
  elif self.kind == teVar and self.vVar.constructor.variant.kind == vcRecord:
    some(self.vVar.constructor.variant.vRecord.arity)
  elif self.kind == teModuleSelect and self.vModuleSelect.constructor.kind == mvRecord:
    some(self.vModuleSelect.constructor.vRecord.arity)
  else:
    none(int)

func varConstructor*(self: TypedExpr): Option[(ValueConstructor, string)] =
  if self.kind == teVar:
    some((self.vVar.constructor, self.vVar.name))
  else:
    none((ValueConstructor, string))

func isPanic*(self: TypedExpr): bool =
  self.kind == tePanic

func callArguments*(self: TypedExpr): Option[seq[TypedCallArg]] =
  if self.kind == teCall:
    some(self.vCall.arguments)
  else:
    none(seq[TypedCallArg])

func fnExpressionBody*(self: TypedExpr): Option[seq[TypedStatement]] =
  if self.kind == teFn:
    some(self.vFn.body)
  else:
    none(seq[TypedStatement])

func lastLocation*(self: TypedExpr): SrcSpan =
  ## If the expression is a fn or a block then returns the location of its
  ## last element, otherwise it returns the location of the whole expression.
  case self.kind
  of teBlock:
    self.vBlock.statements[^1].lastLocation
  of teFn:
    self.vFn.body[^1].lastLocation
  else:
    self.location

func fieldMap*(self: TypedExpr): Option[FieldMap] =
  case self.kind
  of teVar:
    self.vVar.constructor.fieldMap
  of teModuleSelect:
    let constructor = self.vModuleSelect.constructor
    case constructor.kind
    of mvRecord: constructor.vRecord.fieldMap
    of mvFn: constructor.vFn.fieldMap
    of mvConstant: none(FieldMap)
  else:
    none(FieldMap)

func isInvalid*(self: TypedExpr): bool =
  self.kind == teInvalid

func todoKindsAreEqual(one, other: TodoKind): bool =
  ## Not upstream: its derived `==` on `TodoKind`.
  one.kind == other.kind and (
    one.kind != tdEmptyFunction or
    one.vEmptyFunction.functionLocation == other.vEmptyFunction.functionLocation
  )

func syntacticallyEq*(self, other: TypedExpr): bool =
  ## Checks that two expressions are written in the same (ignoring
  ## whitespace).
  ##
  ## This is useful for the language server to know when it is possible to
  ## merge two blocks of code together because they are the same.
  ## Simply checking for equality of the AST nodes wouldn't work as those
  ## also contain the source location (meaning that two expression that look
  ## the same but are in different places would be considered different)!
  if self.kind != other.kind:
    return false
  case self.kind
  of teInt:
    self.vInt.intValue == other.vInt.intValue
  of teFloat:
    self.vFloat.floatValue == other.vFloat.floatValue
  of teString:
    self.vString.value == other.vString.value
  of teBlock:
    pairwiseAll(self.vBlock.statements, other.vBlock.statements, one.syntacticallyEq(other))
  of teList:
    let tailsAreEqual =
      optionsAre(self.vList.tail, other.vList.tail, one[].syntacticallyEq(other[]))
    tailsAreEqual and
      pairwiseAll(self.vList.elements, other.vList.elements, one.syntacticallyEq(other))
  of teVar:
    self.vVar.name == other.vVar.name
  of teFn:
    let argumentsAreEqual = pairwiseAll(
      self.vFn.arguments, other.vFn.arguments, one.getVariableName == other.getVariableName
    )
    let bodiesAreEqual =
      pairwiseAll(self.vFn.body, other.vFn.body, one.syntacticallyEq(other))
    argumentsAreEqual and bodiesAreEqual
  of tePipeline:
    self.vPipeline.firstValue.value[].syntacticallyEq(other.vPipeline.firstValue.value[]) and
      pairwiseAll(
        self.vPipeline.assignments,
        other.vPipeline.assignments,
        one[0].value[].syntacticallyEq(other[0].value[]),
      ) and self.vPipeline.final[].syntacticallyEq(other.vPipeline.final[])
  of teCall:
    self.vCall.fun[].syntacticallyEq(other.vCall.fun[]) and
      pairwiseAll(
        self.vCall.arguments,
        other.vCall.arguments,
        one.label == other.label and one.value.syntacticallyEq(other.value),
      )
  of teBinOp:
    self.vBinOp.operator == other.vBinOp.operator and
      self.vBinOp.left[].syntacticallyEq(other.vBinOp.left[]) and
      self.vBinOp.right[].syntacticallyEq(other.vBinOp.right[])
  of teCase:
    pairwiseAll(self.vCase.subjects, other.vCase.subjects, one.syntacticallyEq(other)) and
      pairwiseAll(self.vCase.clauses, other.vCase.clauses, one.syntacticallyEq(other))
  of teRecordAccess:
    self.vRecordAccess.label == other.vRecordAccess.label and
      self.vRecordAccess.record[].syntacticallyEq(other.vRecordAccess.record[])
  of teModuleSelect:
    self.vModuleSelect.label == other.vModuleSelect.label and
      self.vModuleSelect.moduleAlias == other.vModuleSelect.moduleAlias
  of teTuple:
    pairwiseAll(self.vTuple.elements, other.vTuple.elements, one.syntacticallyEq(other))
  of teTupleIndex:
    self.vTupleIndex.index == other.vTupleIndex.index and
      self.vTupleIndex.tupl[].syntacticallyEq(other.vTupleIndex.tupl[])
  of teTodo:
    let messagesAreEqual =
      optionsAre(self.vTodo.message, other.vTodo.message, one[].syntacticallyEq(other[]))
    messagesAreEqual and todoKindsAreEqual(self.vTodo.kind, other.vTodo.kind)
  of tePanic:
    optionsAre(self.vPanic.message, other.vPanic.message, one[].syntacticallyEq(other[]))
  of teEcho:
    let messagesAreEqual =
      optionsAre(self.vEcho.message, other.vEcho.message, one[].syntacticallyEq(other[]))
    let expressionsAreEqual = optionsAre(
      self.vEcho.expression, other.vEcho.expression, one[].syntacticallyEq(other[])
    )
    messagesAreEqual and expressionsAreEqual
  of teBitArray:
    pairwiseAll(
      self.vBitArray.segments, other.vBitArray.segments, one.syntacticallyEq(other)
    )
  of teRecordUpdate:
    self.vRecordUpdate.constructor[].syntacticallyEq(other.vRecordUpdate.constructor[]) and
      pairwiseAll(
        self.vRecordUpdate.arguments,
        other.vRecordUpdate.arguments,
        one.label == other.label and one.value.syntacticallyEq(other.value),
      )
  of teNegateBool:
    self.vNegateBool.value[].syntacticallyEq(other.vNegateBool.value[])
  of teNegateInt:
    self.vNegateInt.value[].syntacticallyEq(other.vNegateInt.value[])
  of tePositionalAccess, teInvalid:
    false

func isTodoWithNoMessage*(self: TypedExpr): bool =
  self.kind == teTodo and self.vTodo.message.isNone

func unchangedRecordFields*(self: TypedExpr): Option[seq[(string, Type)]] =
  ## If the expression is a record update, this returns a list with the names
  ## of its labelled arguments that are not being changed by the record
  ## update.
  if self.kind != teRecordUpdate:
    return none(seq[(string, Type)])

  var unchangedArguments: seq[(string, Type)]
  for argument in self.vRecordUpdate.arguments:
    # All arguments that stay the same are generated as "implicit"
    # arguments, we only care about them!
    if not argument.isImplicit:
      continue
    # The label should always be present for these implicit arguments,
    # technically this will never fail, but rather than panicking I
    # just "continue".
    if argument.label.isNone:
      continue
    unchangedArguments.add (argument.label.get, argument.value.typ)
  some(unchangedArguments)

func isModuleSelect*(self: TypedExpr): bool =
  self.kind == teModuleSelect
