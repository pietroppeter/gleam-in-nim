## port-of: compiler-core/src/javascript/typescript.rs
## port-status: conformant
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2022 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/javascript/typescript.rs.

## TypeScript declaration files (`.d.mts`): the types of what a module
## exports, without the code. Included into `javascript.nim`, after
## `javascript/decision.nim`, as upstream's `typescript` module uses the
## helpers of `javascript.rs`.
##
## How this differs from the Rust:
##
## - Upstream's `UsageTracker` holds one flag; here it is the field
##   `preludeUsed` of the generator (`UsageTracker` is the JavaScript one).
## - `tuple` is a Nim keyword: the helper is `tsTuple`.
## - `GenericPrinting` is an object with a kind; the usages are copied in.
## - The procs that share a name with the JavaScript generator's (`compile`,
##   `definitions`, `importPath` and so on) are told apart by their first
##   argument, a `TypeScriptGenerator`.

type
  TypeScriptGenerator = ref object
    module: ptr TypedModule
      ## Upstream borrows the module (`&'a TypedModule`); a copy here copied
      ## every function of it. The generator lives only inside `tsDeclaration`.
    aliasedModuleNames: Table[string, string]
    preludeUsed: bool
    currentModuleNameSegmentsCount: int

  GenericPrintingKind = enum
    gpFromUsage
      ## Print the generic parameters based on how many times they are used:
      ## not printed when unused, `any` when used once, a generic otherwise.
    gpAlwaysGeneric
      ## Every generic parameter is a generic (custom types).
    gpAsAny
      ## Every generic parameter is `any` (constants).

  GenericPrinting = object
    kind: GenericPrintingKind
    usages: Table[uint64, uint64]

func fromUsage(usages: Table[uint64, uint64]): GenericPrinting =
  GenericPrinting(kind: gpFromUsage, usages: usages)

const
  alwaysGeneric = GenericPrinting(kind: gpAlwaysGeneric)
  asAny = GenericPrinting(kind: gpAsAny)

proc idToTypeVar(id: uint64): Document =
  ## When rendering a type variable to a TypeScript type spec we need all type
  ## variables with the same id to end up with the same name in the generated
  ## TypeScript. This converts an id into base 26 A-Z for this purpose.
  if id < 26:
    return toDoc($chr(int(id mod 26 + 65)))
  var name: string
  var lastChar = id
  while lastChar >= 26:
    name.add chr(int(lastChar mod 26 + 65))
    lastChar = lastChar div 26
  name.add chr(int(lastChar mod 26 + 64))
  var reversed = newString(name.len)
  for i, c in name: reversed[name.high - i] = c
  reversed.toDoc

proc genericIds(t: Type, ids: var Table[uint64, uint64]) =
  case t.kind
  of tpVar:
    let v = t.vVar.typ
    case v.kind
    of tvUnbound: ids.mgetOrPut(v.vUnbound.id, 0) += 1
    of tvGeneric: ids.mgetOrPut(v.vGeneric.id, 0) += 1
    of tvLink: genericIds(v.vLink.typ, ids)
  of tpNamed:
    for argument in t.vNamed.arguments: genericIds(argument, ids)
  of tpFn:
    for argument in t.vFn.arguments: genericIds(argument, ids)
    genericIds(t.vFn.returns, ids)
  of tpTuple:
    for element in t.vTuple.elements: genericIds(element, ids)

proc collectGenericUsages(ids: Table[uint64, uint64],
    types: openArray[Type]): Table[uint64, uint64] =
  ## A generic is rendered as a type variable such as `A` when it is used more
  ## than once, and as `any` when it is used once. This gathers the usages.
  result = ids
  for t in types: genericIds(t, result)

proc sortedKeys(usages: Table[uint64, uint64]): seq[uint64] =
  for id in usages.keys: result.add id
  result.sort

proc wrapGenericArguments(arguments: openArray[Document]): Document =
  emptyBreakDocument
    .append(join(arguments, commaBreakDocument))
    .nest(INDENT)
    .append(emptyBreakDocument)
    .surround(ltIntDocument, gtIntDocument)
    .group

proc nameWithGenerics(name: Document, types: openArray[Type]): Document =
  let genericUsages = collectGenericUsages(initTable[uint64, uint64](), types)
  var genericNames: seq[Document]
  for id in genericUsages.sortedKeys: genericNames.add idToTypeVar(id)
  docvec(name,
    if genericNames.len == 0: emptyDocument
    else: wrapGenericArguments(genericNames))

