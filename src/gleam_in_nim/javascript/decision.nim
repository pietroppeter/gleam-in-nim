## port-of: compiler-core/src/javascript/decision.rs
## port-status: conformant
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2025 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/javascript/decision.rs.

## The code of a decision tree: `case` expressions and `let assert`
## statements, as chains of `if` and `else`. Included into `javascript.nim`,
## after `javascript/expression.nim`.
##
## How this differs from the Rust:
##
## - Upstream's `case` and `let_` are `decisionCase` and `decisionLet`.
## - `Variables` and `CasePrinter` are `ref` objects: upstream lends them
##   `&mut` to closures.
## - `CaseBody::IfElse` keeps the decision of its `else` as a pointer into the
##   tree, as upstream keeps a reference; it is compared by value, as upstream
##   does.
## - The closures of `inside_enclosing_scope` and `inside_new_scope` are
##   templates with a body.

type
  CaseBodyKind = enum
    cbIf
      ## A JavaScript `if`` statement by itself. This can be merged with any
      ## preceding `else` statements to form an `else if` construct.
    cbStatements
      ## A sequence of statements. This must be wrapped as the body of an `if` or
      ## `else` statement.
    cbIfElse
      ## A JavaScript `if` statement followed by a single `else` clause. In some
      ## cases this can be flattened to reduce the size of the generated decision
      ## tree.
    cbIfElseChain
      ## A JavaScript `if` statement followed by more than one `else` clause. This
      ## can sometimes be merged with preceding `else` statements in the same way
      ## that `if` can.

  CaseBody = object
    ## The generated code for a decision tree.
    kind: CaseBodyKind
    check: Document ## `cbIf`, `cbIfElse`
    body: Document ## The body of `cbIf` and `cbIfElse`, the document of the others.
    elseBody: Document ## `cbIfElse`
    fallbackDecision: ptr Decision
      ## `cbIfElse`: the decision in the tree that is used to generate the code for the
      ## `else` clause of this statement. If this is the same as another `if`-
      ## `else` statement, the two can be merged into one.

  VariableAssignment = enum
    vaDeclare
    vaReassign

  SubjectAssignmentKind = enum
    saBindToVariable
      ## The subject is a complex expression with a `value` that has to be
      ## assigned to a variable with the given `name` as repeating the `value`
      ## multiple times could possibly change the meaning of the program.
    saAlreadyAVariable
      ## The subject is already a simple variable with the given name, we will
      ## keep using that name to reference it.

  SubjectAssignment = object
    ## When going over the subjects of a case expression/let we might end up in two
    ## situation: the subject might be a variable or it could be a more complex
    ## expression (like a function call, a complex expression, ...).
    kind: SubjectAssignmentKind
    name: string
    value: Document ## `saBindToVariable`
    location: SrcSpan ## `saBindToVariable`

  Variables = ref object
    ## This is a useful piece of state that is kept separate from the generator
    ## itself so we can reuse it both with `case`s and `let`s without rewriting
    ## everything from scratch.
    expressionGenerator: ExprGenerator
    variableAssignment: VariableAssignment
      ## Whether to bind variables using `let` as we do in `case` expressions,
      ## or to reassign them as we do in `let assert` statements.
    variableValues: Table[int, string]
      ## All the pattern variables will be assigned a specific value: being bound
      ## to a constructor field, tuple element and so on. Pattern variables never
      ## end up in the generated code but we replace them with their actual value.
      ## We store those values as `EcoString`s in this map; the key is the pattern
      ## variable's unique id.
    segmentValues: Table[string, Document]
      ## The same happens for bit array segments. Unlike pattern variables, we
      ## identify those using their names and store their value as a `Document`.
    scopedVariableNames: Table[int, string]
      ## When we discover new variables after a runtime check we don't immediately
      ## generate assignments for each of them, because that could lead to wasted
      ## work. We only bind a variable to a name right before we're checking it
      ## so we're sure we're never generating useless bindings. In this map we
      ## store the name a variable is bound to in the current scope.
    scopedSegmentNames: Table[string, string]
      ## Once again, this is the same as `scoped_variable_names` with the
      ## difference that a segment is identified by its name.

  PrinterKind = enum
    ## Upstream `DecisionKind`: information specific to the different kinds of
    ## decision trees: `case` expressions and `let assert` statements.
    pkCase
    pkLetAssert

  CasePrinter = ref object
    variables: Variables
    assignments: seq[SubjectAssignment]
    case kind: PrinterKind
    of pkCase:
      clauses: seq[TypedClause]
    of pkLetAssert:
      letKind: AssignmentKind[TypedExpr]
      subjectLocation: SrcSpan
      patternLocation: SrcSpan
      subject: string

  BodyExpressionKind = enum
    beVariable
      ## This happens when a case expression branch returns the same value that
      ## is being matched on. So instead of rebuilding it from scratch we can
      ## return the case subject directly. For example:
      ## `Ok(1) -> Ok(1)`
      ## `a -> a`
      ## `[1, ..rest] -> [1, ..rest]`
    beExpressions
      ## This happens when a case expression has a complex body that is not just
      ## returning the matched subject. For example:
      ## `Ok(1) -> Ok(2)`
      ## `_ -> [1, 2, 3]`
      ## `1 -> "wibble"`

  BodyExpression = object
    kind: BodyExpressionKind
    document: Document

func statementsBody(document: Document): CaseBody =
  CaseBody(kind: cbStatements, body: document)

proc breakBlock(doc: Document): Document =
  docvec(openCurlyDocument, docvec(lineDocument, doc).nest(INDENT), lineDocument,
    closeCurlyDocument).forceBreak

proc joinWithLine(one, other: Document): Document =
  ## Appends the second document to the first one separating the two with a newline.
  ## However, if the second document is empty the empty line is not added.
  if one.isEmpty: other
  elif other.isEmpty: one
  else: docvec(one, lineDocument, other)

proc reassignmentDoc(variableName: string, value: Document): Document =
  docvec(variableName, spaceEqualSpaceDocument, value, semicolonDocument)

proc letDoc(variableName: string, value: Document): Document =
  docvec(letSpaceDocument, variableName, spaceEqualSpaceDocument, value, semicolonDocument)

func utf16NoEscapeLen(str: string): int =
  ## Calculates the length of str as utf16 without escape characters.
  lengthUtf16(convertStringEscapeChars(str))

proc checkDoc(check: Document): Document =
  emptyBreakDocument.append(check).nest(INDENT).append(emptyBreakDocument).group

proc intoDoc(self: CaseBody): Document =
  case self.kind
  of cbIf:
    docvec(ifSpaceOpenParenDocument, checkDoc(self.check), closeParenSpaceDocument,
      breakBlock(self.body))
  of cbIfElse:
    if self.body.isEmpty:
      # If we have some code like the following:
      # ```javascript
      # if (some_condition) {
      #
      # } else {
      #   fallback()
      # }
      # ```
      #
      # Here, the body of the `if` statement is empty. This can happen
      # sometimes when generating decision trees for `let assert`.
      #
      # Instead, we can write this more concisely:
      # ```javascript
      # if (!some_condition) {
      #   fallback()
      # }
      # ```
      docvec(ifSpaceOpenParenExclamationOpenParenDocument, checkDoc(self.check),
        doubleCloseParenSpaceDocument, self.elseBody)
    else:
      docvec(ifSpaceOpenParenDocument, checkDoc(self.check), closeParenSpaceDocument,
        breakBlock(self.body), spaceElseSpaceDocument, self.elseBody)
  of cbStatements, cbIfElseChain: self.body

