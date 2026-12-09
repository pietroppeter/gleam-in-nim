## locatedump: what the port's `findNode` and `findStatement` answer at every
## byte of a module, printed as the analysis oracle prints its `locate` section
## (tests/differential/analyse/src/locate.rs), so the two compare byte for byte.
##
## Usage: locatedump FILE
##
## Each line of FILE is a module, escaped as in lexdump.nim. For each module it
## prints `== N`, then `syntax-error`, or `ok`, `partial` or `error` (as the
## oracle does), and for a typed module `-- locate` and one line per run of
## bytes with the same answer: `START-END answer`.
##
## The module is typed as upstream's `compile_module` test helper does it
## (module `test_module` of package `thepackage`, only the prelude to import);
## the definition locations are looked up in the prelude and the module itself.

import std/[options, os, strutils, tables, unicode]
import gleam_in_nim/[analyse, ast, build, located, parse, rust_debug, src_span, uid]
import gleam_in_nim/typ
import gleam_in_nim/typ/[environment, error, module_interface, prelude]
import lexdump

proc span(s: SrcSpan): string = $s.start & ".." & $s.stop

proc optionText(x: Option[string]): string =
  ## Rust's `{:?}` of an `Option<EcoString>`, on one line.
  if x.isNone: "None" else: "Some(" & debugRepr(x.get) & ")"

proc definitionText(d: DefinitionLocation): string =
  d.module.get("") & "@" & span(d.span)

proc describe(located: Located, modules: Table[string, ModuleInterface]): string =
  var body = ""
  case located.kind
  of loPattern: body = "Pattern " & span(located.vPattern[].location)
  of loPatternSpread:
    body = "PatternSpread " & span(located.vPatternSpread.spreadLocation) & " " &
      span(located.vPatternSpread.pattern[].location)
  of loStringPrefixPatternPrefixAlias:
    let a = located.vStringPrefixPatternPrefixAlias
    body = "StringPrefixPatternPrefixAlias " & $a.nameStartPosition & " " & span(a.location) &
      " " & a.name
  of loStringPrefixPatternSuffix:
    let a = located.vStringPrefixPatternSuffix
    body = "StringPrefixPatternSuffix " & span(a.location) & " " & a.name
  of loStatement: body = "Statement " & span(located.vStatement[].location)
  of loExpression:
    let e = located.vExpression
    var position = ""
    case e.position.kind
    of epExpression: position = "Expression"
    of epArgumentOrLabel:
      position = "ArgumentOrLabel " & span(e.position.vArgumentOrLabel.calledFunction[].location) &
        " " & $e.position.vArgumentOrLabel.functionArguments[].len
    of epUpdatedRecord:
      var names: seq[string]
      for (name, _) in e.position.vUpdatedRecord.unchangedRecordFields: names.add name
      position = "UpdatedRecord [" & names.join(",") & "]"
    body = "Expression " & span(e.expression[].location) & " " & position
  of loVariantConstructorDefinition:
    body = "VariantConstructorDefinition " & span(located.vVariantConstructorDefinition[].location) &
      " " & located.vVariantConstructorDefinition[].name
  of loFunctionBody: body = "FunctionBody " & span(located.vFunctionBody[].location)
  of loArg: body = "Arg " & span(located.vArg[].location)
  of loAnnotation: body = "Annotation " & span(located.vAnnotation.ast[].location)
  of loTypeVariable:
    body = "TypeVariable " & span(located.vTypeVariable.location) & " " & located.vTypeVariable.name
  of loUnqualifiedImport:
    let i = located.vUnqualifiedImport
    body = "UnqualifiedImport " & span(i.location) & " " & i.module & " " & i.name & " " &
      $i.namePosition & " " & optionText(i.asName) & " " & $i.isType & " " & $i.usedNamePosition
  of loLabel: body = "Label " & span(located.vLabel.location)
  of loFunctionLabelDefinition:
    let l = located.vFunctionLabelDefinition
    body = "FunctionLabelDefinition " & span(l.location) & " " & l.label & " " & l.functionName
  of loFunctionLabelUsage:
    let l = located.vFunctionLabelUsage
    body = "FunctionLabelUsage " & span(l.location) & " " & l.label & " " & l.functionModule &
      " " & l.functionName
  of loRecordLabelDefinition:
    let l = located.vRecordLabelDefinition
    body = "RecordLabelDefinition " & span(l.location) & " " & l.label & " " & l.typeName
  of loRecordLabelUsage:
    let l = located.vRecordLabelUsage
    body = "RecordLabelUsage " & span(l.location) & " " & l.label & " " & l.variant
  of loRecordAccessLabel:
    let l = located.vRecordAccessLabel
    body = "RecordAccessLabel " & span(l.location) & " " & l.label & " " & optionText(l.documentation)
  of loModuleName:
    let m = located.vModuleName
    body = "ModuleName " & span(m.location) & " " & m.moduleName & " " & m.moduleAlias & " " &
      (if m.layer == laValue: "Value" else: "Type")
  of loConstant: body = "Constant " & span(located.vConstant[].location)
  of loClauseGuard: body = "ClauseGuard " & span(located.vClauseGuard[].location)
  of loModuleFunction: body = "ModuleFunction " & span(located.vModuleFunction[].location)
  of loModuleConstant: body = "ModuleConstant " & span(located.vModuleConstant[].location)
  of loModuleImport: body = "ModuleImport " & span(located.vModuleImport[].location)
  of loModuleCustomType: body = "ModuleCustomType " & span(located.vModuleCustomType[].location)
  of loModuleTypeAlias: body = "ModuleTypeAlias " & span(located.vModuleTypeAlias[].location)
  let definition = located.definitionLocation(modules)
  let definitionText = if definition.isNone: "-" else: definitionText(definition.get)
  let typeDefinitions = located.typeDefinitionLocations(modules)
  var typeText = "-"
  if typeDefinitions.isSome:
    var parts: seq[string]
    for d in typeDefinitions.get: parts.add definitionText(d)
    typeText = parts.join(",")
  body & " => " & definitionText & " types " & typeText

