## port-of: compiler-core/src/package_interface/tests.rs
## port-status: draft
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2024 The Gleam contributors
#
# Upstream's package interface tests: `compile_package` and
# `package_from_module` of package_interface/tests.rs, translated. The cases'
# sources are the `expression:` of upstream's snapshots, copied unchanged to
# tests/golden/package_interface/; the three cases that compile a dependency
# first, or name the module, are listed below as upstream's test calls them.

import std/[options, os, sets, strutils, tables, unittest]
import gleam_in_nim/[analyse, build, package_interface, parse, uid]
import gleam_in_nim/build/module, gleam_in_nim/[config, globset]
import gleam_in_nim/hexpm/version
import gleam_in_nim/typ
import gleam_in_nim/typ/[error, module_interface, prelude]
import gleam_in_nim/src_span
import ../tools/snapshots

const golden = currentSourcePath().parentDir / "golden" / "package_interface"

type Dependency = tuple[package, name, src: string]

const
  dependencies = {
    "imported_type": ("other_package", "other_module", "pub type Element(a)"),
    "imported_aliased_type_keeps_original_name":
      ("other_package", "other_module", "pub type Element(a)"),
  }.toTable
  moduleNames = {"internal_modules_are_not_exported": "internals/internal_module"}.toTable

proc unquote(expression: string): string =
  ## A snapshot's `expression:`, a YAML string in double quotes, or plain
  ## when it needs no quotes.
  if not expression.startsWith('"'):
    return expression
  doAssert expression.len >= 2 and expression[^1] == '"'
  var i = 1
  while i < expression.len - 1:
    if expression[i] == '\\':
      inc i
      case expression[i]
      of 'n': result.add '\n'
      of 't': result.add '\t'
      of '"': result.add '"'
      of '\\': result.add '\\'
      else: doAssert false, "escape not handled: \\" & expression[i]
    else:
      result.add expression[i]
    inc i

proc analyse(
    name, src, package: string, ids: UniqueIdGenerator,
    modules: Table[string, ModuleInterface], directDependencies: HashSet[string],
): (TypedModule, Parsed) =
  var parserWarnings: ParserWarnings
  let parsed = parseModule(src, parserWarnings)
  doAssert parsed.isOk, "syntax error"
  var ast = parsed.value.module
  ast.name = name
  let outcome = ModuleAnalyzerConstructor(
    target: tgErlang,
    ids: ids,
    origin: orSrc,
    importableModules: modules,
    warnings: proc (warning: Warning) = discard,
    directDependencies: directDependencies,
    targetSupport: tsEnforced,
    packageConfig: AnalysedPackage(name: package),
  ).inferModule(ast, initLineNumbers(src), "")
  doAssert outcome.kind == ocOk, "should successfully infer"
  (outcome.vOk, parsed.value)

proc compilePackage*(moduleName: Option[string], src: string,
                     dep: Option[Dependency]): string =
  var modules = initTable[string, ModuleInterface]()
  let ids = newUniqueIdGenerator()
  modules[PRELUDE_MODULE_NAME] = buildPrelude(ids)
  var directDependencies = initHashSet[string]()
  if dep.isSome:
    let (depPackage, depName, depSrc) = dep.get
    let (typed, _) = analyse(depName, depSrc, depPackage, ids, modules,
                             initHashSet[string]())
    modules[depName] = typed.typeInfo
    directDependencies.incl depPackage

  let name = moduleName.get("my/module")
  let (typed, parsed) = analyse(name, src, "my_package", ids, modules, directDependencies)
  var module = BuildModule(
    name: name, code: src, inputPath: "wibble", origin: orSrc, ast: typed,
    extra: parsed.extra)
  module.attachDocAndModuleComments()

  # `package_from_module`
  let config = PackageConfig(
    name: "my_package",
    version: Version.parse("11.10.9-1.wibble+build").value,
    gleamVersion: some(GleamVersion(range: Range.new("1.0.0").value)),
    target: tgErlang,
    internalModules: some(@[newGlob("internals/*").value]))
  fromPackage(config, [module], [], initTable[string, ModuleInterface]()).toPrettyJson

suite "package interface: upstream's snapshots":
  for path in walkFiles(golden / "*.snap"):
    let snap = parseSnap(readFile(path), path)
    test snap.name:
      let source = snap.expression.unquote
      let dep =
        if snap.name in dependencies: some(dependencies[snap.name]) else: none(Dependency)
      let name =
        if snap.name in moduleNames: some(moduleNames[snap.name]) else: none(string)
      # Insta compares without the trailing newlines.
      check compilePackage(name, source, dep) == snap.section("").strip(leading = false)
