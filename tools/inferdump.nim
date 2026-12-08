## What the Nim type checker makes of a source, in the format of the type
## checker's oracle (tests/differential/analyse): the two outputs, both passed
## through tools/debugsort.nim, are compared byte for byte.
##
## Usage: inferdump statements FILE
##
## Each line of FILE is one source, escaped as in lexdump.nim. For each source
## it prints `== N`, then `syntax-error`, or `ok` with the type of the last
## statement (`-- type`) and the typed statements (`-- statements`), or
## `error` with the errors (`-- errors`), as upstream's `assert_infer!` and
## `assert_error!` tests see them.
##
## A source that reaches a part of the type checker not ported yet prints
## `unported` and the step that will port it, instead of crashing the run.

import std/[options, os, sets, strutils, tables, unicode]
import gleam_in_nim/[analyse, ast, build, exhaustiveness, parse, rust_debug, uid, version_ranges]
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

proc main() =
  let args = commandLineParams()
  if args.len != 2 or args[0] != "statements":
    quit "usage: inferdump statements FILE"
  var index = 0
  var output = ""
  for line in lines(args[1]):
    inc index
    output.add "== " & $index & "\n"
    output.add dumpStatements(unescapeBytes(line))
    if output.len > 1 shl 20:
      stdout.write output
      output.setLen 0
  stdout.write output

when isMainModule:
  main()