proc documentAfterElse(self: CaseBody): Document =
  ## Convert this value into the required document to put directly after an
  ## `else` keyword.
  case self.kind
  # `if` and `if-else` statements can come directly after an `else` keyword
  of cbIf, cbIfElse: self.intoDoc
  of cbIfElseChain: self.body
  # Lists of statements must be wrapped in a block
  of cbStatements: breakBlock(self.body)

func isEmpty(self: CaseBody): bool =
  case self.kind
  of cbIf, cbIfElse: false
  of cbStatements, cbIfElseChain: self.body.isEmpty

# -- Free functions ---------------------------------------------------------

proc singleCharacterPrefixCode(check: RuntimeCheck): Option[int] =
  ## Returns the character code for the character being matched for patterns matching
  ## on single-character string prefixes.
  # On JavaScript, a single "character" is one that can be represented as
  # a single UTF-16 codepoint.
  if check.kind == rcStringPrefix and utf16NoEscapeLen(check.vStringPrefix.prefix) == 1:
    let converted = convertStringEscapeChars(check.vStringPrefix.prefix)
    if converted.len > 0:
      return some(int(converted.runeAt(0)))
  none(int)

proc multipleSingleCharacterPrefixChecks(choices: openArray[(RuntimeCheck, Decision)]): bool =
  ## Returns whether a `case` expression contains multiple patterns matching on
  ## the first character of a string.
  var encounteredCheck = false
  for (check, _) in choices:
    if check.kind == rcStringPrefix and utf16NoEscapeLen(check.vStringPrefix.prefix) == 1:
      if encounteredCheck:
        return true
      else:
        encounteredCheck = true
  false

proc derivedVariables(variable: Variable, choices: openArray[(RuntimeCheck, Decision)],
    fallbackCheck: FallbackCheck): HashSet[int] =
  ## The ids of `var` and of every variable the switch's checks pull out of it.
  ##
  ## Using one of these uses `var`'s value as well, for example, the value of
  ## `x.tail` is the value of `x` with `.tail` tacked onto it.
  var checks: seq[RuntimeCheck]
  for (check, _) in choices: checks.add check
  if fallbackCheck.kind == fcRuntimeCheck:
    checks.add fallbackCheck.vRuntimeCheck.check[]
  result.incl variable.id
  for check in checks:
    case check.kind
    of rcInt, rcFloat, rcString, rcBitArray, rcEmptyList: discard
    of rcStringPrefix: result.incl check.vStringPrefix.rest.id
    of rcTuple:
      for element in check.vTuple.elements: result.incl element.id
    of rcVariant:
      for field in check.vVariant.fields: result.incl field.id
    of rcNonEmptyList:
      result.incl check.vNonEmptyList.first.id
      result.incl check.vNonEmptyList.rest.id

proc assignSubject(expressionGenerator: ExprGenerator, subject: TypedExpr,
    ordering: Ordering): SubjectAssignment =
  # If the value is a variable we don't need to assign it to a new
  # variable, we can use the value expression safely without worrying about
  # performing computation or side effects multiple times.
  if subject.kind == teVar and subject.vVar.constructor.isLocalVariable:
    SubjectAssignment(kind: saAlreadyAVariable,
      name: expressionGenerator.localVar(subject.vVar.name))
  else:
    # If it's not a variable we need to assign it to a variable
    # to avoid rendering the subject expression multiple times
    let name = expressionGenerator.nextLocalVar(ASSIGNMENT_VAR)
    let value = expressionGenerator.notInTailPosition(some(ordering)):
      expressionGenerator.wrapExpression(subject)
    SubjectAssignment(kind: saBindToVariable, value: value, name: name,
      location: subject.location)

proc assignmentsToDoc(expressionGenerator: ExprGenerator,
    assignments: openArray[SubjectAssignment]): Document =
  var docs: seq[Document]
  for assignment in assignments:
    if assignment.kind != saBindToVariable: continue
    docs.add docvec(expressionGenerator.sourceMapTracker(assignment.location.start),
      letDoc(assignment.name, assignment.value), lineDocument)
  concat(docs)

# -- Variables ---------------------------------------------------------------

proc newVariables(expressionGenerator: ExprGenerator,
    variableAssignment: VariableAssignment): Variables =
  Variables(expressionGenerator: expressionGenerator, variableAssignment: variableAssignment)

proc localVar(self: Variables, name: string): string =
  self.expressionGenerator.localVar(name)

proc nextLocalVar(self: Variables, name: string): string =
  self.expressionGenerator.nextLocalVar(name)

proc setValue(self: Variables, variable: Variable, value: string) =
  ## Records that a given pattern `variable` has been assigned a runtime
  ## `value`.
  self.variableValues[variable.id] = value

proc bindName(self: Variables, name: string, variable: Variable) =
  ## Upstream `bind`: during the code generation process we might end up
  ## having to generate code to materialises one of the pattern variables and
  ## gives it a name to be used to avoid repeating it every single time.
  self.scopedVariableNames[variable.id] = name

proc bindSegment(self: Variables, boundToVariable: string, segment: string) =
  ## This has the exact same purpose as `bind` but works with bit array
  ## segments instead of pattern variables introduced during the decision
  ## tree compilation.
  self.scopedSegmentNames[segment] = boundToVariable

proc getValue(self: Variables, variable: Variable): string =
  ## Returns a string representing the value of a pattern variable: it might
  ## be the code needed to obtain such variable (for example accessing a
  ## list item `wibble.head`), or it could be a name this variable was bound
  ## to in the current scope to avoid doing any repeated work!
  # If the pattern variable was already assigned to a variable that is
  # in scope we use that variable name!
  if variable.id in self.scopedVariableNames:
    return self.scopedVariableNames[variable.id]
  # Otherwise we fallback to using its value directly.
  self.variableValues[variable.id] # pattern variable used before assignment

proc getSegmentValue(self: Variables, segmentName: string): Option[Document] =
  # If the segment was already assigned to a variable that is in scope
  # we use that variable name!
  if segmentName in self.scopedSegmentNames:
    return some(self.scopedSegmentNames[segmentName].toDoc)
  # Otherwise we fallback to using its value directly.
  if segmentName in self.segmentValues:
    some(self.segmentValues[segmentName])
  else:
    none(Document)

func isBoundInScope(self: Variables, variable: Variable): bool =
  variable.id in self.scopedVariableNames

func segmentIsBoundInScope(self: Variables, segmentName: string): bool =
  segmentName in self.scopedSegmentNames

proc assignCaseSubjects(self: Variables, compiledCase: CompiledCase,
    subjects: openArray[TypedExpr]): seq[SubjectAssignment] =
  ## Give a unique name to each of the subjects of a case expression and keep
  ## track of each of those names in case it needs to be referenced later.
  var assignments: seq[SubjectAssignment]
  for subject in subjects:
    assignments.add assignSubject(self.expressionGenerator, subject, orStrict)
  for i in 0 ..< min(compiledCase.subjectVariables.len, assignments.len):
    let variable = compiledCase.subjectVariables[i]
    # We need to record the fact that each subject corresponds to a
    # pattern variable.
    self.setValue(variable, assignments[i].name)
    self.bindName(assignments[i].name, variable)
  assignments

