## Tests of ours for the typed tree (`ast/typed.nim`, `ast/typed_functions.nim`,
## `ast/constant_typed.nim`, the typed half of `ast.nim`, `typ/in_tree.nim`,
## `ast/visit.nim`):
## small typed trees built by hand, the way the type checker will build them.
## Upstream tests these functions through the type checker and the language
## server (`ast/tests.rs`); those tests come with them.

import std/sets
import gleam_in_nim/typ # `typ` exports `ast`: one import gives the tree and its types.
import gleam_in_nim/ast/visit

func span(start, stop: int): SrcSpan =
  initSrcSpan(start, stop)

func origin(name: string): VariableOrigin =
  VariableOrigin(
    syntax: VariableSyntax(kind: vsVariable, vVariable: name),
    declaration: VariableDeclaration(kind: vdLetPattern),
  )

func named(module, name: string, arguments: seq[Type] = @[]): Type =
  Type(
    kind: tpNamed,
    vNamed: TypeNamed(
      publicity: Publicity(kind: pbPublic),
      package: "thepackage",
      module: module,
      name: name,
      arguments: arguments,
    ),
  )

func intExpr(value: int, start = 0, stop = 1): TypedExpr =
  TypedExpr(
    kind: teInt,
    vInt: TypedExprInt(
      location: span(start, stop), typ: intType(), value: $value, intValue: initBigInt(value)
    ),
  )

func stringExpr(value: string, start = 0, stop = 1): TypedExpr =
  TypedExpr(
    kind: teString,
    vString: TypedExprString(location: span(start, stop), typ: stringType(), value: value),
  )

func localVar(name: string, typ: Type, start = 0, stop = 1): TypedExpr =
  TypedExpr(
    kind: teVar,
    vVar: TypedExprVar(
      location: span(start, stop),
      name: name,
      constructor: ValueConstructor(
        publicity: Publicity(kind: pbPrivate),
        variant: ValueConstructorVariant(
          kind: vcLocalVariable,
          vLocalVariable: ValueConstructorVariantLocalVariable(
            location: span(100, 101), origin: origin(name)
          ),
        ),
        typ: typ,
      ),
    ),
  )

func recordVar(name: string, arity: int, typ: Type, module = "themodule"): TypedExpr =
  ## A record constructor used by its name: `Wibble`.
  TypedExpr(
    kind: teVar,
    vVar: TypedExprVar(
      location: span(0, name.len),
      name: name,
      constructor: ValueConstructor(
        publicity: Publicity(kind: pbPublic),
        variant: ValueConstructorVariant(
          kind: vcRecord,
          vRecord: ValueConstructorVariantRecord(
            name: name,
            arity: arity,
            location: span(200, 210),
            module: module,
            variantsCount: 2,
            variantIndex: 1,
            documentation: some("A wibble."),
          ),
        ),
        typ: typ,
      ),
    ),
  )

func call(fun: TypedExpr, typ: Type, arguments: varargs[TypedExpr]): TypedExpr =
  var callArguments: seq[TypedCallArg]
  for argument in arguments:
    callArguments.add TypedCallArg(location: argument.location, value: argument)
  TypedExpr(
    kind: teCall,
    vCall: TypedExprCall(
      location: span(0, 20), typ: typ, fun: box(fun), arguments: callArguments
    ),
  )

func println(): TypedExpr =
  ## `io.println`, an impure function of another module.
  TypedExpr(
    kind: teModuleSelect,
    vModuleSelect: TypedExprModuleSelect(
      location: span(0, 10),
      fieldStart: 3,
      typ: Type(kind: tpFn, vFn: TypeFn(arguments: @[stringType()], returns: nilType())),
      label: "println",
      moduleName: "gleam/io",
      moduleAlias: "io",
      constructor: ModuleValueConstructor(
        kind: mvFn,
        vFn: ModuleValueConstructorFn(
          location: span(300, 310), module: "gleam/io", name: "println", purity: puImpure
        ),
      ),
    ),
  )

func expression(e: TypedExpr): TypedStatement =
  TypedStatement(kind: stExpression, vExpression: e)

func blockExpr(statements: varargs[TypedStatement]): TypedExpr =
  TypedExpr(
    kind: teBlock, vBlock: TypedExprBlock(location: span(0, 30), statements: @statements)
  )

