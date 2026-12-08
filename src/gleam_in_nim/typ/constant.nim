## port-of: compiler-core/src/type_/constant.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/type_/constant.rs.

## The type checker of constants: module constants, and the constants of a
## clause guard (`x if x == 1`).
##
## Upstream's `ConstantTyper` borrows the `ExprTyper` and reaches into its
## private parts, as a separate file of the same crate may. In Nim this file is
## `include`d by `typ/expression.nim`, after the expression typer, so that it
## can do the same; it is not a module of its own.
##
## Upstream's `infer_bit_segment` takes a closure that types a value; here
## `inferBitSegment` types the constant's value and size, then calls the
## typer's `finishBitSegment`.

type ConstantTyper = object
  typer: ptr ExprTyper
    ## Upstream a `&mut ExprTyper`, held while the constant is typed.

proc doInfer(self: var ConstantTyper, value: UntypedConstant): TypedConstant
proc inferConst*(
  self: var ExprTyper, annotation: Option[TypeAst], value: UntypedConstant
): TypedConstant

proc newInvalidConstant(self: var ConstantTyper, location: SrcSpan): TypedConstant =
  ## Returns an invalid constant with an unbound type and no extra information
  ## attached.
  variant(Constant[Type], co, Invalid,
    location = location,
    typ = self.typer[].newUnboundVar(),
    extraInformation = none(InvalidExpression))

proc inferStringConcatenation(
    self: var ConstantTyper,
    location: SrcSpan,
    operatorStart: int,
    left, right: UntypedConstant,
    operator: BinOp,
): TypedConstant =
  self.typer[].trackFeatureUsage(fkConstantStringConcatenation, location)
  let left = self.doInfer(left)

  let leftError = unify(stringType(), left.typ)
  if leftError.isSome:
    self.typer.problems[].error(
      leftError.get.operatorSituation(boConcatenate).intoError(left.location))

  let right = self.doInfer(right)
  let rightError = unify(stringType(), right.typ)
  if rightError.isSome:
    self.typer.problems[].error(
      rightError.get.operatorSituation(boConcatenate).intoError(right.location))

  variant(Constant[Type], co, BinaryOperator,
    location = location,
    operatorStart = operatorStart,
    operator = operator,
    typ = stringType(),
    left = box(left),
    right = box(right))