proc assignLetSubject(self: Variables, compiledCase: CompiledCase,
    subject: TypedExpr): SubjectAssignment =
  ## Give a unique name to the subject of a let expression (if it needs one
  ## and it's not already a variable) and keep track of that name in case it
  ## needs to be referenced later.
  let variable = compiledCase.subjectVariables[0] # decision tree with no subjects
  let assignment = assignSubject(self.expressionGenerator, subject, orLoose)
  self.setValue(variable, assignment.name)
  self.bindName(assignment.name, variable)
  assignment

proc offsetToDoc(self: Variables, offset: Offset, parenthesise: bool): Document
proc readSizeToDoc(self: Variables, size: ReadSize): Option[Document]

func readSizeMustBeWrapped(size: ReadSize): bool =
  case size.kind
  of rsConstantBits, rsRemainingBits, rsRemainingBytes: false
  of rsVariableBits: size.vVariableBits.unit != 1
  of rsBinaryOperator: true

proc readSizeToDoc(self: Variables, size: ReadSize): Option[Document] =
  ## If the read size has a constant value (that is, it's not a "read all the
  ## remaining bits/bytes") this returns a document representing that size.
  ## Otherwise it returns an empty document.
  case size.kind
  of rsConstantBits: some(toDoc($size.vConstantBits))
  of rsVariableBits:
    let variable = self.localVar(size.vVariableBits.variable[].name)
    if size.vVariableBits.unit == 1:
      some(variable.toDoc)
    else:
      some(docvec(variable, spaceTimesSpaceDocument, size.vVariableBits.unit))
  of rsRemainingBits, rsRemainingBytes: none(Document)
  of rsBinaryOperator:
    let b = size.vBinaryOperator
    let leftDoc = self.readSizeToDoc(b.left[])
    if leftDoc.isNone: return none(Document)
    let left =
      if readSizeMustBeWrapped(b.left[]): leftDoc.get.surround(openParenDocument,
        closeParenDocument)
      else: leftDoc.get
    let rightDoc = self.readSizeToDoc(b.right[])
    if rightDoc.isNone: return none(Document)
    let right =
      if readSizeMustBeWrapped(b.right[]): rightDoc.get.surround(openParenDocument,
        closeParenDocument)
      else: rightDoc.get
    some(self.expressionGenerator.binOpWithDocOperands(b.operator.toBinOp, left, right,
      intType()))

proc offsetToDoc(self: Variables, offset: Offset, parenthesise: bool): Document =
  if offset.isZero:
    return zeroDocument
  var pieces: seq[Document]
  if offset.constant != initBigInt(0):
    pieces.add ecoStringInt($offset.constant)
  var variables: seq[(VariableUsage, int)]
  for variable, times in offset.variables: variables.add (variable, times)
  variables.sort(proc (a, b: (VariableUsage, int)): int = cmp(a[0].name, b[0].name))
  for (usage, times) in variables:
    var variable =
      case usage.kind
      of vuPatternSegment:
        self.getSegmentValue(usage.vPatternSegment[0]).get
          # segment referenced in a check before being created
      of vuOutsideVariable: self.localVar(usage.vOutsideVariable).toDoc
    if times != 1:
      variable = variable.append(spaceTimesSpaceDocument).append(times)
    pieces.add variable
  for calculation in offset.calculations:
    let left = self.offsetToDoc(calculation.left, true)
    let right = self.offsetToDoc(calculation.right, true)
    let doc = self.expressionGenerator.binOpWithDocOperands(calculation.operator.toBinOp,
      left, right, intType())
    if parenthesise:
      pieces.add doc.surround(openParenDocument, closeParenDocument)
    else:
      pieces.add doc
  if pieces.len > 1 and parenthesise:
    docvec(openParenDocument, join(pieces, spacePlusSpaceDocument), closeParenDocument)
  else:
    join(pieces, spacePlusSpaceDocument)

proc bitArraySliceToInt(self: Variables, bitArray, start, finish: Document,
    endianness: ast.Endianness, signed: bool): Document =
  ## Generates the document that calls the `bitArraySliceToInt` function, with
  ## the given arguments.
  self.expressionGenerator.tracker.bitArraySliceToIntUsed = true
  let endiannessDoc =
    case endianness
    of enBig: trueLowercaseDocument
    of enLittle: falseLowercaseDocument
  let signedDoc = if signed: trueLowercaseDocument else: falseLowercaseDocument
  let arguments = join([bitArray, start, finish, endiannessDoc, signedDoc],
    commaSpaceDocument)
  docvec(bitArraySliceToIntOpenParenDocument, arguments, closeParenDocument)

proc bitArraySliceToFloat(self: Variables, bitArray, start, finish: Document,
    endianness: ast.Endianness): Document =
  ## Generates the document that calls the `bitArraySliceToFloat` function,
  ## with the given arguments.
  self.expressionGenerator.tracker.bitArraySliceToFloatUsed = true
  let endiannessDoc =
    case endianness
    of enBig: trueLowercaseDocument
    of enLittle: falseLowercaseDocument
  let arguments = join([bitArray, start, finish, endiannessDoc], commaSpaceDocument)
  docvec(bitArraySliceToFloatOpenParenDocument, arguments, closeParenDocument)

proc bitArraySliceWithEnd(self: Variables, bitArray: Document, `from`: Offset,
    finish: Document): Document =
  ## Generates the document that calls the `bitArraySlice` function, with
  ## an end argument as well.
  self.expressionGenerator.tracker.bitArraySliceUsed = true
  let fromDoc = self.offsetToDoc(`from`, false)
  docvec(bitArraySliceOpenParenDocument, bitArray, commaSpaceDocument, fromDoc,
    commaSpaceDocument, finish, closeParenDocument)

proc bitArraySlice(self: Variables, bitArray: Document, `from`: Offset): Document =
  ## Generates the document that calls the `bitArraySlice` function, starting
  ## at a given offset.
  self.expressionGenerator.tracker.bitArraySliceUsed = true
  let fromDoc = self.offsetToDoc(`from`, false)
  docvec(bitArraySliceOpenParenDocument, bitArray, commaSpaceDocument, fromDoc,
    closeParenDocument)

proc readActionToDoc(self: Variables, bitArray: Variable, readAction: ReadAction): Document =
  ## Turns a read action into a document that can be used to extract the
  ## corresponding value from the given bit array and assign it to a
  ## variable.
  let `from` = readAction.`from`
  let size = readAction.size
  let bitArray = self.getValue(bitArray)
  let fromBits = `from`.constantBits
  # There's two special cases we need to take care of:
  # If we're reading a single byte as un unsigned int from a byte aligned
  # offset then we can optimise this call as a `.byteAt` call!
  if size.kind == rsConstantBits and fromBits.isSome and readAction.typ.isInt and
      size.vConstantBits == initBigInt(8) and not readAction.signed and
      fromBits.get mod initBigInt(8) == initBigInt(0):
    let fromByte = fromBits.get div initBigInt(8)
    return docvec(bitArray, dotByteAtOpenParenDocument, $fromByte, closeParenDocument)
  # If we're reading all the remaining bits/bytes of an array we'll
  # take the remaining slice.
  if size.kind in {rsRemainingBits, rsRemainingBytes}:
    return self.bitArraySlice(bitArray.toDoc, `from`)
  # Otherwise we'll take a regular slice out of the bit array, depending
  # on the type of the segment.
  var start, finish: Document
  if size.kind == rsConstantBits and fromBits.isSome:
    # If both the start and and are known at compile time we can use
    # those directly in the slice call and perform no addition at
    # runtime.
    start = toDoc($fromBits.get)
    finish = toDoc($(fromBits.get + size.vConstantBits))
  else:
    # Otherwise we'll have to sum the variable part and the constant
    # one to tell how long the slice should be.
    let sizeDoc = self.readSizeToDoc(size).get # no variable size
    start = self.offsetToDoc(`from`, false)
    finish =
      if `from`.isZero: sizeDoc
      else: docvec(start, spacePlusSpaceDocument, sizeDoc)
  case readAction.typ
  of rtInt:
    self.bitArraySliceToInt(bitArray.toDoc, start, finish, readAction.endianness,
      readAction.signed)
  of rtFloat:
    self.bitArraySliceToFloat(bitArray.toDoc, start, finish, readAction.endianness)
  of rtBitArray: self.bitArraySliceWithEnd(bitArray.toDoc, `from`, finish)
  of rtString, rtUtfCodepoint:
    raiseAssert "invalid slice type made it to code generation"

