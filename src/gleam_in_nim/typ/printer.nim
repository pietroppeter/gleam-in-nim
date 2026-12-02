## port-part-of: compiler-core/src/type_/printer.rs
## (only a part of that file is ported so far: when the rest is, this becomes `port-of` with a `port-status`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2024 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/type_/printer.rs.

## Only `Names` is ported so far, with its fields and the functions that the
## exhaustiveness checker's printer calls: every module of the syntax tree
## carries one, empty until the type checker fills it. The two `BiMap`s of
## upstream are plain tables here until the printer is ported; the one
## function that needs the other direction looks it up by value.

import std/[options, tables]
import ../src_span

type Names* = object
  ## This class keeps track of what names are used for modules in the current
  ## scope, so they can be printed in errors, etc.
  localTypes*: Table[(string, string), string]
    ## key: (Defining module name, type name), value: Alias name
  importedModules*: Table[string, (string, SrcSpan)]
  typeVariables*: Table[uint64, string]
  localValueConstructors*: Table[(string, string), string]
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
