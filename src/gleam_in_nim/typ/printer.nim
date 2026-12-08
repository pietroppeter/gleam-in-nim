## port-part-of: compiler-core/src/type_/printer.rs
## (only a part of that file is ported so far: when the rest is, this becomes `port-of` with a `port-status`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2024 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/type_/printer.rs.

## `Names`, with the functions that need no `Type`: every module of the
## syntax tree carries one, empty until the type checker fills it. The rest of
## `printer.rs` (the `Printer`, and the two functions of `Names` that look at
## a type) is in `typ/type_printer.nim`, because the syntax tree imports this
## module and so this module cannot import the tree's types.
##
## The two `BiMap`s of upstream are `bimap.BiMap`s, tables: a key has one alias, and
## the functions that insert remove the old key of an alias first
## (`remove_by_right`), so an alias has one key too.

import std/[options, sets, tables]
import ../[bimap, src_span]

export bimap

type Names* = object
  ## This class keeps track of what names are used for modules in the current
  ## scope, so they can be printed in errors, etc.
  localTypes*: BiMap[(string, string), string]
    ## key: (Defining module name, type name), value: Alias name
  importedModules*: Table[string, (string, SrcSpan)]
  typeVariables*: Table[uint64, string]
  localValueConstructors*: BiMap[(string, string), string]
    ## key: (Defining module name, type name), value: Alias name
  reexportAliases*: Table[(string, string), (string, string)]

func initNames*(): Names =
  ## Upstream `Names::new`.
  Names()

type
  NameContextInformationKind* = enum
    nciUnimported
      ## This type is from a module that has not been imported in this module.
    nciUnqualified
      ## This type has been imported in an unqualifid fashion in this module.
    nciQualified
      ## This type is from a module that has been imported.

  NameContextInformation* = object
    ## Upstream borrows the strings; here they are copies.
    case kind*: NameContextInformationKind
    of nciUnimported: vUnimported*: (string, string)
    of nciUnqualified: vUnqualified*: string
    of nciQualified: vQualified*: (string, string)

proc importedModule*(
    self: var Names, moduleName, moduleAlias: string, location: SrcSpan): Option[SrcSpan] =
  ## Record an imported module in this module, returning the location of a
  ## previous import of the same module, if there was one.
  if moduleName in self.importedModules:
    result = some(self.importedModules[moduleName][1])
  self.importedModules[moduleName] = (moduleAlias, location)

proc namedConstructorInScope*(self: var Names, moduleName, valueName, localAlias: string) =
  ## Record a named value in this module (`BiMap::insert` after
  ## `remove_by_right`: one key per alias, one alias per key).
  var stale: seq[(string, string)]
  for key, alias in self.localValueConstructors:
    if alias == localAlias:
      stale.add key
  for key in stale:
    self.localValueConstructors.del key
  self.localValueConstructors[(moduleName, valueName)] = localAlias

func namedConstructor*(self: Names, module, name: string): NameContextInformation =
  ## Get the name and optional module qualifier for a named constructor.
  let key = (module, name)

  # There is a local name for this value, use that.
  if key in self.localValueConstructors:
    return NameContextInformation(kind: nciUnqualified,
      vUnqualified: self.localValueConstructors[key])

  # This value is from a module that has been imported
  if module in self.importedModules:
    return NameContextInformation(kind: nciQualified,
      vQualified: (self.importedModules[module][0], name))

  NameContextInformation(kind: nciUnimported, vUnimported: (module, name))

proc removeByRight(table: var BiMap[(string, string), string], alias: string) =
  ## Upstream `BiMap::remove_by_right`.
  var stale: seq[(string, string)]
  for key, value in table.pairs:
    if value == alias:
      stale.add key
  for key in stale:
    table.del key

proc namedTypeInScope*(self: var Names, moduleName, typeName, localAlias: string) =
  ## Record a named type in this module.
  self.localTypes.removeByRight(localAlias)
  self.localTypes[(moduleName, typeName)] = localAlias

proc removeLocalTypeAlias*(self: var Names, localAlias: string) =
  ## Not upstream: what `type_in_scope` does when the type is not the one
  ## named (`typ/type_printer.nim`), which cannot see the private table helper.
  self.localTypes.removeByRight(localAlias)

proc typeVariableInScope*(self: var Names, id: uint64, localAlias: string) =
  ## Record a type variable in this module.
  self.typeVariables[id] = localAlias

type PrintMode* = enum
  pmNormal ## Prints the context-specific representation of a type.
  pmExpandAliases
    ## Prints full detail of the given type, always qualified.
    ## Useful for providing more detail to the user.
    ##
    ## For example, with this code:
    ## ```gleam
    ## type A = Int
    ## ```
    ## If the type `gleam.Int` were printed using the `Normal` mode,
    ## we would print `A`, since that is the local alias for the `Int` type.
    ##
    ## However, if the user were hovering over the type `A` itself, it wouldn't be
    ## particularly helpful to print `A`.
    ## So with `ExpandAliases`, it would print `gleam.Int`,
    ## which tells the user exactly what type `A` represents.

func namedType*(self: Names, module, name: string, printMode: PrintMode): NameContextInformation =
  ## Get the name and optional module qualifier for a named type. Private
  ## upstream; the printer, in another module here, calls it.
  if printMode == pmExpandAliases:
    if module in self.importedModules:
      return NameContextInformation(
        kind: nciQualified, vQualified: (self.importedModules[module][0], name)
      )
    return NameContextInformation(kind: nciUnimported, vUnimported: (module, name))

  let key = (module, name)

  # Only check for local aliases if we want to print aliases
  # There is a local name for this type, use that.
  if key in self.localTypes:
    return NameContextInformation(kind: nciUnqualified, vUnqualified: self.localTypes[key])

  if key in self.reexportAliases:
    let (aliasModule, alias) = self.reexportAliases[key]
    if aliasModule in self.importedModules:
      return NameContextInformation(
        kind: nciQualified, vQualified: (self.importedModules[aliasModule][0], alias)
      )
    else:
      return NameContextInformation(kind: nciUnimported, vUnimported: (aliasModule, alias))

  # This type is from a module that has been imported
  if module in self.importedModules:
    return NameContextInformation(
      kind: nciQualified, vQualified: (self.importedModules[module][0], name)
    )

  NameContextInformation(kind: nciUnimported, vUnimported: (module, name))

func isImported*(self: Names, module: string): bool =
  module in self.importedModules

func getTypeVariable*(self: Names, id: uint64): Option[string] =
  if id in self.typeVariables: some(self.typeVariables[id]) else: none(string)

func reexportAlias*(self: Names, module, name: string): Option[(string, string)] =
  let key = (module, name)
  if key in self.reexportAliases: some(self.reexportAliases[key]) else: none((string, string))

func typeVariableNames*(self: Names): HashSet[string] =
  ## Not upstream: `names.type_variables.values().cloned().collect()`, for
  ## `Printer::new` in `typ/type_printer.nim`.
  for name in self.typeVariables.values:
    result.incl name
