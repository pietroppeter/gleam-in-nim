## port-of: language-server/src/reference.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2019 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), language-server/src/reference.rs.

## What a node under the cursor refers to (`Referenced`), and where else the
## same thing is used: in one module (document highlight) or in all of them
## (find references).
##
## How this differs from the Rust:
##
## - `RenameTarget` is upstream in `rename.rs`; it is here until that file is
##   ported, because `Referenced` holds one.
## - Upstream returns `lsp_types::Location`s with a URI made from the module's
##   path; here a `Location` holds the path (`engine.nim`).
## - `FindVariableReferences` collects into a `HashSet` upstream; here into a
##   `HashSet` too, and the engine reports the references in the order of their
##   spans, because a Nim set and a Rust set do not iterate alike. The tests
##   do not depend on the order.

import std/[algorithm, hashes, options, sequtils, sets, strutils, tables]
import ../[ast, located, rust_enum, src_span, typ]
import ../reference as core_reference
import ../analyse/inferred
import ../ast/visit
import ../typ/[error, module_interface]

type
  RenameTarget* = enum
    rtQualified
    rtUnqualified
    rtDefinition

  ModuleSourceInformation* = object
    ## Upstream in `compiler.rs`.
    path*: string ## The path to the source file from within the project root
    lineNumbers*: LineNumbers
      ## Useful for converting from Gleam's byte index offsets to the LSP line
      ## and column number positions.

  SpanLocation* = object
    ## A span in a module, by its path: what becomes an `lsp::Location`.
    path*: string
    lineNumbers*: LineNumbers
    span*: SrcSpan

  ReferencedKind* = enum
    rfLocalVariable
    rfModuleName
    rfModuleValue
    rfModuleType
    rfTypeVariable
    rfLabel

  ReferencedLocalVariable* = object of StructVariant
    definitionLocation*: SrcSpan
    location*: SrcSpan
    origin*: Option[VariableOrigin]
    name*: string

  ReferencedModuleName* = object of StructVariant
    moduleName*: string
    moduleAlias*: string
    location*: SrcSpan

  ReferencedModuleValue* = object of StructVariant
    module*: string
    name*: string
    location*: SrcSpan
    nameStart*: int
      ## The starting position of the name.
      ##
      ## For example, when location covers an aliased import statement, e.g.
      ## `wibble as wobble`, this will point to the start of `wobble`.
      ## In all other cases, this is the same as `location.start`.
    nameKind*: Named
    targetKind*: RenameTarget

  ReferencedModuleType* = object of StructVariant
    module*: string
    name*: string
    location*: SrcSpan
    nameStart*: int
      ## The starting position of the name.
      ##
      ## For example, when location covers an aliased import statement, e.g.
      ## `type Wibble as Wobble`, this will point to the start of `Wobble`.
      ## When location covers a non-aliased import statement, e.g. `type
      ## Wibble`, this will point to the start of `Wibble`.
      ## In all other cases, this is the same as `location.start`.
    targetKind*: RenameTarget

  ReferencedTypeVariable* = object of StructVariant
    location*: SrcSpan
    name*: string

  ReferencedLabel* = object of StructVariant
    owner*: LabelOwner ## The record or function this label belongs to.
    label*: string
    location*: SrcSpan

  Referenced* = object
    case kind*: ReferencedKind
    of rfLocalVariable: vLocalVariable*: ReferencedLocalVariable
    of rfModuleName: vModuleName*: ReferencedModuleName
    of rfModuleValue: vModuleValue*: ReferencedModuleValue
    of rfModuleType: vModuleType*: ReferencedModuleType
    of rfTypeVariable: vTypeVariable*: ReferencedTypeVariable
    of rfLabel: vLabel*: ReferencedLabel

func localVariable(definitionLocation, location: SrcSpan, origin: Option[VariableOrigin],
                   name: string): Option[Referenced] =
  some(Referenced(kind: rfLocalVariable, vLocalVariable: ReferencedLocalVariable(
    definitionLocation: definitionLocation, location: location, origin: origin, name: name)))

func moduleValue(module, name: string, location: SrcSpan, nameStart: int, nameKind: Named,
                 targetKind: RenameTarget): Option[Referenced] =
  some(Referenced(kind: rfModuleValue, vModuleValue: ReferencedModuleValue(
    module: module, name: name, location: location, nameStart: nameStart, nameKind: nameKind,
    targetKind: targetKind)))

