## port-part-of: compiler-core/src/ast/tests.rs
## port-part-of-note: the `find_node` tests, read from a copy of the Rust file
## port-status: conformant
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2018 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), the file above.
#
# Upstream's `find_node` tests type a small expression (or module) and ask what
# is at some bytes of it. They are read from a copy of the Rust file
# (tests/golden/units/), not retyped: for each `find_node(N)` the test takes what
# Rust expects (`None`, `is_some()`, or `Located::Expression` of a named
# expression, with its position) and asks the port's `findNode` the same. A
# named expression is compared by its kind and its location, the two things
# that tell the sub-expressions of a test apart. The test that builds a module
# select by hand, and the one about the shape of `1 - 2 - 3`, are written out.

import std/[options, os, re, sets, strutils, tables]
import bigints
import gleam_in_nim/[analyse, ast, build, located, parse, src_span, uid, version_ranges]
import gleam_in_nim/hexpm/version
import gleam_in_nim/typ
import gleam_in_nim/typ/[environment, error, expression, prelude]
import ./module_typing
import ../tools/[common, harvest]

const rustPath = "compiler-core/src/ast/tests.rs"
const rustFile = currentSourcePath().parentDir / "golden" / "units" / rustPath

# -- compile_expression ---------------------------------------------------------

proc catType(): Type =
  Type(kind: tpNamed, vNamed: TypeNamed(publicity: Publicity(kind: pbPublic),
    package: "mypackage", module: "mymod", name: "Cat", arguments: @[]))

proc compileExpression(src: string): TypedStatement =
  ## Upstream's helper: types the statements in module `mymod`, with a record
  ## `Cat(name: String, age: Int)` in scope, and gives the first.
  let parsed = parseStatementSequence(src)
  doAssert parsed.isOk, src
  let ids = newUniqueIdGenerator()
  var modules = initTable[string, ModuleInterface]()
  modules[PRELUDE_MODULE_NAME] = buildPrelude(ids)
  let environment = EnvironmentArguments(
    ids: ids, currentPackage: "thepackage", gleamVersion: none(Ranges[Version]),
    currentModule: "mymod", target: tgErlang, importableModules: modules,
    targetSupport: tsEnforced, currentOrigin: orSrc, devDependencies: initHashSet[string](),
  ).build()
  let cat = catType()
  environment.insertVariable("Cat",
    ValueConstructorVariant(kind: vcRecord, vRecord: ValueConstructorVariantRecord(
      documentation: some("wibble"), variantsCount: 1, name: "Cat", arity: 2,
      location: initSrcSpan(12, 15),
      fieldMap: some(FieldMap(arity: 2, fields: {"name": 0, "age": 1}.toTable)),
      module: "mymod", variantIndex: 0)),
    fnType(@[stringType(), intType()], cat), Publicity(kind: pbPublic),
    Deprecation(kind: dpNotDeprecated))
  let accessors = {
    "name": RecordAccessor(index: 0, label: "name", typ: stringType()),
    "age": RecordAccessor(index: 1, label: "age", typ: intType()),
  }.toTable
  environment.insertAccessors("Cat", AccessorsMap(publicity: Publicity(kind: pbPublic),
    typ: cat, sharedAccessors: accessors, variantSpecificAccessors: @[accessors],
    variantPositionalAccessors: @[newSeq[Type]()]))
  let problems = new Problems
  problems[] = initProblems()
  var typer = newExprTyper(environment,
    FunctionDefinition(hasBody: true, hasErlangExternal: false, hasJavascriptExternal: false),
    problems)
  typer.inferStatements(parsed.value)[0]

# -- reading the Rust tests ------------------------------------------------------

type
  Expected = object
    kind: string   ## `Int`, `Var`, ... or "" for the whole expression of the test
    span: SrcSpan
  Answer = object
    ## what the port says at a byte, in the terms the tests use
    some: bool
    located: string            ## `Expression`, `ModuleName`, ...
    exprKind: string
    span: SrcSpan
    position: string

proc kindName(e: TypedExpr): string = ($e.kind)[2 .. ^1]

proc answer(found: Option[Located]): Answer =
  if found.isNone: return Answer(some: false)
  let l = found.get
  result = Answer(some: true, located: ($l.kind)[2 .. ^1])
  if l.kind == loExpression:
    result.exprKind = l.vExpression.expression[].kindName
    result.span = l.vExpression.expression[].location
    result.position = ($l.vExpression.position.kind)[2 .. ^1]
  elif l.kind == loRecordAccessLabel:
    result.span = l.vRecordAccessLabel.location

let rust = readFile(rustFile)
var tests, checks = 0