proc setSegmentValue(self: Variables, bitArray: Variable, segmentName: string,
    readAction: ReadAction) =
  ## This is conceptually the same as set value, but it's for bit array
  ## segments instead of pattern variables.
  let value = self.readActionToDoc(bitArray, readAction)
  self.segmentValues[segmentName] = value

proc bodyBindingDoc(self: Variables, variableName: string, value: BoundValue): Document =
  let localVariableName = self.nextLocalVar(variableName)
  let assignedValue =
    case value.kind
    of bdvVariable: self.getValue(value.vVariable).toDoc
    of bdvLiteralString: jsString(value.vLiteralString)
    of bdvLiteralFloat: jsFloat(value.vLiteralFloat)
    of bdvLiteralInt: ecoStringInt($value.vLiteralInt)
    of bdvBitArraySlice:
      let segment = self.getSegmentValue(variableName)
      if segment.isSome: segment.get
      else: self.readActionToDoc(value.vBitArraySlice.bitArray, value.vBitArraySlice.readAction)
    of bdvStringSlice:
      let subjectValue = self.getValue(value.vStringSlice.subject)
      let prefixSize = utf16NoEscapeLen(value.vStringSlice.prefix)
      docvec(subjectValue, ".slice(", prefixSize, ")")
  case self.variableAssignment
  of vaDeclare: letDoc(localVariableName, assignedValue)
  of vaReassign: reassignmentDoc(localVariableName, assignedValue)

proc bindingsDoc(self: Variables, bindings: openArray[(string, BoundValue)]): Document =
  var docs: seq[Document]
  for (variable, value) in bindings: docs.add self.bodyBindingDoc(variable, value)
  join(docs, lineDocument)

proc literalStringSegmentBytesCheck(self: Variables, bitArray: string,
    stringBytes: seq[byte], readAction: ReadAction): Document =
  ## This generates all the checks that need to be performed to make sure a
  ## bit array segment (obtained with the read action passed as argument)
  ## matches with a literal string.
  var checks: seq[Document]
  let equality = spaceTripleEqualSpaceDocument
  let start = readAction.`from`
  let fromByte = start.constantBytes
  if fromByte.isSome:
    # If the string starts at a compile-time known byte, then we can
    # optimise this by reading all the subsequent bytes and checking
    # they have a specific value.
    var fromByte = fromByte.get
    for byte in stringBytes:
      let byteAccess = docvec(bitArray, dotByteAtOpenParenDocument, $fromByte,
        closeParenDocument)
      checks.add docvec(byteAccess, equality, int(byte))
      fromByte += initBigInt(1)
  else:
    var start = start
    # If the string doesn't start at a byte aligned offset then we'll
    # have to take slices out of it to check that each byte matches.
    for byte in stringBytes:
      let startDoc = self.offsetToDoc(start, false)
      let finish = start.addConstant(8)
      let endDoc = self.offsetToDoc(finish, false)
      let byteAccess = self.bitArraySliceToInt(bitArray.toDoc, startDoc, endDoc,
        readAction.endianness, readAction.signed)
      checks.add docvec(byteAccess, equality, int(byte))
      start = finish
  # Otherwise the check succeeds if all the byte checks succeed.
  join(checks, spaceDoubleAmpersandBreakDocument).nest(INDENT).group

proc sliceEnd(self: Variables, start: Offset, size: ReadSize, startDoc: Document): Document =
  ## The end of a slice that starts at `start` and is `size` long, as the
  ## three checks of literal segments compute it.
  let startBits = start.constantBits
  let sizeBits = size.constantBits
  if startBits.isSome and startBits.get == initBigInt(0):
    self.readSizeToDoc(size).get # unexpected catch all size
  elif startBits.isSome and sizeBits.isSome:
    toDoc($(startBits.get + sizeBits.get))
  else:
    docvec(startDoc, spacePlusSpaceDocument, self.readSizeToDoc(size).get)

proc literalIntSegmentBytesCheck(self: Variables, bitArray: string, literalInt: BigInt,
    readAction: ReadAction): Document =
  ## This generates all the checks that need to be performed to make sure a
  ## bit array segment (obtained with the read action passed as argument)
  ## matches with a literal int.
  let start = readAction.`from`
  let size = readAction.size
  let fromByte = start.constantBytes
  let sizeBytes = size.constantBytes
  if fromByte.isSome and sizeBytes.isSome:
    # If the number starts at a byte-aligned offset and is made of a
    # whole number of bytes then we can optimise this by checking that
    # all the bytes starting at the given offset match the int bytes.
    var fromByte = fromByte.get
    var checks: seq[Document]
    for byte in bitArraySegmentIntValueToBytes(literalInt, sizeBytes.get * initBigInt(8),
        readAction.endianness):
      let byteAccess = docvec(bitArray, dotByteAtOpenParenDocument, $fromByte,
        closeParenDocument)
      checks.add docvec(byteAccess, spaceTripleEqualSpaceDocument, int(byte))
      fromByte += initBigInt(1)
    join(checks, spaceDoubleAmpersandBreakDocument).nest(INDENT).group
  else:
    # Otherwise we have to take an int slice out of the bit array and
    # check it matches the expected value.
    let startDoc = self.offsetToDoc(start, false)
    let finish = self.sliceEnd(start, size, startDoc)
    let check = self.bitArraySliceToInt(bitArray.toDoc, startDoc, finish,
      readAction.endianness, readAction.signed)
    docvec(check, spaceTripleEqualSpaceDocument, $literalInt)

proc literalFloatSegmentBytesCheck(self: Variables, bitArray: string, expected: string,
    readAction: ReadAction): Document =
  ## This generates all the checks that need to be performed to make sure a
  ## bit array segment (obtained with the read action passed as argument)
  ## matches with a literal float.
  let equality = spaceTripleEqualSpaceDocument
  # Unlike literal integers and strings, for now we don't try and apply any
  # optimisation in the way we match on those: we take an entire slice,
  # convert it to a float and check if it matches the expected value.
  let startDoc = self.offsetToDoc(readAction.`from`, false)
  let finish = self.sliceEnd(readAction.`from`, readAction.size, startDoc)
  let check = self.bitArraySliceToFloat(bitArray.toDoc, startDoc, finish,
    readAction.endianness)
  docvec(check, equality, expected)