func moduleType(module, name: string, location: SrcSpan, nameStart: int,
                targetKind: RenameTarget): Option[Referenced] =
  some(Referenced(kind: rfModuleType, vModuleType: ReferencedModuleType(
    module: module, name: name, location: location, nameStart: nameStart,
    targetKind: targetKind)))

func moduleName(moduleName, moduleAlias: string, location: SrcSpan): Referenced =
  Referenced(kind: rfModuleName, vModuleName: ReferencedModuleName(
    moduleName: moduleName, moduleAlias: moduleAlias, location: location))

func labelReferenced(owner: LabelOwner, label: string, location: SrcSpan): Option[Referenced] =
  some(Referenced(kind: rfLabel, vLabel: ReferencedLabel(
    owner: owner, label: label, location: location)))

func recordOwner(module, name: string): LabelOwner =
  LabelOwner(kind: loRecord, vRecord: LabelOwnerRecord(module: module, name: name))

func functionOwner(module, name: string): LabelOwner =
  LabelOwner(kind: loFunction, vFunction: LabelOwnerFunction(module: module, name: name))

func nameKind*(self: LocatedUnqualifiedImport): Named =
  ## Upstream `UnqualifiedImport::name_kind` (build.rs).
  if self.name.len > 0 and self.name[0] in {'A' .. 'Z'}: nmCustomTypeVariant
  else: nmFunction

