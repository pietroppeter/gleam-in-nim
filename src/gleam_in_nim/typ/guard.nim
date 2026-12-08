## port-of: compiler-core/src/type_/guard.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/type_/guard.rs.

## The type checker of clause guards: the `if` after a pattern of a `case`.
##
## Like `typ/constant.nim`, `include`d by `typ/expression.nim`, because
## upstream's `GuardTyper` reaches into the private parts of the `ExprTyper`.

type GuardTyper = object
  typer: ptr ExprTyper
    ## Upstream a `&mut ExprTyper`, held while the guard is typed.

proc inferClauseGuardVariable(
    self: var GuardTyper, name: string, location: SrcSpan
): TypedClauseGuard =
  ## Raises `TypeFailure`.
  let constructor = self.typer[].inferValueConstructor(
    none((string, SrcSpan)), name, location, variant(ValueUsage, vu, Other))

  # We cannot support all values in guard expressions as the BEAM does not
  var definitionLocation: SrcSpan
  var origin: VariableOrigin
  case constructor.variant.kind
  of vcLocalVariable:
    definitionLocation = constructor.variant.vLocalVariable.location
    origin = constructor.variant.vLocalVariable.origin
  of vcModuleFn, vcRecord:
    fail variant(Error, er, NonLocalClauseGuardVariable, location = location, name = name)
  of vcModuleConstant:
    return ClauseGuard[Type](kind: cgConstant,
      vConstant: constructor.variant.vModuleConstant.literal)

  variant(ClauseGuard[Type], cg, Var,
    location = location,
    name = name,
    origin = origin,
    typ = constructor.typ,
    definitionLocation = definitionLocation)

proc inferGuardRecordAccess(
    self: var GuardTyper, container: TypedClauseGuard, label: string, location: SrcSpan
): TypedClauseGuard =
  ## Raises `TypeFailure`.
  let accessor = self.typer[].inferKnownRecordAccess(
    container.typ, container.location, fauOther, location, label)
  variant(ClauseGuard[Type], cg, FieldAccess,
    container = box(container),
    label = accessor.label,
    index = some(accessor.index),
    labelLocation = location,
    typ = accessor.typ)

proc inferGuardModuleAccess(
    self: var GuardTyper,
    name: string,
    label: string,
    moduleLocation: SrcSpan,
    labelLocation: SrcSpan,
    recordAccessError: Error,
): TypedClauseGuard =
  ## Raises `TypeFailure`.
  try:
    let moduleSelect =
      self.typer[].inferModuleAccess(name, label, moduleLocation, labelLocation)
    if moduleSelect.kind != teModuleSelect:
      fail variant(Error, er, RecordAccessUnknownType, location = moduleLocation)
    let select = moduleSelect.vModuleSelect
    case select.constructor.kind
    of mvConstant:
      let constant = select.constructor.vConstant
      self.typer.environment.references.registerValueReference(
        select.moduleName,
        select.label,
        select.label,
        labelLocation,
        variant(ReferenceKind, rk, Qualified,
          moduleAlias = select.moduleAlias, moduleLocation = moduleLocation))

      variant(ClauseGuard[Type], cg, ModuleSelect,
        location = select.location,
        fieldStart = labelLocation.start,
        definitionLocation = constant.location,
        typ = select.typ,
        label = select.label,
        moduleName = select.moduleName,
        moduleAlias = select.moduleAlias,
        literal = constant.literal)
    of mvRecord, mvFn:
      fail variant(Error, er, RecordAccessUnknownType, location = select.location)
  except TypeFailure:
    # If the name is in the environment, use the original error from
    # inferring the record access, so that we can suggest possible
    # misspellings of field names
    if name in self.typer.environment.scope:
      fail recordAccessError
    raise

proc unifyOrReport(self: var GuardTyper, expected: Type, guard: TypedClauseGuard) =
  ## `if let Err(error) = unify(expected, guard.type_()) { ... }`, the shape
  ## of most of the checks below.
  let error = unify(expected, guard.typ)
  if error.isSome:
    self.typer.problems[].error(convertUnifyError(error.get, guard.location))

