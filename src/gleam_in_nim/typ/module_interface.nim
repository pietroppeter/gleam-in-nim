## port-part-of: compiler-core/src/type_.rs
## (`ModuleInterface`, `ModuleFunction` and `References`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2018 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/type_.rs.

## What a module offers to the modules that import it, once analysed: its
## types, values, accessors, warnings and references. A module of its own
## because it holds `Warning`s: `typ/error.nim` imports the exhaustiveness
## checker, which imports `typ.nim`, so `typ.nim` cannot import it.
##
## `get_main_function`, which returns the compiler's top-level `Error`, is in
## `typ/main_function.nim`.

import std/[options, sets, tables]
import ../[reference, src_span, typ]
import ../hexpm/version
import ./error

export reference


type
  ModuleFunction* = object
    package*: string

  References* = object
    importedModules*: HashSet[string]
    valueReferences*: ReferenceMap
    typeReferences*: ReferenceMap
    moduleReferences*: Table[string, seq[ModuleNameReference]]
    labelReferences*: Table[LabelKey, seq[LabelReference]]
    labelDefinitions*: Table[LabelKey, seq[LabelDefinition]]

  ModuleInterface* = object
    name*: string
    origin*: Origin
    package*: string
    types*: Table[string, TypeConstructor]
    typesValueConstructors*: Table[string, TypeVariantConstructors]
    values*: Table[string, ValueConstructor]
    accessors*: Table[string, AccessorsMap]
    lineNumbers*: LineNumbers
      ## Used for mapping to original source locations on disk
    srcPath*: string
      ## Used for determining the source path of the module on disk
    isInternal*: bool
      ## Whether the module is internal or not. Internal modules are technically
      ## importable by other packages but to do so is violating the contract of
      ## the package and as such is not recommended.
    warnings*: seq[Warning]
      ## Warnings emitted during analysis of this module.
    minimumRequiredVersion*: Version
      ## The minimum Gleam version needed to use this module.
    typeAliases*: Table[string, TypeAliasConstructor]
    documentation*: seq[string]
    containsEcho*: bool
      ## Wether there's any echo in the module.
    references*: References

func isPrelude*(self: ModuleInterface): bool =
  self.name == "gleam"

func containsTodo*(self: ModuleInterface): bool =
  for warning in self.warnings:
    if warning.isTodo:
      return true
  false

func getPublicValue*(self: ModuleInterface, name: string): Option[ValueConstructor] =
  ## Search for a public value that matches the given `name`
  if name notin self.values:
    return none(ValueConstructor)
  let value = self.values[name]
  if value.publicity.isPublic: some(value) else: none(ValueConstructor)

func hasArity(value: ValueConstructor, arity: int): bool =
  ## Not upstream: the filter its two `get_*_function` repeat.
  let types = value.typ.fnTypes
  types.isSome and types.get[0].len == arity

func getPublicFunction*(
    self: ModuleInterface, name: string, arity: int
): Option[ValueConstructor] =
  ## Search for a public value that matches the given `name` and `arity`
  let value = self.getPublicValue(name)
  if value.isSome and value.get.hasArity(arity): value else: none(ValueConstructor)

func getPublicType*(self: ModuleInterface, name: string): Option[TypeConstructor] =
  ## Search for an importable type that matches the given `name`
  if name notin self.types:
    return none(TypeConstructor)
  let typ = self.types[name]
  if typ.publicity.isPublic: some(typ) else: none(TypeConstructor)

func getImportableValue*(self: ModuleInterface, name: string): Option[ValueConstructor] =
  ## Search for an importable value that matches the given `name`
  if name notin self.values:
    return none(ValueConstructor)
  let value = self.values[name]
  if value.publicity.isImportable: some(value) else: none(ValueConstructor)

func getImportableFunction*(
    self: ModuleInterface, name: string, arity: int
): Option[ValueConstructor] =
  ## Search for an importable function that matches the given `name` and `arity`
  let value = self.getImportableValue(name)
  if value.isSome and value.get.hasArity(arity): value else: none(ValueConstructor)

func getImportableType*(self: ModuleInterface, name: string): Option[TypeConstructor] =
  ## Search for an importable type that matches the given `name`
  if name notin self.types:
    return none(TypeConstructor)
  let typ = self.types[name]
  if typ.publicity.isImportable: some(typ) else: none(TypeConstructor)

func publicValueNames*(self: ModuleInterface): seq[string] =
  ## In the order of the table: upstream's is a `HashMap`'s, random. Who
  ## shows the names sorts them.
  for name in self.values.keys:  # `pairs` would copy every value
    if self.values[name].publicity.isImportable:
      result.add name

func publicTypeNames*(self: ModuleInterface): seq[string] =
  ## In the order of the table, as `publicValueNames`.
  for name, typ in self.types:
    if typ.publicity.isImportable:
      result.add name

type TypedModule* = Module[ModuleInterface, TypedDefinitions]
  ## Upstream in ast.rs: here, because the syntax tree comes before the
  ## module's interface.

type ImportableModules* = TableRef[string, ModuleInterface]
  ## The interfaces of the modules a module may import, by module name.
  ## Upstream gives each analysis its own `imbl::HashMap`, a persistent map
  ## whose clone is cheap; the port shares one table by reference instead of
  ## copying a `Table` of values for every module (decision 0019). Nothing in
  ## the analysis writes to it: only the package compiler adds the interface of
  ## a module once that module is typed.

converter toImportableModules*(modules: Table[string, ModuleInterface]): ImportableModules =
  ## A table of values becomes a shared one: one copy, here.
  result = newTable[string, ModuleInterface](modules.len)
  result[] = modules
