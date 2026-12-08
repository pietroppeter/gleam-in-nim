## port-part-of: compiler-core/src/reference.rs
## (only a part of that file is ported so far: when the rest is, this becomes `port-of` with a `port-status`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2025 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/reference.rs.

## The references between the names of a module: which name is used where,
## for renaming, "find references" and the warnings about unused names. The
## data types are here, because the syntax tree needs `LabelSyntax` and so
## imports this module; `ReferenceTracker`, which needs the tree's
## `Publicity`, is in `reference_tracker.nim`.

import std/[hashes, options, tables]
import ./[rust_enum, src_span]

type LabelSyntax* = enum
  ## The syntax used to write a record field label where it is used.
  lsLonghand
    ## The label is written out on its own, as in `Wibble(label: value)` or
    ## `record.label`, so renaming it is a simple replacement.
  lsShorthand
    ## The label shorthand syntax (`label:`), which stands for both the label
    ## and a variable with the same name. Renaming the field then has to
    ## expand it so the value keeps its name: `wibble:` becomes
    ## `wobble: wibble`.

type
  ReferenceKindKind* = enum
    ## Describes one of a number of situations where references can be generated.
    rkQualified
      ## A type or value which is referenced using the qualified syntax, along
      ## with the qualifier (`module_alias`) and where it is written
      ## (`module_location`): `option.Option(Int)`, `integer.add(1, 2)`.
    rkUnqualified
      ## A type or value is being referenced using unqualified syntax, because
      ## it was imported unqualified or because it's from the same module.
    rkImport
      ## A value or type is being referenced inside an unqualified import:
      ## `import gleam/option.{None}`. The span is the location of the
      ## `as ...` part, if it exists, otherwise it will just be empty.
    rkDefinition
      ## The original definition location of a type or value. This also counts
      ## as a reference for renaming and "find references" purposes.
    rkAlias
      ## A value or type is being referenced using unqualified syntax, with a
      ## name other than its original definition: an aliased import, or a
      ## type alias.

  ReferenceKindQualified* = object of StructVariant
    moduleAlias*: string
    moduleLocation*: SrcSpan

  ReferenceKind* = object
    case kind*: ReferenceKindKind
    of rkQualified: vQualified*: ReferenceKindQualified
    of rkImport: vImport*: SrcSpan
    of rkUnqualified, rkDefinition, rkAlias: discard

  Reference* = object
    location*: SrcSpan
    kind*: ReferenceKind

  ModuleNameReferenceKind* = enum
    ## A reference to a module name. This is similar to a `Reference`, which
    ## covers types and values, but it is separate because we care about
    ## slightly different pieces of information when, for example, renaming
    ## modules vs. renaming types or values.
    mnrModuleSelect
      ## The location of a module name in a `ModuleSelect`, when the module
      ## name is not aliased: `option.None`.
    mnrAliasedModuleSelect
      ## The location of a module name in a `ModuleSelect`, when the module
      ## name *is* aliased: `maybe.None`.
    mnrImport
      ## The location of the module name in an import, with the end of the
      ## import statement.
    mnrAliasedImport
      ## The location of the module name in an aliased import, with the alias
      ## and where it is written.

  ModuleNameReferenceImport* = object of StructVariant
    moduleLocation*: SrcSpan
    importEnd*: int

  ModuleNameReferenceAliasedImport* = object of StructVariant
    moduleLocation*: SrcSpan
    aliasLocation*: SrcSpan
    alias*: string

  ModuleNameReference* = object
    case kind*: ModuleNameReferenceKind
    of mnrModuleSelect: vModuleSelect*: SrcSpan
    of mnrAliasedModuleSelect: vAliasedModuleSelect*: SrcSpan
    of mnrImport: vImport*: ModuleNameReferenceImport
    of mnrAliasedImport: vAliasedImport*: ModuleNameReferenceAliasedImport

  ReferenceMap* = Table[(string, string), seq[Reference]]

  LabelReference* = object
    ## A use of a record field label: a labelled argument in a record
    ## constructor call or pattern, a record update argument, or a
    ## `record.field` access.
    location*: SrcSpan
    syntax*: LabelSyntax

  LabelDefinition* = object
    location*: SrcSpan
    variant*: Option[string]

  LabelOwnerKind* = enum
    loRecord
    loFunction

  LabelOwnerRecord* = object of StructVariant
    module*: string
    name*: string

  LabelOwnerFunction* = object of StructVariant
    module*: string
    name*: string

  LabelOwner* = object
    case kind*: LabelOwnerKind
    of loRecord: vRecord*: LabelOwnerRecord
    of loFunction: vFunction*: LabelOwnerFunction

  LabelKey* = object
    owner*: LabelOwner
    label*: string

  EntityKindKind* = enum
    ekFunction
    ekConstant
    ekConstructor
    ekType
    ekImportedModule
    ekModuleAlias
    ekImportedConstructor
    ekImportedType
    ekImportedValue

  EntityKind* = object
    case kind*: EntityKindKind
    of ekFunction, ekConstant, ekConstructor, ekType: discard
    of ekImportedModule: moduleName*: string
      ## Upstream `ImportedModule { module_name }`.
    of ekModuleAlias, ekImportedConstructor, ekImportedType, ekImportedValue:
      module*: string
        ## Upstream `{ module }` of the four variants that have it.

  EntityInformation* = object
    ## Information about an "Entity". This determines how we warn about an
    ## entity being unused.
    origin*: SrcSpan
    kind*: EntityKind

  EntityLayer* = enum
    ## Like `ast::Layer`, this type differentiates between different scopes.
    ## For example, there can be a `wibble` value, a `wibble` module and a
    ## `wibble` type in the same scope all at once! Private upstream.
    elType
      ## An entity which exists in the type layer: a custom type, type variable
      ## or type alias.
    elValue
      ## An entity which exists in the value layer: a constant, function or
      ## custom type variant constructor.
    elShadowed
      ## An entity which has been shadowed. This allows us to keep track of
      ## unused imports even if they have been shadowed by another value in
      ## the current module.
    elModule ## The name of an imported module. Modules are separate to values!

  Entity* = object
    name*: string
    layer*: EntityLayer

func module*(self: LabelOwner): string =
  case self.kind
  of loRecord: self.vRecord.module
  of loFunction: self.vFunction.module

func `==`*(a, b: LabelOwner): bool =
  a.kind == b.kind and a.module == b.module and
    (case a.kind
     of loRecord: a.vRecord.name == b.vRecord.name
     of loFunction: a.vFunction.name == b.vFunction.name)

func hash*(self: LabelOwner): Hash =
  let name = (case self.kind
    of loRecord: self.vRecord.name
    of loFunction: self.vFunction.name)
  !$(hash(ord(self.kind)) !& hash(self.module) !& hash(name))

func `==`*(a, b: LabelKey): bool =
  a.owner == b.owner and a.label == b.label

func hash*(self: LabelKey): Hash =
  !$(hash(self.owner) !& hash(self.label))

func `==`*(a, b: EntityKind): bool =
  if a.kind != b.kind:
    return false
  case a.kind
  of ekFunction, ekConstant, ekConstructor, ekType: true
  of ekImportedModule: a.moduleName == b.moduleName
  of ekModuleAlias, ekImportedConstructor, ekImportedType, ekImportedValue: a.module == b.module

func hash*(self: Entity): Hash =
  !$(hash(self.name) !& hash(ord(self.layer)))
