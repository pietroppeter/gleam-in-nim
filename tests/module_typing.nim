## Types one module with the port as upstream's type checker tests do with
## `compile_module_with_opts` (compiler-core/src/type_/tests.rs): the module
## `test_module` of the package `thepackage`, with only the prelude to import.
## For the tests that read a module's interface rather than print it.

import std/tables
import gleam_in_nim/[analyse, ast, build, parse, uid]
import gleam_in_nim/typ
import gleam_in_nim/typ/[environment, error, expression, prelude]
export analyse, ast, build, typ, expression

proc typeModule*(src: string, target = tgErlang,
                 support = tsEnforced): Outcome[TypedModule, seq[Error]] =
  var parserWarnings: ParserWarnings
  let parsed = parseModule(src, parserWarnings)
  doAssert parsed.isOk, src
  var module = parsed.value.module
  module.name = "test_module"
  let ids = newUniqueIdGenerator()
  var modules = initTable[string, ModuleInterface]()
  modules[PRELUDE_MODULE_NAME] = buildPrelude(ids)
  let sink: WarningSink = proc (warning: Warning) = discard
  ModuleAnalyzerConstructor(
    target: target,
    ids: ids,
    origin: orSrc,
    importableModules: modules,
    warnings: sink,
    targetSupport: support,
    packageConfig: AnalysedPackage(name: "thepackage"),
  ).inferModule(module, initLineNumbers(src), "")
