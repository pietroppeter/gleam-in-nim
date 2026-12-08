## What the Nim type checker makes of a source, in the format of the type
## checker's oracle (tests/differential/analyse): the two outputs, both passed
## through tools/debugsort.nim, are compared byte for byte.
##
## Usage: inferdump statements FILE
##        inferdump modules FILE
##
## Each line of FILE is one source, escaped as in lexdump.nim. For each source
## it prints `== N`, then `syntax-error`, or `ok` with the type of the last
## statement (`-- type`) and the typed statements (`-- statements`), or
## `error` with the errors (`-- errors`), as upstream's `assert_infer!` and
## `assert_error!` tests see them.
##
## With `modules` each line is a whole module, analysed as upstream's
## `compile_module` test helper does it (module `test_module` of package
## `thepackage`, only the prelude to import), and printed as the oracle's
## `--only:values,types,errors,warnings`: `ok`, `partial` or `error`, then
## the values and types of the module's interface, its errors and its
## warnings.
##
## A source that reaches a part of the type checker not ported yet prints
## `unported` and the step that will port it, instead of crashing the run.

import std/[algorithm, options, os, sets, strutils, tables, unicode]
import gleam_in_nim/[analyse, ast, build, exhaustiveness, parse, rust_debug, src_span, uid, version_ranges]
import gleam_in_nim/hexpm/version
import gleam_in_nim/typ
import gleam_in_nim/typ/[environment, error, expression, prelude, pretty]
import ./lexdump

proc compileStatementSequenceWithWarnings*(
    statements: seq[UntypedStatement]
): (seq[TypedStatement], seq[Error], seq[Warning]) =
  ## Upstream's test helper `compile_statement_sequence` (type_/tests.rs),
  ## the one the oracle runs, keeping the warnings too.
  let ids = newUniqueIdGenerator()
  var modules = initTable[string, ModuleInterface]()
  modules[PRELUDE_MODULE_NAME] = buildPrelude(ids)
  let problems = new Problems
  problems[] = initProblems()
  let environment = EnvironmentArguments(
    ids: ids,
    currentPackage: "thepackage",
    gleamVersion: none(Ranges[Version]),
    currentModule: "themodule",
    target: tgErlang,
    importableModules: modules,
    targetSupport: tsEnforced,
    currentOrigin: orSrc,
    devDependencies: initHashSet[string](),
  ).build()
  var typer = newExprTyper(
    environment,
    FunctionDefinition(hasBody: true, hasErlangExternal: false, hasJavascriptExternal: false),
    problems,
  )
  let typed = typer.inferStatements(statements)
  (typed, problems[].takeErrors(), problems[].takeWarnings())

proc compileStatementSequence*(
    statements: seq[UntypedStatement]
): (seq[TypedStatement], seq[Error]) =
  ## Upstream's test helper `compile_statement_sequence` (type_/tests.rs),
  ## the one the oracle runs.
  let (typed, errors, _) = compileStatementSequenceWithWarnings(statements)
  (typed, errors)

proc dumpStatements*(source: string): string =
  ## What the oracle prints for one source, after its `== N` line.
  if validateUtf8(source) != -1:
    return "not utf8\n"
  let parsed = parseStatementSequence(source)
  if not parsed.isOk:
    return "syntax-error\n"
  try:
    let (typed, errors) = compileStatementSequence(parsed.value)
    if errors.len == 0:
      var printer = initPrinter()
      result.add "ok\n"
      result.add "-- type\n"
      result.add printer.prettyPrint(typed[^1].typ, 0).replace("\n", "\\n") & "\n"
      result.add "-- statements\n" & debugRepr(typed) & "\n"
    else:
      result.add "error\n-- errors\n"
      for error in errors:
        result.add debugRepr(error) & "\n"
  except AssertionDefect as defect:
    # `raiseAssert` in a branch that a later step ports.
    result = "unported\n" & defect.msg & "\n"

proc publicityName(publicity: Publicity): string =
  ## `{:?}` of a `Publicity`, on one line.
  case publicity.kind
  of pbPublic: "Public"
  of pbPrivate: "Private"
  of pbInternal:
    let location = publicity.vInternal.attributeLocation
    if location.isNone: "Internal { attribute_location: None }"
    else:
      "Internal { attribute_location: Some(SrcSpan { start: " & $location.get.start &
        ", end: " & $location.get.stop & " }) }"

proc dumpModule*(source: string, target = tgErlang): string =
  ## What the oracle prints for one module, after its `== N` line.
  if validateUtf8(source) != -1:
    return "not utf8\n"
  var parserWarnings: ParserWarnings
  let parsed = parseModule(source, parserWarnings)
  if not parsed.isOk:
    return "syntax-error\n"
  var module = parsed.value.module
  module.name = "test_module"
  let ids = newUniqueIdGenerator()
  var modules = initTable[string, ModuleInterface]()
  modules[PRELUDE_MODULE_NAME] = buildPrelude(ids)
  var emitted: seq[Warning]
  let sink: WarningSink = proc (warning: Warning) = emitted.add warning
  try:
    let outcome = ModuleAnalyzerConstructor(
      target: target,
      ids: ids,
      origin: orSrc,
      importableModules: modules,
      warnings: sink,
      targetSupport: tsEnforced,
      packageConfig: AnalysedPackage(name: "thepackage"),
    ).inferModule(module, initLineNumbers(source), "")
    var typed: Option[TypedModule]
    var errors: seq[Error]
    case outcome.kind
    of ocOk:
      result.add "ok\n"
      typed = some(outcome.vOk)
    of ocPartialFailure:
      result.add "partial\n"
      typed = some(outcome.partial)
      errors = outcome.errors
    of ocTotalFailure:
      result.add "error\n"
      errors = outcome.vTotalFailure
    if typed.isSome:
      let info = typed.get.typeInfo
      result.add "-- values\n"
      var names: seq[string]
      for name in info.values.keys: names.add name
      names.sort(system.cmp[string])
      for name in names:
        let value = info.values[name]
        var printer = initPrinter()
        result.add publicityName(value.publicity) & " " & name & ": " &
          printer.prettyPrint(value.typ, 0).replace("\n", "\\n") & "\n"
      result.add "-- types\n"
      names.setLen 0
      for name in info.types.keys: names.add name
      names.sort(system.cmp[string])
      for name in names:
        let typ = info.types[name]
        var printer = initPrinter()
        result.add publicityName(typ.publicity) & " " & name & ": " &
          printer.prettyPrint(typ.typ, 0).replace("\n", "\\n") & "\n"
    result.add "-- errors\n"
    for error in errors:
      result.add debugRepr(error) & "\n"
    result.add "-- warnings\n"
    for warning in emitted:
      result.add debugRepr(warning) & "\n"
  except AssertionDefect as defect:
    # `raiseAssert` in a branch that a later step ports.
    result = "unported\n" & defect.msg & "\n"

proc main() =
  let args = commandLineParams()
  if args.len != 2 or args[0] notin ["statements", "modules"]:
    quit "usage: inferdump statements|modules FILE"
  var index = 0
  var output = ""
  for line in lines(args[1]):
    inc index
    output.add "== " & $index & "\n"
    let source = unescapeBytes(line)
    output.add(if args[0] == "statements": dumpStatements(source) else: dumpModule(source))
    if output.len > 1 shl 20:
      stdout.write output
      output.setLen 0
  stdout.write output

when isMainModule:
  main()