proc runtimeCheck(self: Variables, variable: Variable, runtimeCheck: RuntimeCheck): Document =
  ## Generates the document to perform a (possibly negated) runtime check on
  ## the given variable.
  let value = self.getValue(variable)
  case runtimeCheck.kind
  of rcString:
    docvec(value, spaceTripleEqualSpaceDocument, jsString(runtimeCheck.vString.value))
  of rcFloat:
    docvec(value, spaceTripleEqualSpaceDocument,
      floatFromValue(runtimeCheck.vFloat.floatValue.value))
  of rcInt:
    docvec(value, spaceTripleEqualSpaceDocument, $runtimeCheck.vInt.intValue)
  of rcStringPrefix:
    docvec(value, dotStartsWithOpenParenDocument, jsString(runtimeCheck.vStringPrefix.prefix),
      closeParenDocument)
  of rcBitArray:
    let test = runtimeCheck.vBitArray.test
    case test.kind
    # In this case we need to check that the remaining part of the
    # bit array has a whole number of bytes.
    of btCatchAllIsBytes:
      let sizeSoFar = test.vCatchAllIsBytes.sizeSoFar
      if sizeSoFar.isZero:
        docvec(value, dotBitSizeModulo8Document, spaceTripleEqualSpaceDocument, zeroDocument)
      else:
        let sizeSoFarDoc = self.offsetToDoc(sizeSoFar, true)
        let remainingBits = docvec(value, dotBitSizeMinusSpaceDocument, sizeSoFarDoc)
        docvec(openParenDocument, remainingBits, closeParenModulo8Document,
          spaceTripleEqualSpaceDocument, zeroDocument)
    of btReadSizeIsNotNegative:
      docvec(self.readSizeToDoc(test.vReadSizeIsNotNegative.size).get, # empty size
        spaceGtEqZeroDocument)
    of btSegmentIsFiniteFloat:
      let readAction = test.vSegmentIsFiniteFloat.readAction
      let startDoc = self.offsetToDoc(readAction.`from`, false)
      let finish = self.sliceEnd(readAction.`from`, readAction.size, startDoc)
      let check = self.bitArraySliceToFloat(value.toDoc, startDoc, finish,
        readAction.endianness)
      docvec(globalThisDotNumberDotIsFiniteOpenParenDocument, check, closeParenDocument)
    # Here we need to make sure that the bit array has a specific
    # size.
    of btSize:
      let operator =
        case test.vSize.operator
        of soGreaterEqual: spaceGtEqSpaceDocument
        of soEqual: spaceTripleEqualSpaceDocument
      let size = self.offsetToDoc(test.vSize.size, false)
      docvec(value, dotBitSizeDocument, operator, size)
    # Finally, here we need to check that a given portion of the
    # bit array matches a given value.
    of btMatch:
      let expected = test.vMatch.value
      let readAction = test.vMatch.readAction
      case expected.kind
      of bmLiteralString:
        self.literalStringSegmentBytesCheck(value, expected.vLiteralString.bytes, readAction)
      of bmLiteralFloat:
        self.literalFloatSegmentBytesCheck(value, expected.vLiteralFloat, readAction)
      of bmLiteralInt:
        self.literalIntSegmentBytesCheck(value, expected.vLiteralInt.value, readAction)
      of bmVariable, bmDiscard, bmAssign:
        raiseAssert "unreachable"
  # When checking on a tuple there's always going to be a single choice
  # and the code generation will always skip generating the check for it
  # as the type system ensures it must match.
  of rcTuple: raiseAssert "tried generating runtime check for tuple"
  of rcVariant:
    let v = runtimeCheck.vVariant
    # Some variants like `Bool` and `Result` are special cased and checked
    # in a different way from all other variants.
    if variable.typ.isBool:
      if v.match.usedName == "True": value.toDoc
      else: docvec(exclamationMarkDocument, value)
    else:
      if variable.typ.isResult and v.match.module.isNone:
        if v.index == 0:
          self.expressionGenerator.tracker.okUsed = true
        else:
          self.expressionGenerator.tracker.errorUsed = true
      let qualification =
        if v.match.module.isSome: "$" & v.match.module.get & "." else: ""
      # If this variant has no fields, register it as being used
      # so that we know to import it.
      if v.fields.len == 0:
        let named = variable.typ.namedTypeNameAndPackage
        if named.isSome:
          let (package, module, typeName) = named.get
          self.expressionGenerator.tracker.variantsUsedInInstanceof.incl TypeVariant(
            package: package, module: module, typeName: typeName,
            name: v.match.variantName)
      docvec(value, spaceInstanceOfSpaceDocument, qualification, v.match.usedName)
  of rcNonEmptyList:
    self.expressionGenerator.tracker.listNonEmptyClassUsed = true
    docvec(value, spaceInstanceOfNonEmptyDocument)
  of rcEmptyList:
    self.expressionGenerator.tracker.listEmptyClassUsed = true
    docvec(value, spaceInstanceOfEmptyDocument)

proc recordCheckAssignments(self: Variables, variable: Variable, check: RuntimeCheck) =
  ## In case the check introduces new variables, this will record their
  ## actual value to be used by later checks and assignments.
  let value = self.getValue(variable)
  case check.kind
  of rcInt, rcFloat, rcString, rcEmptyList: discard
  of rcBitArray:
    for (segmentName, readAction) in check.vBitArray.test.referencedSegmentPatterns:
      self.setSegmentValue(variable, segmentName, readAction)
  of rcStringPrefix:
    let prefixSize = utf16NoEscapeLen(check.vStringPrefix.prefix)
    self.setValue(check.vStringPrefix.rest, value & ".slice(" & $prefixSize & ")")
  of rcTuple:
    for i, element in check.vTuple.elements:
      self.setValue(element, value & "[" & $i & "]")
  of rcVariant:
    for i, field in check.vVariant.fields:
      let access =
        if i in check.vVariant.labels:
          value & "." & maybeEscapeProperty(check.vVariant.labels[i])
        else:
          value & "[" & $i & "]"
      self.setValue(field, access)
  of rcNonEmptyList:
    self.setValue(check.vNonEmptyList.first, value & ".head")
    self.setValue(check.vNonEmptyList.rest, value & ".tail")

proc bitArraySegmentAssignments(self: Variables, check: RuntimeCheck): seq[Document] =
  ## A runtime check might need to reference some bit array segments in its
  ## check (for example if a bit array length depends on a previous segment).
  ## This function returns a vector with all the assignments needed to bring
  ## the referenced segments into scope, so they're available to use for the
  ## runtime check.
  for (segment, _) in check.referencedSegmentPatterns:
    # If the segment was already bound to a variable in this scope we
    # don't need to generate any further assignment for it. We will just
    # reuse that existing variable when we need to access this segment
    if self.segmentIsBoundInScope(segment):
      continue
    let variableName = self.nextLocalVar(segment)
    let segmentValue = self.getSegmentValue(segment).get
      # segment referenced in a check before being created
    self.bindSegment(variableName, segment)
    result.add letDoc(variableName, segmentValue)

# -- The case printer ---------------------------------------------------------