proc doInfer(self: var GuardTyper, guard: UntypedClauseGuard): TypedClauseGuard =
  case guard.kind
  of cgInvalid:
    raiseAssert "untyped guard should never be invalid"

  of cgVar:
    let v = guard.vVar
    try:
      self.inferClauseGuardVariable(v.name, v.location)
    except TypeFailure as failure:
      self.typer.problems[].error(failure.error)
      variant(ClauseGuard[Type], cg, Invalid,
        location = v.location, typ = self.typer[].newUnboundVar())

  of cgTupleIndex:
    let v = guard.vTupleIndex
    let tupl = self.doInfer(v.tupl[])
    let tupleType = tupl.typ
    var indexType: Type
    if tupleType.kind == tpTuple:
      let elements = tupleType.vTuple.elements
      if v.index < elements.len.uint64:
        indexType = elements[v.index]
      else:
        # If the index is outside the tuple range, then we
        # report the error and return an unbound type to keep
        # going.
        self.typer.problems[].error variant(Error, er, OutOfBoundsTupleIndex,
          location = v.location, index = v.index, size = elements.len)
        indexType = self.typer[].newUnboundVar()
    elif tupleType.isUnbound:
      self.typer.problems[].error variant(Error, er, NotATupleUnbound,
        location = tupl.location)
      indexType = self.typer[].newUnboundVar()
    else:
      self.typer.problems[].error variant(Error, er, NotATuple,
        location = tupl.location, given = tupl.typ)
      indexType = self.typer[].newUnboundVar()

    variant(ClauseGuard[Type], cg, TupleIndex,
      location = v.location, index = v.index, typ = indexType, tupl = box(tupl))

  of cgFieldAccess:
    let v = guard.vFieldAccess
    let container = v.container[]
    let containerLocation = container.location
    try:
      if container.kind == cgVar:
        # If the container looks like a regular variable, then this
        # could either be a module select, or a record access.
        let name = container.vVar.name
        let location = container.vVar.location
        var variable: TypedClauseGuard
        try:
          variable = self.inferClauseGuardVariable(name, location)
        except TypeFailure as failure:
          # If the variable itself cannot be inferred as one, then
          # it could really be a module select. We try that one
          # as an alternative.
          return self.inferGuardModuleAccess(
            name, v.label, location, v.labelLocation, failure.error)
        # Otherwise that's a proper variable and not a module name,
        # so the whole expression has to be inferred as a regular
        # record access.
        self.inferGuardRecordAccess(variable, v.label, v.labelLocation)
      else:
        # If it doesn't this has to be a regular record access and
        # we try and infer it as such.
        let inferredContainer = self.doInfer(container)
        self.inferGuardRecordAccess(inferredContainer, v.label, v.labelLocation)
    except TypeFailure as failure:
      self.typer.problems[].error(failure.error)
      variant(ClauseGuard[Type], cg, Invalid,
        location = containerLocation.merge(v.labelLocation),
        typ = self.typer[].newUnboundVar())

  of cgModuleSelect:
    raiseAssert "untyped guard should never be module select"

  of cgNot:
    let v = guard.vNot
    let expression = self.doInfer(v.expression[])
    self.unifyOrReport(boolType(), expression)
    variant(ClauseGuard[Type], cg, Not, location = v.location, expression = box(expression))

  of cgConstant:
    ClauseGuard[Type](kind: cgConstant,
      vConstant: self.typer[].inferConst(none(TypeAst), guard.vConstant))

  of cgBlock:
    let v = guard.vBlock
    variant(ClauseGuard[Type], cg, Block,
      location = v.location, value = box(self.doInfer(v.value[])))

  of cgBinaryOperator:
    let v = guard.vBinaryOperator
    let left = self.doInfer(v.left[])
    let right = self.doInfer(v.right[])

    case v.operator
    of boAnd, boOr:
      self.unifyOrReport(boolType(), left)
      self.unifyOrReport(boolType(), right)

    of boEq, boNotEq:
      self.unifyOrReport(left.typ, right)

    of boGtInt, boGtEqInt, boLtInt, boLtEqInt, boAddInt, boSubInt, boDivInt, boMultInt,
        boRemainderInt:
      self.typer[].trackFeatureUsage(fkArithmeticInGuards, v.location)
      # If both operands are floats, then we use a more specialised
      # error.
      if left.typ.isFloat and right.typ.isFloat:
        self.typer.problems[].error variant(Error, er, IntOperatorOnFloats,
          operator = v.operator,
          location = initSrcSpan(v.operatorStart, v.operatorStart + v.operator.size))
      else:
        self.unifyOrReport(intType(), left)
        self.unifyOrReport(intType(), right)

    of boGtFloat, boGtEqFloat, boLtFloat, boLtEqFloat, boAddFloat, boSubFloat, boDivFloat,
        boMultFloat:
      self.typer[].trackFeatureUsage(fkArithmeticInGuards, v.location)
      # If both operands are int then we use a more specialised
      # error
      if left.typ.isInt and right.typ.isInt:
        self.typer.problems[].error variant(Error, er, FloatOperatorOnInts,
          operator = v.operator,
          location = initSrcSpan(v.operatorStart, v.operatorStart + v.operator.size))
      else:
        self.unifyOrReport(floatType(), left)
        self.unifyOrReport(floatType(), right)

    of boConcatenate:
      self.typer[].trackFeatureUsage(fkConcatenateInGuards, v.location)
      self.unifyOrReport(stringType(), left)
      self.unifyOrReport(stringType(), right)

    variant(ClauseGuard[Type], cg, BinaryOperator,
      location = v.location,
      operator = v.operator,
      operatorStart = v.operatorStart,
      left = box(left),
      right = box(right))

proc infer(self: var GuardTyper, guard: UntypedClauseGuard): TypedClauseGuard =
  self.doInfer(guard)