func varPattern(name: string, typ: Type, start = 0, stop = 1): TypedPattern =
  TypedPattern(
    kind: paVariable,
    vVariable: PatternVariable[Type](
      location: span(start, stop), name: name, typ: typ, origin: origin(name)
    ),
  )

func intPattern(value: int): TypedPattern =
  TypedPattern(
    kind: paInt,
    vInt: PatternInt(location: span(0, 1), value: $value, intValue: initBigInt(value)),
  )

let wibble = named("themodule", "Wibble")

block types:
  # A type is a ref: it is shared, and a prelude type is built new each time.
  doAssert intType().kind == tpNamed and intType().vNamed.name == "Int"
  doAssert intType().vNamed.module == PRELUDE_MODULE_NAME
  doAssert intType().isInt and not floatType().isInt and not wibble.isInt
  doAssert boolWithVariant(some(true)).vNamed.inferredVariant == some(0)
  doAssert boolWithVariant(some(false)).vNamed.inferredVariant == some(1)
  doAssert boolType().vNamed.inferredVariant.isNone
  doAssert tupleType(@[intType(), stringType()]).vTuple.elements.len == 2

  # A type variable is the one thing that changes after it is built: linking
  # it is seen by every type that holds it.
  let variable = TypeVar(kind: tvUnbound, vUnbound: TypeVarUnbound(id: 1))
  let a = Type(kind: tpVar, vVar: TypeVarFields(typ: variable))
  let b = Type(kind: tpVar, vVar: TypeVarFields(typ: variable))
  doAssert not a.isInt and not b.isInt
  variable[] = TypeVarObj(kind: tvLink, vLink: TypeVarLink(typ: intType()))
  doAssert a.isInt and b.isInt

  doAssert not Deprecation().isDeprecated
  doAssert Deprecation(kind: dpDeprecated, vDeprecated: DeprecationDeprecated(message: "old")).isDeprecated

block literalsAndTypes:
  let one = intExpr(1)
  doAssert one.typ.isInt and one.location == span(0, 1)
  doAssert one.isLiteral and one.isKnownBool and one.isPureValueConstructor
  doAssert one.isNonZeroCompileTimeNumber and not one.isZeroCompileTimeNumber
  doAssert intExpr(0).isZeroCompileTimeNumber and not stringExpr("a").isZeroCompileTimeNumber
  doAssert one.asIntLiteral == some(initBigInt(1)) and stringExpr("a").asIntLiteral.isNone
  doAssert stringExpr("a").isLiteralString and not one.isLiteralString
  doAssert one.definitionLocation.isNone and one.getDocumentation.isNone
  doAssert one.calledFunctionPurity == puUnknown

  let x = localVar("x", wibble, 4, 5)
  doAssert x.isVar and x.typ == wibble and not x.isLiteral
  doAssert x.definitionLocation == some(DefinitionLocation(span: span(100, 101)))
  doAssert x.getDocumentation == some("A locally defined variable.")
  doAssert x.varConstructor.get[1] == "x"

  let negated = TypedExpr(
    kind: teNegateBool, vNegateBool: TypedExprNegateBool(location: span(0, 2), value: box(x))
  )
  doAssert negated.typ.vNamed.name == "Bool" and negated.isPureValueConstructor

block records:
  let constructor = recordVar("Wibble", 2, wibble)
  doAssert constructor.isRecordLiteral and constructor.isRecordConstructorFunction
  doAssert constructor.recordConstructorVariantName == some("Wibble")
  doAssert constructor.variantIndex == some(1) and constructor.recordConstructorArity == some(2)
  doAssert constructor.getDocumentation == some("A wibble.")
  doAssert constructor.definitionLocation ==
    some(DefinitionLocation(module: some("themodule"), span: span(200, 210)))
  doAssert constructor.calledFunctionPurity == puPure
  doAssert constructor.moduleFunctionName.isNone
  doAssert not constructor.isLiteral # it takes arguments
  doAssert recordVar("Wobble", 0, wibble).isLiteral
  doAssert not recordVar("Wobble", 0, wibble).isRecordConstructorFunction

  let built = call(constructor, wibble, intExpr(1), stringExpr("a"))
  doAssert built.isRecordLiteral and built.isLiteral and built.isPureValueConstructor
  doAssert built.variantIndex == some(1) and built.callArguments.get.len == 2
  doAssert not call(constructor, wibble, intExpr(1), localVar("x", wibble)).isLiteral