proc inferRecord(
    self: var ConstantTyper,
    module: Option[(string, SrcSpan)],
    location: SrcSpan,
    argumentsStartPosition: int,
    name: string,
    arguments: Option[seq[CallArg[UntypedConstant]]],
): TypedConstant =
  # We start by inferring the value constructor. If we can't do that we
  # immediately fail and return an invalid node.
  # TODO: in future we might want to make this more fault tolerant and
  #       still check the arguments even if the constructor itself cannot
  #       be inferred, like we do for expressions!

  # The usage counts as a call only if there's actually an arguments list!
  # `Wibble()` and `Wibble(1, 2)` are calls, but `Wibble` is not!
  let usage =
    if arguments.isSome: variant(ValueUsage, vu, Call, arity = arguments.get.len)
    else: variant(ValueUsage, vu, Other)

  let constructorLocation = initSrcSpan(location.start, argumentsStartPosition)
  var constructor: ValueConstructor
  try:
    constructor = self.typer[].inferValueConstructor(module, name, constructorLocation, usage)
  except TypeFailure as failure:
    self.typer.problems[].error(failure.error)
    return self.newInvalidConstant(location)

  var fieldMap: Option[FieldMap]
  case constructor.variant.kind
  of vcRecord:
    fieldMap = constructor.variant.vRecord.fieldMap
  of vcModuleFn, vcLocalVariable:
    self.typer.problems[].error variant(Error, er, NonLocalClauseGuardVariable,
      location = location, name = name)
    return self.newInvalidConstant(location)
  of vcModuleConstant:
    raiseAssert "module constant called as a record is a syntax error"

  let inferredFieldMap =
    if fieldMap.isSome: Inferred[FieldMap](kind: inKnown, vKnown: fieldMap.get)
    else: Inferred[FieldMap](kind: inUnknown)

  # If the arguments are none, then there's nothing else left to type, we
  # can just return.
  # Otherwise we'll have to go on and also check the arguments.
  if arguments.isNone:
    return variant(Constant[Type], co, Record,
      module = module,
      location = location,
      argumentsStartPosition = argumentsStartPosition,
      name = name,
      arguments = none(seq[CallArg[TypedConstant]]),
      typ = constructor.typ,
      fieldMap = inferredFieldMap,
      recordConstructor = some(box(constructor)))
  var arguments = arguments.get

  # This is basically the same code as do_infer_call_with_known_fun()
  # except the args are typed with infer_clause_guard() here.
  # This duplication is a bit awkward but it works!
  # Potentially this could be improved later
  #
  # If there's an error with the constructor being passed the wrong
  # number of arguments we keep track of it, but don't immediately return
  # an invalid node!
  # We still want to analyse the passed arguments.
  var labelledArityError = false
  try:
    if fieldMap.isSome:
      # The fun has a field map so labelled arguments may be present
      # and need to be reordered.
      fieldMap.get.reorder(arguments, location, iacFunction)
    elif constructor.variant.isRecordConstructorFunction:
      # The fun or constructor has no field map and so we error
      # if arguments have been labelled.
      assertNoLabelledArguments(arguments, ulaRecordConstructorArgument)
    else:
      assertNoLabelledArguments(arguments, ulaFunctionParameter)
  except TypeFailure as failure:
    if failure.error.kind == erIncorrectArity:
      labelledArityError = true
    self.typer.problems[].error(failure.error)

  let calledLocation =
    if module.isSome: module.get[1].merge(location)
    else: location

  let functionTypeMatch = self.typer[].faultTolerantMatchFunctionType(
    labelledArityError,
    CallKind(kind: ckFunction),
    constructor.typ,
    calledLocation,
    location,
    arguments,
  )
  let expectedArguments = functionTypeMatch.expectedArguments
  let expectedReturn = functionTypeMatch.expectedReturn
  let ignoredLabelledArguments = functionTypeMatch.ignoredLabelledArguments

  var typedArguments: seq[CallArg[TypedConstant]]
  for index in 0 ..< min(expectedArguments.len, arguments.len):
    let typ = expectedArguments[index]
    let argument = arguments[index]
    if argument.usesLabelShorthand:
      self.typer[].trackFeatureUsage(fkLabelShorthandSyntax, argument.location)
    let value = self.doInfer(argument.value)
    let error = unify(typ, value.typ)
    if error.isSome:
      self.typer.problems[].error(convertUnifyError(error.get, value.location))
    typedArguments.add CallArg[TypedConstant](
      label: argument.label,
      value: value,
      implicit: argument.implicit,
      location: argument.location)

  # Register a reference to each labelled field so the language server can
  # offer go-to-definition, find-references and rename on record fields. We
  # do this before adding back the ignored arguments below, as those are
  # synthetic placeholders without a real value: their labels are
  # registered using the locations captured before the values were
  # discarded.
  let named = expectedReturn.namedTypeName
  if named.isSome:
    let owner = variant(LabelOwner, lo, Record, module = named.get[0], name = named.get[1])
    for argument in typedArguments:
      let labelLocation = argument.labelLocation
      if argument.label.isSome and labelLocation.isSome:
        self.typer.environment.references.registerLabelReference(
          owner, argument.label.get, labelLocation.get, argument.labelSyntax)

    for argument in ignoredLabelledArguments:
      if argument.label.isSome and argument.labelLocation.isSome and
          argument.implicit.isNone:
        self.typer.environment.references.registerLabelReference(
          owner, argument.label.get, argument.labelLocation.get, argument.syntax)

  # Now if we had supplied less arguments than required and some of those
  # were labelled, in the previous step we would have got rid of those
  # _before_ typing.
  # That is because we can only reliably type positional arguments in
  # case of mismatched arity, as labelled arguments cannot be reordered.
  #
  # So now what we want to do is add back those labelled arguments to
  # make sure the LS can still see that those were explicitly supplied.
  for ignored in ignoredLabelledArguments:
    typedArguments.add CallArg[TypedConstant](
      label: ignored.label,
      value: variant(Constant[Type], co, Invalid,
        location = ignored.location,
        typ = self.typer[].newUnboundVar(),
        extraInformation = none(InvalidExpression)),
      implicit: ignored.implicit,
      location: ignored.location)

  variant(Constant[Type], co, Record,
    module = module,
    location = location,
    argumentsStartPosition = argumentsStartPosition,
    name = name,
    arguments = some(typedArguments),
    typ = expectedReturn,
    fieldMap = inferredFieldMap,
    recordConstructor = some(box(constructor)))

