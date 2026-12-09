## port-part-of: compiler-core/src/build.rs
## port-part-of: compiler-core/src/ast.rs
## port-part-of: compiler-core/src/ast/typed.rs
## port-part-of: compiler-core/src/ast/constant.rs
## (the `find_node` and `find_statement` functions of those files, and `Located`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace): `Located`,
# `ExpressionPosition`, `UnqualifiedImport` and their functions from
# compiler-core/src/build.rs, and every `find_node` and `find_statement` of
# compiler-core/src/ast.rs, ast/typed.rs and ast/constant.rs.

## What is under the cursor: given a byte index in a module, `findNode` walks
## the typed tree down to the smallest node that holds it and says what it is.
## The language server answers hover, go to definition and references from
## that answer.
##
## How it differs from the Rust:
##
## - Upstream's `Located<'a>` borrows the nodes of the tree (`&'a TypedExpr`),
##   and so does a `Located` here: `Borrowed[T]` (decision 0021), a pointer
##   into the module's tree, which outlives every request that reads it. A
##   copy looked cheap (only the node found is copied) but was not: a `Located`
##   holding the nodes by value was 880 bytes, and every level of the walk
##   zeroed and moved one or two of them, on every node of the module before
##   the cursor. Every node borrowed here is larger than three words, which
##   Nim passes to a function by reference, so its address is the tree's.
## - `find_node` lives upstream on each type of the tree (`impl TypedExpr`,
##   `impl TypedPattern`, ...). Here they are all in this file, as `findNode`
##   overloads, because the tree's own files are included by `ast.nim` before
##   the type checker's types exist.
## - Upstream's `build::UnqualifiedImport<'a>` is `LocatedUnqualifiedImport`:
##   `ast.nim` already has an `UnqualifiedImport` (the one of the tree).

import std/[options, tables]
import ./[ast, reference, reinterpret, rust_enum, src_span, typ]
import ./typ/module_interface

{.push nosinks.}
# No parameter here is a `sink`: Nim may infer one for a parameter that a
# function passes on, and the caller then hands over a copy, on its stack. What
# `findNode` finds borrows its parameters, so they must be the tree's own nodes.

type
  ExpressionPositionKind* = enum
    epExpression
    epArgumentOrLabel
    epUpdatedRecord
      ## This is for an expression that is used in a record update spread:
      ## ```gleam
      ## Wibble(..wibble, a: 1)
      ## //     ^^^^^^^^ This!
      ## ```

  ExpressionPositionArgumentOrLabel* = object of StructVariant
    calledFunction*: Borrowed[TypedExpr]
    functionArguments*: Borrowed[seq[TypedCallArg]]

  ExpressionPositionUpdatedRecord* = object of StructVariant
    unchangedRecordFields*: seq[(string, Type)]
      ## These are all the record fields that are not being updated in the
      ## update.

  ExpressionPosition* = object
    ## The position of a located expression. Used to determine extra context,
    ## such as whether to provide label completions if the expression is in
    ## argument position.
    case kind*: ExpressionPositionKind
    of epExpression: discard
    of epArgumentOrLabel: vArgumentOrLabel*: ExpressionPositionArgumentOrLabel
    of epUpdatedRecord: vUpdatedRecord*: ExpressionPositionUpdatedRecord

  LocatedUnqualifiedImport* = object
    ## Upstream's `build::UnqualifiedImport`.
    name*: string
    module*: string
    location*: SrcSpan
    namePosition*: int
      ## The position of the original name. For example, in `type Wibble as
      ## Wobble`, it points to the start of `Wibble`.
    asName*: Option[string]

  LocatedKind* = enum
    loPattern
    loPatternSpread
    loStringPrefixPatternPrefixAlias
      ## A prefix alias defined in a string prefix pattern:
      ##
      ## ```gleam
      ## "prefix" as alias <> suffix
      ## //       ^^^^^^^^
      ## ```
    loStringPrefixPatternSuffix
      ## A suffix variable defined in a string prefix pattern:
      ##
      ## ```gleam
      ## "prefix" as alias <> suffix
      ## //                   ^^^^^^
      ## ```
    loStatement
    loExpression
    loVariantConstructorDefinition
    loFunctionBody
    loArg
    loAnnotation
    loTypeVariable
    loUnqualifiedImport
    loLabel ## The label of a labelled argument in a function call.
    loFunctionLabelDefinition ## An argument label at its definition in a function.
    loFunctionLabelUsage ## An argument label used in a call to a module function.
    loRecordLabelDefinition
      ## A record field label at its definition in a custom type variant.
    loRecordLabelUsage
      ## A record field label used in a record constructor call or pattern, or
      ## in a record update.
    loRecordAccessLabel ## The label of a record field access: `record.label`.
    loModuleName
    loConstant
    loClauseGuard
    # A module's top level definitions
    loModuleFunction
    loModuleConstant
    loModuleImport
    loModuleCustomType
    loModuleTypeAlias

  LocatedPatternSpread* = object of StructVariant
    spreadLocation*: SrcSpan
    pattern*: Borrowed[TypedPattern]

  LocatedStringPrefixPatternPrefixAlias* = object of StructVariant
    nameStartPosition*: int
      ## Start position of the name:
      ## ```gleam
      ## "prefix" as alias <> suffix
      ## //          ^
      ## ```
    location*: SrcSpan
      ## Full location of the binding:
      ## ```gleam
      ## "prefix" as alias <> suffix
      ## //      ^^^^^^^^^
      ## ```
    name*: string

  LocatedStringPrefixPatternSuffix* = object of StructVariant
    location*: SrcSpan
      ## Location of the name:
      ## ```gleam
      ## "prefix" as alias <> suffix
      ## //                   ^^^^^^
      ## ```
    name*: string

  LocatedExpression* = object of StructVariant
    expression*: Borrowed[TypedExpr]
    position*: ExpressionPosition

  LocatedAnnotation* = object of StructVariant
    ast*: Borrowed[TypeAst]
    typ*: Type

  LocatedTypeVariable* = object of StructVariant
    name*: string
    location*: SrcSpan

  LocatedLabel* = object of StructVariant
    location*: SrcSpan
    fieldType*: Type ## The type of the labelled argument's value (used for hover).

  LocatedFunctionLabelDefinition* = object of StructVariant
    location*: SrcSpan
    fieldType*: Type ## The type of the argument (used for hover).
    label*: string
    functionName*: string
      ## The name of the function this label belongs to. The function is
      ## being defined in the module being analysed, so only its name is
      ## needed.

  LocatedFunctionLabelUsage* = object of StructVariant
    location*: SrcSpan
    fieldType*: Type ## The type of the labelled argument's value (used for hover).
    label*: string
    functionModule*: string ## The module the function this label belongs to is defined in.
    functionName*: string ## The name of the function this label belongs to.

  LocatedRecordLabelDefinition* = object of StructVariant
    location*: SrcSpan
    fieldType*: Type ## The type of the field (used for hover).
    label*: string
    typeName*: string
      ## The name of the custom type this field belongs to. The type is
      ## being defined in the module being analysed, so only its name is
      ## needed.

  LocatedRecordLabelUsage* = object of StructVariant
    location*: SrcSpan
    fieldType*: Type ## The type of the field's value (used for hover).
    label*: string
    recordType*: Type ## The record type the field belongs to.
    variant*: string ## The name of the variant the field was used with.

  LocatedRecordAccessLabel* = object of StructVariant
    location*: SrcSpan
    fieldType*: Type ## The type of the field (used for hover).
    label*: string
    recordType*: Type ## The record type the field belongs to.
    documentation*: Option[string] ## The documentation of the field (used for hover).

  LocatedModuleName* = object of StructVariant
    location*: SrcSpan
    moduleName*: string
    moduleAlias*: string
    layer*: Layer

  Located* = object
    case kind*: LocatedKind
    of loPattern: vPattern*: Borrowed[TypedPattern]
    of loPatternSpread: vPatternSpread*: LocatedPatternSpread
    of loStringPrefixPatternPrefixAlias:
      vStringPrefixPatternPrefixAlias*: LocatedStringPrefixPatternPrefixAlias
    of loStringPrefixPatternSuffix: vStringPrefixPatternSuffix*: LocatedStringPrefixPatternSuffix
    of loStatement: vStatement*: Borrowed[TypedStatement]
    of loExpression: vExpression*: LocatedExpression
    of loVariantConstructorDefinition: vVariantConstructorDefinition*: Borrowed[TypedRecordConstructor]
    of loFunctionBody: vFunctionBody*: Borrowed[TypedFunction]
    of loArg: vArg*: Borrowed[TypedArg]
    of loAnnotation: vAnnotation*: LocatedAnnotation
    of loTypeVariable: vTypeVariable*: LocatedTypeVariable
    of loUnqualifiedImport: vUnqualifiedImport*: LocatedUnqualifiedImport
    of loLabel: vLabel*: LocatedLabel
    of loFunctionLabelDefinition: vFunctionLabelDefinition*: LocatedFunctionLabelDefinition
    of loFunctionLabelUsage: vFunctionLabelUsage*: LocatedFunctionLabelUsage
    of loRecordLabelDefinition: vRecordLabelDefinition*: LocatedRecordLabelDefinition
    of loRecordLabelUsage: vRecordLabelUsage*: LocatedRecordLabelUsage
    of loRecordAccessLabel: vRecordAccessLabel*: LocatedRecordAccessLabel
    of loModuleName: vModuleName*: LocatedModuleName
    of loConstant: vConstant*: Borrowed[TypedConstant]
    of loClauseGuard: vClauseGuard*: Borrowed[TypedClauseGuard]
    of loModuleFunction: vModuleFunction*: Borrowed[TypedFunction]
    of loModuleConstant: vModuleConstant*: Borrowed[TypedModuleConstant]
    of loModuleImport: vModuleImport*: Borrowed[TypedImport]
    of loModuleCustomType: vModuleCustomType*: Borrowed[TypedCustomType]
    of loModuleTypeAlias: vModuleTypeAlias*: Borrowed[TypedTypeAlias]

