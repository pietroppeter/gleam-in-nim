## port-of: compiler-core/src/type_/pattern.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/type_/pattern.rs.

## Type inference and checking of patterns used in case expressions
## and variables bindings.
##
## Step `infer-core` ports what `let` needs: variables, discards, `as`,
## literals, string prefixes, tuples and lists, and the bookkeeping of the
## variables a pattern binds. Constructor and bit array patterns belong to
## step `infer-patterns` and stop with `raiseAssert` naming it.

import std/[algorithm, options, sets, tables]
import ../[ast, build, rust_enum, src_span]
import ../hexpm/version
import ../parse
import ../analyse/name
import ../typ
import ./[environment, error, fields, hydrator]

type
  Usage = enum
    usUsedInPattern
    usUnusedSoFar

  Scope = enum
    scCurrentBitArrayPattern
    scOtherPattern

  LocalVariable = object
    location: SrcSpan
    origin: VariableOrigin
    typ: Type
    usage: Usage
    scope: Scope

  PatternModeKind = enum
    pmInitial
    pmAlternative

  PatternMode = object
    case kind: PatternModeKind
    of pmInitial: discard
    of pmAlternative: vAlternative: seq[string]

  PatternTyper* = object
    environment: Environment
    currentFunction: FunctionDefinition
    hydrator: Hydrator ## Upstream a `&Hydrator`: the pattern typer only reads it.
    mode: PatternMode
    initialPatternVars: HashSet[string]
    inferredVariantVariables: Table[string, int]
      ## Variables which have been inferred to a specific variant of their type
      ## from this pattern-matching. Key is the variable name, Value is the inferred variant index.
    problems: ref Problems
    minimumRequiredVersion*: Version
      ## The minimum Gleam version required to compile the typed pattern.
    errorEncountered*: bool
    variables: OrderedTable[string, LocalVariable]
      ## Variables which have been assigned in the current pattern. We can't
      ## register them immediately. If we're in a bit array, variables that are
      ## assigned in the pattern can be used as part of the pattern, e.g.
      ## `<<a, b:size(a)>>`. However, if we are not in a bit array pattern,
      ## variables cannot be used within the pattern. This is invalid:
      ## `#(size, <<a:size(size)>>)`. This is due to a limitation of Erlang.
      ##
      ## What we do instead is store the variables in this map. Each variable
      ## keeps track of whether it is in scope, so that we can correctly detect
      ## valid/invalid uses.
      ##
      ## Upstream a `HashMap`, which it walks in a random order when it
      ## registers the variables; the order shows only in the order of the
      ## warnings, which are sorted before they are printed.
    position: PatternPosition ## What kind of pattern we are typing

func inScope(self: LocalVariable): bool =
  case self.scope
  of scCurrentBitArrayPattern: true
  of scOtherPattern: false

func wasUsed(self: LocalVariable): bool =
  case self.usage
  of usUsedInPattern: true
  of usUnusedSoFar: false

proc newPatternTyper*(
    environment: Environment,
    currentFunction: FunctionDefinition,
    hydrator: Hydrator,
    problems: ref Problems,
    position: PatternPosition,
): PatternTyper =
  PatternTyper(
    environment: environment,
    currentFunction: currentFunction,
    hydrator: hydrator,
    mode: PatternMode(kind: pmInitial),
    initialPatternVars: initHashSet[string](),
    inferredVariantVariables: initTable[string, int](),
    minimumRequiredVersion: Version.new(0, 1, 0),
    problems: problems,
    errorEncountered: false,
    variables: initOrderedTable[string, LocalVariable](),
    position: position,
  )

proc error(self: var PatternTyper, error: Error) =
  self.problems[].error(error)
  self.errorEncountered = true

proc checkNameCase(self: var PatternTyper, location: SrcSpan, name: string, kind: Named) =
  try:
    checkNameCase(location, name, kind)
  except TypeFailure as failure:
    self.problems[].error(failure.error)