proc inferRecordUpdate(
    self: var ConstantTyper, update: ConstantRecordUpdate[Unit]
): TypedConstant =
  let location = update.location
  let constructorLocation = update.constructorLocation
  let module = update.module
  let name = update.name
  let record = update.record
  let arguments = update.arguments

  self.typer[].trackFeatureUsage(fkConstantRecordUpdate, location)
  let firstArgumentStart =
    if arguments.len > 0: some(arguments[0].location.start) else: none(int)
  var constructor: ValueConstructor
  try:
    constructor = self.typer[].inferValueConstructor(
      module, name, location, variant(ValueUsage, vu, Call, arity = arguments.len))
  except TypeFailure as failure:
    self.typer.problems[].error(failure.error)
    return self.newInvalidConstant(location)

  var constructorTag: string
  var fieldMap: FieldMap
  case constructor.variant.kind
  of vcRecord:
    let r = constructor.variant.vRecord
    if r.fieldMap.isNone:
      self.typer.problems[].error variant(Error, er, RecordUpdateVariantWithNoFields,
        location = constructorLocation)
      return self.newInvalidConstant(location)
    constructorTag = r.name
    fieldMap = r.fieldMap.get
  of vcModuleFn, vcLocalVariable:
    self.typer.problems[].error variant(Error, er, NonLocalClauseGuardVariable,
      location = location, name = name)
    return self.newInvalidConstant(location)
  of vcModuleConstant:
    raiseAssert "constant called as a record constructor"

  # Type-check the record being updated
  let typedRecord = self.doInfer(record.base[])
  let typedRecordType = typedRecord.typ

  # Instantiate the constructor type to enable generic re-specialization.
  let instantiatedConstructorType = self.typer[].instantiate(constructor.typ)

  # Extract field types and return type from the instantiated constructor
  var fieldTypes: seq[Type]
  var expectedType: Type
  case instantiatedConstructorType.kind
  of tpFn:
    fieldTypes = instantiatedConstructorType.vFn.arguments
    expectedType = instantiatedConstructorType.vFn.returns
  of tpNamed, tpVar, tpTuple:
    self.typer.problems[].error variant(Error, er, RecordUpdateInvalidConstructor,
      location = constructorLocation)
    return self.newInvalidConstant(location)

  # If the record being updated is a reference to a constant variable, resolve
  # it to get the actual record value
  var resolvedRecord = typedRecord
  if typedRecord.kind == coVar and typedRecord.vVar.constructor.isSome:
    let valueConstructor = typedRecord.vVar.constructor.get
    if valueConstructor.variant.kind == vcModuleConstant:
      resolvedRecord = valueConstructor.variant.vModuleConstant.literal

  # Get the field arguments from the record that we'll use as the base.
  var baseArguments: seq[CallArg[TypedConstant]]
  var updatedRecordTag: string
  if resolvedRecord.kind == coRecord and resolvedRecord.vRecord.arguments.isSome and
      resolvedRecord.vRecord.recordConstructor.isSome and
      resolvedRecord.vRecord.recordConstructor.get.variant.kind == vcRecord:
    baseArguments = resolvedRecord.vRecord.arguments.get
    updatedRecordTag = resolvedRecord.vRecord.recordConstructor.get.variant.vRecord.name
  else:
    self.typer.problems[].error(convertUnifyError(
      variant(UnifyError, uni, CouldNotUnify,
        expected = expectedType, given = typedRecordType, situation = none(UnifyErrorSituation)),
      record.base[].location))
    return self.newInvalidConstant(location)

  # Check that the variant being spread matches the constructor variant
  # For multi-variant custom types, you can't spread Dog to create Cat
  if constructorTag != updatedRecordTag:
    self.typer.problems[].error variant(Error, er, UnsafeRecordUpdate,
      location = record.base[].location,
      reason = variant(UnsafeRecordUpdateReason, uru, WrongVariant,
        constructedVariant = constructorTag, spreadVariant = updatedRecordTag))
    return self.newInvalidConstant(location)

  # Emit warning if no fields are being overridden
  if arguments.len == 0:
    self.typer.problems[].warning variant(Warning, wa, NoFieldsRecordUpdate,
      location = location)

  var implicitLabelledArguments = fieldMap.fields
  var updateArgumentIndices = initHashSet[int]()

  # If there's any missing or additional base arguments then we
  # know that there must have been an error typing the constant
  # used in this record update. For example:
  #
  # ```rs
  # pub type Wibble { Wibble(a: Int, b: Int) }
  #
  # const wibble = Wibble(1) // <- just one argument
  # const wobble = Wibble(..wibble, b: 2)
  # ```
  #
  # In that case we avoid typing this record update!
  # In future we might try and be smarter, for example we could
  # try and fill holes with invalid expressions.
  if baseArguments.len != fieldTypes.len:
    return self.newInvalidConstant(location)

  var finalArguments = baseArguments
  for argument in arguments:
    let syntax = argument.labelSyntax
    let labelLocation = argument.labelLocation
    if argument.usesLabelShorthand:
      self.typer[].trackFeatureUsage(fkLabelShorthandSyntax, argument.location)

    let label = argument.label
    let typedValue = self.doInfer(argument.value)

    var index: int
    if not implicitLabelledArguments.pop(label, index):
      if label in fieldMap.fields:
        self.typer.problems[].error variant(Error, er, DuplicateArgument,
          location = argument.location, label = label)
      else:
        var fields: seq[string]
        for field in fieldMap.fields.keys:
          fields.add field
        self.typer.problems[].error self.typer[].unknownFieldError(
          fields, expectedType, argument.location, label, fauOther)
      return self.newInvalidConstant(location)

    # Record update argument value must match the field type
    if index < fieldTypes.len:
      let error = unify(fieldTypes[index], typedValue.typ)
      if error.isSome:
        self.typer.problems[].error(convertUnifyError(error.get, typedValue.location))
        return self.newInvalidConstant(location)

    let named = expectedType.namedTypeName
    if named.isSome:
      self.typer.environment.references.registerLabelReference(
        variant(LabelOwner, lo, Record, module = named.get[0], name = named.get[1]),
        label, labelLocation, syntax)

    updateArgumentIndices.incl index

    doAssert index < finalArguments.len, "Index out of bounds"
    finalArguments[index] = CallArg[TypedConstant](
      label: some(label),
      value: typedValue,
      location: argument.location,
      implicit: none(ImplicitCallArgOrigin))

  # Emit warning if all fields are being overridden
  if implicitLabelledArguments.len == 0:
    self.typer.problems[].warning variant(Warning, wa, AllFieldsRecordUpdate,
      location = location,
      recordLocation = initSrcSpan(
        record.location.start, firstArgumentStart.get(record.location.stop)))

  # Check that fields implicitly overridden (including unlabelled ones) have compatible types.
  for index, fieldArg in finalArguments:
    # Skip fields that were record update arguments, as they've already been type-checked above
    if index in updateArgumentIndices:
      continue

    if index < fieldTypes.len:
      let unifyError = unify(fieldTypes[index], fieldArg.value.typ)
      if unifyError.isSome:
        var field = RecordField(kind: rfUnlabelled, vUnlabelled: index)
        for name, i in fieldMap.fields:
          if i == index:
            field = RecordField(kind: rfLabelled, vLabelled: name)
            break

        let error = unifyError.get
        self.typer.problems[].error(
          if error.kind == uniCouldNotUnify:
            variant(Error, er, UnsafeRecordUpdate,
              location = record.base[].location,
              reason = variant(UnsafeRecordUpdateReason, uru, IncompatibleFieldTypes,
                constructedVariant = expectedType,
                recordVariant = typedRecordType,
                expectedFieldType = error.vCouldNotUnify.expected,
                recordFieldType = error.vCouldNotUnify.given,
                field = field))
          else:
            convertUnifyError(error, location))
        return self.newInvalidConstant(location)

  variant(Constant[Type], co, Record,
    module = module,
    location = location,
    argumentsStartPosition = constructorLocation.stop,
    name = name,
    arguments = some(finalArguments),
    typ = expectedType,
    fieldMap = Inferred[FieldMap](kind: inKnown, vKnown: fieldMap),
    recordConstructor = some(box(constructor)))