proc tsTuple(elements: openArray[Document]): Document =
  ## Prints a Gleam tuple in the TypeScript equivalent syntax.
  emptyBreakDocument
    .append(join(elements, commaBreakDocument))
    .nest(INDENT)
    .append(emptyBreakDocument)
    .surround(openSquareDocument, closeSquareDocument)
    .group

func tsSafeTypeName(name: string): string =
  ## A name that can be used as a TypeScript type name. If there is a naming
  ## clash a '_' is appended.
  case name
  of "any", "boolean", "constructor", "declare", "get", "module", "require",
      "number", "set", "string", "symbol", "type", "from", "of":
    name & "_"
  else:
    maybeEscapeIdentifierString(name)

func argumentTypes(constructor: TypedRecordConstructor): seq[Type] =
  for argument in constructor.arguments: result.add argument.typ

proc newTypeScriptGenerator(module: TypedModule): TypeScriptGenerator =
  TypeScriptGenerator(module: addr module,
    currentModuleNameSegmentsCount: module.name.split('/').len)

# -- Printing types -----------------------------------------------------------

proc moduleName(self: TypeScriptGenerator, name: string): string =
  ## The locally used name for a module: the last segment, or the alias if one
  ## was given when imported.
  # The prelude is always `_`
  if name.len == 0:
    return "_"
  let name =
    if name in self.aliasedModuleNames: self.aliasedModuleNames[name]
    else: name.rsplit('/', maxsplit = 1)[^1]
  "$" & name

proc doPrint(self: TypeScriptGenerator, t: Type, genericPrinting: GenericPrinting): Document

proc printVar(self: TypeScriptGenerator, v: TypeVar,
    genericPrinting: GenericPrinting): Document =
  case v.kind
  of tvUnbound, tvGeneric:
    let id = if v.kind == tvUnbound: v.vUnbound.id else: v.vGeneric.id
    case genericPrinting.kind
    of gpFromUsage:
      let usages = genericPrinting.usages
      if id in usages and usages[id] == 0: emptyDocument
      elif id in usages and usages[id] == 1: anyDocument
      else: idToTypeVar(id)
    of gpAlwaysGeneric: idToTypeVar(id)
    of gpAsAny: anyDocument
  of tvLink: self.doPrint(v.vLink.typ, genericPrinting)

proc printPreludeType(self: TypeScriptGenerator, name: string, arguments: seq[Type],
    genericPrinting: GenericPrinting): Document =
  ## Prints a type of the Gleam prelude. If there is no built-in TypeScript
  ## equivalent, the type is prefixed with "_." and the prelude is imported.
  case name
  of "Nil": undefinedDocument
  of "Int", "Float": numberDocument
  of "UtfCodepoint":
    self.preludeUsed = true
    underscoreDotUtfCodepointDocument
  of "String": stringDocument
  of "Bool": booleanDocument
  of "BitArray":
    self.preludeUsed = true
    underscoreDotBitArrayDocument
  of "List", "Result":
    self.preludeUsed = true
    var printed: seq[Document]
    for argument in arguments: printed.add self.doPrint(argument, genericPrinting)
    docvec(if name == "List": underscoreDotListDocument else: underscoreDotResultDocument,
      wrapGenericArguments(printed))
  else:
    # Getting here should mean we either forgot a built-in type or there is a
    # compiler error
    raise newException(Defect, name & " is not a built-in type.")

proc printTypeApp(self: TypeScriptGenerator, name: string, arguments: seq[Type],
    module: string, genericPrinting: GenericPrinting): Document =
  ## Prints a programmer-defined named type.
  let name = tsSafeTypeName(name) & "$"
  let nameDoc =
    if module == self.module.name: name.toDoc
    # If type comes from a separate module, use that module's name as a
    # TypeScript namespace prefix
    else: docvec(self.moduleName(module), dotDocument, name)
  if arguments.len == 0:
    return nameDoc
  # If the type takes arguments, pass them in as TypeScript generics
  var printed: seq[Document]
  for argument in arguments: printed.add self.doPrint(argument, genericPrinting)
  docvec(nameDoc, wrapGenericArguments(printed))