func referenceForAstNode*(found: Located, currentModule: string): Option[Referenced] =
  case found.kind
  of loExpression:
    let expression = found.vExpression.expression
    case expression.kind
    of teVar:
      let v = expression.vVar
      let variant = v.constructor.variant
      case variant.kind
      of vcLocalVariable:
        localVariable(variant.vLocalVariable.location, v.location,
                      some(variant.vLocalVariable.origin), v.name)
      of vcModuleConstant:
        moduleValue(variant.vModuleConstant.module, variant.vModuleConstant.name, v.location,
                    v.location.start, nmFunction, rtUnqualified)
      of vcModuleFn:
        moduleValue(variant.vModuleFn.module, variant.vModuleFn.name, v.location,
                    v.location.start, nmFunction, rtUnqualified)
      of vcRecord:
        moduleValue(variant.vRecord.module, variant.vRecord.name, v.location,
                    v.location.start, nmCustomTypeVariant, rtUnqualified)
    of teModuleSelect:
      let s = expression.vModuleSelect
      let nameKind =
        case s.constructor.kind
        of mvFn, mvConstant: nmFunction
        of mvRecord: nmCustomTypeVariant
      moduleValue(s.moduleName, s.label, initSrcSpan(s.fieldStart, s.location.stop),
                  s.fieldStart, nameKind, rtQualified)
    else: none(Referenced)

  of loPattern:
    let pattern = found.vPattern
    case pattern.kind
    of paVariable:
      let p = pattern.vVariable
      localVariable(p.location, p.location, some(p.origin), p.name)
    of paBitArraySize:
      if pattern.vBitArraySize.kind != bsVariable: return
      let size = pattern.vBitArraySize.vVariable
      if size.constructor.isNone: return
      let variant = size.constructor.get.variant
      case variant.kind
      of vcLocalVariable:
        localVariable(variant.vLocalVariable.location, size.location,
                      some(variant.vLocalVariable.origin), size.name)
      of vcModuleConstant, vcModuleFn, vcRecord: none(Referenced)
    of paAssign:
      let p = pattern.vAssign
      localVariable(p.location, p.location, none(VariableOrigin), p.name)
    of paConstructor:
      let p = pattern.vConstructor
      if p.constructor.kind != inKnown: return
      let constructor = p.constructor.vKnown
      moduleValue(constructor.module, constructor.name, p.nameLocation, p.nameLocation.start,
                  nmCustomTypeVariant, if p.module.isSome: rtQualified else: rtUnqualified)
    else: none(Referenced)

  of loArg:
    let names = found.vArg.names
    case names.kind
    of agNamed:
      localVariable(names.vNamed.location, names.vNamed.location, none(VariableOrigin),
                    names.vNamed.name)
    of agNamedLabelled:
      let n = names.vNamedLabelled
      localVariable(n.nameLocation, n.nameLocation, none(VariableOrigin), n.name)
    of agDiscard, agLabelledDiscard: none(Referenced)

  of loModuleFunction:
    let fun = found.vModuleFunction
    if fun.name.isNone: return
    let (location, name) = fun.name.get
    moduleValue(currentModule, name, location, location.start, nmFunction, rtDefinition)

  of loModuleConstant:
    let constant = found.vModuleConstant
    moduleValue(currentModule, constant.name, constant.nameLocation,
                constant.nameLocation.start, nmFunction, rtDefinition)

  of loVariantConstructorDefinition:
    let constructor = found.vVariantConstructorDefinition
    moduleValue(currentModule, constructor.name, constructor.nameLocation,
                constructor.nameLocation.start, nmCustomTypeVariant, rtDefinition)

  of loStringPrefixPatternPrefixAlias:
    let alias = found.vStringPrefixPatternPrefixAlias
    let nameLocation = initSrcSpan(alias.nameStartPosition, alias.location.stop)
    localVariable(nameLocation, nameLocation, none(VariableOrigin), alias.name)

  of loStringPrefixPatternSuffix:
    let suffix = found.vStringPrefixPatternSuffix
    localVariable(suffix.location, suffix.location, none(VariableOrigin), suffix.name)

  of loAnnotation:
    let ast = found.vAnnotation.ast
    case ast.kind
    of tyConstructor:
      let named = found.vAnnotation.typ.namedTypeName
      if named.isNone: return
      let constructor = ast.vConstructor
      let targetKind = if constructor.name.isQualified: rtQualified else: rtUnqualified
      let location = constructor.name.nameLocation
      if location.isNone: return
      moduleType(named.get[0], named.get[1], location.get, location.get.start, targetKind)
    of tyVar:
      some(Referenced(kind: rfTypeVariable, vTypeVariable: ReferencedTypeVariable(
        location: ast.vVar.location, name: ast.vVar.name)))
    of tyFn, tyTuple, tyHole: none(Referenced)

  of loTypeVariable:
    let v = found.vTypeVariable
    some(Referenced(kind: rfTypeVariable, vTypeVariable: ReferencedTypeVariable(
      location: v.location, name: v.name)))

  of loModuleCustomType:
    let t = found.vModuleCustomType
    moduleType(currentModule, t.name, t.nameLocation, t.nameLocation.start, rtDefinition)

  of loModuleName:
    let m = found.vModuleName
    some(moduleName(m.moduleName, m.moduleAlias, m.location))

  of loModuleImport:
    let i = found.vModuleImport
    if i.asName.isSome:
      let (assignName, aliasLocation) = i.asName.get
      let alias =
        case assignName.kind
        of anVariable: assignName.vVariable
        of anDiscard: assignName.vDiscard
      some(moduleName(i.module, alias,
                      initSrcSpan(aliasLocation.stop - alias.len, aliasLocation.stop)))
    else:
      var alias = i.module
      let slash = alias.rfind('/')
      if slash >= 0: alias = alias[slash + 1 .. ^1]
      some(moduleName(i.module, alias, i.moduleLocation))

  of loClauseGuard:
    let guard = found.vClauseGuard
    case guard.kind
    of cgVar:
      let g = guard.vVar
      localVariable(g.definitionLocation, g.location, some(g.origin), g.name)
    of cgModuleSelect:
      let g = guard.vModuleSelect
      moduleValue(g.moduleName, g.label, initSrcSpan(g.fieldStart, g.location.stop),
                  g.fieldStart, nmFunction, rtQualified)
    else: none(Referenced)

  of loUnqualifiedImport:
    let i = found.vUnqualifiedImport
    if i.isType:
      moduleType(i.module, i.name, i.location, i.usedNamePosition, rtUnqualified)
    else:
      moduleValue(i.module, i.name, i.location, i.usedNamePosition, i.nameKind, rtUnqualified)

  of loRecordLabelUsage:
    let l = found.vRecordLabelUsage
    let named = l.recordType.namedTypeName
    if named.isNone: return
    labelReferenced(recordOwner(named.get[0], named.get[1]), l.label, l.location)

  of loRecordAccessLabel:
    let l = found.vRecordAccessLabel
    let named = l.recordType.namedTypeName
    if named.isNone: return
    labelReferenced(recordOwner(named.get[0], named.get[1]), l.label, l.location)

  of loRecordLabelDefinition:
    # A label at its definition in a custom type, which lives in the
    # current module.
    let l = found.vRecordLabelDefinition
    labelReferenced(recordOwner(currentModule, l.typeName), l.label, l.location)

  of loFunctionLabelDefinition:
    let l = found.vFunctionLabelDefinition
    labelReferenced(functionOwner(currentModule, l.functionName), l.label, l.location)

  of loFunctionLabelUsage:
    let l = found.vFunctionLabelUsage
    labelReferenced(functionOwner(l.functionModule, l.functionName), l.label, l.location)

  of loPatternSpread, loStatement, loFunctionBody, loLabel, loConstant, loModuleTypeAlias:
    none(Referenced)