proc inferBitSegment(
    self: var ConstantTyper,
    value: UntypedConstant,
    options: seq[BitArrayOption[UntypedConstant]],
    location: SrcSpan,
): BitArraySegment[TypedConstant, Type] =
  ## `infer_bit_segment` with `|env, expr| Ok(env.infer_const(&None, expr))`.
  ## Raises `TypeFailure`.
  let value = self.typer[].inferConst(none(TypeAst), value)
  var typedOptions: seq[BitArrayOption[TypedConstant]]
  for option in options:
    var size = none(TypedConstant)
    if option.kind == baSize:
      let typedValue = self.typer[].inferConst(none(TypeAst), option.vSize.value[])
      let error = unify(intType(), typedValue.typ)
      if error.isSome:
        fail convertUnifyError(error.get, typedValue.location)
      size = some(typedValue)
    typedOptions.add option.withTypedSize(size)
  self.typer[].finishBitSegment(value, typedOptions, location)

proc inferBitArray(
    self: var ConstantTyper,
    segments: seq[BitArraySegment[UntypedConstant, Unit]],
    location: SrcSpan,
): TypedConstant =
  ## Raises `TypeFailure`.
  var typedSegments: seq[BitArraySegment[TypedConstant, Type]]
  for segment in segments:
    var options = segment.options
    # If the segment doesn't have an explicit type option we add a default
    # one ourselves if the pattern is unambiguous: literal strings are
    # implicitly considered utf-8 encoded strings, while floats are
    # implicitly given the float type option.
    if not segment.hasTypeOption:
      case segment.value[].kind
      of coString:
        self.typer[].trackFeatureUsage(
          fkUnannotatedUtf8StringSegment, segment.value[].vString.location)
        options.add BitArrayOption[UntypedConstant](kind: baUtf8,
          vUtf8: BitArrayOptionLocation(location: SrcSpan()))
      of coFloat:
        self.typer[].trackFeatureUsage(
          fkUnannotatedFloatSegment, segment.value[].vFloat.location)
        options.add BitArrayOption[UntypedConstant](kind: baFloat,
          vFloat: BitArrayOptionLocation(location: SrcSpan()))
      else:
        discard

    # If we could successfully infer the segment we would need to check if
    # its `size` option uses any feature that has to be tracked; constants
    # allow no expression there, so upstream's check does nothing yet.
    typedSegments.add self.inferBitSegment(segment.value[], options, segment.location)

  variant(Constant[Type], co, BitArray, location = location, segments = typedSegments)