proc printFn(self: TypeScriptGenerator, arguments: seq[Type], returns: Type,
    genericPrinting: GenericPrinting): Document =
  ## Prints the TypeScript type of an anonymous function.
  var printed: seq[Document]
  for idx, argument in arguments:
    printed.add docvec(xDocument, idx, colonSpaceDocument,
      self.doPrint(argument, genericPrinting))
  docvec(wrapArguments(printed), spaceEqualRightArrowSpaceDocument,
    self.doPrint(returns, genericPrinting))

proc doPrint(self: TypeScriptGenerator, t: Type, genericPrinting: GenericPrinting): Document =
  case t.kind
  of tpVar: self.printVar(t.vVar.typ, genericPrinting)
  of tpNamed:
    if isPreludeModule(t.vNamed.module):
      self.printPreludeType(t.vNamed.name, t.vNamed.arguments, genericPrinting)
    else:
      self.printTypeApp(t.vNamed.name, t.vNamed.arguments, t.vNamed.module, genericPrinting)
  of tpFn: self.printFn(t.vFn.arguments, t.vFn.returns, genericPrinting)
  of tpTuple:
    var printed: seq[Document]
    for element in t.vTuple.elements: printed.add self.doPrint(element, genericPrinting)
    tsTuple(printed)

proc doPrintForceGenericParam(self: TypeScriptGenerator, t: Type): Document =
  self.doPrint(t, alwaysGeneric)

proc printType(self: TypeScriptGenerator, t: Type): Document =
  ## Converts a Gleam type into a TypeScript type string.
  self.doPrint(t, asAny)

proc printTypeWithGenericUsages(self: TypeScriptGenerator, t: Type,
    genericUsages: Table[uint64, uint64]): Document =
  self.doPrint(t, fromUsage(genericUsages))

# -- Imports ------------------------------------------------------------------

proc importPath(self: TypeScriptGenerator, package, module: string): string =
  ## Where to import an external module from.
  if package == self.module.typeInfo.package or package.len == 0:
    # Same package
    if self.currentModuleNameSegmentsCount == 1: "./" & module & ".d.mts"
    else: "../".repeat(self.currentModuleNameSegmentsCount - 1) & module & ".d.mts"
  else:
    # Different package
    "../".repeat(self.currentModuleNameSegmentsCount) & package & "/" & module & ".d.mts"

proc registerImport(self: TypeScriptGenerator, imports: var Imports, package, module: string) =
  ## Registers an import of an external module. Module names are prefixed with
  ## "$" to prevent clashes with other Gleam names used in this module.
  let path = self.importPath(package, module)
  imports.registerModule(path, [self.moduleName(module)], [])

proc collectImportsForType(self: TypeScriptGenerator, t: Type, imports: var Imports) =
  ## Recurses through a type and the types it references, registering their
  ## imports.
  case t.kind
  of tpNamed:
    let isPrelude = t.vNamed.module == "gleam" and t.vNamed.package.len == 0
    let isCurrentModule = t.vNamed.module == self.module.name
    if not isPrelude and not isCurrentModule:
      self.registerImport(imports, t.vNamed.package, t.vNamed.module)
    for argument in t.vNamed.arguments: self.collectImportsForType(argument, imports)
  of tpFn:
    for argument in t.vFn.arguments: self.collectImportsForType(argument, imports)
    self.collectImportsForType(t.vFn.returns, imports)
  of tpTuple:
    for element in t.vTuple.elements: self.collectImportsForType(element, imports)
  of tpVar:
    if t.vVar.typ.kind == tvLink:
      self.collectImportsForType(t.vVar.typ.vLink.typ, imports)

proc collectImports(self: TypeScriptGenerator): Imports =
  var imports = newImports()
  # Collect the aliases first, so the definitions can look them up.
  for imp in self.module.definitions.imports:
    if imp.asName.isSome and imp.asName.get[0].kind == anVariable:
      self.aliasedModuleNames[imp.module] = imp.asName.get[0].vVariable
  for function in self.module.definitions.functions:
    for argument in function.arguments:
      self.collectImportsForType(argument.typ, imports)
    self.collectImportsForType(function.returnType, imports)
  for typeAlias in self.module.definitions.typeAliases:
    self.collectImportsForType(typeAlias.typ, imports)
  for customType in self.module.definitions.customTypes:
    for t in customType.typedParameters:
      self.collectImportsForType(t, imports)
    for constructor in customType.constructors:
      for argument in constructor.arguments:
        self.collectImportsForType(argument.typ, imports)
  for constant in self.module.definitions.constants:
    self.collectImportsForType(constant.typ, imports)
  imports

