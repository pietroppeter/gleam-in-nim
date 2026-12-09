## port-part-of: compiler-core/src/ast.rs
## port-part-of: compiler-core/src/javascript/import.rs
## port-part-of: compiler-core/src/type_/tests.rs
## port-part-of: compiler-core/src/type_/tests/errors.rs
## port-part-of: compiler-core/src/type_/tests/warnings.rs
## port-part-of: compiler-core/src/build/package_compiler/tests.rs
## port-part-of-note: the last single tests the audit found unreplayed (the post *The audit, closing*)
## port-status: verified
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2018 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), the files above.
#
# Nine tests that no harvester could take: two with a value of the syntax tree or of the
# JavaScript imports built by hand, one comparing a whole module interface, one syntax error
# and one warning whose macros the error oracle does not read, a JavaScript test that wants no
# warning, and the two package compiler tests of duplicate modules. Where upstream compares
# with a snapshot, the test reads the copy in tests/golden/units/.

import std/[options, os, sequtils, sets, strutils, tables, unittest]
import ./module_typing
import ../tools/snapshots
import gleam_in_nim/[error, io, parse, pretty, src_span, termcolor, warning]
import gleam_in_nim/parse/error as parse_error
import gleam_in_nim/javascript/imports
import gleam_in_nim/typ/[constructors, fields, module_interface, prelude]
import gleam_in_nim/typ/error as typerror
import gleam_in_nim/build/[package_compiler, package_loader, telemetry]
import gleam_in_nim/io/memory
import gleam_in_nim/[config, rust_debug, uid]
import gleam_in_nim/hexpm/version
import bigints

const units = currentSourcePath().parentDir / "golden" / "units"

proc snap(path: string): Snap = loadSnap(units, path)