when defined(checkBorrows):
  template borrow[T](x: T): Borrowed[T] =
    ## `-d:checkBorrows`: fail on a borrow of a value on the stack, a copy that
    ## Nim made of a node of the tree, which the answer would outlive.
    block:
      let p = reinterpret.borrow(x)
      var probe: int
      # The stack grows down: a caller's temporary is above this frame, by less
      # than the 8 MB the stack has; the heap is elsewhere.
      let above = cast[int](p) - cast[int](addr probe)
      doAssert above < 0 or above > 8_388_608,
        "a borrow of a copy on the stack: " & astToStr(x) & " " & $cast[int](p) & " " & $cast[int](addr probe)
      p

iterator inPlace[T](items: openArray[T]): lent T =
  ## `for x in items`, without a copy of `items`. Iterating a field of the
  ## tree with the `items` of `seq` (`for x in self.vCall.arguments`) copied
  ## the whole sequence, and the subtrees in it, before the first step: a
  ## `findNode` that walks the tree copied it all. An `openArray` is a view.
  for i in 0 ..< items.len:
    yield items[i]

# -- Constructors ---------------------------------------------------------------
# Short names for the variants used below, so that each `find_node` reads as
# upstream's.

func locatedExpression(expression: TypedExpr): Located =
  Located(kind: loExpression, vExpression: LocatedExpression(
    expression: borrow(expression), position: ExpressionPosition(kind: epExpression)))

func locatedAnnotation(ast: TypeAst, typ: Type): Located =
  Located(kind: loAnnotation, vAnnotation: LocatedAnnotation(ast: borrow(ast), typ: typ))

func locatedModuleName(location: SrcSpan, moduleName, moduleAlias: string,
                       layer: Layer): Located =
  Located(kind: loModuleName, vModuleName: LocatedModuleName(
    location: location, moduleName: moduleName, moduleAlias: moduleAlias, layer: layer))

# -- find_node ------------------------------------------------------------------
# The tree holds itself (expressions hold patterns, constants, statements), so
# every `findNode` is declared first.

func findNode*(self: TypedExpr, byteIndex: int): Option[Located]
func findNode*(self: TypedStatement, byteIndex: int): Option[Located]
func findNode*(self: TypedPattern, byteIndex: int): Option[Located]
func findNode*(self: TypedConstant, byteIndex: int): Option[Located]
func findNode*(self: TypedClauseGuard, byteIndex: int): Option[Located]
func findNode*(self: TypeAst, byteIndex: int, typ: Type): Option[Located]
func findStatement*(self: TypedStatement, byteIndex: int): Option[TypedStatement]
func findStatement*(self: TypedExpr, byteIndex: int): Option[TypedStatement]

func findNode*(self: TypedArg, byteIndex: int): Option[Located] =
  if self.location.contains(byteIndex):
    if self.annotation.isSome:
      let typ = self.typ  # not in the call: a call beside the node copies it first
      let found = self.annotation.get.findNode(byteIndex, typ)
      if found.isSome: return found
      return some(Located(kind: loArg, vArg: borrow(self)))
    some(Located(kind: loArg, vArg: borrow(self)))
  else:
    none(Located)

func findNode*(self: TypeAst, byteIndex: int, typ: Type): Option[Located] =
  if not self.location.contains(byteIndex):
    return none(Located)

  case self.kind
  of tyFn:
    let types = typ.fnTypes
    if types.isSome:
      let (argTypes, retType) = types.get
      var i = 0  # in place: what is found borrows the annotation
      for element in inPlace(self.vFn.arguments):
        if i >= argTypes.len: break
        let typ = argTypes[i]  # not in the call: a call beside `element` copies it first
        let found = element.findNode(byteIndex, typ)
        if found.isSome: return found
        inc i
      let ret = self.vFn.returns[].findNode(byteIndex, retType)
      if ret.isSome: return ret
    some(locatedAnnotation(self, typ))
  of tyConstructor:
    let information = typ.namedTypeInformation
    if information.isSome:
      let (moduleName, _, argTypes) = information.get
      var i = 0  # in place: what is found borrows the annotation
      for element in inPlace(self.vConstructor.arguments):
        if i >= argTypes.len: break
        let typ = argTypes[i]  # not in the call: a call beside `element` copies it first
        let found = element.findNode(byteIndex, typ)
        if found.isSome: return found
        inc i
      let name = self.vConstructor.name
      if name.kind == tnQualified and name.vQualified.moduleLocation.contains(byteIndex):
        return some(locatedModuleName(name.vQualified.moduleLocation, moduleName,
          name.vQualified.module, laType))
    some(locatedAnnotation(self, typ))
  of tyTuple:
    let elementTypes = typ.tupleTypes
    if elementTypes.isSome:
      let types = elementTypes.get
      var i = 0  # in place: what is found borrows the annotation
      for element in inPlace(self.vTuple.elements):
        if i >= types.len: break
        let typ = types[i]  # not in the call: a call beside `element` copies it first
        let found = element.findNode(byteIndex, typ)
        if found.isSome: return found
        inc i
    some(locatedAnnotation(self, typ))
  of tyVar, tyHole:
    some(locatedAnnotation(self, typ))