# -- References in other modules --------------------------------------------------

proc findReferencesInModule(moduleName, name: string, module: ModuleInterface,
                            sourceInformation: ModuleSourceInformation,
                            referenceLocations: var seq[SpanLocation], layer: Layer) =
  let referenceMap =
    case layer
    of laValue: module.references.valueReferences
    of laType: module.references.typeReferences
  if (moduleName, name) notin referenceMap: return
  for reference in referenceMap[(moduleName, name)]:
    referenceLocations.add SpanLocation(path: sourceInformation.path,
      lineNumbers: sourceInformation.lineNumbers, span: reference.location)

proc findModuleReferences*(moduleName, name: string,
                           modules: Table[string, ModuleInterface],
                           sources: Table[string, ModuleSourceInformation],
                           layer: Layer): seq[SpanLocation] =
  for module in modules.values:
    if module.name == moduleName or moduleName in module.references.importedModules:
      if module.name notin sources: continue
      findReferencesInModule(moduleName, name, module, sources[module.name], result, layer)

proc findModuleReferencesInModule*(moduleName, name: string, module: ModuleInterface,
                                   sourceInformation: ModuleSourceInformation,
                                   layer: Layer): seq[SpanLocation] =
  findReferencesInModule(moduleName, name, module, sourceInformation, result, layer)

proc findLabelReferencesInModule*(owner: LabelOwner, label: string, module: ModuleInterface,
                                  sourceInformation: ModuleSourceInformation): seq[SpanLocation] =
  let key = LabelKey(owner: owner, label: label)
  template add(at: SrcSpan) =
    result.add SpanLocation(path: sourceInformation.path,
                            lineNumbers: sourceInformation.lineNumbers, span: at)
  for definition in module.references.labelDefinitions.getOrDefault(key):
    add(definition.location)
  for reference in module.references.labelReferences.getOrDefault(key):
    add(reference.location)

proc findLabelReferences*(owner: LabelOwner, label: string,
                          modules: Table[string, ModuleInterface],
                          sources: Table[string, ModuleSourceInformation]): seq[SpanLocation] =
  # Unlike values and types, a label can be referenced in a module that
  # doesn't import the module it is defined in: a record value can be
  # obtained transitively through another module and have its fields
  # accessed. So every module has to be searched.
  for module in modules.values:
    if module.name notin sources: continue
    result.add findLabelReferencesInModule(owner, label, module, sources[module.name])

# -- References to a local variable -------------------------------------------------

type
  VariableReferenceKind* = enum
    vrVariable
    vrLabelShorthand

  VariableReference* = object
    location*: SrcSpan
    kind*: VariableReferenceKind

  AlternativeVariable = enum
    ## How to treat variables defined in alternative patterns
    avTrack
    avIgnore

  DefinitionLocationKind = enum
    dlRegular
      ## This is the location where the variable is defined, nothing special is
      ## going on here. For example:
      ##
      ## ```gleam
      ##    let wibble = 1
      ## //   ^^^^^^ Definition location for `wibble`
      ##    wibble + 1
      ##    ^^^^^^
      ## // `wibble` used here, defined earlier
      ## ```
    dlAlternative
      ## When dealing with alternative patterns and aliases we need special care:
      ## each usage wil always reference the first alternative where a variable
      ## is defined and not the following ones. For example:
      ##
      ## ```gleam
      ## case wibble {
      ##   [] as var | [_] as var -> var
      ##   //    ^^^                 ^^^ If we look where `var` thinks it's defined
      ##   //    It will say it's defined here!
      ## }
      ## ```
      ##
      ## This poses a problem if we start the renaming from the second
      ## alternative pattern: since `var` uses the first alternative as its
      ## definition location, this would not be considered a reference to that
      ## same var.
      ##
      ## So we keep track of the location of this definition, but we also need
      ## to store the location of the first definition in the alternative case
      ## (that's `firstAlternativeLocation`), so that when we look for
      ## references we can check against this one that is canonically used by
      ## expressions in the AST

  DefinitionLocation = object
    ## Where the variable we're finding references for is defined.
    kind: DefinitionLocationKind
    location: SrcSpan
    firstAlternativeLocation: SrcSpan ## Only for `dlAlternative`.

  FindVariableReferences* = ref object of Visit
    references: HashSet[VariableReference]
      ## Due to the structure of some AST nodes (for example, record updates),
      ## when we traverse the AST it is possible to accidentally duplicate
      ## references. To avoid this, we use a `HashSet` instead of a `Vec` here.
      ## See: https://github.com/gleam-lang/gleam/issues/4859 and the linked PR.
    definitionLocation: DefinitionLocation
    alternativeVariable: AlternativeVariable
    name: string