block purity:
  let printed = call(println(), nilType(), stringExpr("Hello"))
  doAssert printed.isPrintln and expression(printed).isPrintln
  doAssert not printed.isPureValueConstructor
  doAssert println().calledFunctionPurity == puImpure
  doAssert println().isPureValueConstructor # selecting it is pure, calling it is not
  doAssert println().moduleFunctionName == some(("gleam/io", "println"))
  doAssert println().isModuleSelect and println().definitionLocation ==
    some(DefinitionLocation(module: some("gleam/io"), span: span(300, 310)))
  doAssert not call(println(), nilType(), intExpr(1), intExpr(2)).isPrintln

  let pure = blockExpr(expression(intExpr(1)), expression(stringExpr("a", 5, 8)))
  doAssert pure.isPureValueConstructor
  doAssert pure.typ.vNamed.name == "String" # the type of a block is its last statement's
  doAssert pure.typeDefiningLocation == span(5, 8) and pure.lastLocation == span(5, 8)
  doAssert pure.location == span(0, 30)
  doAssert not blockExpr(expression(printed)).isPureValueConstructor

  let panic = TypedExpr(kind: tePanic, vPanic: TypedExprPanic(location: span(0, 5), typ: wibble))
  doAssert panic.isPanic and not panic.isPureValueConstructor
  let todo = TypedExpr(
    kind: teTodo,
    vTodo: TypedExprTodo(location: span(0, 4), kind: TodoKind(kind: tdKeyword), typ: wibble),
  )
  doAssert todo.isTodoWithNoMessage and not panic.isTodoWithNoMessage

block statements:
  let assignment = TypedStatement(
    kind: stAssignment,
    vAssignment: box(
      TypedAssignment(
        location: span(0, 9),
        value: intExpr(1, 8, 9),
        pattern: varPattern("x", intType(), 4, 5),
        kind: AssignmentKind[TypedExpr](kind: akLet),
        compiledCase: CompiledCase.failure,
      )
    ),
  )
  doAssert assignment.typ.isInt and assignment.location == span(0, 9)
  doAssert assignment.lastLocation == span(8, 9)
  doAssert assignment.typeDefiningLocation == span(0, 9)
  doAssert assignment.definitionLocation.isNone and not assignment.isPrintln

  let assertion = TypedStatement(
    kind: stAssert, vAssert: TypedAssert(location: span(0, 12), value: intExpr(1, 7, 8))
  )
  doAssert assertion.typ.vNamed.name == "Nil"
  # An assert can crash, so a block that holds one is not a pure value.
  doAssert not blockExpr(assertion).isPureValueConstructor
  doAssert blockExpr(assignment).isPureValueConstructor

block syntacticEquality:
  # The same code at two places is the same code.
  doAssert intExpr(1, 0, 1).syntacticallyEq(intExpr(1, 50, 51))
  doAssert not intExpr(1).syntacticallyEq(intExpr(2))
  doAssert not intExpr(1).syntacticallyEq(stringExpr("1"))
  doAssert localVar("x", wibble).syntacticallyEq(localVar("x", intType(), 7, 8))
  let a = call(println(), nilType(), stringExpr("Hello", 11, 18))
  let b = call(println(), nilType(), stringExpr("Hello", 40, 47))
  doAssert a.syntacticallyEq(b)
  doAssert not a.syntacticallyEq(call(println(), nilType(), stringExpr("Bye")))
  doAssert blockExpr(expression(a)).syntacticallyEq(blockExpr(expression(b)))
  doAssert not blockExpr(expression(a)).syntacticallyEq(blockExpr(expression(a), expression(b)))
  # Two invalid expressions are never the same.
  let invalid = TypedExpr(kind: teInvalid, vInvalid: TypedExprInvalid(location: span(0, 1), typ: wibble))
  doAssert invalid.isInvalid and not invalid.syntacticallyEq(invalid)

  doAssert varPattern("x", wibble).syntacticallyEq(varPattern("x", wibble, 9, 10))
  doAssert not varPattern("x", wibble).syntacticallyEq(varPattern("y", wibble))
  doAssert intPattern(1).syntacticallyEq(intPattern(1))
  doAssert not intPattern(1).syntacticallyEq(varPattern("x", intType()))