func findNode*(self: TypedFunction, byteIndex: int): Option[Located] =
  # Search for the corresponding node inside the function
  # only if the index falls within the function's full location.
  if not self.fullLocation.contains(byteIndex):
    return none(Located)

  for statement in inPlace(self.body):
    let found = statement.findNode(byteIndex)
    if found.isSome: return found

  for argument in inPlace(self.arguments):
    if argument.location.contains(byteIndex):
      let label = argument.names.getLabel
      if self.name.isSome and label.isSome and label.get[1].contains(byteIndex):
        return some(Located(kind: loFunctionLabelDefinition,
          vFunctionLabelDefinition: LocatedFunctionLabelDefinition(
            location: label.get[1], fieldType: argument.typ, label: label.get[0],
            functionName: self.name.get[1])))
      let foundArgument = argument.findNode(byteIndex)
      if foundArgument.isSome: return foundArgument
      break

  for statement in inPlace(self.body):
    if statement.location.contains(byteIndex):
      return some(Located(kind: loStatement, vStatement: borrow(statement)))

  # Check if location is within the return annotation.
  if self.returnAnnotation.isSome:
    let typ = self.returnType  # not in the call: a call beside the node copies it first
    let located = self.returnAnnotation.get.findNode(byteIndex, typ)
    if located.isSome: return located

  # Note that the fn `.location` covers the function head, not
  # the entire statement.
  if self.location.contains(byteIndex):
    some(Located(kind: loModuleFunction, vModuleFunction: borrow(self)))
  elif self.fullLocation.contains(byteIndex):
    some(Located(kind: loFunctionBody, vFunctionBody: borrow(self)))
  else:
    none(Located)

func findStatement*(self: TypedFunction, byteIndex: int): Option[TypedStatement] =
  if not self.fullLocation.contains(byteIndex):
    return none(TypedStatement)
  for statement in inPlace(self.body):
    let found = statement.findStatement(byteIndex)
    if found.isSome: return found
  none(TypedStatement)

func findNode*(self: TypedImport, byteIndex: int): Option[Located] =
  if not self.location.contains(byteIndex):
    return none(Located)

  for unqualified in inPlace(self.unqualifiedValues):
    if unqualified.location.contains(byteIndex):
      return some(Located(kind: loUnqualifiedImport, vUnqualifiedImport: LocatedUnqualifiedImport(
        name: unqualified.name, module: self.module, location: unqualified.location,
        namePosition: unqualified.namePosition, asName: unqualified.asName)))

  for unqualified in inPlace(self.unqualifiedTypes):
    if unqualified.location.contains(byteIndex):
      return some(Located(kind: loUnqualifiedImport, vUnqualifiedImport: LocatedUnqualifiedImport(
        name: unqualified.name, module: self.module, location: unqualified.location,
        namePosition: unqualified.namePosition, asName: unqualified.asName)))

  some(Located(kind: loModuleImport, vModuleImport: borrow(self)))

func findNode*(self: TypedModuleConstant, byteIndex: int): Option[Located] =
  # Check if location is within the annotation.
  if self.annotation.isSome:
    let typ = self.typ  # not in the call: a call beside the node copies it first
    let located = self.annotation.get.findNode(byteIndex, typ)
    if located.isSome: return located

  let located = self.value[].findNode(byteIndex)
  if located.isSome: return located

  if self.location.contains(byteIndex):
    some(Located(kind: loModuleConstant, vModuleConstant: borrow(self)))
  else:
    none(Located)

func findNode*(self: TypedCustomType, byteIndex: int): Option[Located] =
  for (location, name) in inPlace(self.parameters):
    if location.contains(byteIndex):
      return some(Located(kind: loTypeVariable,
        vTypeVariable: LocatedTypeVariable(name: name, location: location)))

  # Check if location is within the type of one of the arguments of a constructor.
  for constructor in inPlace(self.constructors):
    if constructor.location.contains(byteIndex):
      for argument in inPlace(constructor.arguments):
        if argument.location.contains(byteIndex):
          if argument.label.isSome and argument.label.get[0].contains(byteIndex):
            return some(Located(kind: loRecordLabelDefinition,
              vRecordLabelDefinition: LocatedRecordLabelDefinition(
                location: argument.label.get[0], fieldType: argument.typ,
                label: argument.label.get[1], typeName: self.name)))
          let typ = argument.typ  # not in the call: a call beside the node copies it first
          let annotation = argument.ast.findNode(byteIndex, typ)
          if annotation.isSome: return annotation
          break
      return some(Located(kind: loVariantConstructorDefinition,
        vVariantConstructorDefinition: borrow(constructor)))

  # Note that the custom type `.location` covers the function
  # head, not the entire statement.
  if self.fullLocation.contains(byteIndex):
    some(Located(kind: loModuleCustomType, vModuleCustomType: borrow(self)))
  else:
    none(Located)

func findNode*(self: TypedTypeAlias, byteIndex: int): Option[Located] =
  for (location, name) in inPlace(self.parameters):
    if location.contains(byteIndex):
      return some(Located(kind: loTypeVariable,
        vTypeVariable: LocatedTypeVariable(name: name, location: location)))

  # Check if location is within the type being aliased.
  let typ = self.typ  # not in the call: a call beside the node copies it first
  let located = self.typeAst.findNode(byteIndex, typ)
  if located.isSome: return located

  if self.location.contains(byteIndex):
    some(Located(kind: loModuleTypeAlias, vModuleTypeAlias: borrow(self)))
  else:
    none(Located)

func findNode*(self: TypedModule, byteIndex: int): Option[Located] =
  for definition in inPlace(self.definitions.imports):
    let found = definition.findNode(byteIndex)
    if found.isSome: return found
  for definition in inPlace(self.definitions.constants):
    let found = definition.findNode(byteIndex)
    if found.isSome: return found
  for definition in inPlace(self.definitions.customTypes):
    let found = definition.findNode(byteIndex)
    if found.isSome: return found
  for definition in inPlace(self.definitions.typeAliases):
    let found = definition.findNode(byteIndex)
    if found.isSome: return found
  for definition in inPlace(self.definitions.functions):
    let found = definition.findNode(byteIndex)
    if found.isSome: return found
  none(Located)

func findStatement*(self: TypedModule, byteIndex: int): Option[TypedStatement] =
  # Statements can only be found inside a module function, there's no
  # need to go over all the other module definitions.
  for function in inPlace(self.definitions.functions):
    let found = function.findStatement(byteIndex)
    if found.isSome: return found
  none(TypedStatement)