proc unifyTypes(self: var PatternTyper, first, second: Type, location: SrcSpan) =
  let error = unify(first, second)
  if error.isSome:
    self.error(convertUnifyError(error.get, location))

proc unifyConstructorVariants(into: Type, `from`: Type) =
  ## When two alternative patterns bind the same variable to different
  ## variants of a type, the variable's variant is no longer known.
  ##
  ## Upstream takes `Arc::make_mut(&mut initial.type_)`, a copy of the type
  ## when it is shared; the caller makes that copy here.
  if into.kind == tpNamed and `from`.kind == tpNamed and
      `from`.vNamed.inferredVariant != into.vNamed.inferredVariant:
    into.vNamed.inferredVariant = none(int)

proc insertVariable(
    self: var PatternTyper, name: string, typ: Type, location: SrcSpan, origin: VariableOrigin
) =
  self.checkNameCase(location, name, nmVariable)

  case self.mode.kind
  of pmInitial:
    # Ensure there are no duplicate variable names in the pattern
    if name in self.initialPatternVars:
      self.error(convertUnifyError(
        variant(UnifyError, uni, DuplicateVarInPattern, name = name), location))
      return
    # We no longer have access to the variable from the subject of the pattern
    # so it doesn't need to be inferred any more.
    self.inferredVariantVariables.del(name)
    # Record that this variable originated in this pattern so any
    # following alternative patterns can be checked to ensure they
    # have the same variables.
    self.initialPatternVars.incl name

    self.variables[name] = LocalVariable(
      location: location,
      origin: origin,
      typ: typ,
      usage: usUnusedSoFar,
      scope: scCurrentBitArrayPattern,
    )

  of pmAlternative:
    # This variable was defined in the Initial multi-pattern
    if name in self.environment.scope and name in self.initialPatternVars:
      if name in self.mode.vAlternative:
        self.error(convertUnifyError(
          variant(UnifyError, uni, DuplicateVarInPattern, name = name), location))
        return

      self.mode.vAlternative.add name
      let initialType = self.environment.scope[name].typ
      let error = unify(initialType, typ)
      if error.isSome:
        self.problems[].error(convertUnifyError(error.get, location))
        self.errorEncountered = true
      # `Arc::make_mut`: the variable in scope gets its own copy of the type.
      let own = new TypeObj
      own[] = self.environment.scope[name].typ[]
      unifyConstructorVariants(own, typ)
      self.environment.scope[name].typ = own

    # This variable was not defined in the Initial multi-pattern
    else:
      self.error(convertUnifyError(
        variant(UnifyError, uni, ExtraVarInAlternativePattern, name = name), location))

func subjectVariable(subject: TypedExpr): Option[string] =
  case subject.kind
  of teVar:
    # Records should not be considered local variables
    # See: https://github.com/gleam-lang/gleam/issues/3861
    if subject.vVar.constructor.variant.kind == vcRecord: none(string)
    else: some(subject.vVar.name)
  of teEcho:
    # If the subject of a `case` expression is something like
    # `echo some_variable`, we still want to narrow the variant for
    # `some_variable`.
    if subject.vEcho.expression.isSome: subjectVariable(subject.vEcho.expression.get[])
    else: none(string)
  of teInt, teFloat, teString, teBlock, tePipeline, teFn, teList, teCall, teBinOp, teCase,
      teRecordAccess, tePositionalAccess, teModuleSelect, teTuple, teTupleIndex, teTodo,
      tePanic, teBitArray, teRecordUpdate, teNegateBool, teNegateInt, teInvalid:
    none(string)

