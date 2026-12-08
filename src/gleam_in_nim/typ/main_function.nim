## port-part-of: compiler-core/src/type_.rs
## (`ModuleInterface::get_main_function` and `assert_suitable_main_function`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2018 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/type_.rs.

## Whether a module can be run: it needs a public `main` function that takes
## no arguments and supports the target. A module of its own because these
## return the compiler's top-level `Error`, which `typ/module_interface.nim`
## cannot import. Upstream's `Err` is a raised `CompileFailure`.

import std/tables
import ../[ast, build, error, typ]
import ./module_interface

proc assertSuitableMainFunction*(value: ValueConstructor, moduleName: string,
                                 origin: Origin, target: Target) =
  ## Verify that a value is suitable to be used as a main function.
  # The value must be a module function
  if value.variant.kind != vcModuleFn:
    raise compileFailure(Error(kind: ekModuleDoesNotHaveMainFunction,
      vModuleDoesNotHaveMainFunction: ErrorModuleDoesNotHaveMainFunction(
        module: moduleName, origin: origin)))
  let fn = value.variant.vModuleFn

  # The target must be supported
  if not fn.implementations.supports(target):
    raise compileFailure(Error(kind: ekMainFunctionDoesNotSupportTarget,
      vMainFunctionDoesNotSupportTarget: ErrorMainFunctionDoesNotSupportTarget(
        module: moduleName, target: target)))

  # The function must be zero arity
  if fn.arity != 0:
    raise compileFailure(Error(kind: ekMainFunctionHasWrongArity,
      vMainFunctionHasWrongArity: ErrorMainFunctionHasWrongArity(
        module: moduleName, arity: fn.arity)))

  # The function must be public, or trying to run it would result in a
  # runtime crash
  if not value.publicity.isImportable:
    raise compileFailure(Error(kind: ekMainFunctionIsPrivate, vMainFunctionIsPrivate: moduleName))

proc getMainFunction*(self: ModuleInterface, target: Target): ModuleFunction =
  # Module must have a value with the name "main"
  if "main" notin self.values:
    raise compileFailure(Error(kind: ekModuleDoesNotHaveMainFunction,
      vModuleDoesNotHaveMainFunction: ErrorModuleDoesNotHaveMainFunction(
        module: self.name, origin: self.origin)))
  assertSuitableMainFunction(self.values["main"], self.name, self.origin, target)
  ModuleFunction(package: self.package)