func findNode*(self: TypedCallArg, byteIndex: int, calledFunction: Borrowed[TypedExpr],
               functionArguments: Borrowed[seq[TypedCallArg]]): Option[Located] =
  ## The caller borrows `calledFunction` and `functionArguments`: a `seq`
  ## parameter is passed as a copy of its header, and `fun[]` passed beside an
  ## argument that is a call was copied to the stack first (Nim keeps the order
  ## of evaluation), so neither address would be the tree's.
  if self.implicit == some(icUse) and self.value.kind == teInvalid:
    # If a call argument is the implicit use callback then we don't
    # want to look at its arguments and body but we don't want to
    # return the whole anonymous function if anything else doesn't
    # match.
    #
    # In addition, if the callback is invalid because it couldn't be
    # typed, we don't want to return it as it would make it hard for
    # the LSP to give any suggestions on the use function being typed.
    return none(Located)
  if self.implicit == some(icUse) and self.value.kind == teFn:
    # So the code below is exactly the same as
    # `TypedExpr::Fn{}.find_node()` except we do not return self as a
    # fallback.
    for argument in inPlace(self.value.vFn.arguments):
      let found = argument.findNode(byteIndex)
      if found.isSome: return found
    for statement in inPlace(self.value.vFn.body):
      let found = statement.findNode(byteIndex)
      if found.isSome: return found
    return none(Located)

  # In all other cases we're happy with the default behaviour.
  let found = self.value.findNode(byteIndex)
  if found.isSome:
    # This is only possibly a label if we are at the end of the expression
    # (so not in the middle like `[abc|]`) and if this argument doesn't
    # already have a label.
    if found.get.kind == loExpression and byteIndex == self.value.location.stop and
        self.label.isNone:
      return some(Located(kind: loExpression, vExpression: LocatedExpression(
        expression: found.get.vExpression.expression,
        position: ExpressionPosition(kind: epArgumentOrLabel,
          vArgumentOrLabel: ExpressionPositionArgumentOrLabel(
            calledFunction: calledFunction, functionArguments: functionArguments)))))
    return found

  if not self.location.contains(byteIndex):
    return none(Located)
  if self.label.isNone:
    return none(Located)
  let label = self.label.get

  var labelLocation = self.labelLocation
  if labelLocation.isSome and not labelLocation.get.contains(byteIndex):
    labelLocation = none(SrcSpan)

  let variant = calledFunction[].recordConstructorVariantName
  if labelLocation.isSome and variant.isSome:
    let recordType = calledFunction[].typ.returnType
    if recordType.isNone:
      raiseAssert "record constructors with arguments are functions"
    return some(Located(kind: loRecordLabelUsage, vRecordLabelUsage: LocatedRecordLabelUsage(
      location: labelLocation.get, fieldType: self.value.typ, label: label,
      recordType: recordType.get, variant: variant.get)))
  let function = calledFunction[].moduleFunctionName
  if labelLocation.isSome and function.isSome:
    return some(Located(kind: loFunctionLabelUsage, vFunctionLabelUsage: LocatedFunctionLabelUsage(
      location: labelLocation.get, fieldType: self.value.typ, label: label,
      functionModule: function.get[0], functionName: function.get[1])))
  some(Located(kind: loLabel, vLabel: LocatedLabel(location: self.location,
    fieldType: self.value.typ)))

func findStatement*(self: TypedCallArg, byteIndex: int): Option[TypedStatement] =
  if self.implicit == some(icUse) and self.value.kind == teInvalid:
    return none(TypedStatement)
  if self.implicit == some(icUse) and self.value.kind == teFn:
    for statement in inPlace(self.value.vFn.body):
      let found = statement.findStatement(byteIndex)
      if found.isSome: return found
    return none(TypedStatement)
  self.value.findStatement(byteIndex)

template labelledArgumentFindNode(self, byteIndex, recordType, variant: untyped): untyped =
  ## The `find_node` of `CallArg<TypedPattern>` and of `CallArg<TypedConstant>`:
  ## the same code upstream.
  let found = self.value.findNode(byteIndex)
  if found.isSome:
    found
  elif not self.location.contains(byteIndex) or self.label.isNone:
    none(Located)
  else:
    let labelLocation = self.labelLocation
    if labelLocation.isSome and labelLocation.get.contains(byteIndex):
      some(Located(kind: loRecordLabelUsage, vRecordLabelUsage: LocatedRecordLabelUsage(
        location: labelLocation.get, fieldType: self.value.typ, label: self.label.get,
        recordType: recordType, variant: variant)))
    else:
      some(Located(kind: loLabel, vLabel: LocatedLabel(location: self.location,
        fieldType: self.value.typ)))

func findNode*(self: CallArg[TypedPattern], byteIndex: int, recordType: Type,
               variant: string): Option[Located] =
  labelledArgumentFindNode(self, byteIndex, recordType, variant)

func findNode*(self: CallArg[TypedConstant], byteIndex: int, recordType: Type,
               variant: string): Option[Located] =
  ## `recordType` is the type of the record this constant is building, and
  ## `variant` is the name of the variant being built. They are used to
  ## resolve the definition of the field if the cursor is on this
  ## argument's label.
  labelledArgumentFindNode(self, byteIndex, recordType, variant)

func findNode*(self: TypedClause, byteIndex: int): Option[Located] =
  for pattern in inPlace(self.pattern):
    let found = pattern.findNode(byteIndex)
    if found.isSome: return found
  for alternative in inPlace(self.alternativePatterns):
    for pattern in inPlace(alternative):
      let found = pattern.findNode(byteIndex)
      if found.isSome: return found
  if self.guard.isSome:
    let found = self.guard.get.findNode(byteIndex)
    if found.isSome: return found
  self.then.findNode(byteIndex)

func findNode*(self: TypedClauseGuard, byteIndex: int): Option[Located] =
  if not self.location.contains(byteIndex):
    return none(Located)

  case self.kind
  of cgModuleSelect:
    let location = self.vModuleSelect.location
    let moduleSpan = SrcSpan(start: location.start,
      stop: location.start + self.vModuleSelect.moduleAlias.len)
    if moduleSpan.contains(byteIndex):
      some(locatedModuleName(moduleSpan, self.vModuleSelect.moduleName,
        self.vModuleSelect.moduleAlias, laValue))
    else:
      some(Located(kind: loClauseGuard, vClauseGuard: borrow(self)))
  of cgBinaryOperator:
    let found = self.vBinaryOperator.left[].findNode(byteIndex)
    if found.isSome: found
    else: self.vBinaryOperator.right[].findNode(byteIndex)
  of cgNot: self.vNot.expression[].findNode(byteIndex)
  of cgTupleIndex: self.vTupleIndex.tupl[].findNode(byteIndex)
  of cgFieldAccess: self.vFieldAccess.container[].findNode(byteIndex)
  of cgBlock: self.vBlock.value[].findNode(byteIndex)
  of cgConstant: self.vConstant.findNode(byteIndex)
  of cgVar, cgInvalid: some(Located(kind: loClauseGuard, vClauseGuard: borrow(self)))

func findNode*(self: TypedPatternBitArraySegment, byteIndex: int): Option[Located]

func findNode*(self: TypedPattern, byteIndex: int): Option[Located] =
  if not self.location.contains(byteIndex):
    return none(Located)

  # For pipes the pattern can't be pointed to
  if self.kind == paVariable and self.vVariable.name == PIPE_VARIABLE:
    return none(Located)

  var found = none(Located)
  case self.kind
  of paInt, paFloat, paString, paVariable, paBitArraySize, paDiscard, paInvalid:
    found = some(Located(kind: loPattern, vPattern: borrow(self)))
  of paStringPrefix:
    template prefix: untyped = self.vStringPrefix  # read in place: a `let` copies the subtree
    # Handle the prefix alias: "prefix" as name
    if prefix.leftSideAssignment.isSome:
      let left = prefix.leftSideAssignment.get
      let nameLocation = SrcSpan(start: left.nameStartPosition, stop: left.location.stop)
      if nameLocation.contains(byteIndex):
        return some(Located(kind: loStringPrefixPatternPrefixAlias,
          vStringPrefixPatternPrefixAlias: LocatedStringPrefixPatternPrefixAlias(
            nameStartPosition: left.nameStartPosition, location: left.location,
            name: left.name)))
    # Handle the suffix: <> name
    if prefix.rightSideAssignment.kind == anVariable and prefix.rightLocation.contains(byteIndex):
      return some(Located(kind: loStringPrefixPatternSuffix,
        vStringPrefixPatternSuffix: LocatedStringPrefixPatternSuffix(
          location: prefix.rightLocation, name: prefix.rightSideAssignment.vVariable)))
    found = some(Located(kind: loPattern, vPattern: borrow(self)))
  of paAssign:
    found = self.vAssign.pattern[].findNode(byteIndex)
    if found.isNone: found = some(Located(kind: loPattern, vPattern: borrow(self)))
  of paConstructor:
    template c: untyped = self.vConstructor  # read in place: a `let` copies the subtree
    if c.module.isSome and c.constructor.kind == inKnown and c.module.get[1].contains(byteIndex):
      found = some(locatedModuleName(c.module.get[1], c.constructor.vKnown.module,
        c.module.get[0], laValue))
    elif c.spread.isSome and c.spread.get.contains(byteIndex):
      found = some(Located(kind: loPatternSpread, vPatternSpread: LocatedPatternSpread(
        spreadLocation: c.spread.get, pattern: borrow(self))))
    else:
      for argument in inPlace(c.arguments):
        found = argument.findNode(byteIndex, c.typ, c.name)
        if found.isSome: break
  of paList:
    for element in inPlace(self.vList.elements):
      found = element.findNode(byteIndex)
      if found.isSome: break
    if found.isNone and self.vList.tail.isSome:
      found = self.vList.tail.get.pattern.findNode(byteIndex)
  of paTuple:
    for element in inPlace(self.vTuple.elements):
      found = element.findNode(byteIndex)
      if found.isSome: break
  of paBitArray:
    for segment in inPlace(self.vBitArray.segments):
      found = segment.findNode(byteIndex)
      if found.isSome: break
  if found.isNone: some(Located(kind: loPattern, vPattern: borrow(self)))
  else: found