proc registerVariables(self: var PatternTyper) =
  ## Register the variables bound in this pattern in the environment
  let variables = move(self.variables)
  self.variables = initOrderedTable[string, LocalVariable]()
  for name, variable in variables:
    # If this variable has already been referenced in another part of
    # the pattern, we don't need to register it for usage tracking as
    # it has already been used.
    if not variable.wasUsed:
      self.environment.initUsage(name, variable.origin, variable.location, self.problems[])

    self.environment.insertLocalVariable(name, variable.location, variable.origin, variable.typ)

proc unify(
  self: var PatternTyper, pattern: UntypedPattern, typ: Type, subjectVariable: Option[string]
): TypedPattern

proc assertNoLabelledArguments*[A](
    arguments: seq[CallArg[A]], kind: UnexpectedLabelledArgKind
) =
  ## Upstream in `type_.rs`; here because both typers use it. Raises
  ## `TypeFailure`.
  for argument in arguments:
    if argument.label.isSome:
      fail variant(Error, er, UnexpectedLabelledArg,
        location = argument.location, label = argument.label.get, kind = kind)

proc setSubjectVariableVariant(self: var PatternTyper, name: string, variantIndex: int) =
  case self.mode.kind
  of pmInitial:
    # If this name is reassigned in the pattern itself, we don't need to infer
    # it, since it isn't accessible in this scope anymore.
    if name in self.initialPatternVars:
      return

    doAssert name in self.environment.scope, "Variable already exists in the case subjects"
    let variable = self.environment.scope[name]

    # The type in this scope is now separate from the parent scope, so we
    # remove any links to ensure that they aren't linked in any way and that
    # we don't accidentally set the variant of the variable outside of this scope
    var typ = collapseLinks(variable.typ)
    typ.setCustomTypeVariant(variantIndex)
    # Mark this variable as having been inferred
    self.inferredVariantVariables[name] = variantIndex

    let origin =
      case variable.variant.kind
      of vcLocalVariable: variable.variant.vLocalVariable.origin
      of vcModuleConstant, vcModuleFn, vcRecord: VariableOrigin.generated()

    # This variable is only inferred in this branch of the case expression
    self.environment.insertLocalVariable(
      name, variable.variant.definitionLocation, origin, typ)

  of pmAlternative:
    # If we haven't inferred this variable in all alternative patterns so far,
    # we can't set its variant here
    if name notin self.inferredVariantVariables:
      return
    let inferredVariant = self.inferredVariantVariables[name]

    # If multiple variants are possible in this pattern, we can't infer it at all
    # and we have to remove the variant index
    if inferredVariant != variantIndex:
      # This variable's variant is no longer known
      self.inferredVariantVariables.del(name)
      doAssert name in self.environment.scope, "Variable already exists in the case subjects"
      var typ = self.environment.scope[name].typ
      typ.generaliseCustomTypeVariant()
      self.environment.scope[name].typ = typ

proc inferPatternCallArguments(
    self: var PatternTyper,
    patternArguments: seq[CallArg[UntypedPattern]],
    expectedTypes: openArray[Type],
    fieldMap: Option[FieldMap],
): seq[CallArg[TypedPattern]]


proc inferMultiPattern*(
    self: var PatternTyper, multiPattern: UntypedMultiPattern, subjects: openArray[TypedExpr]
): seq[TypedPattern] =
  # If there are N subjects the multi-pattern is expected to be N patterns
  if subjects.len != multiPattern.len:
    let first = multiPattern[0]
    let last = multiPattern[^1]
    self.error variant(Error, er, IncorrectNumClausePatterns,
      location = first.location.merge(last.location),
      expected = subjects.len,
      given = multiPattern.len)
    return @[]

  # Unify each pattern in the multi-pattern with the corresponding subject
  var typedMulti = newSeqOfCap[TypedPattern](multiPattern.len)
  for i, pattern in multiPattern:
    let subject = subjects[i]
    let subjectVariable = subjectVariable(subject)
    typedMulti.add self.unify(pattern, subject.typ, subjectVariable)

  self.registerVariables()

  typedMulti