# -- Definitions --------------------------------------------------------------

proc typeAlias(self: TypeScriptGenerator, typeAlias: TypedTypeAlias): Option[Document] =
  if not typeAlias.publicity.isImportable:
    return none(Document)
  some docvec(exportTypeSpaceDocument, tsSafeTypeName(typeAlias.alias),
    spaceEqualSpaceDocument, self.printType(typeAlias.typ), semicolonDocument)

proc variantClassDefinition(self: TypeScriptGenerator,
    constructor: TypedRecordConstructor, publicity: Publicity): Document =
  let head = docvec(
    if publicity.isPublic: exportSpaceDocument else: declareSpaceDocument,
    classSpaceDocument,
    nameWithGenerics(maybeEscapeIdentifier(constructor.name).toDoc,
      constructor.argumentTypes),
    spaceExtendsUnderscoreCustomTypeDocument)
  if constructor.arguments.len == 0:
    return head.append(closeCurlyDocument)
  var parameters: seq[Document]
  for i, argument in constructor.arguments:
    let name =
      if argument.label.isSome: maybeEscapeIdentifier(argument.label.get[1])
      else: "argument$" & $i
    parameters.add docvec(name, colonSpaceDocument,
      self.doPrintForceGenericParam(argument.typ))
  var fields: seq[Document]
  for i, argument in constructor.arguments:
    let name =
      if argument.label.isSome: maybeEscapeProperty(argument.label.get[1])
      else: $i
    fields.add docvec(deprecatedMultilineCommentDocument, lineDocument, name,
      colonSpaceDocument, self.doPrintForceGenericParam(argument.typ), semicolonDocument)
  let classBody = docvec(
    lineDocument,
    deprecatedMultilineCommentDocument,
    lineDocument,
    # First add the constructor
    constructorDocument,
    wrapArguments(parameters),
    semicolonDocument,
    lineDocument,
    # Then add each field to the class
    join(fields, lineDocument)).nest(INDENT)
  docvec(head, classBody, lineDocument, "}")

proc variantConstructorDefinition(self: TypeScriptGenerator,
    constructor: TypedRecordConstructor, typeName: string,
    typeNameWithGenerics: Document, typeParameters: seq[Type]): Document =
  var arguments: seq[Document]
  for index, parameter in constructor.arguments:
    let name =
      if parameter.label.isSome: maybeEscapeIdentifier(parameter.label.get[1])
      else: "$" & $index
    arguments.add docvec(name, colonSpaceDocument,
      self.doPrintForceGenericParam(parameter.typ))
  let functionName = (typeName & "$" & constructor.name).toDoc
  let hasArguments = arguments.len > 0
  docvec(
    exportFunctionSpaceDocument,
    nameWithGenerics(functionName, typeParameters),
    openParenDocument,
    docvec(emptyBreakDocument, join(arguments, commaBreakDocument)).nest(INDENT),
    if hasArguments: trailingCommaBreakDocument else: emptyBreakDocument,
    closeParenColonSpaceDocument,
    typeNameWithGenerics,
    semicolonDocument).group

proc variantCheckDefinition(self: TypeScriptGenerator,
    constructor: TypedRecordConstructor, typeName: string,
    typeParameters: seq[Type]): Document =
  let variantName = constructor.name
  let functionName = (typeName & "$is" & variantName).toDoc
  let typeNameDollarDocument = docvec(typeName, dollarDocument)
  var document = docvec(
    exportFunctionSpaceDocument,
    nameWithGenerics(functionName, typeParameters),
    openParenDocument,
    docvec(emptyBreakDocument, valueColonSpaceAnyDocument).nest(INDENT),
    trailingCommaBreakDocument,
    closeParenColonSpaceValueIsSpaceDocument,
    typeNameDollarDocument)
  if typeParameters.len > 0:
    for i in 0 ..< typeParameters.len:
      if i == 0: document = document.append(ltIntUnknownDocument)
      else: document = document.append(commaSpaceUnknownDocument)
    document = document.append(gtIntDocument)
  document = document.append(semicolonDocument)
  document = document.group
  let overload =
    if typeParameters.len > 0:
      docvec(
        exportFunctionSpaceDocument,
        nameWithGenerics(functionName, typeParameters),
        openParenDocument,
        valueColonSpaceDocument,
        nameWithGenerics(typeNameDollarDocument, typeParameters),
        closeParenColonSpaceValueIsSpaceDocument,
        nameWithGenerics(variantName.toDoc, constructor.argumentTypes),
        semicolonDocument,
        lineDocument)
    else:
      emptyDocument
  overload.append(document)