func findNode*(self: BitArrayOption[TypedPattern], byteIndex: int): Option[Located] =
  if self.kind == baSize: self.vSize.value[].findNode(byteIndex)
  else: none(Located)

func findNode*(self: BitArrayOption[TypedConstant], byteIndex: int): Option[Located] =
  if self.kind == baSize: self.vSize.value[].findNode(byteIndex)
  else: none(Located)

func findNode*(self: TypedExprBitArraySegment, byteIndex: int): Option[Located] =
  self.value[].findNode(byteIndex)

func findNode*(self: TypedPatternBitArraySegment, byteIndex: int): Option[Located] =
  let found = self.value[].findNode(byteIndex)
  if found.isSome: return found
  for option in inPlace(self.options):
    let found = option.findNode(byteIndex)
    if found.isSome: return found
  none(Located)

func findNode*(self: TypedConstantBitArraySegment, byteIndex: int): Option[Located] =
  let found = self.value[].findNode(byteIndex)
  if found.isSome: return found
  for option in inPlace(self.options):
    let found = option.findNode(byteIndex)
    if found.isSome: return found
  none(Located)

func findNode*(self: TypedUse, byteIndex: int): Option[Located] =
  for assignment in inPlace(self.assignments):
    let found = assignment.pattern.findNode(byteIndex)
    if found.isSome: return found
    if assignment.annotation.isSome:
      let typ = assignment.pattern.typ  # not in the call: a call beside the node copies it first
      let found = assignment.annotation.get.findNode(byteIndex, typ)
      if found.isSome: return found
  self.call[].findNode(byteIndex)

func findNode*(self: TypedAssignment, byteIndex: int): Option[Located] =
  if self.annotation.isSome:
    let typ = self.pattern.typ  # not in the call: a call beside the node copies it first
    let found = self.annotation.get.findNode(byteIndex, typ)
    if found.isSome: return found
  let found = self.pattern.findNode(byteIndex)
  if found.isSome: found
  else: self.value.findNode(byteIndex)

func findNode*(self: TypedAssert, byteIndex: int): Option[Located] =
  let found = self.value.findNode(byteIndex)
  if found.isSome: return found
  if self.message.isSome:
    let found = self.message.get.findNode(byteIndex)
    if found.isSome: return found
  none(Located)

func findNode*(self: TypedStatement, byteIndex: int): Option[Located] =
  case self.kind
  of stUse: self.vUse.findNode(byteIndex)
  of stExpression: self.vExpression.findNode(byteIndex)
  of stAssignment:
    let found = self.vAssignment[].findNode(byteIndex)
    if found.isSome: found
    elif self.vAssignment.location.contains(byteIndex):
      some(Located(kind: loStatement, vStatement: borrow(self)))
    else: none(Located)
  of stAssert:
    let found = self.vAssert.findNode(byteIndex)
    if found.isSome: found
    elif self.vAssert.location.contains(byteIndex):
      some(Located(kind: loStatement, vStatement: borrow(self)))
    else: none(Located)

func findStatement*(self: TypedStatement, byteIndex: int): Option[TypedStatement] =
  case self.kind
  of stUse: self.vUse.call[].findStatement(byteIndex)
  of stExpression: self.vExpression.findStatement(byteIndex)
  of stAssignment:
    let found = self.vAssignment.value.findStatement(byteIndex)
    if found.isSome: found
    elif self.vAssignment.location.contains(byteIndex): some(self)
    else: none(TypedStatement)
  of stAssert:
    let found = self.vAssert.value.findStatement(byteIndex)
    if found.isSome: found
    elif self.vAssert.location.contains(byteIndex): some(self)
    else: none(TypedStatement)

func findNode*(self: TypedPipelineAssignment, byteIndex: int): Option[Located] =
  self.value[].findNode(byteIndex)

func findStatement*(self: TypedPipelineAssignment, byteIndex: int): Option[TypedStatement] =
  self.value[].findStatement(byteIndex)

func selfIfContainsLocation(self: TypedExpr, byteIndex: int): Option[Located] =
  if self.location.contains(byteIndex): some(locatedExpression(self))
  else: none(Located)

func orSelfIfContains(found: sink Option[Located], self: TypedExpr,
                      byteIndex: int): Option[Located] =
  ## `found.or_else(|| self.self_if_contains_location(byte_index))`. A `sink`
  ## so that what was found, which holds the expression it points at, is moved
  ## on and not copied at each level of the tree it is returned through.
  if found.isSome: found else: self.selfIfContainsLocation(byteIndex)