proc inferAlternativeMultiPattern*(
    self: var PatternTyper,
    multiPattern: UntypedMultiPattern,
    subjects: openArray[TypedExpr],
    location: SrcSpan,
): seq[TypedPattern] =
  self.mode = PatternMode(kind: pmAlternative, vAlternative: @[])
  let typedMulti = self.inferMultiPattern(multiPattern, subjects)

  if self.errorEncountered:
    return typedMulti

  case self.mode.kind
  of pmInitial:
    raiseAssert "Pattern mode switched from Alternative to Initial"
  of pmAlternative:
    let assigned = self.mode.vAlternative
    if assigned.len < self.initialPatternVars.len:
      for name in assigned:
        self.initialPatternVars.excl name
      # It is safe to take the first here as we checked the length above.
      # Upstream walks a `HashSet`, in a random order, when more than one
      # variable is missing.
      var missing = ""
      for name in self.initialPatternVars:
        missing = name
        break
      self.error variant(Error, er, MissingVarInAlternativePattern,
        location = location, name = missing)
    typedMulti

proc inferSinglePattern*(
    self: var PatternTyper, pattern: UntypedPattern, subject: TypedExpr
): TypedPattern =
  let subjectVariable = subjectVariable(subject)
  let typedPattern = self.unify(pattern, subject.typ, subjectVariable)
  self.registerVariables()
  typedPattern

