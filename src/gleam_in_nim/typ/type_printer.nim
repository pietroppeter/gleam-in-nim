## port-part-of: compiler-core/src/type_/printer.rs
## (the `Printer`, and the functions of `Names` that look at a type; `Names` itself is in `typ/printer.nim`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2024 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/type_/printer.rs.

## A type printer that does not wrap and indent, but does take into account
## the names that types and modules have been aliased with in the current
## module: the printer of the error messages.
##
## Upstream's `Printer` borrows the `Names` it reads. Here it holds a copy:
## `Names` is a value, and a printer does not change it.

import std/[options, sets, strutils, tables]
import ../typ
import ./printer

export printer

func compareArguments(arguments, parameters: seq[Type]): bool =
  ## The `PartialEq` implementation for `Type` doesn't account for `TypeVar::Link`,
  ## so we implement an equality check that does account for it here.
  if arguments.len != parameters.len:
    return false
  for i in 0 ..< arguments.len:
    if not arguments[i].sameAs(parameters[i]):
      return false
  true

proc typeInScope*(self: var Names, localAlias: string, typ: Type, parameters: seq[Type]) =
  if typ.kind == tpNamed and compareArguments(typ.vNamed.arguments, parameters):
    self.namedTypeInScope(typ.vNamed.module, typ.vNamed.name, localAlias)
  else:
    self.removeLocalTypeAlias(localAlias)

proc maybeRegisterReexportAlias*(
    self: var Names, package: string, aliasName: string, alias: TypeAliasConstructor
) =
  ## Check whether a particular type alias is reexporting an internal type,
  ## and if so register it so we can print it correctly.
  let typ = alias.typ
  case typ.kind
  of tpNamed:
    # We only count this alias as a reexport if it is:
    # - aliasing a type in the same package
    # - the type is internal
    # - the alias exposes the same type parameters as the internal type
    let named = typ.vNamed
    if named.package == package and named.publicity.isInternal and
        compareArguments(named.arguments, alias.parameters):
      self.reexportAliases[(named.module, named.name)] = (alias.module, aliasName)
  of tpFn, tpVar, tpTuple:
    discard

type Printer* = object
  names: Names
  uid: uint64
  printedTypeVariables: Table[uint64, string]
    ## Some type variables aren't bound to names, so when trying to print those,
    ## we need to create our own names which don't overlap with existing type variables.
    ## These two data structures store a mapping of IDs to created type-variable names,
    ## to ensure consistent printing, and the set of all printed names so that we don't
    ## create a type variable name which matches an existing one.
  printedTypeVariableNames: HashSet[string]

func newPrinter*(names: Names): Printer =
  ## Upstream `Printer::new`.
  Printer(names: names, printedTypeVariableNames: names.typeVariableNames)

func newPrinterWithoutTypeVariables*(names: Names): Printer =
  ## Upstream `Printer::new_without_type_variables`. In the AST, type
  ## variables are represented by their IDs, not their names, so a printer
  ## either finds the name the programmer gave or makes one up. By default
  ## the printer avoids every name of the module; this one avoids none, for
  ## use with `registerTypeVariable`.
  Printer(names: names)

proc clearTypeVariables*(self: var Printer) =
  ## Clear the registered type variable names. This allows the same `Printer`
  ## to be used in multiple different scopes, which have different sets of
  ## type variables. After clearing, the correct variables from the desired
  ## scope can be registered using `register_type_variable`.
  self.printedTypeVariableNames.clear()

proc registerTypeVariable*(self: var Printer, name: string) =
  self.printedTypeVariableNames.incl name

proc print(self: var Printer, typ: Type, buffer: var string, printMode: PrintMode)

proc printType*(self: var Printer, typ: Type): string =
  self.print(typ, result, pmNormal)

func printModule*(self: Printer, module: string): string =
  if module in self.names.importedModules:
    self.names.importedModules[module][0]
  else:
    module.split("/")[^1]

proc printTypeWithoutAliases*(self: var Printer, typ: Type): string =
  self.print(typ, result, pmExpandAliases)

func lastSegment(module: string): string =
  ## `module.split('/').next_back()`
  module.split('/')[^1]

proc nextLetter(self: var Printer): string =
  const alphabetLength = 26'u64
  const charOffset = 97'u64
  var chars: seq[char]
  var rest = self.uid
  while true:
    let n = rest mod alphabetLength
    rest = rest div alphabetLength
    chars.add char(n + charOffset)
    if rest == 0:
      break
    rest -= 1
  self.uid += 1
  for i in countdown(chars.high, 0):
    result.add chars[i]

proc typeVariable*(self: var Printer, id: uint64): string =
  ## A suitable name of a type variable.
  if id in self.names.typeVariables:
    return self.names.typeVariables[id]
  if id in self.printedTypeVariables:
    return self.printedTypeVariables[id]
  while true:
    let name = self.nextLetter()
    if name notin self.printedTypeVariableNames:
      self.printedTypeVariableNames.incl name
      self.printedTypeVariables[id] = name
      return name

proc printArguments(self: var Printer, arguments: seq[Type], buffer: var string, printMode: PrintMode) =
  for i, argument in arguments:
    self.print(argument, buffer, printMode)
    if i < arguments.len - 1:
      buffer.add ", "

proc print(self: var Printer, typ: Type, buffer: var string, printMode: PrintMode) =
  case typ.kind
  of tpNamed:
    let information = self.names.namedType(typ.vNamed.module, typ.vNamed.name, printMode)
    var module: Option[string]
    var name: string
    case information.kind
    of nciQualified:
      (module, name) = (some(information.vQualified[0]), information.vQualified[1])
    of nciUnqualified:
      (module, name) = (none(string), information.vUnqualified)
    of nciUnimported:
      # TODO: indicate that the module is not import and as such
      # needs to be, as well as how.
      (module, name) = (some(lastSegment(information.vUnimported[0])), information.vUnimported[1])
    if module.isSome:
      buffer.add module.get
      buffer.add '.'
    buffer.add name
    if typ.vNamed.arguments.len > 0:
      buffer.add '('
      self.printArguments(typ.vNamed.arguments, buffer, printMode)
      buffer.add ')'
  of tpFn:
    buffer.add "fn("
    self.printArguments(typ.vFn.arguments, buffer, printMode)
    buffer.add ") -> "
    self.print(typ.vFn.returns, buffer, printMode)
  of tpVar:
    let variable = typ.vVar.typ
    case variable.kind
    of tvLink: self.print(variable.vLink.typ, buffer, printMode)
    of tvUnbound: buffer.add self.typeVariable(variable.vUnbound.id)
    of tvGeneric: buffer.add self.typeVariable(variable.vGeneric.id)
  of tpTuple:
    buffer.add "#("
    self.printArguments(typ.vTuple.elements, buffer, printMode)
    buffer.add ')'

proc printConstructor*(self: var Printer, module, name: string): string =
  let information = self.names.namedConstructor(module, name)
  case information.kind
  of nciQualified: information.vQualified[0] & "." & information.vQualified[1]
  of nciUnqualified: information.vUnqualified
  of nciUnimported: lastSegment(information.vUnimported[0]) & "." & information.vUnimported[1]
