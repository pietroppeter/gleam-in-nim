## port-part-of: compiler-core/src/type_/tests.rs
## port-part-of-note: the five `assert_suitable_main_function_*` tests, and the three on the publicity of a type of an internal module
## port-status: conformant
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2018 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), the file above.

import std/options
import bigints
import gleam_in_nim/[ast, build, error, typ]
import gleam_in_nim/typ/[expression, main_function, prelude]

proc isOk(value: ValueConstructor, target: Target): bool =
  try:
    assertSuitableMainFunction(value, "module", orSrc, target)
    true
  except CompileFailure:
    false

const pureGleam = Implementations(gleam: true, canRunOnErlang: true,
                                  canRunOnJavascript: true)

proc moduleFn(arity: int, implementations = pureGleam,
              externals = false): ValueConstructor =
  let external = if externals: some(("wibble", "wobble")) else: none((string, string))
  let externalJs = if externals: some(("wobble", "wibble")) else: none((string, string))
  ValueConstructor(
    publicity: Publicity(kind: pbPublic),
    deprecation: Deprecation(kind: dpNotDeprecated),
    typ: fnType(@[], intType()),
    variant: ValueConstructorVariant(kind: vcModuleFn, vModuleFn: ValueConstructorVariantModuleFn(
      name: "main", module: "module", arity: arity, implementations: implementations,
      externalErlang: external, externalJavascript: externalJs, purity: puPure)))

block assertSuitableMainFunctionNotModuleFunction:
  let value = ValueConstructor(
    publicity: Publicity(kind: pbPublic),
    deprecation: Deprecation(kind: dpNotDeprecated),
    typ: fnType(@[], intType()),
    variant: ValueConstructorVariant(kind: vcModuleConstant,
      vModuleConstant: ValueConstructorVariantModuleConstant(
        module: "module", name: "main", implementations: pureGleam,
        literal: Constant[Type](kind: coInt, vInt: ConstantInt(value: "1", intValue: initBigInt(1))))))
  doAssert not value.isOk(tgErlang)

block assertSuitableMainFunctionWrongArity:
  doAssert not moduleFn(1).isOk(tgErlang)

block assertSuitableMainFunctionOk:
  doAssert moduleFn(0).isOk(tgErlang)

block assertSuitableMainFunctionErlangNotSupported:
  let value = moduleFn(0, Implementations(usesErlangExternals: true,
    usesJavascriptExternals: true, canRunOnJavascript: true), externals = true)
  doAssert not value.isOk(tgErlang)

block assertSuitableMainFunctionJavascriptNotSupported:
  let value = moduleFn(0, Implementations(usesErlangExternals: true,
    usesJavascriptExternals: true, canRunOnErlang: true), externals = true)
  doAssert not value.isOk(tgJavaScript)

# The publicity of the types of an internal module (`thepackage/internal`).

import ./module_typing
import gleam_in_nim/typ/module_interface

proc internalModule(src: string): ModuleInterface =
  let outcome = typeModule(src, name = "thepackage/internal")
  doAssert outcome.kind == ocOk, src
  outcome.vOk.typeInfo

block publicTypeFromInternalModuleHasInternalPublicity:
  let typ = internalModule("pub type Wibble").getImportableType("Wibble")
  doAssert typ.isSome and typ.get.publicity.isInternal

block internalTypeFromInternalModuleHasInternalPublicity:
  let typ = internalModule("@internal pub type Wibble").getImportableType("Wibble")
  doAssert typ.isSome and typ.get.publicity.isInternal

block privateTypeFromInternalModuleIsNotExposedAsInternal:
  doAssert internalModule("type Wibble").getImportableType("Wibble").isNone

echo "main function and internal types: 8 tests passed"