proc inferTuple(
    self: var ConstantTyper, untypedElements: seq[UntypedConstant], location: SrcSpan
): TypedConstant =
  var elements = newSeqOfCap[TypedConstant](untypedElements.len)
  for element in untypedElements:
    elements.add self.doInfer(element)

  var types: seq[Type]
  for element in elements:
    types.add element.typ

  variant(Constant[Type], co, Tuple,
    elements = elements, location = location, typ = tupleType(types))

proc inferList(
    self: var ConstantTyper,
    untypedElements: seq[UntypedConstant],
    location: SrcSpan,
    tail: Option[ref UntypedConstant],
): TypedConstant =
  let elementType = self.typer[].newUnboundVar()
  var elements = newSeqOfCap[TypedConstant](untypedElements.len)

  for element in untypedElements:
    let element = self.doInfer(element)
    let error = unify(elementType, element.typ)
    if error.isSome:
      self.typer.problems[].error(convertUnifyError(error.get, element.location))
    elements.add element

  let typ = listType(elementType)

  var typedTail = none(ref TypedConstant)
  if tail.isSome:
    self.typer[].trackFeatureUsage(fkConstantListWithTail, location)
    let tail = self.doInfer(tail.get[])
    let error = unify(typ, tail.typ)
    if error.isSome:
      self.typer.problems[].error(convertUnifyError(error.get, tail.location))
    typedTail = some(box(tail))

  variant(Constant[Type], co, List,
    elements = elements, location = location, typ = typ, tail = typedTail)