template insideEnclosingScope(self: CasePrinter, run: untyped): untyped =
  ## Generate code that goes directly into the enclosing JavaScript scope,
  ## with no wrapping if-else block to contain it, then put back the user
  ## variables that were in scope beforehand.
  ##
  ## User variables bound in the branch go out of scope at its end, so their
  ## counters are reset and later references resolve to the outer bindings.
  ## Compiler synthesised variables (the `$` case subjects, `_pipe`,
  ## `_block`, ...) can't be referenced by user code and their declarations
  ## leak into this scope. Restoring only the user-variable counters leaves
  ## the synthesised counters advanced, so later code can't redeclare one of
  ## them, and the high-water marks keep any user variable that leaked out of
  ## the branch from being redeclared by a later `let`.
  let oldUserVariables =
    case self.kind
    of pkCase: self.variables.expressionGenerator.currentScope.userVariables
    of pkLetAssert: initTable[string, int]()
  let oldNames = self.variables.scopedVariableNames
  let oldSegments = self.variables.segmentValues
  let oldSegmentNames = self.variables.scopedSegmentNames
  let enclosingOutput = block:
    run
  case self.kind
  of pkCase:
    self.variables.expressionGenerator.currentScope.restoreUserVariables(oldUserVariables)
  of pkLetAssert: discard
  self.variables.scopedVariableNames = oldNames
  self.variables.segmentValues = oldSegments
  self.variables.scopedSegmentNames = oldSegmentNames
  enclosingOutput

template insideNewScope(self: CasePrinter, run: untyped): untyped =
  # Since we use reassignment for `let assert`, we can't reset the scope
  # as it loses data about the assigned variables.
  let oldScope =
    case self.kind
    of pkCase: self.variables.expressionGenerator.currentScope
    of pkLetAssert: Scope()
  let oldNames = self.variables.scopedVariableNames
  let oldSegments = self.variables.segmentValues
  let oldSegmentNames = self.variables.scopedSegmentNames
  let newScopeOutput = block:
    run
  case self.kind
  of pkCase: self.variables.expressionGenerator.currentScope = oldScope
  of pkLetAssert: discard
  self.variables.scopedVariableNames = oldNames
  self.variables.segmentValues = oldSegments
  self.variables.scopedSegmentNames = oldSegmentNames
  newScopeOutput

proc decision(self: CasePrinter, decision: ptr Decision): CaseBody

proc bodyReturnsSubject(self: CasePrinter, body: Body): bool =
  ## Whether the clause `body` belongs to just rebuilds and returns one of
  ## the case subjects, like `Ok(value) -> Ok(value)` or `n -> n`.
  if self.kind != pkCase:
    return false
  self.clauses[body.clauseIndex].returnedSubject.isSome

func bodyUsesValue(body: Body, derived: HashSet[int]): bool =
  ## Whether any value bound by `body` is one of the `derived` variables,
  ## that is the variable we're deciding whether to bind and everything the
  ## switch's checks pull out of it.
  for (_, value) in body.bindings:
    let id =
      case value.kind
      of bdvVariable: value.vVariable.id
      of bdvBitArraySlice: value.vBitArraySlice.bitArray.id
      of bdvStringSlice: value.vStringSlice.subject.id
      of bdvLiteralString, bdvLiteralInt, bdvLiteralFloat: -1
    if id >= 0 and id in derived:
      return true
  false

proc decisionUsesValue(self: CasePrinter, decision: Decision, derived: HashSet[int]): bool =
  ## Whether `decision` uses the value of one of the `derived` variables.
  case decision.kind
  of deFail: false
  of deRun:
    # A clause that just returns one of the case subjects reuses it
    # directly and its bindings are never used, so they can't make us
    # recompute anything.
    if self.bodyReturnsSubject(decision.vRun.body): false
    # Otherwise, we need to check if the body uses any of the derived
    # variables.
    else: bodyUsesValue(decision.vRun.body, derived)
  of deGuard:
    # A guarded body is different: even when it returns a subject, the
    # bindings its check needs are used before the check itself, so
    # those still count.
    bodyUsesValue(decision.vGuard.ifTrue, derived) or
      self.decisionUsesValue(decision.vGuard.ifFalse[], derived)
  of deSwitch:
    # A nested switch checks the value it switches on, so if that is
    # one of the derived variables then the value is used here no
    # matter what the branches go on to do. Otherwise it's only used if
    # one of those branches uses it.
    if decision.vSwitch.`var`.id in derived:
      return true
    for (_, choice) in decision.vSwitch.choices:
      if self.decisionUsesValue(choice, derived):
        return true
    self.decisionUsesValue(decision.vSwitch.fallback[], derived)

proc valueUsedMoreThanOnce(self: CasePrinter, variable: Variable,
    choices: openArray[(RuntimeCheck, Decision)], fallback: Decision,
    fallbackCheck: FallbackCheck): bool =
  ## Returns whether the value of `var` is going to be used more than once by
  ## the switch made up of `choices` and `fallback`.
  ##
  ## A variable that is not bound to a name has its value inlined at every
  ## reference, and any variable derived from it (for example `x.tail` or
  ## `x[0]`) embeds that whole expression. So a single reference costs
  ## nothing, while any further one recomputes the work a binding would have
  ## done just once.
  # Every choice uses the value to perform its own check, so more than
  # one choice already means more than one use.
  if choices.len > 1:
    return true
  # Otherwise there's exactly one choice (`switch` returns early when
  # there's none) and its check is the first use, so the value gets used
  # again as soon as any of the branches does.
  let derived = derivedVariables(variable, choices, fallbackCheck)
  for (_, decision) in choices:
    if self.decisionUsesValue(decision, derived):
      return true
  self.decisionUsesValue(fallback, derived)

proc bodyExpression(self: CasePrinter, clauseIndex: int): BodyExpression =
  # If we are not in a `case` expression, there is no additional code to
  # execute when a branch matches; we only assign variables bound in the
  # pattern.
  if self.kind != pkCase:
    return BodyExpression(kind: beExpressions, document: emptyDocument)
  let clause = addr self.clauses[clauseIndex] # invalid clause index
  let subjectIndex = clause[].returnedSubject
  if subjectIndex.isSome:
    let variable = self.assignments[subjectIndex.get].name # case with no subjects
    BodyExpression(kind: beVariable,
      document: self.variables.expressionGenerator.wrapReturn(variable.toDoc))
  else:
    BodyExpression(kind: beExpressions,
      document: self.variables.expressionGenerator.expressionFlatteningBlocks(clause[].then))

proc assignmentNoMatch(self: CasePrinter, subject: Document, kind: AssignmentKind[TypedExpr],
    subjectLocation, patternLocation: SrcSpan): Document =
  if kind.kind != akAssert:
    raiseAssert "inexhaustive let made it to code generation"
  let location = kind.vAssert.location
  let generator = self.variables.expressionGenerator
  let message =
    if kind.vAssert.message.isNone:
      jsString("Pattern match failed, no pattern matched the value.")
    else:
      generator.notInTailPosition(strict()):
        generator.wrapExpression(kind.vAssert.message.get)
  generator.throwError("let_assert", message, location, @[
    ("value", subject),
    ("start", location.start.toDoc),
    ("end", subjectLocation.stop.toDoc),
    ("pattern_start", patternLocation.start.toDoc),
    ("pattern_end", patternLocation.stop.toDoc)])

