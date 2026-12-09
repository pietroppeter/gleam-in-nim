## Types one module with the port as upstream's type checker tests do with
## `compile_module_with_opts` (compiler-core/src/type_/tests.rs): the
## dependencies first, each in its package, then the module `test_module` of
## the package `thepackage`. As upstream: the dependencies use the given target
## support, the module itself always enforces targets, every dependency's
## package but `non-dependency-package` is a direct dependency, and
## `dev_dependency` is a dev dependency.

import std/[algorithm, options, sets, tables]
import gleam_in_nim/[analyse, ast, build, parse, uid, version_ranges]
import gleam_in_nim/hexpm/version
import gleam_in_nim/typ
import gleam_in_nim/typ/[environment, error, expression, prelude, pretty]
export analyse, ast, build, typ, expression

type DependencyModule* = tuple[package, name, src: string]

proc typeModule*(src: string, target = tgErlang, support = tsEnforced,
                 deps: seq[DependencyModule] = @[],
                 gleamVersion = none(Ranges[Version]),
                 name = "test_module",
                 warnings: WarningSink = nil): Outcome[TypedModule, seq[Error]] =
  ## `warnings` gets the module's warnings (not its dependencies'), as upstream's
  ## `get_warnings` does; by default they are dropped.
  let ids = newUniqueIdGenerator()
  let modules = newTable[string, ModuleInterface]()
  modules[PRELUDE_MODULE_NAME] = buildPrelude(ids)
  let ignore: WarningSink = proc (warning: Warning) = discard
  var directDependencies: HashSet[string]
  for dep in deps:
    var parserWarnings: ParserWarnings
    let parsed = parseModule(dep.src, parserWarnings)
    doAssert parsed.isOk, dep.src
    var module = parsed.value.module
    module.name = dep.name
    let outcome = ModuleAnalyzerConstructor(
      target: target, ids: ids, origin: orSrc, importableModules: modules,
      warnings: ignore, targetSupport: support,
      packageConfig: AnalysedPackage(name: dep.package),
    ).inferModule(module, initLineNumbers(dep.src), "")
    doAssert outcome.kind == ocOk, "should successfully infer: " & dep.src
    modules[dep.name] = outcome.vOk.typeInfo
    if dep.package != "non-dependency-package":
      directDependencies.incl dep.package
  var parserWarnings: ParserWarnings
  let parsed = parseModule(src, parserWarnings)
  doAssert parsed.isOk, src
  var module = parsed.value.module
  module.name = name
  ModuleAnalyzerConstructor(
    target: target, ids: ids, origin: orSrc, importableModules: modules,
    warnings: (if warnings.isNil: ignore else: warnings), directDependencies: directDependencies,
    devDependencies: toHashSet(["dev_dependency"]), targetSupport: tsEnforced,
    packageConfig: AnalysedPackage(name: "thepackage", gleamVersion: gleamVersion),
  ).inferModule(module, initLineNumbers(src), "")

proc publicValueTypes*(module: TypedModule): seq[(string, string)] =
  ## Upstream's `infer_module`: every importable value and its type, printed,
  ## sorted.
  for name, value in module.typeInfo.values:
    if value.publicity.isImportable:
      var printer = initPrinter()
      result.add (name, printer.prettyPrint(value.typ, 0))
  result.sort()