proc doInfer(self: var ConstantTyper, value: UntypedConstant): TypedConstant =
  case value.kind
  of coInt:
    let v = value.vInt
    if self.typer.environment.target == tgJavaScript:
      checkJavascriptIntSafety(v.intValue, v.location, self.typer.problems[])
    Constant[Type](kind: coInt, vInt: v)

  of coFloat:
    let v = value.vFloat
    checkFloatSafety(v.floatValue, v.location, self.typer.problems[])
    Constant[Type](kind: coFloat, vFloat: v)

  of coString:
    let v = value.vString
    Constant[Type](kind: coString, vString: v)

  of coTuple:
    let v = value.vTuple
    self.inferTuple(v.elements, v.location)

  of coList:
    let v = value.vList
    self.inferList(v.elements, v.location, v.tail)

  of coBitArray:
    let v = value.vBitArray
    try:
      self.inferBitArray(v.segments, v.location)
    except TypeFailure as failure:
      self.typer.problems[].error(failure.error)
      variant(Constant[Type], co, Invalid,
        location = v.location,
        typ = bitArrayType(),
        extraInformation = none(InvalidExpression))

  of coRecordUpdate:
    self.inferRecordUpdate(value.vRecordUpdate)

  of coRecord:
    let v = value.vRecord
    self.inferRecord(v.module, v.location, v.argumentsStartPosition, v.name, v.arguments)

  of coVar:
    let v = value.vVar
    # Infer the type of this constant
    var constructor: ValueConstructor
    try:
      constructor = self.typer[].inferValueConstructor(
        v.module, v.name, v.location, variant(ValueUsage, vu, Other))
    except TypeFailure as failure:
      self.typer.problems[].error(failure.error)
      let information =
        if v.module.isSome:
          variant(InvalidExpression, ie, ModuleSelect,
            moduleName = v.module.get[0], label = v.name)
        else:
          variant(InvalidExpression, ie, UnknownVariable, name = v.name)
      return variant(Constant[Type], co, Invalid,
        location = v.location,
        typ = self.typer[].newUnboundVar(),
        extraInformation = some(information))

    case constructor.variant.kind
    of vcModuleConstant, vcModuleFn, vcLocalVariable:
      variant(Constant[Type], co, Var,
        location = v.location,
        module = v.module,
        name = v.name,
        typ = constructor.typ,
        constructor = some(box(constructor)))
    of vcRecord:
      # It cannot be a Record because then this constant would have been
      # parsed as a Constant::Record. Therefore this code is unreachable.
      raiseAssert "unreachable"

  of coBinaryOperator:
    let v = value.vBinaryOperator
    case v.operator
    of boAnd, boOr, boEq, boNotEq, boLtInt, boLtEqInt, boLtFloat, boLtEqFloat, boGtEqInt,
        boGtInt, boGtEqFloat, boGtFloat, boAddInt, boAddFloat, boSubInt, boSubFloat,
        boMultInt, boMultFloat, boDivInt, boDivFloat, boRemainderInt:
      # These operators are not currently allowed in constants.
      # We keep inferring the left and right values to catch
      # other invalid usages of this kind but we don't try and
      # type check those against some expected type!
      let left = self.doInfer(v.left[])
      let right = self.doInfer(v.right[])
      self.typer.problems[].error variant(Error, er, InvalidConstantBinaryOperator,
        operatorStart = v.operatorStart, operator = v.operator)

      variant(Constant[Type], co, BinaryOperator,
        location = v.location,
        operatorStart = v.operatorStart,
        operator = v.operator,
        left = box(left),
        right = box(right),
        # We use an unbound type so we don't get type errors
        # for this invalid binary operator. We only want an
        # error message saying "this is not supported", other
        # type errors like "Expected String, got Int" wouldn't
        # be all that useful.
        typ = self.typer[].newUnboundVar())

    of boConcatenate:
      self.inferStringConcatenation(
        v.location, v.operatorStart, v.left[], v.right[], v.operator)

  of coTodo:
    let v = value.vTodo
    let typ = self.typer[].newUnboundVar()
    var message = none(ref TypedConstant)
    if v.message.isSome:
      let typed = self.doInfer(v.message.get[])
      let error = unify(stringType(), typed.typ)
      if error.isSome:
        self.typer.problems[].error(convertUnifyError(error.get, typed.location))
      message = some(box(typed))

    # Constant todos always result in a compile time error, this
    # way the developer has to remember to change them before
    # running their code!
    self.typer.problems[].error variant(Error, er, TodoConstant, location = v.location)

    variant(Constant[Type], co, Todo, location = v.location, typ = typ, message = message)

  of coInvalid:
    raiseAssert "invalid constants can not be in an untyped ast"