proc switch(self: CasePrinter, variable: Variable, choices: ptr seq[(RuntimeCheck, Decision)],
    fallback: ptr Decision, fallbackCheck: FallbackCheck): CaseBody =
  # If there's just a single choice we can just generate the code for
  # it: no need to do any checking, we know it must match!
  if choices[].len == 0:
    # However, if the choice had an associated check (that is, it was
    # not just a simple catch all) we need to keep track of all the
    # variables brought into scope by the (always) successfull check.
    if fallbackCheck.kind == fcRuntimeCheck:
      self.variables.recordCheckAssignments(variable, fallbackCheck.vRuntimeCheck.check[])
    # We can't use `inside_new_scope` here: the code we generate goes
    # directly into the enclosing scope, there's no wrapping if-else
    # block to contain it.
    return self.insideEnclosingScope(self.decision(fallback))

  # Otherwise we'll have to generate a series of if-else to check which
  # pattern is going to match!
  var assignments: seq[Document]
  if not self.variables.isBoundInScope(variable) and
      self.valueUsedMoreThanOnce(variable, choices[], fallback[], fallbackCheck):
    # If the variable we need to perform a check on is not already bound
    # in scope we will be binding it to a new made up name. This way we
    # can also reference this exact name in further checks instead of
    # recomputing the value each time.
    #
    # If the value is only ever used once there's nothing to share the
    # name with, so binding it would just add a statement and stop the
    # resulting `if` from being merged into the enclosing one.
    let name = self.variables.nextLocalVar(ASSIGNMENT_VAR)
    let value = self.variables.getValue(variable)
    self.variables.bindName(name, variable)
    assignments.add letDoc(name, value.toDoc)

  # Variable storing the character code for the first character of a string.
  # This is only declared if multiple patterns match on just the first
  # character, as it allows us to avoid calling `.startsWith` multiple times
  # and just call `.charCodeAt(0)` once, which is much faster.
  let firstCharacterVariable =
    if multipleSingleCharacterPrefixChecks(choices[]):
      let name = self.variables.nextLocalVar(ASSIGNMENT_VAR)
      let str = self.variables.getValue(variable)
      let firstCharacter = docvec(str, dotCharCodeAtZeroDocument)
      assignments.add letDoc(name, firstCharacter)
      some(name)
    else:
      none(string)

  var ifBody = statementsBody(emptyDocument)
  for i in 0 ..< choices[].len:
    let check = addr choices[][i][0]
    let decision = addr choices[][i][1]
    self.variables.recordCheckAssignments(variable, check[])

    # For each check we generate:
    # - the document to perform such check
    # - the body to run if the check is successful
    # - the assignments we need to bring all the bit array segments
    #   referenced by this check
    let (checkDoc, body, segmentAssignments) = self.insideNewScope:
      let segmentAssignments = self.variables.bitArraySegmentAssignments(check[])
      # If the pattern matches on a single character, use the character
      # code instead of `.startsWith`.
      let code = singleCharacterPrefixCode(check[])
      let checkDoc =
        if code.isSome:
          let firstCharacter =
            if firstCharacterVariable.isSome:
              firstCharacterVariable.get.toDoc
            else:
              # This is the only single-character match in this `case`
              # expression, so we don't bind it to a variable and just
              # call `.charCodeAt` inline. This is still faster than
              # `.startsWith`.
              let str = self.variables.getValue(variable)
              docvec(str, dotCharCodeAtZeroDocument)
          docvec(firstCharacter, spaceTripleEqualSpaceDocument, code.get)
        else:
          self.variables.runtimeCheck(variable, check[])
      let body = self.decision(decision)
      (checkDoc, body, segmentAssignments)
    assignments.add segmentAssignments

    var finalCheck, finalBody: Document
    case body.kind
    of cbIf:
      # If we have a statement like this:
      # ```javascript
      # if (x) {
      #   if (y) {
      #     ...
      #   }
      # }
      # ```
      #
      # We can transform it into:
      # ```javascript
      # if (x && y) {
      #   ...
      # }
      # ```
      finalCheck = docvec(checkDoc, spaceDoubleAmpersandBreakDocument, body.check)
      finalBody = body.body
    of cbIfElse:
      # The following code is a pretty common pattern in the code
      # generated by decision trees:
      #
      # ```javascript
      # if (something) {
      #   if (something_else) {
      #     do_thing()
      #   } else {
      #     do_fallback()
      #   }
      # } else {
      #   do_fallback()
      # }
      # ```
      #
      # Here, the `do_fallback()` branch is repeated, which we want
      # to avoid if possible. In this case, we can transform the above
      # code into the following:
      #
      # ```javascript
      # if (something && something_else) {
      #   do_thing()
      # } else {
      #   do_fallback()
      # }
      # ```
      #
      # This only works if both `else` branches run the same code,
      # otherwise we would be losing information.
      # It also only works if the inner statement has only a single
      # `else` clause, and not multiple `else if`s.
      if body.fallbackDecision[] == fallback[]:
        finalCheck = docvec(checkDoc, spaceDoubleAmpersandBreakDocument, body.check)
        finalBody = body.body
      else:
        finalCheck = checkDoc
        finalBody = body.intoDoc
    of cbStatements, cbIfElseChain:
      finalCheck = checkDoc
      finalBody = body.body

    if i == 0:
      # The first statement will always be an `if`
      ifBody = CaseBody(kind: cbIf, check: finalCheck, body: finalBody)
    else:
      # If this is the second check, the `if` becomes `else if`
      let previous =
        case ifBody.kind
        of cbIf, cbIfElse: ifBody.intoDoc
        of cbIfElseChain, cbStatements: ifBody.body
      ifBody = CaseBody(kind: cbIfElseChain, body: docvec(previous, " else if (",
        checkDoc(finalCheck), closeParenSpaceDocument, breakBlock(finalBody)))

  # In case there's some new variables we can extract after the
  # successful final check we store those. But we don't need to perform
  # the check itself: the type system ensures that, if we ever get here,
  # the check is going to match no matter what!
  if fallbackCheck.kind == fcRuntimeCheck:
    self.variables.recordCheckAssignments(variable, fallbackCheck.vRuntimeCheck.check[])

  let elseBody = self.insideNewScope(self.decision(fallback))
  let document =
    if elseBody.isEmpty:
      ifBody
    elif ifBody.kind == cbIf:
      # When the `if` body is empty the check gets negated and the else
      # body becomes the entire statement, so it needs a block of its own
      # rather than being joined onto an `else` keyword.
      let elseDoc =
        if ifBody.body.isEmpty: breakBlock(elseBody.intoDoc)
        else: elseBody.documentAfterElse
      CaseBody(kind: cbIfElse, check: ifBody.check, body: ifBody.body, elseBody: elseDoc,
        fallbackDecision: fallback)
    else:
      CaseBody(kind: cbIfElseChain, body: docvec(ifBody.intoDoc, spaceElseSpaceDocument,
        elseBody.documentAfterElse))

  if assignments.len == 0:
    document
  else:
    statementsBody(joinWithLine(join(assignments, lineDocument), document.intoDoc))