func hash*(self: VariableReference): Hash =
  !$(hash(self.location.start) !& hash(self.location.stop) !& hash(ord(self.kind)))

func `<`(a, b: SrcSpan): bool = (a.start, a.stop) < (b.start, b.stop)

proc newFindVariableReferences*(variableDefinitionLocation: SrcSpan,
                                variableName: string): FindVariableReferences =
  FindVariableReferences(
    definitionLocation: DefinitionLocation(kind: dlRegular,
                                           location: variableDefinitionLocation),
    alternativeVariable: avIgnore, name: variableName)

func definitionOriginLocation(self: FindVariableReferences): SrcSpan =
  ## Where the definition for which we're accumulating references is
  ## originally defined. In case of alternative patterns this will point to
  ## the first occurrence of that name! Look at the docs for
  ## `DefinitionLocation` to learn more on why this is needed.
  case self.definitionLocation.kind
  of dlRegular: self.definitionLocation.location
  of dlAlternative: self.definitionLocation.firstAlternativeLocation

func targetDefinitionLocation(self: FindVariableReferences): SrcSpan =
  ## This is the location of the definition for which we're accumulating
  ## references. In most cases you'll want to use `definitionOriginLocation`.
  self.definitionLocation.location

proc updateAlternativeOrigin(self: FindVariableReferences, alternativeLocation: SrcSpan) =
  let d = self.definitionLocation
  case d.kind
  of dlRegular:
    # We've found the location of the origin of an alternative pattern.
    if alternativeLocation < d.location:
      self.definitionLocation = DefinitionLocation(kind: dlAlternative, location: d.location,
        firstAlternativeLocation: alternativeLocation)
  of dlAlternative:
    # Since the new alternative location we've found is smaller, that
    # is the actual first one for the alternative pattern!
    if alternativeLocation < d.firstAlternativeLocation:
      self.definitionLocation = DefinitionLocation(kind: dlAlternative, location: d.location,
        firstAlternativeLocation: alternativeLocation)

proc findInModule*(self: FindVariableReferences, module: TypedModule): HashSet[VariableReference] =
  self.visitTypedModule(module.definitions)
  self.references

proc find*(self: FindVariableReferences, expression: TypedExpr): HashSet[VariableReference] =
  self.visitTypedExpr(expression)
  self.references

proc registerAlternativeDefinition(self: FindVariableReferences, name: string,
                                   location: SrcSpan) =
  # If we are inside the same alternative pattern as the target
  # variable and the name is the same, this is an alternative definition
  # of the same variable. We don't register the reference if this is
  # the exact variable though, as that would result in a duplicated
  # reference.
  if self.alternativeVariable == avTrack and name == self.name and
      location != self.targetDefinitionLocation:
    self.updateAlternativeOrigin(location)
    self.references.incl VariableReference(location: location, kind: vrVariable)

method visitTypedFunction*(self: FindVariableReferences, fun: TypedFunction) =
  if fun.fullLocation.contains(self.definitionOriginLocation.start):
    procCall Visit(self).visitTypedFunction(fun)

method visitTypedExprVar*(self: FindVariableReferences, node: TypedExprVar) =
  let variant = node.constructor.variant
  if variant.kind == vcLocalVariable and
      variant.vLocalVariable.location == self.definitionOriginLocation:
    self.references.incl VariableReference(location: node.location, kind: vrVariable)

method visitTypedClauseGuardVar*(self: FindVariableReferences, node: ClauseGuardVar[Type]) =
  if node.definitionLocation == self.definitionOriginLocation:
    self.references.incl VariableReference(location: node.location, kind: vrVariable)

method visitTypedClause*(self: FindVariableReferences, clause: TypedClause) =
  # If this alternative pattern contains the variable we are finding
  # references for, we track that so we can find alternative definitions
  # of the target variable.
  if clause.patternLocation.contains(self.definitionOriginLocation.start):
    self.alternativeVariable = avTrack

  for pattern in clause.pattern:
    self.visitTypedPattern(pattern)
  for patterns in clause.alternativePatterns:
    for pattern in patterns:
      self.visitTypedPattern(pattern)

  self.alternativeVariable = avIgnore

  if clause.guard.isSome:
    self.visitTypedClauseGuard(clause.guard.get)
  self.visitTypedExpr(clause.then)