proc infer(self: var ConstantTyper, constant: UntypedConstant): TypedConstant =
  self.doInfer(constant)

func invalidConstantWithAnnotatedType(constant: TypedConstant, newType: Type): TypedConstant =
  ## In case the types cannot be unified we change the inferred we
  ## return a constant where the type matches the annotated one.
  ## This can help minimise false positive later on!
  result = constant
  case constant.kind
  # For simple variants that don't carry their own type we
  # replace them with an invalid constant with the same
  # location and the new annotated type.
  of coInt, coFloat, coString, coBitArray:
    result = variant(Constant[Type], co, Invalid,
      location = constant.location, typ = newType, extraInformation = none(InvalidExpression))
  # Todos should never result in type errors like this one, but just to
  # be safe rather than panicking we replace the type with the new one.
  of coTodo: result.vTodo.typ = newType
  of coBinaryOperator: result.vBinaryOperator.typ = newType
  # In all other cases we don't want to lose information on
  # the actual structure of the invalid expression. So we just
  # replace the type with the annotated one.
  of coInvalid: result.vInvalid.typ = newType
  of coTuple: result.vTuple.typ = newType
  of coList: result.vList.typ = newType
  of coRecord: result.vRecord.typ = newType
  of coRecordUpdate: result.vRecordUpdate.typ = newType
  of coVar: result.vVar.typ = newType

proc inferConst*(
    self: var ExprTyper, annotation: Option[TypeAst], value: UntypedConstant
): TypedConstant =
  ## Upstream in `type_/expression.rs`.
  var constantTyper = ConstantTyper(typer: addr self)
  let inferred = constantTyper.infer(value)

  if annotation.isNone:
    return inferred
  try:
    let annotatedType = self.typeFromAst(annotation.get)
    # If there's an annotation we try and unify it with the inferred
    # type.
    let error = unify(annotatedType, inferred.typ)
    if error.isSome:
      self.problems[].error(convertUnifyError(error.get, inferred.location))
      invalidConstantWithAnnotatedType(inferred, annotatedType)
    else:
      inferred
  except TypeFailure as failure:
    self.problems[].error(failure.error)
    inferred