proc decisionGuard(self: CasePrinter, guard: int, ifTrue: Body,
    ifFalse: ptr Decision): CaseBody =
  if self.kind != pkCase:
    raiseAssert "Guards cannot appear in let assert decision trees"
  let guard = self.clauses[guard].guard.get # invalid clause index, missing guard

  # Before generating the if-else condition we want to generate all the
  # assignments that will be needed by the guard condition so we can rest
  # assured they are in scope and the guard check can use those.
  let guardVariables = guard.referencedVariables
  var checkBindings, ifTrueBindings: seq[(string, BoundValue)]
  for binding in ifTrue.bindings:
    if binding[0] in guardVariables: checkBindings.add binding
    else: ifTrueBindings.add binding

  let (checkBindingsDoc, check, ifTrueDoc) = self.insideEnclosingScope:
    # check_bindings and if_true generation have to be in this scope so that pattern-bound
    # variables used in guards don't leak into other case branches (if_false).
    # The check bindings are emitted before the `if`, so they end up in
    # the enclosing scope and their names have to stay reserved there.
    let checkBindingsDoc = self.variables.bindingsDoc(checkBindings)
    let check = self.variables.expressionGenerator.guard(guard)
    # All the other bindings that are not needed by the guard check will
    # end up directly in the body of the if clause.
    let ifTrueBindingsDoc = self.variables.bindingsDoc(ifTrueBindings)
    let ifTrueBody = self.bodyExpression(ifTrue.clauseIndex)
    let ifTrueDoc =
      case ifTrueBody.kind
      of beVariable: ifTrueBody.document
      of beExpressions: joinWithLine(ifTrueBindingsDoc, ifTrueBody.document)
    (checkBindingsDoc, check, ifTrueDoc)

  let ifFalseBody = self.insideNewScope(self.decision(ifFalse))

  # We can now piece everything together into a case body!
  let ifDoc =
    if ifFalseBody.isEmpty:
      CaseBody(kind: cbIf, check: check, body: ifTrueDoc)
    else:
      CaseBody(kind: cbIfElse, check: check, body: ifTrueDoc,
        elseBody: ifFalseBody.documentAfterElse, fallbackDecision: ifFalse)

  if checkBindingsDoc.isEmpty:
    ifDoc
  else:
    statementsBody(joinWithLine(checkBindingsDoc, ifDoc.intoDoc))

proc decision(self: CasePrinter, decision: ptr Decision): CaseBody =
  case decision[].kind
  of deFail:
    if self.kind == pkLetAssert:
      statementsBody(self.assignmentNoMatch(self.subject.toDoc, self.letKind,
        self.subjectLocation, self.patternLocation))
    else:
      raiseAssert "Invalid decision tree reached code generation"
  of deRun:
    let body = decision[].vRun.body
    let location =
      case self.kind
      of pkCase: self.clauses[body.clauseIndex].location # invalid clause index
      of pkLetAssert:
        case self.variables.variableAssignment
        # When the variables are being declared, they
        # correspond to the pattern.
        of vaDeclare: self.patternLocation
        # When the variables are being assigned, they
        # correspond to the subject.
        of vaReassign: self.subjectLocation
    let sourceMapTracker = self.variables.expressionGenerator.sourceMapTracker(location.start)
    let bindings = docvec(sourceMapTracker, self.variables.bindingsDoc(body.bindings))
    let bodyExpression = self.bodyExpression(body.clauseIndex)
    let document =
      case bodyExpression.kind
      of beVariable: bodyExpression.document
      of beExpressions: joinWithLine(bindings, bodyExpression.document)
    statementsBody(document)
  of deSwitch:
    let s = addr decision[].vSwitch
    self.switch(s[].`var`, addr s[].choices, cast[ptr Decision](s[].fallback),
      s[].fallbackCheck)
  of deGuard:
    let g = addr decision[].vGuard
    self.decisionGuard(g[].guard, g[].ifTrue, cast[ptr Decision](g[].ifFalse))

# -- Entry points -----------------------------------------------------------

proc decisionCase(compiledCase: CompiledCase, clauses: openArray[TypedClause],
    subjects: openArray[TypedExpr], generator: ExprGenerator): Document =
  ## Upstream `case`.
  let scopePosition = generator.scopePosition
  let variables = newVariables(generator, vaDeclare)
  let assignments = variables.assignCaseSubjects(compiledCase, subjects)
  let printer = CasePrinter(kind: pkCase, variables: variables, assignments: assignments,
    clauses: @clauses)
  let tree = unsafeAddr compiledCase.tree
  let decision =
    if tree[].kind == deGuard and not scopePosition.isTail:
      # Printing needs extra care if we're dealing with a sort of "degenerate"
      # tree that immediately starts with a guard node.
      # Code generation for guard nodes require defining variables outside of
      # the safe scope of the generated `if` statement. So if we were to just
      # generate code like usual we run the risk of leaking variables in the
      # outer scope:
      #
      # ```case
      # case 11 {
      #   n if n == 10 -> todo
      #   _ -> todo
      # }
      #
      # let n = 12
      # ```
      #
      # That case would have us generate something like this:
      #
      # ```js
      # let n = 11
      # if (n === 10) { todo } else { todo }
      #
      # // If we don't wrap it in a block that `n = 11` definition that was
      # // introduced would end up clashing with the `let n = 12` that comes
      # // later!
      # ```
      #
      # So in this special case we have to wrap everything in a block.
      breakBlock(printer.insideNewScope(printer.decision(tree)).intoDoc)
    else:
      printer.insideEnclosingScope(printer.decision(tree)).intoDoc
  let tracker =
    if subjects.len > 0: generator.sourceMapTracker(subjects[0].location.start)
    else: emptyDocument
  docvec(tracker, assignmentsToDoc(generator, assignments), decision).forceBreak

proc decisionLet(compiledCase: CompiledCase, subject: TypedExpr, kind: AssignmentKind[TypedExpr],
    generator: ExprGenerator, pattern: TypedPattern): Document =
  ## Upstream `let_`.
  let scopePosition = generator.scopePosition
  let tree = unsafeAddr compiledCase.tree
  let variableAssignmentKind =
    # If the binding is exhaustive (so no runtime checks need to be done), then
    # assignments don't need to be separate from declarations.
    if tree[].kind == deSwitch and tree[].vSwitch.choices.len == 0 and
        tree[].vSwitch.fallback[].kind == deRun:
      vaDeclare
    else:
      vaReassign
  let variables = newVariables(generator, variableAssignmentKind)
  let assignment = variables.assignLetSubject(compiledCase, subject)
  let assignmentName = assignment.name
  let assignments = @[assignment]
  let patternLocation = pattern.location
  let printer = CasePrinter(kind: pkLetAssert, variables: variables, assignments: assignments,
    letKind: kind, subjectLocation: subject.location, patternLocation: patternLocation,
    subject: assignmentName)
  let decision = printer.decision(tree)
  let assignmentsDoc = assignmentsToDoc(generator, assignments)
  let beginningAssignments =
    case variableAssignmentKind
    # If the decision tree will generate declarations, don't declare them here.
    of vaDeclare: emptyDocument
    # If the decision tree will only assign, declare the variables here.
    of vaReassign:
      # When we generate `let assert` statements, we want to produce code like
      # this:
      # ```javascript
      # let some_var;
      # let other_var;
      # if (condition_to_check_pattern) {
      #   some_var = x;
      #   other_var = y;
      # }
      # ```
      # This generates the code for binding the initial variables before the
      # check so the scoping of them is correct.
      #
      # We must generate this after we generate the code for the decision tree
      # itself as we might be re-binding variables which are used in the checks
      # to determine whether the pattern matches or not.
      var docs: seq[Document]
      for boundVariable in pattern.boundVariables:
        docs.add docvec(letSpaceDocument, generator.localVar(boundVariable.variableName),
          semicolonDocument, lineDocument)
      concat(docs)
  let doc = docvec(assignmentsDoc, beginningAssignments, decision.intoDoc)
  case scopePosition.kind
  of poExpression, poStatement: doc
  of poTail:
    docvec(doc, lineDocument, "return ", assignmentName, semicolonDocument)
  of poAssign:
    docvec(doc, lineDocument, scopePosition.vAssign, spaceEqualSpaceDocument, assignmentName,
      semicolonDocument)