block patterns:
  let pair = TypedPattern(
    kind: paTuple,
    vTuple: PatternTuple[Type](
      location: span(0, 9),
      elements: @[varPattern("a", intType(), 2, 3), varPattern("b", stringType(), 5, 6)],
    ),
  )
  doAssert pair.typ.kind == tpTuple and pair.typ.vTuple.elements[1].vNamed.name == "String"
  doAssert pair.alwaysMatches and not intPattern(1).alwaysMatches
  let bound = pair.boundVariables
  doAssert bound.len == 2 and bound[0].variableName == "a" and bound[1].variableName == "b"
  doAssert bound[1].location == span(5, 6) and bound[0].typ.isInt
  doAssert intPattern(1).asIntLiteral == some(initBigInt(1)) and pair.asIntLiteral.isNone

  # [first, ..rest]
  let list = TypedPattern(
    kind: paList,
    vList: PatternList[Type](
      location: span(0, 15),
      elements: @[varPattern("first", intType(), 1, 6)],
      tail: some(box(TypedTailPattern(location: span(8, 14), pattern: varPattern("rest", wibble, 10, 14)))),
      typ: wibble,
    ),
  )
  let listBound = list.boundVariables
  doAssert listBound.len == 2 and listBound[1].name.kind == bvListTail
  doAssert listBound[1].name.vListTail.tailLocation == span(8, 14)
  doAssert listBound[1].location == span(10, 14) and listBound[1].typ == wibble

  # Wibble(1, ..): the spread stands for one positional and one labelled field.
  let constructor = TypedPattern(
    kind: paConstructor,
    vConstructor: PatternConstructorFields[Type](
      location: span(0, 13),
      nameLocation: span(0, 6),
      name: "Wibble",
      arguments: @[
        CallArg[TypedPattern](location: span(7, 8), value: intPattern(1)),
        CallArg[TypedPattern](
          location: span(10, 12),
          value: TypedPattern(kind: paDiscard, vDiscard: PatternDiscard[Type](name: "_", location: span(10, 12), typ: stringType())),
          implicit: some(icPatternFieldSpread),
        ),
        CallArg[TypedPattern](
          label: some("other"),
          location: span(10, 12),
          value: TypedPattern(kind: paDiscard, vDiscard: PatternDiscard[Type](name: "_", location: span(10, 12), typ: intType())),
          implicit: some(icPatternFieldSpread),
        ),
      ],
      constructor: known(
        PatternConstructor(
          name: "Wibble", module: "themodule", location: span(200, 210), documentation: some("A wibble.")
        )
      ),
      spread: some(span(10, 12)),
      typ: wibble,
    ),
  )
  let unused = constructor.unusedArguments.get
  doAssert unused.positional.len == 1 and unused.positional[0].vNamed.name == "String"
  doAssert unused.labelled.len == 1 and unused.labelled[0][0] == "other"
  doAssert pair.unusedArguments.isNone
  doAssert constructor.getDocumentation == some("A wibble.") and constructor.typ == wibble
  doAssert constructor.definitionLocation ==
    some(DefinitionLocation(module: some("themodule"), span: span(200, 210)))