func findNode*(self: TypedExpr, byteIndex: int): Option[Located] =
  template orSelf(found: Option[Located]): Option[Located] =
    orSelfIfContains(found, self, byteIndex)

  case self.kind
  of teVar, teInt, teFloat, teString, teInvalid, tePositionalAccess:
    self.selfIfContainsLocation(byteIndex)

  of teModuleSelect:
    template s: untyped = self.vModuleSelect  # read in place: a `let` copies the subtree
    # We want to return the `ModuleSelect` only when we're hovering
    # over the selected field, not on the module part.
    let fieldSpan = SrcSpan(start: s.fieldStart, stop: s.location.stop)
    let moduleSpan = SrcSpan(start: s.location.start, stop: s.location.start + s.moduleAlias.len)
    if fieldSpan.contains(byteIndex):
      some(locatedExpression(self))
    elif SrcSpan(start: s.location.start, stop: s.fieldStart - 1).contains(byteIndex):
      some(locatedModuleName(moduleSpan, s.moduleName, s.moduleAlias, laValue))
    else:
      none(Located)

  of teEcho:
    var found = none(Located)
    if self.vEcho.expression.isSome:
      found = self.vEcho.expression.get[].findNode(byteIndex)
    if found.isNone and self.vEcho.message.isSome:
      found = self.vEcho.message.get[].findNode(byteIndex)
    orSelf(move found)

  of tePanic:
    var found = none(Located)
    if self.vPanic.message.isSome:
      found = self.vPanic.message.get[].findNode(byteIndex)
    orSelf(move found)

  of teTodo:
    case self.vTodo.kind.kind
    of tdKeyword:
      var found = none(Located)
      if self.vTodo.message.isSome:
        found = self.vTodo.message.get[].findNode(byteIndex)
      orSelf(move found)
    else:
      # We don't want to match on todos that were implicitly inserted
      # by the compiler as it would result in confusing suggestions
      # from the LSP.
      none(Located)

  of tePipeline:
    var found = self.vPipeline.firstValue.findNode(byteIndex)
    if found.isNone:
      for step in inPlace(self.vPipeline.assignments):  # `for (assignment, _)` would copy each step
        found = step[0].findNode(byteIndex)
        if found.isSome: break
    if found.isNone:
      found = self.vPipeline.final[].findNode(byteIndex)
    found

  of teBlock:
    # Exit the search and return None if during iteration a statement
    # is found with a start index beyond the index under search.
    for statement in inPlace(self.vBlock.statements):
      if statement.location.start > byteIndex:
        break
      let located = statement.findNode(byteIndex)
      if located.isSome: return located
    none(Located)

  of teTuple:
    # Exit the search and return the encompassing type (e.g., list or tuple)
    # if during iteration, an element is encountered with a start index
    # beyond the index under search.
    for expression in inPlace(self.vTuple.elements):
      if expression.location.start > byteIndex:
        break
      let located = expression.findNode(byteIndex)
      if located.isSome: return located
    self.selfIfContainsLocation(byteIndex)

  of teList:
    for expression in inPlace(self.vList.elements):
      if expression.location.start > byteIndex:
        break
      let located = expression.findNode(byteIndex)
      if located.isSome: return located
    if self.vList.tail.isSome:
      let node = self.vList.tail.get[].findNode(byteIndex)
      if node.isSome: return node
    self.selfIfContainsLocation(byteIndex)

  of teNegateBool:
    orSelf(self.vNegateBool.value[].findNode(byteIndex))
  of teNegateInt:
    orSelf(self.vNegateInt.value[].findNode(byteIndex))

  of teFn:
    var found = none(Located)
    for argument in inPlace(self.vFn.arguments):
      found = argument.findNode(byteIndex)
      if found.isSome: break
    if found.isNone:
      for statement in inPlace(self.vFn.body):
        found = statement.findNode(byteIndex)
        if found.isSome: break
    orSelf(move found)

  of teCall:
    var found = none(Located)
    let called = borrow(self.vCall.fun[])
    let arguments = borrow(self.vCall.arguments)
    for argument in inPlace(self.vCall.arguments):
      found = argument.findNode(byteIndex, called, arguments)
      if found.isSome: break
    if found.isNone:
      found = self.vCall.fun[].findNode(byteIndex)
    orSelf(move found)

  of teBinOp:
    let found = self.vBinOp.left[].findNode(byteIndex)
    if found.isSome: found
    else: self.vBinOp.right[].findNode(byteIndex)

  of teCase:
    var found = none(Located)
    for subject in inPlace(self.vCase.subjects):
      found = subject.findNode(byteIndex)
      if found.isSome: break
    if found.isNone:
      for clause in inPlace(self.vCase.clauses):
        found = clause.findNode(byteIndex)
        if found.isSome: break
    orSelf(move found)

  of teRecordAccess:
    template access: untyped = self.vRecordAccess  # read in place: a `let` copies the subtree
    var found = access.record[].findNode(byteIndex)
    if found.isNone:
      # The label is the final part of the access, so its span
      # ends where the whole `record.label` expression does.
      let labelLocation = SrcSpan(start: access.location.stop - access.label.len,
        stop: access.location.stop)
      if labelLocation.contains(byteIndex):
        found = some(Located(kind: loRecordAccessLabel,
          vRecordAccessLabel: LocatedRecordAccessLabel(
            location: labelLocation, fieldType: access.typ, label: access.label,
            recordType: access.record[].typ, documentation: access.documentation)))
    orSelf(move found)

  of teTupleIndex:
    orSelf(self.vTupleIndex.tupl[].findNode(byteIndex))

  of teBitArray:
    var found = none(Located)
    for segment in inPlace(self.vBitArray.segments):
      found = segment.findNode(byteIndex)
      if found.isSome: break
    orSelf(move found)

  of teRecordUpdate:
    template update: untyped = self.vRecordUpdate  # read in place: a `let` copies the subtree
    var found = none(Located)
    let called = borrow(update.constructor[])
    let arguments = borrow(update.arguments)
    for argument in inPlace(update.arguments):
      # By index (`update.arguments[i]` through a template) Nim passed a copy of the
      # argument to `findNode`, and what it found pointed into that copy.
      if argument.implicit.isSome: continue
      found = argument.findNode(byteIndex, called, arguments)
      if found.isSome: break
    if found.isNone:
      found = update.constructor[].findNode(byteIndex)
    if found.isNone:
      # If the updated record contains the index, then we update
      # the found position to be `UpdatedRecord`
      found = update.updatedRecord[].findNode(byteIndex)
      if found.isSome and found.get.kind == loExpression and
          found.get.vExpression.position.kind in {epArgumentOrLabel, epExpression}:
        found = some(Located(kind: loExpression, vExpression: LocatedExpression(
          expression: found.get.vExpression.expression,
          position: ExpressionPosition(kind: epUpdatedRecord,
            vUpdatedRecord: ExpressionPositionUpdatedRecord(
              unchangedRecordFields: self.unchangedRecordFields.get(@[]))))))
    if found.isNone:
      # If we're hovering over the two `..` then we also want to
      # count that as hovering the entire expression and show the
      # fields that are not being updated.
      if SrcSpan(start: update.spreadStart, stop: update.updatedRecord[].location.start).contains(byteIndex):
        found = some(Located(kind: loExpression, vExpression: LocatedExpression(
          expression: borrow(self),
          position: ExpressionPosition(kind: epUpdatedRecord,
            vUpdatedRecord: ExpressionPositionUpdatedRecord(
              unchangedRecordFields: self.unchangedRecordFields.get(@[]))))))
    orSelf(move found)

func findStatement*(self: TypedExpr, byteIndex: int): Option[TypedStatement] =
  template first(items, call: untyped): untyped =
    # By index: a `for it in items` here, where `items` is a parameter of a
    # template, iterated over a copy of the whole sequence.
    var found = none(TypedStatement)
    for i in 0 ..< items.len:
      template it: untyped {.inject.} = items[i]
      found = call
      if found.isSome: break
    found

  case self.kind
  of teVar, teInt, teFloat, teString, teModuleSelect, teInvalid, tePositionalAccess:
    none(TypedStatement)
  of tePipeline:
    var found = self.vPipeline.firstValue.findStatement(byteIndex)
    if found.isNone:
      for step in inPlace(self.vPipeline.assignments):  # `for (assignment, _)` would copy each step
        found = step[0].findStatement(byteIndex)
        if found.isSome: break
    if found.isNone:
      found = self.vPipeline.final[].findStatement(byteIndex)
    found
  of teBlock:
    # Exit the search and return None if during iteration a statement
    # is found with a start index beyond the index under search.
    for statement in inPlace(self.vBlock.statements):
      if statement.location.start > byteIndex: break
      let located = statement.findStatement(byteIndex)
      if located.isSome: return located
    none(TypedStatement)
  of teTuple:
    # Exit the search and return the encompassing type (e.g., list or tuple)
    # if during iteration, an element is encountered with a start index
    # beyond the index under search.
    for expression in inPlace(self.vTuple.elements):
      if expression.location.start > byteIndex: break
      let located = expression.findStatement(byteIndex)
      if located.isSome: return located
    none(TypedStatement)
  of teList:
    for expression in inPlace(self.vList.elements):
      if expression.location.start > byteIndex: break
      let located = expression.findStatement(byteIndex)
      if located.isSome: return located
    if self.vList.tail.isSome:
      let node = self.vList.tail.get[].findStatement(byteIndex)
      if node.isSome: return node
    none(TypedStatement)
  of teNegateBool: self.vNegateBool.value[].findStatement(byteIndex)
  of teNegateInt: self.vNegateInt.value[].findStatement(byteIndex)
  of teFn: first(self.vFn.body, it.findStatement(byteIndex))
  of teCall:
    let found = first(self.vCall.arguments, it.findStatement(byteIndex))
    if found.isSome: found
    else: self.vCall.fun[].findStatement(byteIndex)
  of teBinOp:
    let found = self.vBinOp.left[].findStatement(byteIndex)
    if found.isSome: found
    else: self.vBinOp.right[].findStatement(byteIndex)
  of teCase:
    let found = first(self.vCase.subjects, it.findStatement(byteIndex))
    if found.isSome: found
    else: first(self.vCase.clauses, it.then.findStatement(byteIndex))
  of teRecordAccess: self.vRecordAccess.record[].findStatement(byteIndex)
  of teTupleIndex: self.vTupleIndex.tupl[].findStatement(byteIndex)
  of teEcho:
    var found = none(TypedStatement)
    if self.vEcho.expression.isSome:
      found = self.vEcho.expression.get[].findStatement(byteIndex)
    if found.isNone and self.vEcho.message.isSome:
      found = self.vEcho.message.get[].findStatement(byteIndex)
    found
  of teTodo:
    if self.vTodo.kind.kind == tdKeyword and self.vTodo.message.isSome:
      self.vTodo.message.get[].findStatement(byteIndex)
    else:
      none(TypedStatement)
  of tePanic:
    if self.vPanic.message.isSome: self.vPanic.message.get[].findStatement(byteIndex)
    else: none(TypedStatement)
  of teBitArray: first(self.vBitArray.segments, it.value[].findStatement(byteIndex))
  of teRecordUpdate:
    var found = none(TypedStatement)
    for argument in inPlace(self.vRecordUpdate.arguments):
      if argument.implicit.isSome: continue
      found = argument.findStatement(byteIndex)
      if found.isSome: break
    if found.isSome: found
    else: self.vRecordUpdate.updatedRecord[].findStatement(byteIndex)