suite "the last single tests":

  # compiler-core/src/ast.rs
  test "module_dependencies_test":
    var parserWarnings: ParserWarnings
    let parsed = parseModule("""import one
         @target(erlang)
         import two

         @target(javascript)
         import three

         import four""", parserWarnings)
    check parsed.isOk
    check parsed.value.module.dependencies(tgErlang) ==
      @[("one", initSrcSpan(0, 10)), ("two", initSrcSpan(45, 55)), ("four", initSrcSpan(118, 129))]

  # compiler-core/src/javascript/import.rs
  test "into_doc":
    var imports = newImports()
    imports.registerModule("./gleam/empty", [], [])
    imports.registerModule("./multiple/times", ["wibble", "wobble"], [])
    imports.registerModule("./multiple/times", ["wubble"], [])
    imports.registerModule("./multiple/times", [], [Member(name: "one")])
    imports.registerModule("./other", [], [
      Member(name: "one"),
      Member(name: "one", alias: some("onee".toDoc)),
      Member(name: "two", alias: some("twoo".toDoc))])
    imports.registerModule("./other", [], [Member(name: "three"), Member(name: "four")])
    imports.registerModule("./zzz", [], [Member(name: "one"), Member(name: "two")])
    check lineDocument.append(imports.intoDoc(jtJavaScript)).toPrettyString(40) == "\n" & """
import * as wibble from "./multiple/times";
import * as wobble from "./multiple/times";
import * as wubble from "./multiple/times";
import { one } from "./multiple/times";
import {
  one,
  one as onee,
  two as twoo,
  three,
  four,
} from "./other";
import { one, two } from "./zzz";
"""

  # compiler-core/src/type_/tests.rs
  test "field_map_reorder_test":
    proc intExpr(value: string): UntypedExpr =
      UntypedExpr(kind: ueInt, vInt: UntypedExprInt(value: value,
        intValue: initBigInt(parseInt(value)), location: initSrcSpan(0, 0)))
    proc arg(value: string, label = none(string)): CallArg[UntypedExpr] =
      CallArg[UntypedExpr](label: label, value: intExpr(value))
    proc case0(arity: int, fields: Table[string, int], arguments: seq[CallArg[UntypedExpr]],
               expected: seq[CallArg[UntypedExpr]]) =
      var arguments = arguments
      let fm = FieldMap(arity: arity, fields: fields)
      fm.reorder(arguments, initSrcSpan(0, 0), iacFunction)  # Ok(()): no TypeFailure
      check arguments.len == expected.len
      for i in 0 ..< arguments.len:
        check arguments[i].label == expected[i].label
        check arguments[i].value.vInt.value == expected[i].value.vInt.value
    case0(0, initTable[string, int](), @[], @[])
    case0(3, initTable[string, int](), @[arg("1"), arg("2"), arg("3")],
          @[arg("1"), arg("2"), arg("3")])
    case0(3, {"last": 2}.toTable, @[arg("1"), arg("2"), arg("3", some("last"))],
          @[arg("1"), arg("2"), arg("3", some("last"))])

  test "infer_module_type_retention_test":
    # The module `ok` with no definitions, in the package `thepackage`: what its interface
    # keeps is the prelude's types with their constructors, and nothing else.
    let outcome = typeModule("", name = "ok")
    check outcome.kind == ocOk
    let info = outcome.vOk.typeInfo
    check info.warnings.len == 0
    check info.origin == orSrc
    check info.package == "thepackage"
    check info.name == "ok"
    check not info.isInternal
    check info.types.len == 0
    check info.values.len == 0
    check info.accessors.len == 0
    check info.srcPath == ""
    check $info.minimumRequiredVersion == "0.1.0"
    check info.typeAliases.len == 0
    check info.documentation.len == 0
    check not info.containsEcho
    let tvc = info.typesValueConstructors
    check toHashSet(toSeq(tvc.keys)) == toHashSet(["Bool", "UtfCodepoint", "Result", "Nil"])
    proc names(t: TypeVariantConstructors): seq[string] =
      for v in t.variants: result.add v.name
    check tvc["Bool"].typeParametersIds.len == 0
    check tvc["Bool"].names == @["True", "False"]
    check tvc["UtfCodepoint"].variants.len == 0
    check tvc["Nil"].names == @["Nil"]
    check tvc["Result"].typeParametersIds == @[1'u64, 2]
    check tvc["Result"].names == @["Ok", "Error"]
    for (i, id) in [(0, 1'u64), (1, 2'u64)]:
      let v = tvc["Result"].variants[i]
      check v.parameters.len == 1
      check v.parameters[0].label.isNone
      check v.parameters[0].documentation.isNone
      check v.parameters[0].typ.debugRepr == genericVar(id).debugRepr
    for t in tvc.values:
      check t.opaque == opNotOpaque
      for v in t.variants:
        check v.documentation.isNone
        check v.deprecation.kind == dpNotDeprecated

  # compiler-core/src/type_/tests/errors.rs
  test "functions_called_outside_module":
    let src = "const first = list.at([1], 0)"
    var parserWarnings: ParserWarnings
    let parsed = parseModule(src, parserWarnings)
    check not parsed.isOk
    let got = prettyParseErrorString("/src/one/two.gleam", src, parsed.error)
    let want = snap("compiler-core/src/type_/tests/snapshots/" &
      "gleam_core__type___tests__errors__functions_called_outside_module.snap")
    check got.strip(leading = false) == want.section("ERROR").strip(leading = false)

  # compiler-core/src/type_/tests/warnings.rs
  proc printedWarnings(src: string, target: Target,
                       deps: seq[DependencyModule] = @[]): string =
    ## Upstream's `get_printed_warnings`: the warnings of the module, each printed.
    var found: seq[typerror.Warning]
    discard typeModule(src, target, deps = deps,
                       warnings = proc (w: typerror.Warning) = found.add w)
    for w in found:
      let boxed = new typerror.Warning
      boxed[] = w
      result.add warning.Warning(kind: wkType, vType: WarningType(
        path: "/src/warning/wrn.gleam", src: src, warning: boxed)).toPrettyString

  test "importing_non_direct_dep_package":
    let got = printedWarnings("\nimport some_module\npub const x = some_module.x\n        ",
      tgErlang, @[("non-dependency-package", "some_module", "pub const x = 1")])
    let want = snap("compiler-core/src/type_/tests/snapshots/" &
      "gleam_core__type___tests__warnings__importing_non_direct_dep_package.snap")
    check got.strip(leading = false) == want.section("WARNING").strip(leading = false)

  test "javascript_unsafe_int_with_external_implementation":
    check printedWarnings("""
@external(javascript, "./test.mjs", "go")
pub fn go() -> Int {
  9_007_199_254_740_992
}
""", tgJavaScript) == ""

  # compiler-core/src/build/package_compiler/tests.rs
  proc compileModules(packageName, module: string,
                      existingModules: seq[(string, string)]): string =
    let fs = newInMemoryFileSystem()
    fs.write("/src/" & module & ".gleam", "pub fn main() -> Nil { Nil }")
    var config = defaultPackageConfig()
    config.name = packageName
    let compiler = newPackageCompiler(config, mdDev, "/", "/out", "/lib",
      TargetCodegenConfiguration(kind: tcErlang, appFile: none(ErlangAppCodegenConfiguration),
                                 output: eoBinary),
      newUniqueIdGenerator(), fs)
    let alreadyDefined = newTable[string, DefinedModuleOrigin]()
    for (package, name) in existingModules:
      alreadyDefined[name] = DefinedModuleOrigin(packageName: package,
                                                 path: package & "/" & name & ".gleam")
    let outcome = compiler.compile(newWarningEmitter(newVectorWarningEmitterIO()),
      newTable[string, ModuleInterface](), alreadyDefined, newStaleTracker(),
      new HashSet[string], nullTelemetry())
    check outcome.kind != ocOk
    let err = if outcome.kind == ocTotalFailure: outcome.vTotalFailure else: outcome.errors
    err.prettyString

  test "different_packages_defining_duplicate_module":
    let want = snap("compiler-core/src/build/package_compiler/snapshots/" &
      "gleam_core__build__package_compiler__tests__different_packages_defining_duplicate_module.snap")
    check compileModules("a_package", "a_module", @[("dep1", "a_module")]).strip ==
      want.section("").strip

  test "same_package_defining_duplicate_module":
    let want = snap("compiler-core/src/build/package_compiler/snapshots/" &
      "gleam_core__build__package_compiler__tests__same_package_defining_duplicate_module.snap")
    check compileModules("a_package", "a_module", @[("a_package", "a_module")]).strip ==
      want.section("").strip