block clauses:
  proc clause(pattern: seq[TypedPattern], then: TypedExpr): TypedClause =
    TypedClause(location: span(0, 20), pattern: pattern, then: then)

  # n -> n
  doAssert clause(@[varPattern("n", intType())], localVar("n", intType())).returnedSubject == some(0)
  # 1 -> { 1 }
  doAssert clause(@[intPattern(1)], blockExpr(expression(intExpr(1)))).returnedSubject == some(0)
  # "a", n -> n
  doAssert clause(
    @[TypedPattern(kind: paString, vString: PatternString(location: span(0, 3), value: "a")), varPattern("n", intType())],
    localVar("n", intType()),
  ).returnedSubject == some(1)
  # _ -> 1
  let discard1 = TypedPattern(kind: paDiscard, vDiscard: PatternDiscard[Type](name: "_", location: span(0, 1), typ: intType()))
  doAssert clause(@[discard1], intExpr(1)).returnedSubject.isNone
  # n -> m
  doAssert clause(@[varPattern("n", intType())], localVar("m", intType())).returnedSubject.isNone

  # Wobble -> Wobble, also when the expression takes it from its module.
  let wobblePattern = TypedPattern(
    kind: paConstructor,
    vConstructor: PatternConstructorFields[Type](
      location: span(0, 6),
      name: "Wobble",
      constructor: known(PatternConstructor(name: "Wobble", module: "themodule")),
      typ: wibble,
    ),
  )
  doAssert clause(@[wobblePattern], recordVar("Wobble", 0, wibble)).returnedSubject == some(0)
  doAssert clause(@[wobblePattern], recordVar("Wobble", 0, wibble, "other")).returnedSubject.isNone
  doAssert clause(@[wobblePattern], recordVar("Wibble", 0, wibble)).returnedSubject.isNone

  var two = clause(@[varPattern("a", intType(), 0, 1)], intExpr(1, 10, 11))
  two.alternativePatterns = @[@[varPattern("c", intType(), 4, 5)]]
  doAssert two.returnedSubject.isNone # alternatives: no single subject comes back
  doAssert two.clauseLocation == span(0, 11) and two.location == span(0, 20) and two.patternLocation == span(0, 5)
  doAssert two.boundVariables.len == 2 and two.boundVariables[1].variableName == "c"
  doAssert two.syntacticallyEq(two)
  doAssert not two.syntacticallyEq(clause(@[varPattern("a", intType())], intExpr(1)))

block guards:
  let x = TypedClauseGuard(
    kind: cgVar,
    vVar: ClauseGuardVar[Type](
      location: span(0, 1), typ: intType(), name: "x", definitionLocation: span(90, 91), origin: origin("x")
    ),
  )
  let one = TypedClauseGuard(
    kind: cgConstant,
    vConstant: TypedConstant(kind: coInt, vInt: ConstantInt(location: span(4, 5), value: "1", intValue: initBigInt(1))),
  )
  let greater = TypedClauseGuard(
    kind: cgBinaryOperator,
    vBinaryOperator: ClauseGuardBinaryOperator[Type](
      location: span(0, 5), operator: boGtInt, operatorStart: 2, left: box(x), right: box(one)
    ),
  )
  doAssert greater.typ.vNamed.name == "Bool" and x.typ.isInt and one.typ.isInt
  doAssert greater.referencedVariables == ["x"].toHashSet
  doAssert greater.syntacticallyEq(greater) and not greater.syntacticallyEq(x)
  doAssert x.definitionLocation == some(DefinitionLocation(span: span(90, 91)))
  doAssert greater.definitionLocation.isNone

block constants:
  func intConstant(value: int): TypedConstant =
    TypedConstant(kind: coInt, vInt: ConstantInt(location: span(0, 1), value: $value, intValue: initBigInt(value)))

  proc listConstant(elements: seq[TypedConstant], tail = none(ref TypedConstant)): TypedConstant =
    TypedConstant(
      kind: coList,
      vList: ConstantList[Type](location: span(0, 9), elements: elements, typ: wibble, tail: tail),
    )

  # The knot of decision 0011: a constant names another constant through a
  # `ValueConstructor`, which holds that constant.
  let numbers = listConstant(@[intConstant(3), intConstant(4)])
  let named = TypedConstant(
    kind: coVar,
    vVar: ConstantVar[Type](
      location: span(0, 7),
      name: "numbers",
      typ: wibble,
      constructor: some(
        box(
          ValueConstructor(
            publicity: Publicity(kind: pbPublic),
            variant: ValueConstructorVariant(
              kind: vcModuleConstant,
              vModuleConstant: ValueConstructorVariantModuleConstant(
                location: span(400, 407), module: "themodule", name: "numbers", literal: numbers
              ),
            ),
            typ: wibble,
          )
        )
      ),
    ),
  )
  # [1, 2, ..numbers]
  let all = listConstant(@[intConstant(1), intConstant(2)], some(box(named)))
  let elements = all.listElements.get
  doAssert elements.len == 4 and elements[3].vInt.intValue == initBigInt(4)
  doAssert all.referencedVariables == ["numbers"].toHashSet
  doAssert named.definitionLocation ==
    some(DefinitionLocation(module: some("themodule"), span: span(400, 407)))
  doAssert all.typ == wibble and intConstant(1).typ.isInt
  doAssert all.syntacticallyEq(all) and not all.syntacticallyEq(numbers)
  doAssert intConstant(1).constantRecordTag.isNone
  doAssert intConstant(7).asIntLiteral == some(initBigInt(7))