func moduleOfVariant(variant: ValueConstructorVariant): Option[string] =
  case variant.kind
  of vcModuleConstant: some(variant.vModuleConstant.module)
  of vcModuleFn: some(variant.vModuleFn.module)
  of vcRecord: some(variant.vRecord.module)
  of vcLocalVariable: none(string)

func findNode*(self: TypedConstant, byteIndex: int): Option[Located] =
  if not self.location.contains(byteIndex):
    return none(Located)
  let itself = Located(kind: loConstant, vConstant: borrow(self))

  template orItself(found: Option[Located]): Option[Located] =
    (let f = found; if f.isSome: f else: some(itself))

  # A module name in front of a constant or a record: `module.name`.
  var module = none((string, SrcSpan))
  var constructor = none(ref ValueConstructor)
  if self.kind == coVar:
    module = self.vVar.module
    constructor = self.vVar.constructor
  elif self.kind == coRecord:
    module = self.vRecord.module
    constructor = self.vRecord.recordConstructor
  if module.isSome and constructor.isSome and module.get[1].contains(byteIndex):
    let moduleName = constructor.get.variant.moduleOfVariant
    if moduleName.isSome:
      return some(locatedModuleName(module.get[1], moduleName.get, module.get[0], laValue))
    return some(itself)

  case self.kind
  of coInt, coFloat, coString, coInvalid, coVar:
    some(itself)
  of coTodo:
    if self.vTodo.message.isSome: orItself(self.vTodo.message.get[].findNode(byteIndex))
    else: some(itself)
  of coTuple:
    var found = none(Located)
    for element in inPlace(self.vTuple.elements):
      found = element.findNode(byteIndex)
      if found.isSome: break
    orItself(found)
  of coList:
    var found = none(Located)
    for element in inPlace(self.vList.elements):
      found = element.findNode(byteIndex)
      if found.isSome: break
    if found.isNone and self.vList.tail.isSome:
      found = self.vList.tail.get[].findNode(byteIndex)
    orItself(found)
  of coRecord:
    var found = none(Located)
    if self.vRecord.arguments.isSome:
      for argument in inPlace(self.vRecord.arguments.get):
        found = argument.findNode(byteIndex, self.vRecord.typ, self.vRecord.name)
        if found.isSome: break
    orItself(found)
  of coRecordUpdate:
    var found = self.vRecordUpdate.record.base[].findNode(byteIndex)
    if found.isNone:
      for argument in inPlace(self.vRecordUpdate.arguments):
        found = argument.value.findNode(byteIndex)
        if found.isSome: break
    orItself(found)
  of coBitArray:
    var found = none(Located)
    for segment in inPlace(self.vBitArray.segments):
      found = segment.findNode(byteIndex)
      if found.isSome: break
    orItself(found)
  of coBinaryOperator:
    let found = self.vBinaryOperator.left[].findNode(byteIndex)
    if found.isSome: found
    else: orItself(self.vBinaryOperator.right[].findNode(byteIndex))

# -- UnqualifiedImport ------------------------------------------------------------

func nameLocation*(self: LocatedUnqualifiedImport): SrcSpan =
  ## The location of the original name, excluding the potential `as ...`
  ## clause or the `type` keyword. For example, in `type Wibble as Wobble`,
  ## it covers `Wibble`.
  SrcSpan(start: self.namePosition, stop: self.namePosition + self.name.len)

func usedNamePosition*(self: LocatedUnqualifiedImport): int =
  ## If the import is aliased, it is the start of the alias. Otherwise, it is
  ## the start of the imported name.
  ##
  ## For example, in `type Wibble as Wobble`, the used name will start at
  ## `Wobble`. In `type Wibble`, it will start at `Wibble`.
  if self.asName.isSome:
    # For aliases, the location span will cover the whole of `type
    # Wibble as Wobble`.
    # So, the used name will start 6 chars (length of `Wobble`) before
    # the span ends.
    self.location.stop - self.asName.get.len
  else:
    # For non-aliased imports, use the start of the imported name
    # location. It covers `Wibble` in `type Wibble as Wobble`.
    self.namePosition

func isType*(self: LocatedUnqualifiedImport): bool =
  # If the position is not at the start location then that means
  # that there is a `type` keyword before it, along with an amount of
  # whitespace and optional comments
  self.namePosition != self.location.start

# -- Located --------------------------------------------------------------------

func typeConstructorFromModules*(importableModules: Table[string, ModuleInterface],
                                 typ: Type): Option[TypeConstructor] =
  ## Looks up the type constructor for the given type
  let typ = collapseLinks(typ)
  case typ.kind
  of tpNamed:
    if typ.vNamed.module in importableModules and
        typ.vNamed.name in importableModules[typ.vNamed.module].types:
      some(importableModules[typ.vNamed.module].types[typ.vNamed.name])
    else:
      none(TypeConstructor)
  of tpFn, tpVar, tpTuple:
    none(TypeConstructor)

func typeLocation(self: Located, importableModules: Table[string, ModuleInterface],
                  typ: Type): Option[DefinitionLocation] =
  ## Looks up the type constructor for the given type and then create the location.
  let t = typeConstructorFromModules(importableModules, typ)
  if t.isNone: return none(DefinitionLocation)
  some(DefinitionLocation(module: some(t.get.module), span: t.get.origin))

func labelDefinitionLocation(self: Located, importableModules: Table[string, ModuleInterface],
                             owner: LabelOwner, label: string,
                             variant: Option[string]): Option[DefinitionLocation] =
  ## Looks up the location at which a label was defined, using the label
  ## definitions gathered during analysis.
  let moduleName = owner.module
  if moduleName notin importableModules: return none(DefinitionLocation)
  template module: untyped = importableModules[moduleName]  # no copy
  let key = LabelKey(owner: owner, label: label)
  if key notin module.references.labelDefinitions: return none(DefinitionLocation)
  let definitions = module.references.labelDefinitions[key]
  # A record field can be defined in multiple variants of the same type.
  # If we know which variant the label was used with we jump to its
  # definition in that variant. Otherwise we jump to the first
  # definition. Either the label comes from a `record.field` access,
  # which works across all the variants defining it, or a function
  # which only defines labels once anyway.
  var definition = none(LabelDefinition)
  if variant.isNone:
    if definitions.len > 0: definition = some(definitions[0])
  else:
    for d in inPlace(definitions):
      if d.variant == variant:
        definition = some(d)
        break
  if definition.isNone: return none(DefinitionLocation)
  some(DefinitionLocation(module: some(moduleName), span: definition.get.location))