proc dumpLocate*(module: TypedModule, length: int, modules: Table[string, ModuleInterface]): string =
  var start = 0
  var previous = ""
  var havePrevious = false
  for index in 0 .. length:
    let found = module.findNode(index)
    let node = if found.isNone: "None" else: describe(found.get, modules)
    let statement = module.findStatement(index)
    let line = node & " | statement " & (if statement.isNone: "-" else: span(statement.get.location))
    if not havePrevious or line != previous:
      if havePrevious:
        result.add $start & "-" & $(index - 1) & " " & previous & "\n"
      start = index
      previous = line
      havePrevious = true
  if havePrevious:
    result.add $start & "-" & $length & " " & previous & "\n"

proc dumpModuleLocate*(source: string): string =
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
  let sink: WarningSink = proc (warning: Warning) = discard
  try:
    let outcome = ModuleAnalyzerConstructor(
      target: tgErlang, ids: ids, origin: orSrc, importableModules: modules,
      warnings: sink, targetSupport: tsEnforced,
      packageConfig: AnalysedPackage(name: "thepackage"),
    ).inferModule(module, initLineNumbers(source), "")
    var typed: Option[TypedModule]
    case outcome.kind
    of ocOk:
      result.add "ok\n"
      typed = some(outcome.vOk)
    of ocPartialFailure:
      result.add "partial\n"
      typed = some(outcome.partial)
    of ocTotalFailure:
      result.add "error\n"
    if typed.isSome:
      result.add "-- locate\n"
      modules[typed.get.name] = typed.get.typeInfo
      result.add dumpLocate(typed.get, source.len, modules)
  except AssertionDefect as defect:
    result = "unported\n" & defect.msg & "\n"

when isMainModule:
  let args = commandLineParams()
  if args.len != 1:
    quit "usage: locatedump FILE"
  var index = 0
  for line in lines(args[0]):
    inc index
    stdout.write "== " & $index & "\n" & dumpModuleLocate(unescapeBytes(line))