proc replay(name, body: string) =
  let src = stringLiterals(body)[0]
  # What the test asks `find_node` of: a module, a statement, or the bare
  # expression of the statement.
  let isModule = "compile_module(" in body
  var bare = ""
  var bareMatch: array[1, string]
  if body.find(re"let ([a-z_]+) = get_bare_expression", bareMatch) >= 0: bare = bareMatch[0]
  var ask: proc (byte: int): Answer
  var whole: TypedExpr
  if isModule:
    let outcome = typeModule(src)
    doAssert outcome.kind == ocOk, name
    let module = outcome.vOk
    ask = proc (byte: int): Answer = answer(module.findNode(byte))
  else:
    let statement = compileExpression(src)
    if bare.len > 0:
      doAssert statement.kind == stExpression, name
      whole = statement.vExpression
      let e = whole
      ask = proc (byte: int): Answer = answer(e.findNode(byte))
    else:
      ask = proc (byte: int): Answer = answer(statement.findNode(byte))
  # The expressions the test names: `let int1 = TypedExpr::Int { location: .. }`.
  var named: Table[string, Expected]
  for n in body.findAll(re"let [a-z_0-9]+ = TypedExpr::[A-Za-z]+ \{\s*location: SrcSpan \{ start: \d+, end: \d+ \}"):
    var parts: array[4, string]
    doAssert n.find(re"let ([a-z_0-9]+) = TypedExpr::([A-Za-z]+) \{\s*location: SrcSpan \{ start: (\d+), end: (\d+) \}", parts) >= 0
    named[parts[0]] = Expected(kind: parts[1], span: initSrcSpan(parts[2].parseInt, parts[3].parseInt))
  if bare.len > 0:
    named[bare] = Expected(kind: whole.kindName, span: whole.location)
  # The locations the test names: `let label = Located::RecordAccessLabel { location: .. }`.
  var namedLocated: Table[string, (string, SrcSpan)]
  var lm: array[4, string]
  if body.find(re"let ([a-z_0-9]+) = Located::([A-Za-z]+) \{\s*location: SrcSpan \{ start: (\d+), end: (\d+) \}", lm) >= 0:
    namedLocated[lm[0]] = (lm[1], initSrcSpan(lm[2].parseInt, lm[3].parseInt))
  # Each `find_node(N)` and what follows it, up to the next one.
  var starts: seq[int]
  var i = body.find("find_node(")
  while i >= 0:
    starts.add i
    i = body.find("find_node(", i + 1)
  for k, s in starts:
    let stop = if k + 1 < starts.len: starts[k + 1] else: body.len
    let piece = body[s ..< stop]
    let byte = piece["find_node(".len ..< piece.find(')')].parseInt
    let got = ask(byte)
    let what = name & " at " & $byte & ": " & $got
    if piece.contains(re"^find_node\(\d+\)\.is_some\(\)"):
      doAssert got.some, what
    elif piece.contains(re"^find_node\(\d+\)\.is_none\(\)") or piece.contains(re"^find_node\(\d+\),\s*None\)"):
      doAssert not got.some, what
    elif piece.contains(re"^find_node\(\d+\),\s*Some\([a-z_0-9]+(\.clone\(\))?\)"):
      var v: array[1, string]
      doAssert piece.find(re"^find_node\(\d+\),\s*Some\(([a-z_0-9]+)", v) >= 0
      doAssert v[0] in namedLocated, what & ": unknown location " & v[0]
      let (k, span) = namedLocated[v[0]]
      doAssert got.located == k and got.span == span, what & ", expected " & k & " " & $span
    else:
      var located: array[1, string]
      doAssert piece.find(re"Some\(Located::([A-Za-z]+)", located) >= 0, what & "\n" & piece
      doAssert got.located == located[0], what
      if located[0] == "Expression":
        var parts: array[2, string]
        doAssert piece.find(re"expression: &?([a-z_0-9]+),\s*position: ExpressionPosition::([A-Za-z]+)", parts) >= 0, what
        doAssert parts[0] in named, what & ": unknown expression " & parts[0]
        let want = named[parts[0]]
        doAssert got.exprKind == want.kind and got.span == want.span, what & ", expected " & $want
        doAssert got.position == parts[1], what & ", expected position " & parts[1]
    inc checks
  auditNote("case", rustPath, name)
  inc tests

for m in rust.findAll(re"#\[test\]\s*fn [a-z0-9_]+"):
  let name = m.split(' ')[^1]
  if not name.startsWith("find_node"): continue
  let body = rustFunctionBody(rust, name)
  if "TypedExpr::ModuleSelect {" in body: continue  # written out below
  replay(name, body)

# -- written out -----------------------------------------------------------------

block findNodeModuleSelect:
  let expr = TypedExpr(kind: teModuleSelect, vModuleSelect: TypedExprModuleSelect(
    location: initSrcSpan(1, 4), fieldStart: 2, typ: intType(), label: "label",
    moduleName: "name", moduleAlias: "alias",
    constructor: ModuleValueConstructor(kind: mvFn, vFn: ModuleValueConstructorFn(
      module: "module", name: "function", location: initSrcSpan(1, 55), purity: puPure))))
  doAssert expr.findNode(0).isNone
  let one = expr.findNode(1)
  doAssert one.isSome and one.get.kind == loModuleName
  doAssert one.get.vModuleName.location == initSrcSpan(1, 6)
  doAssert one.get.vModuleName.moduleName == "name" and one.get.vModuleName.moduleAlias == "alias"
  doAssert one.get.vModuleName.layer == laValue
  for byte in [2, 3]:
    let a = answer(expr.findNode(byte))
    doAssert a.located == "Expression" and a.exprKind == "ModuleSelect" and
      a.span == initSrcSpan(1, 4) and a.position == "Expression", $byte
  auditNote("case", rustPath, "find_node_module_select")
  inc tests

block subtractionIsLeftAssociativeInAst:
  # `1 - 2 - 3` must parse as `(1 - 2) - 3`, not `1 - (2 - 3)`.
  let statement = compileExpression("1 - 2 - 3")
  let expr = statement.vExpression
  doAssert expr.kind == teBinOp and expr.vBinOp.operator == boSubInt
  let left = expr.vBinOp.left[]
  let right = expr.vBinOp.right[]
  doAssert left.kind == teBinOp and left.vBinOp.operator == boSubInt, "expected inner SubInt on the left"
  doAssert left.vBinOp.left[].kind == teInt and left.vBinOp.left[].vInt.value == "1"
  doAssert left.vBinOp.right[].kind == teInt and left.vBinOp.right[].vInt.value == "2"
  doAssert right.kind == teInt and right.vInt.value == "3"
  auditNote("case", rustPath, "subtraction_is_left_associative_in_ast")
  inc tests

doAssert tests == 22, $tests
echo "find_node: ", tests, " tests (", checks, " bytes asked) passed"