method visitTypedPatternVariable*(self: FindVariableReferences, node: PatternVariable[Type]) =
  self.registerAlternativeDefinition(node.name, node.location)

method visitTypedPatternAssign*(self: FindVariableReferences, node: PatternAssign[Type]) =
  self.registerAlternativeDefinition(node.name, node.location)
  procCall Visit(self).visitTypedPatternAssign(node)

method visitTypedBitArraySizeVariable*(self: FindVariableReferences,
                                       node: BitArraySizeVariable[Type]) =
  if node.constructor.isNone: return
  let variant = node.constructor.get.variant
  if variant.kind == vcLocalVariable and
      variant.vLocalVariable.location == self.definitionOriginLocation:
    self.references.incl VariableReference(location: node.location, kind: vrVariable)

method visitTypedCallArg*(self: FindVariableReferences, arg: TypedCallArg) =
  if arg.value.kind == teVar:
    let v = arg.value.vVar
    let variant = v.constructor.variant
    if variant.kind == vcLocalVariable and arg.usesLabelShorthand and
        variant.vLocalVariable.location == self.definitionOriginLocation:
      self.references.incl VariableReference(location: v.location, kind: vrLabelShorthand)
      return
  procCall Visit(self).visitTypedCallArg(arg)

method visitTypedPatternStringPrefix*(self: FindVariableReferences, node: PatternStringPrefix) =
  # Handle the prefix alias in alternative pattern: "prefix" as name | "other_prefix" as name
  if node.leftSideAssignment.isSome:
    let assignment = node.leftSideAssignment.get
    let leftSideAssignmentLocation = initSrcSpan(assignment.nameStartPosition,
                                                 assignment.location.stop)
    self.registerAlternativeDefinition(assignment.name, leftSideAssignmentLocation)

  # Handle the suffix in alternative pattern: "prefix" <> name | "other_prefix" <> name
  case node.rightSideAssignment.kind
  of anVariable:
    self.registerAlternativeDefinition(node.rightSideAssignment.vVariable, node.rightLocation)
  of anDiscard: discard

  procCall Visit(self).visitTypedPatternStringPrefix(node)

func sortedReferences*(references: HashSet[VariableReference]): seq[VariableReference] =
  ## The references in the order of their spans (see the notes at the top).
  result = references.toSeq
  result.sort(proc (a, b: VariableReference): int =
    cmp((a.location.start, a.location.stop, ord(a.kind)),
        (b.location.start, b.location.stop, ord(b.kind))))

# -- References to a type variable ---------------------------------------------------

type FindTypeVariableReferences* = ref object of Visit
  references*: seq[SrcSpan]
  name*: string
  location*: SrcSpan

proc findTypeVariableReferencesInModule*(module: TypedModule, typeVariableLocation: SrcSpan,
                                         typeVariableName: string): seq[SrcSpan] =
  ## Upstream `FindTypeVariableReferences::find_in_module`.
  let finder = FindTypeVariableReferences(name: typeVariableName,
                                          location: typeVariableLocation)
  finder.visitTypedModule(module.definitions)
  finder.references

method visitTypedFunction*(self: FindTypeVariableReferences, fun: TypedFunction) =
  if fun.fullLocation.containsSpan(self.location):
    procCall Visit(self).visitTypedFunction(fun)

method visitTypedCustomType*(self: FindTypeVariableReferences, customType: TypedCustomType) =
  if customType.fullLocation.containsSpan(self.location):
    for (location, name) in customType.parameters:
      if name == self.name:
        self.references.add location
    procCall Visit(self).visitTypedCustomType(customType)

method visitTypedModuleConstant*(self: FindTypeVariableReferences,
                                 constant: TypedModuleConstant) =
  if constant.location.containsSpan(self.location):
    procCall Visit(self).visitTypedModuleConstant(constant)

method visitTypedTypeAlias*(self: FindTypeVariableReferences, typeAlias: TypedTypeAlias) =
  if typeAlias.location.containsSpan(self.location):
    for (location, name) in typeAlias.parameters:
      if name == self.name:
        self.references.add location
    procCall Visit(self).visitTypedTypeAlias(typeAlias)

method visitTypeAstVar*(self: FindTypeVariableReferences, node: TypeAstVar) =
  if node.name == self.name:
    self.references.add node.location