proc accessorDefinition(self: TypeScriptGenerator, prefix: Document, functionName: string,
    typeNameWithGenerics: Document, typeParameters: seq[Type], t: Type): Document =
  ## The shape shared by every field getter. The prefix is inside the group:
  ## a line there ends the measure of whether the group fits, as upstream.
  docvec(
    prefix,
    exportFunctionSpaceDocument,
    nameWithGenerics(functionName.toDoc, typeParameters),
    openParenDocument,
    docvec(emptyBreakDocument, valueColonSpaceDocument, typeNameWithGenerics).nest(INDENT),
    trailingCommaBreakDocument,
    closeParenColonSpaceDocument,
    self.doPrintForceGenericParam(t),
    semicolonDocument).group

proc variantFieldsDefinition(self: TypeScriptGenerator,
    constructor: TypedRecordConstructor, typeName: string,
    typeNameWithGenerics: Document, typeParameters: seq[Type]): Document =
  var functions: seq[Document]
  for index, argument in constructor.arguments:
    # Always generate the accessor for the value at this index, so that adding
    # a label to a record isn't a breaking change.
    functions.add self.accessorDefinition(lineDocument,
      typeName & "$" & constructor.name & "$" & $index,
      typeNameWithGenerics, typeParameters, argument.typ)
    # If the argument is labelled, also generate a getter for the label.
    if argument.label.isSome:
      functions.add self.accessorDefinition(lineDocument,
        typeName & "$" & constructor.name & "$" & argument.label.get[1],
        typeNameWithGenerics, typeParameters, argument.typ)
  concat(functions)

proc sharedCustomTypeFields(self: TypeScriptGenerator, typeName: string,
    typeNameWithGenerics: Document, typeParameters: seq[Type],
    sharedAccessors: Table[string, RecordAccessor]): Document =
  var fields: seq[string]
  for field in sharedAccessors.keys: fields.add field
  var accessors: seq[Document]
  for field in fields.sorted:
    accessors.add self.accessorDefinition(emptyDocument, typeName & "$" & field, typeNameWithGenerics,
      typeParameters, sharedAccessors[field].typ)
  join(accessors, lineDocument)

proc variantDefinition(self: TypeScriptGenerator, constructor: TypedRecordConstructor,
    publicity: Publicity, typeName: string, typeNameWithGenerics: Document,
    typeParameters: seq[Type]): Document =
  self.preludeUsed = true
  let classDefinition = self.variantClassDefinition(constructor, publicity)
  # If the custom type is private or opaque, we don't need to generate API
  # functions for it.
  if publicity.isPrivate:
    return classDefinition
  let constructorDefinition = self.variantConstructorDefinition(constructor, typeName,
    typeNameWithGenerics, typeParameters)
  let variantCheckDefinition = self.variantCheckDefinition(constructor, typeName,
    typeParameters)
  let fieldsDefinition = self.variantFieldsDefinition(constructor, typeName,
    typeNameWithGenerics, typeParameters)
  docvec(classDefinition, lineDocument, constructorDefinition, lineDocument,
    variantCheckDefinition, fieldsDefinition)

proc customTypeDefinition(self: TypeScriptGenerator, customType: TypedCustomType,
    imports: var Imports): Option[seq[Document]] =
  ## A custom type: a class per constructor, and a union type of them. The type
  ## gets a "$" so that it cannot clash with a constructor of the same name.
  let name = customType.name
  let constructors = customType.constructors
  let typedParameters = customType.typedParameters
  # Constructors for opaque and private types are not exported
  let constructorPublicity =
    if customType.publicity.isPrivate or customType.opaque: Publicity(kind: pbPrivate)
    else: Publicity(kind: pbPublic)
  let typeName = nameWithGenerics((name & "$").toDoc, typedParameters)
  var definitions: seq[Document]
  for constructor in constructors:
    definitions.add self.variantDefinition(constructor, constructorPublicity, name,
      typeName, typedParameters)
  var definition: Document
  if constructors.len == 0:
    if customType.externalJavascript.isSome:
      let (module, externalName, _) = customType.externalJavascript.get
      let member = Member(name: externalName, alias: some((name & "$").toDoc))
      imports.registerExport(name & "$")
      imports.registerModule(module, [], [member])
      return some(newSeq[Document]())
    definition = anyDocument
  else:
    var names: seq[Document]
    for constructor in constructors:
      names.add nameWithGenerics(maybeEscapeIdentifier(constructor.name).toDoc,
        constructor.argumentTypes)
    definition = join(names, breakDoc("| ", " | "))
  let head =
    if customType.publicity.isPrivate: typeSpaceDocument
    else: exportTypeSpaceDocument
  definitions.add docvec(head, typeName, spaceEqualSpaceDocument, definition,
    semicolonDocument)
  # Generate getters for fields shared between variants
  if name in self.module.typeInfo.accessors:
    template accessorsMap: untyped = self.module.typeInfo.accessors[name]  # no copy
    if accessorsMap.sharedAccessors.len > 0 and
        # Don't bother generating shared getters when there's only one variant,
        # since the specific accessors can always be uses instead.
        constructors.len != 1 and
        # Only generate accessors for the API if the constructors are public
        constructorPublicity.isPublic:
      definitions.add self.sharedCustomTypeFields(name, typeName, typedParameters,
        accessorsMap.sharedAccessors)
  some(definitions)