proc unify(
    self: var PatternTyper,
    pattern: UntypedPattern,
    typ: Type,
    subjectVariable: Option[string],
): TypedPattern =
  ## `subjectVariable`: the name of the variable this pattern matches on, if
  ## any. Used for variant inference.
  case pattern.kind
  of paDiscard:
    let name = pattern.vDiscard.name
    let location = pattern.vDiscard.location
    self.checkNameCase(location, name, nmDiscard)
    self.environment.discardedNames[name] = location
    variant(Pattern[Type], pa, Discard, typ = typ, name = name, location = location)

  of paInvalid:
    variant(Pattern[Type], pa, Invalid, typ = typ, location = pattern.vInvalid.location)

  of paVariable:
    let v = pattern.vVariable
    case v.name
    of "true", "false":
      self.error variant(Error, er, LowercaseBoolPattern, location = v.location)
      variant(Pattern[Type], pa, Invalid, location = v.location, typ = typ)
    else:
      self.insertVariable(v.name, typ, v.location, v.origin)
      variant(Pattern[Type], pa, Variable,
        typ = typ, name = v.name, location = v.location, origin = v.origin)

  of paBitArraySize:
    raiseAssert "bit array patterns are typed in step infer-patterns"

  of paStringPrefix:
    let v = pattern.vStringPrefix
    # The entire concatenate pattern must be a string
    self.unifyTypes(typ, stringType(), v.location)

    # The left hand side may assign a variable, which is the prefix of the string
    if v.leftSideAssignment.isSome:
      let left = v.leftSideAssignment.get
      let leftNameLocation = initSrcSpan(left.nameStartPosition, left.location.stop)
      self.insertVariable(left.name, stringType(), leftNameLocation, VariableOrigin(
        syntax: variant(VariableSyntax, vs, AssignmentPattern,
          name = left.name, location = left.location),
        declaration: self.position.toDeclaration,
      ))

    # The right hand side may assign a variable, which is the suffix of the string
    case v.rightSideAssignment.kind
    of anVariable:
      let right = v.rightSideAssignment.vVariable
      self.insertVariable(right, stringType(), v.rightLocation, VariableOrigin(
        syntax: variant(VariableSyntax, vs, Variable, right),
        declaration: self.position.toDeclaration,
      ))
    of anDiscard:
      let right = v.rightSideAssignment.vDiscard
      self.environment.discardedNames[right] = v.rightLocation
      self.checkNameCase(v.rightLocation, right, nmDiscard)

    TypedPattern(kind: paStringPrefix, vStringPrefix: v)

  of paAssign:
    let v = pattern.vAssign
    let inner = self.unify(v.pattern[], typ, subjectVariable)

    if inner.isDiscard:
      self.problems[].warning variant(Warning, wa, UnusedDiscardPattern,
        location = v.location, name = v.name)
    # Full location of assignment from the end of pattern to the
    # end of assignment itself, so it includes the `as` keyword.
    let fullLocation = SrcSpan(start: inner.location.stop, stop: v.location.stop)
    self.insertVariable(v.name, inner.typ, v.location, VariableOrigin(
      syntax: variant(VariableSyntax, vs, AssignmentPattern,
        name = v.name, location = fullLocation),
      declaration: self.position.toDeclaration,
    ))
    variant(Pattern[Type], pa, Assign,
      name = v.name, pattern = box(inner), location = v.location)

  of paInt:
    let v = pattern.vInt
    self.unifyTypes(typ, intType(), v.location)

    if self.environment.target == tgJavaScript and
        not self.currentFunction.hasJavascriptExternal:
      checkJavascriptIntSafety(v.intValue, v.location, self.problems[])

    TypedPattern(kind: paInt, vInt: v)

  of paFloat:
    let v = pattern.vFloat
    self.unifyTypes(typ, floatType(), v.location)
    checkFloatSafety(v.floatValue, v.location, self.problems[])
    TypedPattern(kind: paFloat, vFloat: v)

  of paString:
    let v = pattern.vString
    self.unifyTypes(typ, stringType(), v.location)
    TypedPattern(kind: paString, vString: v)

  of paList:
    let v = pattern.vList
    let arguments = typ.namedTypeArguments(
      Publicity(kind: pbPublic), PRELUDE_PACKAGE_NAME, PRELUDE_MODULE_NAME, "List", 1,
      self.environment)
    if arguments.isSome:
      let elementType = arguments.get[0]
      var elements: seq[TypedPattern]
      for element in v.elements:
        elements.add self.unify(element, elementType, none(string))
      let listTyp = listType(elementType)

      var tail = none(ref TailPattern[Type])
      if v.tail.isSome:
        let t = v.tail.get
        tail = some(box(TailPattern[Type](
          location: t.location,
          pattern: self.unify(t.pattern, listTyp, none(string)),
        )))

      variant(Pattern[Type], pa, List,
        location = v.location, elements = elements, tail = tail, typ = listTyp)
    else:
      self.problems[].error variant(Error, er, CouldNotUnify,
        given = listType(self.environment.newUnboundVar()),
        expected = typ,
        situation = none(UnifyErrorSituation),
        location = v.location)
      self.errorEncountered = true

      variant(Pattern[Type], pa, Invalid, location = v.location, typ = typ)

  of paTuple:
    let v = pattern.vTuple
    let collapsed = collapseLinks(typ)
    case collapsed.kind
    of tpTuple:
      let typeElements = collapsed.vTuple.elements
      if v.elements.len != typeElements.len:
        self.error variant(Error, er, IncorrectArity,
          labels = newSeq[string](),
          location = v.location,
          context = iacPattern,
          expected = typeElements.len,
          given = v.elements.len)
        return variant(Pattern[Type], pa, Invalid, location = v.location, typ = typ)

      var elements: seq[TypedPattern]
      for i, pattern in v.elements:
        elements.add self.unify(pattern, typeElements[i], none(string))
      variant(Pattern[Type], pa, Tuple, elements = elements, location = v.location)

    of tpVar:
      var elementsTypes: seq[Type]
      for _ in 0 ..< v.elements.len:
        elementsTypes.add self.environment.newUnboundVar()
      self.unifyTypes(tupleType(elementsTypes), typ, v.location)
      var elements: seq[TypedPattern]
      for i, pattern in v.elements:
        elements.add self.unify(pattern, elementsTypes[i], none(string))
      variant(Pattern[Type], pa, Tuple, elements = elements, location = v.location)

    of tpNamed, tpFn:
      var elementsTypes: seq[Type]
      for _ in 0 ..< v.elements.len:
        elementsTypes.add self.environment.newUnboundVar()

      self.error variant(Error, er, CouldNotUnify,
        given = tupleType(elementsTypes),
        expected = typ,
        situation = none(UnifyErrorSituation),
        location = v.location)
      variant(Pattern[Type], pa, Invalid, location = v.location, typ = typ)

  of paBitArray:
    raiseAssert "bit array patterns are typed in step infer-patterns"

  of paConstructor:
    let v = pattern.vConstructor
    let location = v.location
    let module = v.module
    let nameLocation = v.nameLocation
    let name = v.name
    let spread = v.spread
    var patternArguments = v.arguments

    # Register the value as seen for detection of unused values
    self.environment.incrementUsage(name)

    var constructor: ValueConstructor
    try:
      let moduleName = if module.isSome: some(module.get[0]) else: none(string)
      constructor = self.environment.getValueConstructor(moduleName, name)
    except UnknownValueConstructorFailure as failure:
      let moduleLocation = if module.isSome: some(module.get[1]) else: none(SrcSpan)
      self.error(convertGetValueConstructorError(failure.error, location, moduleLocation))

      # If there's no constructor we still try and infer all
      # the pattern arguments and produce an unknown constructor.
      return Pattern[Type](kind: paConstructor, vConstructor: PatternConstructorFields[Type](
        location: location,
        nameLocation: nameLocation,
        name: name,
        arguments: self.inferPatternCallArguments(patternArguments, [], none(FieldMap)),
        module: module,
        constructor: Inferred[PatternConstructor](kind: inUnknown),
        spread: spread,
        typ: typ))

    var incorrectArityError = false
    let fieldMap = constructor.fieldMap
    if fieldMap.isSome:
      # The fun has a field map so labelled arguments may be present and need to be reordered.
      let fieldMap = fieldMap.get
      if spread.isSome:
        let spreadLocation = spread.get
        # Using the spread operator when you have already provided variables for all of the
        # record's fields throws an error
        if patternArguments.len == fieldMap.arity:
          self.problems[].error variant(Error, er, UnnecessarySpreadOperator,
            location = spreadLocation, arity = fieldMap.arity)
          self.errorEncountered = true

        # Insert discard variables to match the unspecified fields
        # In order to support both positional and labelled arguments we have to insert
        # them after all positional variables and before the labelled ones. This means
        # we have calculate that index and then insert() the discards. It would be faster
        # if we could put the discards anywhere which would let us use push().
        # Potential future optimisation.
        var indexOfFirstLabelledArg = patternArguments.len
        for i, argument in patternArguments:
          if argument.label.isSome:
            indexOfFirstLabelledArg = i
            break

        # In Gleam we can pass in positional unlabelled args to a constructor
        # even if the field was defined as labelled
        #
        #     pub type Wibble {
        #       Wibble(Int, two: Int, three: Int, four: Int)
        #     }
        #     Wibble(1, 2, 3, 4)
        #
        # When using `..` to ignore some fields the compiler needs to add a
        # placeholder implicit discard pattern for each one of the ignored
        # arguments. To give those discards the proper missing label we need to
        # know how many of the labelled fields were provided as unlabelled.
        #
        # That's why we want to keep track of the number of unlabelled argument
        # that have been supplied to the pattern and all the labels that have
        # been explicitly supplied.
        #
        #     Wibble(a, b, four: c, ..)
        #            ┬───  ┬──────
        #            │     ╰ We supplied 1 labelled arg
        #            ╰ We supplied 2 unlabelled args
        #
        let suppliedUnlabelledArguments = indexOfFirstLabelledArg
        var suppliedLabelledArguments = initHashSet[string]()
        for argument in patternArguments:
          if argument.label.isSome:
            suppliedLabelledArguments.incl argument.label.get
        let constructorUnlabelledArguments = fieldMap.arity - fieldMap.fields.len
        let labelledArgumentsSuppliedAsUnlabelled =
          max(suppliedUnlabelledArguments - constructorUnlabelledArguments, 0)

        # We take the labels in order of definition in the constructor...
        var byPosition: seq[(int, string)]
        for label, position in fieldMap.fields:
          byPosition.add (position, label)
        byPosition.sort()
        var missingLabels: seq[string]
        for i, (_, label) in byPosition:
          # ...and then remove the ones that were supplied as unlabelled
          # positional arguments...
          if i < labelledArgumentsSuppliedAsUnlabelled:
            continue
          # ... lastly we still need to remove all those labels that
          # were explicitly supplied in the pattern.
          if label notin suppliedLabelledArguments:
            missingLabels.add label

        var nextMissing = 0
        while patternArguments.len < fieldMap.arity:
          var label = none(string)
          if nextMissing < missingLabels.len:
            label = some(missingLabels[nextMissing])
            inc nextMissing
          let newCallArg = CallArg[UntypedPattern](
            value: variant(Pattern[Unit], pa, Discard,
              name = "_", location = spreadLocation, typ = Unit()),
            location: spreadLocation,
            label: label,
            implicit: some(icPatternFieldSpread),
          )
          patternArguments.insert(newCallArg, indexOfFirstLabelledArg)

      try:
        fieldMap.reorder(patternArguments, location, iacPattern)
      except TypeFailure as failure:
        incorrectArityError = true
        self.problems[].error(failure.error)
        self.errorEncountered = true

    else:
      # The constructor has no field map and so we
      # error if arguments have been labelled
      try:
        assertNoLabelledArguments(patternArguments, ulaRecordConstructorArgument)
      except TypeFailure as failure:
        self.problems[].error(failure.error)
        self.errorEncountered = true

      if spread.isSome and constructor.variant.kind == vcRecord:
        let spreadLocation = spread.get
        while patternArguments.len < constructor.variant.vRecord.arity:
          patternArguments.add CallArg[UntypedPattern](
            value: variant(Pattern[Unit], pa, Discard,
              name = "_", location = spreadLocation, typ = Unit()),
            location: spreadLocation,
            label: none(string),
            implicit: some(icPatternFieldSpread),
          )

    let constructorType = constructor.typ
    let constructorDeprecation = constructor.deprecation
    let constructorFieldMap = constructor.fieldMap
    var patternConstructor: PatternConstructor
    case constructor.variant.kind
    of vcRecord:
      let r = constructor.variant.vRecord
      let constructorIndex = r.variantIndex
      patternConstructor = PatternConstructor(
        documentation: r.documentation,
        name: r.name,
        fieldMap: constructor.fieldMap,
        module: r.module,
        location: r.location,
        constructorIndex: constructorIndex,
      )
      if subjectVariable.isSome:
        self.setSubjectVariableVariant(subjectVariable.get, constructorIndex)
    of vcLocalVariable, vcModuleConstant, vcModuleFn:
      raiseAssert "Unexpected value constructor type for a constructor pattern."

    case constructorDeprecation.kind
    of dpNotDeprecated:
      discard
    of dpDeprecated:
      self.problems[].warning variant(Warning, wa, DeprecatedItem,
        location = location,
        message = constructorDeprecation.vDeprecated.message,
        layer = laValue)

    let kind =
      if module.isSome:
        variant(ReferenceKind, rk, Qualified,
          moduleAlias = module.get[0], moduleLocation = module.get[1])
      else:
        variant(ReferenceKind, rk, Unqualified)
    self.environment.references.registerValueReference(
      patternConstructor.module, patternConstructor.name, name, nameLocation, kind)

    var ids = initTable[uint64, Type]()
    let instantiatedConstructorType =
      self.environment.instantiate(constructorType, ids, self.hydrator)
    case instantiatedConstructorType.kind
    of tpFn:
      let arguments = instantiatedConstructorType.vFn.arguments
      let returns = instantiatedConstructorType.vFn.returns
      self.unifyTypes(typ, returns, location)

      let inferredVariant = returns.customTypeInferredVariant
      if subjectVariable.isSome and inferredVariant.isSome:
        self.setSubjectVariableVariant(subjectVariable.get, inferredVariant.get)

      # We're emitting the incorrect arity error only if we haven't emitted
      # one already. This might happen when we can't reorder the field map
      # of a constructor because there's not enough labels.
      if arguments.len != patternArguments.len and not incorrectArityError:
        self.error variant(Error, er, IncorrectArity,
          labels = newSeq[string](),
          location = location,
          context = iacPattern,
          expected = arguments.len,
          given = patternArguments.len)

      let typedArguments =
        self.inferPatternCallArguments(patternArguments, arguments, constructorFieldMap)

      let named = returns.namedTypeName
      if named.isSome:
        for argument in typedArguments:
          let labelLocation = argument.labelLocation
          if argument.label.isSome and labelLocation.isSome and not argument.isImplicit:
            self.environment.references.registerLabelReference(
              variant(LabelOwner, lo, Record, module = named.get[0], name = named.get[1]),
              argument.label.get,
              labelLocation.get,
              argument.labelSyntax)

      Pattern[Type](kind: paConstructor, vConstructor: PatternConstructorFields[Type](
        location: location,
        nameLocation: nameLocation,
        name: name,
        module: module,
        constructor: Inferred[PatternConstructor](kind: inKnown, vKnown: patternConstructor),
        arguments: typedArguments,
        spread: spread,
        typ: returns))

    of tpNamed:
      self.unifyTypes(typ, instantiatedConstructorType, location)

      let inferredVariant = instantiatedConstructorType.vNamed.inferredVariant
      if subjectVariable.isSome and inferredVariant.isSome:
        self.setSubjectVariableVariant(subjectVariable.get, inferredVariant.get)

      if patternArguments.len > 0:
        self.error variant(Error, er, IncorrectArity,
          labels = newSeq[string](),
          location = location,
          context = iacPattern,
          expected = 0,
          given = patternArguments.len)
      Pattern[Type](kind: paConstructor, vConstructor: PatternConstructorFields[Type](
        location: location,
        nameLocation: nameLocation,
        module: module,
        name: name,
        arguments: newSeq[CallArg[TypedPattern]](),
        constructor: Inferred[PatternConstructor](kind: inKnown, vKnown: patternConstructor),
        spread: spread,
        typ: instantiatedConstructorType))

    of tpVar, tpTuple:
      raiseAssert "Unexpected constructor type for a constructor pattern."

proc trackFeatureUsage(self: var PatternTyper, featureKind: FeatureKind, location: SrcSpan) =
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

proc inferPatternCallArguments(
    self: var PatternTyper,
    patternArguments: seq[CallArg[UntypedPattern]],
    expectedTypes: openArray[Type],
    fieldMap: Option[FieldMap],
): seq[CallArg[TypedPattern]] =
  for index, arg in patternArguments:
    var index = index
    if not arg.isImplicit and arg.usesLabelShorthand:
      self.trackFeatureUsage(fkLabelShorthandSyntax, arg.location)

      if fieldMap.isSome and arg.label.isSome and arg.label.get in fieldMap.get.fields:
        index = fieldMap.get.fields[arg.label.get]

    let typ =
      if index < expectedTypes.len: expectedTypes[index]
      else: self.environment.newUnboundVar()

    let value = self.unify(arg.value, typ, none(string))
    result.add CallArg[TypedPattern](
      value: value, location: arg.location, implicit: arg.implicit, label: arg.label)