block truncatedSegments:
  proc segment(value: int, size: int, unit = none(uint8)): TypedExprBitArraySegment =
    result = TypedExprBitArraySegment(location: span(0, 9), value: box(intExpr(value, 2, 5)), typ: intType())
    result.options.add BitArrayOption[TypedExpr](
      kind: baSize,
      vSize: BitArrayOptionSize[TypedExpr](location: span(6, 7), value: box(intExpr(size)), shortForm: true),
    )
    if unit.isSome:
      result.options.add BitArrayOption[TypedExpr](
        kind: baUnit, vUnit: BitArrayOptionUnit(location: span(8, 9), value: unit.get)
      )

  # <<255:8>> fits, <<256:8>> does not: only the low 8 bits are kept.
  doAssert segment(255, 8).checkForTruncatedValue.isNone
  let truncation = segment(256, 8).checkForTruncatedValue.get
  doAssert truncation.truncatedInto == initBigInt(0) and truncation.segmentBits == 8
  doAssert truncation.valueLocation == span(2, 5)
  doAssert segment(258, 8).checkForTruncatedValue.get.truncatedInto == initBigInt(2)
  # Negative numbers have one bit less.
  doAssert segment(-128, 8).checkForTruncatedValue.isNone
  doAssert segment(-129, 8).checkForTruncatedValue.get.truncatedInto == initBigInt(127)
  # The unit multiplies the size: 256 fits in 2 units of 8 bits.
  doAssert segment(256, 2, some(8'u8)).checkForTruncatedValue.isNone
  doAssert segment(0, 1).checkForTruncatedValue.isNone
  # With no size an int segment is 8 bits.
  var bare = segment(300, 8)
  bare.options = @[]
  doAssert bare.checkForTruncatedValue.get.truncatedInto == initBigInt(44)
  doAssert segment(1, 8).syntacticallyEq(segment(1, 8))

# ---------------------------------------------------------------------------
# The visitor.
# ---------------------------------------------------------------------------

type
  Collector = ref object of Visit
    ## Keeps the name of every variable, the value of every int, and every
    ## annotation with the type that was inferred for it.
    variables: seq[string]
    ints: seq[string]
    annotations: seq[string]

  Shallow = ref object of Collector ## Does not look inside a call.

method visitTypedExprVar(v: Collector, node: TypedExprVar) =
  v.variables.add node.name

method visitTypedPatternVariable(v: Collector, node: PatternVariable[Type]) =
  v.variables.add "pattern " & node.name

method visitTypedExprInt(v: Collector, node: TypedExprInt) =
  v.ints.add node.value

method visitTypedConstantInt(v: Collector, node: ConstantInt) =
  v.ints.add "const " & node.value

method visitTypeAstVar(v: Collector, node: TypeAstVar) =
  v.annotations.add node.name

method visitTypeAst(v: Collector, node: TypeAst, inferredType: Option[Type]) =
  if node.kind == tyConstructor and inferredType.isSome and inferredType.get.kind == tpNamed:
    v.annotations.add "is " & inferredType.get.vNamed.name
  # Keep walking: the default.
  procCall Visit(v).visitTypeAst(node, inferredType)

method visitTypedExprCall(v: Shallow, node: TypedExprCall) =
  discard

block visitor:
  func annotation(name: string, arguments: seq[TypeAst] = @[]): TypeAst =
    TypeAst(
      kind: tyConstructor,
      vConstructor: TypeAstConstructor(
        location: span(0, 1),
        name: TypeAstConstructorName(
          kind: tnUnqualified,
          vUnqualified: TypeAstConstructorNameUnqualified(name: name, location: span(0, 1)),
        ),
        arguments: arguments,
      ),
    )

  # fn(a: List(Int)) -> x { let b = wibble(a, 1)  case b { c if c > 2 -> [c, 3]  _ -> todo } }
  let listOfInt = named("gleam", "List", @[intType()])
  let assignment = TypedStatement(
    kind: stAssignment,
    vAssignment: box(
      TypedAssignment(
        location: span(0, 9),
        value: call(localVar("wibble", wibble), listOfInt, localVar("a", listOfInt), intExpr(1)),
        pattern: varPattern("b", listOfInt),
        kind: AssignmentKind[TypedExpr](kind: akLet),
        compiledCase: CompiledCase.failure,
      )
    ),
  )
  let guard = TypedClauseGuard(
    kind: cgBinaryOperator,
    vBinaryOperator: ClauseGuardBinaryOperator[Type](
      location: span(0, 5),
      operator: boGtInt,
      left: box(
        TypedClauseGuard(
          kind: cgVar,
          vVar: ClauseGuardVar[Type](location: span(0, 1), typ: intType(), name: "c", origin: origin("c")),
        )
      ),
      right: box(
        TypedClauseGuard(
          kind: cgConstant,
          vConstant: TypedConstant(kind: coInt, vInt: ConstantInt(location: span(4, 5), value: "2", intValue: initBigInt(2))),
        )
      ),
    ),
  )
  let theCase = TypedExpr(
    kind: teCase,
    vCase: TypedExprCase(
      location: span(0, 40),
      typ: listOfInt,
      subjects: @[localVar("b", listOfInt)],
      clauses: @[
        TypedClause(
          location: span(0, 20),
          pattern: @[varPattern("c", listOfInt)],
          guard: some(guard),
          then: TypedExpr(
            kind: teList,
            vList: TypedExprList(location: span(0, 6), typ: listOfInt, elements: @[localVar("c", intType()), intExpr(3)]),
          ),
        ),
        TypedClause(
          location: span(0, 20),
          pattern: @[TypedPattern(kind: paDiscard, vDiscard: PatternDiscard[Type](name: "_", location: span(0, 1), typ: listOfInt))],
          then: TypedExpr(kind: teTodo, vTodo: TypedExprTodo(location: span(0, 4), kind: TodoKind(kind: tdKeyword), typ: listOfInt)),
        ),
      ],
      compiledCase: CompiledCase.failure,
    ),
  )
  let function = TypedFunction(
    location: span(0, 100),
    name: some((span(3, 7), "main")),
    arguments: @[
      TypedArg(
        names: ArgNames(kind: agNamed, vNamed: ArgNamesNamed(name: "a", location: span(8, 9))),
        location: span(8, 20),
        annotation: some(annotation("List", @[annotation("Int")])),
        typ: listOfInt,
      )
    ],
    body: @[assignment, expression(theCase)],
    returnAnnotation: some(TypeAst(kind: tyVar, vVar: TypeAstVar(location: span(0, 1), name: "x"))),
    returnType: listOfInt,
  )
  doAssert function.mainFunction.isSome

  let definitions = TypedDefinitions(functions: @[function])
  let collector = Collector()
  collector.visitTypedModule(definitions)
  doAssert collector.variables == @["wibble", "a", "pattern b", "b", "pattern c", "c"],
    $collector.variables
  doAssert collector.ints == @["1", "const 2", "3"], $collector.ints
  # The annotation `List(Int)` is walked with the type inferred for it, and
  # its argument `Int` with the argument of that type.
  doAssert collector.annotations == @["is List", "is Int", "x"], $collector.annotations

  # An override that does not call the default stops the walk there.
  let shallow = Shallow()
  shallow.visitTypedModule(definitions)
  doAssert shallow.variables == @["pattern b", "b", "pattern c", "c"], $shallow.variables
  doAssert shallow.ints == @["const 2", "3"]

  # The visitor is dispatched at run time: a `Visit` that is a `Collector`
  # collects.
  let asBase: Visit = Collector()
  asBase.visitTypedExpr(localVar("z", wibble))
  doAssert Collector(asBase).variables == @["z"]

echo "ok: ast_typed"