func definitionLocation*(self: Located, importableModules: Table[string, ModuleInterface]):
    Option[DefinitionLocation] =
  template here(at: SrcSpan): Option[DefinitionLocation] =
    some(DefinitionLocation(module: none(string), span: at))
  case self.kind
  of loPatternSpread: none(DefinitionLocation)
  of loPattern: self.vPattern[].definitionLocation
  of loStringPrefixPatternPrefixAlias:
    let alias = self.vStringPrefixPatternPrefixAlias
    here(SrcSpan(start: alias.nameStartPosition, stop: alias.location.stop))
  of loStringPrefixPatternSuffix: here(self.vStringPrefixPatternSuffix.location)
  of loStatement: self.vStatement[].definitionLocation
  of loFunctionBody: none(DefinitionLocation)
  of loExpression: self.vExpression.expression[].definitionLocation
  of loModuleImport:
    some(DefinitionLocation(module: some(self.vModuleImport.module), span: SrcSpan(start: 0, stop: 0)))
  of loModuleConstant: here(self.vModuleConstant.location)
  of loModuleCustomType: here(self.vModuleCustomType.location)
  of loModuleFunction: here(self.vModuleFunction.location)
  of loModuleTypeAlias: here(self.vModuleTypeAlias.location)
  of loVariantConstructorDefinition: here(self.vVariantConstructorDefinition.location)
  of loUnqualifiedImport:
    let i = self.vUnqualifiedImport
    if i.module notin importableModules: return none(DefinitionLocation)
    template m: untyped = importableModules[i.module]  # no copy
    if i.isType:
      if i.name in m.types:
        some(DefinitionLocation(module: some(i.module), span: m.types[i.name].origin))
      else: none(DefinitionLocation)
    else:
      if i.name in m.values:
        some(DefinitionLocation(module: some(i.module),
          span: m.values[i.name].variant.definitionLocation))
      else: none(DefinitionLocation)
  of loArg: none(DefinitionLocation)
  of loAnnotation: self.typeLocation(importableModules, self.vAnnotation.typ)
  of loLabel: none(DefinitionLocation)
  of loRecordLabelUsage:
    let usage = self.vRecordLabelUsage
    let named = usage.recordType.namedTypeName
    if named.isNone: return none(DefinitionLocation)
    self.labelDefinitionLocation(importableModules,
      LabelOwner(kind: loRecord, vRecord: LabelOwnerRecord(module: named.get[0], name: named.get[1])),
      usage.label, some(usage.variant))
  of loRecordAccessLabel:
    let access = self.vRecordAccessLabel
    let named = access.recordType.namedTypeName
    if named.isNone: return none(DefinitionLocation)
    self.labelDefinitionLocation(importableModules,
      LabelOwner(kind: loRecord, vRecord: LabelOwnerRecord(module: named.get[0], name: named.get[1])),
      access.label, none(string))
  # Already at the definition; go-to-definition jumps to itself.
  of loRecordLabelDefinition: here(self.vRecordLabelDefinition.location)
  of loFunctionLabelDefinition: here(self.vFunctionLabelDefinition.location)
  of loFunctionLabelUsage:
    let usage = self.vFunctionLabelUsage
    self.labelDefinitionLocation(importableModules,
      LabelOwner(kind: loFunction, vFunction: LabelOwnerFunction(
        module: usage.functionModule, name: usage.functionName)),
      usage.label, none(string))
  of loTypeVariable: none(DefinitionLocation)
  of loModuleName:
    some(DefinitionLocation(module: some(self.vModuleName.moduleName), span: SrcSpan(start: 0, stop: 0)))
  of loConstant: self.vConstant[].definitionLocation
  of loClauseGuard: self.vClauseGuard[].definitionLocation

func typ*(self: Located): Option[Type] =
  ## Upstream `type_`.
  case self.kind
  of loPattern: some(self.vPattern[].typ)
  of loStringPrefixPatternPrefixAlias, loStringPrefixPatternSuffix: some(stringType())
  of loStatement: some(self.vStatement[].typ)
  of loExpression: some(self.vExpression.expression[].typ)
  of loArg: some(self.vArg.typ)
  of loLabel: some(self.vLabel.fieldType)
  of loRecordLabelDefinition: some(self.vRecordLabelDefinition.fieldType)
  of loRecordLabelUsage: some(self.vRecordLabelUsage.fieldType)
  of loRecordAccessLabel: some(self.vRecordAccessLabel.fieldType)
  of loFunctionLabelDefinition: some(self.vFunctionLabelDefinition.fieldType)
  of loFunctionLabelUsage: some(self.vFunctionLabelUsage.fieldType)
  of loAnnotation: some(self.vAnnotation.typ)
  of loConstant: some(self.vConstant[].typ)
  of loClauseGuard: some(self.vClauseGuard[].typ)
  of loPatternSpread, loModuleConstant, loModuleCustomType, loModuleFunction,
     loModuleImport, loModuleTypeAlias, loVariantConstructorDefinition, loFunctionBody,
     loUnqualifiedImport, loModuleName, loTypeVariable:
    none(Type)

func typeToDefinitionLocations(typ: Type, importableModules: Table[string, ModuleInterface]):
    seq[DefinitionLocation] =
  ## Returns the locations of all the types that one could reach starting from
  ## the given type (included). This includes all types that are part of a
  ## tuple/function type or that are used as args in a named type.
  ##
  ## For example, given this type `Dict(Int, #(Wibble, Wobble))` all the
  ## "reachable" include: `Dict`, `Int`, `Wibble` and `Wobble`.
  ##
  ## This is what powers the "go to type definition" capability of the language
  ## server.
  case typ.kind
  of tpNamed:
    # For named types we start with the location of the named type itself
    # followed by the locations of all types they reference in their args.
    #
    # For example with a `Dict(Wibble, Wobble)` we'd start with the
    # definition of `Dict`, followed by the definition of `Wibble` and
    # `Wobble`.
    if typ.vNamed.module notin importableModules: return
    template module: untyped = importableModules[typ.vNamed.module]  # no copy
    let constructor = module.getImportableType(typ.vNamed.name)
    if constructor.isNone: return
    result.add DefinitionLocation(module: some(module.name), span: constructor.get.origin)
    for argument in inPlace(typ.vNamed.arguments):
      result.add typeToDefinitionLocations(argument, importableModules)
  of tpFn:
    # For fn types we just get the locations of their arguments and return
    # type.
    for argument in inPlace(typ.vFn.arguments):
      result.add typeToDefinitionLocations(argument, importableModules)
    result.add typeToDefinitionLocations(typ.vFn.returns, importableModules)
  of tpVar:
    # In case of a var we just follow it and get the locations of the type
    # it points to.
    let variable = typ.vVar.typ
    if variable.kind == tvLink:
      result = typeToDefinitionLocations(variable.vLink.typ, importableModules)
  of tpTuple:
    # In case of tuples we get the locations of the wrapped types.
    for element in inPlace(typ.vTuple.elements):
      result.add typeToDefinitionLocations(element, importableModules)

func typeDefinitionLocations*(self: Located, importableModules: Table[string, ModuleInterface]):
    Option[seq[DefinitionLocation]] =
  let typ = self.typ
  if typ.isNone: return none(seq[DefinitionLocation])
  some(typeToDefinitionLocations(typ.get, importableModules))

{.pop.}
