## Tests of the hydrator (typ/hydrator.nim) and the prelude (typ/prelude.nim):
## type annotations made into types in an environment that holds the
## prelude. Upstream tests these through the whole type checker; these cases
## are written here, from what the Rust code does, until the checker's own
## tests replay them.
#
# SPDX-License-Identifier: Apache-2.0

import std/[options, tables, unittest]
import gleam_in_nim/[analyse, ast, build, src_span, typ, uid]
import gleam_in_nim/typ/[environment, error, hydrator, prelude]

proc newTestEnvironment(): Environment =
  let ids = newUniqueIdGenerator()
  var modules: Table[string, ModuleInterface]
  modules[PRELUDE_MODULE_NAME] = buildPrelude(ids)
  newEnvironment(EnvironmentArguments(
    ids: ids, currentPackage: "thepackage", currentModule: "themodule",
    target: tgErlang, importableModules: modules, targetSupport: tsEnforced,
    currentOrigin: orSrc))

func span(start, stop: int): SrcSpan = SrcSpan(start: start, stop: stop)

func con(name: string, arguments: seq[TypeAst] = @[], parentheses = false): TypeAst =
  TypeAst(kind: tyConstructor, vConstructor: TypeAstConstructor(
    location: span(0, 10),
    name: TypeAstConstructorName(kind: tnUnqualified,
      vUnqualified: TypeAstConstructorNameUnqualified(name: name, location: span(0, 3))),
    arguments: arguments,
    startParentheses: if parentheses: some(3) else: none(int)))

func qualified(module: string, name: Option[string]): TypeAst =
  TypeAst(kind: tyConstructor, vConstructor: TypeAstConstructor(
    location: span(0, 10),
    name: TypeAstConstructorName(kind: tnQualified,
      vQualified: TypeAstConstructorNameQualified(
        module: module, moduleLocation: span(2, 6), dotLocation: 7,
        name: if name.isSome: some((name.get, span(8, 10))) else: none((string, SrcSpan))))))

func tv(name: string): TypeAst =
  TypeAst(kind: tyVar, vVar: TypeAstVar(location: span(1, 2), name: name))

func fnAst(arguments: seq[TypeAst], returns: TypeAst): TypeAst =
  TypeAst(kind: tyFn, vFn: TypeAstFn(arguments: arguments, returns: box(returns)))

func tupleAst(elements: seq[TypeAst]): TypeAst =
  TypeAst(kind: tyTuple, vTuple: TypeAstTuple(elements: elements))

func hole(): TypeAst = TypeAst(kind: tyHole, vHole: TypeAstHole(location: span(4, 5), name: "_"))

proc hydrate(ast: TypeAst, hydrator = newHydrator(), environment = newTestEnvironment()): string =
  ## The printed type, or the kind of the error.
  var problems = initProblems()
  try:
    let typ = hydrator.typeFromAst(ast, environment, problems)
    # After: the printer copies the names, and hydrating adds the type variables'.
    var printer = newPrinter(environment.names)
    printer.printType(typ)
  except TypeFailure as failure:
    $failure.error.kind

suite "typ/prelude":
  test "build_prelude takes seven ids and has nine types":
    let ids = newUniqueIdGenerator()
    let prelude = buildPrelude(ids)
    check ids.next() == 7
    check prelude.types.len == 9
    check prelude.values.len == 5
    check prelude.types["Result"].parameters.len == 2
    check prelude.typesValueConstructors["Result"].typeParametersIds == @[1'u64, 2]

suite "typ/hydrator":
  test "prelude types, functions and tuples":
    check hydrate(con("Int")) == "Int"
    check hydrate(con("List", @[con("String")])) == "List(String)"
    check hydrate(fnAst(@[con("Int"), con("Float")], tupleAst(@[con("Nil"), con("Bool")]))) ==
      "fn(Int, Float) -> #(Nil, Bool)"
    check hydrate(con("Result", @[con("BitArray"), con("UtfCodepoint")])) ==
      "Result(BitArray, UtfCodepoint)"

  test "a type variable keeps its name and is the same type each time":
    let hydrator = newHydrator()
    let environment = newTestEnvironment()
    check hydrate(fnAst(@[tv("element")], con("List", @[tv("element")])), hydrator, environment) ==
      "fn(element) -> List(element)"
    check hydrator.namedTypeVariables["element"].usageCount == 2
    let variable = hydrator.namedTypeVariables["element"].typ
    check variable.kind == tpVar and variable.vVar.typ.kind == tvGeneric
    let id = variable.vVar.typ.vGeneric.id
    check hydrator.isRigid(id)
    check hydrator.rigidNames[id] == "element"

  test "errors":
    check hydrate(con("Wibble")) == "erUnknownType"
    check hydrate(con("List")) == "erIncorrectTypeArity"
    check hydrate(con("Int", parentheses = true)) == "erTypeUsedAsAConstructor"
    check hydrate(con("Int", @[con("Int")], parentheses = true)) == "erTypeUsedAsAConstructor"
    check hydrate(qualified("wibble", none(string))) == "erQualifiedTypeMissingName"
    check hydrate(qualified("wibble", some("Wobble"))) == "erUnknownModule"
    check hydrate(hole()) == "erUnexpectedTypeHole"

  test "holes when permitted":
    let hydrator = newHydrator()
    hydrator.permitHoles(true)
    check hydrate(con("List", @[hole()]), hydrator) == "List(a)"

  test "no new type variables when disallowed":
    let hydrator = newHydrator()
    hydrator.disallowNewTypeVariables()
    check hydrate(tv("a"), hydrator) == "erUnknownType"

  test "a badly named type variable is a problem, not a failure":
    let environment = newTestEnvironment()
    var problems = initProblems()
    discard newHydrator().typeFromAst(tv("Element"), environment, problems)
    let errors = problems.takeErrors()
    check errors.len == 1
    check errors[0].kind == erBadName

  test "a scope forgets its type variables":
    let hydrator = newHydrator()
    let environment = newTestEnvironment()
    let data = hydrator.openNewScope()
    discard hydrate(tv("a"), hydrator, environment)
    check "a" in hydrator.namedTypeVariables
    hydrator.closeScope(data)
    check "a" notin hydrator.namedTypeVariables

  test "add_type_variable says when the name was taken":
    let hydrator = newHydrator()
    let environment = newTestEnvironment()
    check hydrator.addTypeVariable("a", environment)[0]
    check not hydrator.addTypeVariable("a", environment)[0]
    var unused: seq[string]
    for name in hydrator.unusedTypeVariables:
      unused.add name
    check unused == @["a"]

  test "references to types are recorded":
    let environment = newTestEnvironment()
    discard hydrate(con("Int"), environment = environment)
    check ("gleam", "Int") in environment.references.typeReferences