proc moduleConstant(self: TypeScriptGenerator, constant: TypedModuleConstant): Option[Document] =
  if not constant.publicity.isImportable:
    return none(Document)
  some docvec(exportConstSpaceDocument, maybeEscapeIdentifier(constant.name),
    colonSpaceDocument, self.printType(constant.value[].typ), semicolonDocument)

proc moduleFunction(self: TypeScriptGenerator, function: TypedFunction): Option[Document] =
  if function.name.isNone or not function.publicity.isImportable:
    return none(Document)
  let name = function.name.get[1]
  var types = @[function.returnType]
  for argument in function.arguments: types.add argument.typ
  let genericUsages = collectGenericUsages(initTable[uint64, uint64](), types)
  var genericNames: seq[Document]
  for id in genericUsages.sortedKeys:
    if genericUsages[id] > 1: genericNames.add idToTypeVar(id)
  var arguments: seq[Document]
  for i, argument in function.arguments:
    let argumentName = argument.getVariableName
    let printed = self.printTypeWithGenericUsages(argument.typ, genericUsages)
    if argumentName.isNone:
      arguments.add docvec(xDocument, i, colonSpaceDocument, printed)
    else:
      arguments.add docvec(maybeEscapeIdentifier(argumentName.get), colonSpaceDocument,
        printed)
  some docvec(
    exportFunctionSpaceDocument,
    maybeEscapeIdentifier(name),
    if genericNames.len == 0: emptyDocument else: wrapGenericArguments(genericNames),
    wrapArguments(arguments),
    colonSpaceDocument,
    self.printTypeWithGenericUsages(function.returnType, genericUsages),
    semicolonDocument)

proc definitions(self: TypeScriptGenerator, imports: var Imports): seq[Document] =
  for customType in self.module.definitions.customTypes:
    let documents = self.customTypeDefinition(customType, imports)
    if documents.isSome: result.add documents.get
  for typeAlias in self.module.definitions.typeAliases:
    let document = self.typeAlias(typeAlias)
    if document.isSome: result.add document.get
  for constant in self.module.definitions.constants:
    let document = self.moduleConstant(constant)
    if document.isSome: result.add document.get
  for function in self.module.definitions.functions:
    let document = self.moduleFunction(function)
    if document.isSome: result.add document.get

proc compile(self: TypeScriptGenerator): Document =
  var imports = self.collectImports()
  let statements = self.definitions(imports)
  let noStatements = statements.len == 0
  # Two lines between each statement
  let joined = join(statements, twoLinesDocument)
  # Put it all together
  if self.preludeUsed:
    let path = self.importPath(self.module.typeInfo.package, PRELUDE_MODULE_NAME)
    imports.registerModule(path, ["_"], [])
  if imports.isEmpty and noStatements:
    docvec(exportSpaceOpenCloseCurlyDocument, lineDocument)
  elif imports.isEmpty:
    joined.append(lineDocument)
  elif noStatements:
    imports.intoDoc(jtTypeScriptDeclarations)
  else:
    docvec(imports.intoDoc(jtTypeScriptDeclarations), lineDocument, joined, lineDocument)

proc tsDeclaration*(module: TypedModule): string =
  ## The TypeScript declaration file (`.d.mts`) of a module.
  newTypeScriptGenerator(module).compile().toPrettyString(80)
