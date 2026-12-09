## port-part-of: language-server/src/engine.rs
## port-part-of: language-server/src/lib.rs
## (hover, go to definition and go to type definition, with the functions they use)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# language-server/src/engine.rs and `src_span_to_lsp_range` of
# language-server/src/lib.rs.

## The answers of the language server that start from the node under the
## cursor (`located.nim`): hover, go to definition, go to type definition.
##
## Upstream's `LanguageServerEngine` owns a whole project compiler. Until the
## package compiler is ported, `LspProject` stands in for the part these
## answers read: the typed modules by name, their interfaces, and the set of
## packages that come from Hex.

import std/[algorithm, options, sequtils, sets, strutils, tables]
import ../[ast, located, rust_enum, src_span, typ]

import ../typ/[error, module_interface, type_printer]
import ./[code_action, completer, lib, reference, rename, signature_help]
export code_action, completer, lib, rename, signature_help

type
  Hover* = object
    ## `lsp_types::Hover`. Every hover of the engine is Markdown, written as one
    ## string (a `MarkedString::String` or a `MarkupContent`).
    contents*: string
    range*: Option[Range]
    markup*: bool
      ## Written as `MarkupContent` (Markdown) instead of a `MarkedString`.

  Location* = object
    ## `lsp_types::Location`. `path` is the module's path in the project, the
    ## part of the URI after `file:///`.
    path*: string
    range*: Range

  LspProject* = object
    modules*: Table[string, LspModule] ## Every compiled module with source.
    sharedImportableModules*: ImportableModules
      ## The compiler's, shared as upstream reads the compiler's: read it as
      ## `importableModules`.
    hexDeps*: HashSet[string]
    packageName*: string ## The root package's name.
    dependencies*: HashSet[string] ## The root package's direct dependencies.
    devDependencies*: HashSet[string]
    errors*: Table[string, seq[Error]]
      ## The type errors of each module that failed in the last compile
      ## (upstream the compile's `Error::Type`).
    sources*: Table[string, ModuleSourceInformation]
      ## Upstream `LspProjectCompiler::sources`: where every module of the
      ## project and its dependencies is, and its line numbers.

template importableModules*(self: LspProject): Table[string, ModuleInterface] =
  self.sharedImportableModules[]

func markdown(contents: string, location: SrcSpan, lineNumbers: LineNumbers): Hover =
  Hover(contents: contents, range: some(srcSpanToLspRange(location, lineNumbers)))

func docOf(documentation: Option[(int, string)]): string =
  if documentation.isSome: documentation.get[1] else: ""

# -- The engine's answers ---------------------------------------------------------

func nodeAtPosition(self: LspProject, module: string, position: Position):
    Option[(Located, LspModule)] =
  ## Upstream also returns the module's `LineNumbers`: here they are the
  ## module's own (`m.lineNumbers`), read in place by the caller, as a copy of
  ## them for each request cost more than the request.
  if module notin self.modules: return
  let m = self.modules[module]
  let byteIndex = m.lineNumbers.byteIndex(position)
  let node = m.ast.findNode(byteIndex)
  if node.isNone: return
  some((node.get, m))

func definitionLocationToLspLocation(self: LspProject, lineNumbers: LineNumbers,
                                     current: LspModule,
                                     location: DefinitionLocation): Option[Location] =
  if location.module.isNone:
    return some(Location(path: current.path,
                         range: srcSpanToLspRange(location.span, lineNumbers)))
  let name = location.module.get
  if name notin self.sources: return
  let module = self.sources[name]
  some(Location(path: module.path, range: srcSpanToLspRange(location.span, module.lineNumbers)))

func gotoDefinition*(self: LspProject, module: string, position: Position): Option[Location] =
  let found = self.nodeAtPosition(module, position)
  if found.isNone: return
  let (node, m) = found.get
  template lineNumbers: untyped = m.lineNumbers  # read in place
  let location = node.definitionLocation(self.importableModules)
  if location.isNone: return
  self.definitionLocationToLspLocation(lineNumbers, m, location.get)

func gotoTypeDefinition*(self: LspProject, module: string, position: Position): seq[Location] =
  let found = self.nodeAtPosition(module, position)
  if found.isNone: return
  let (node, m) = found.get
  template lineNumbers: untyped = m.lineNumbers  # read in place
  let locations = node.typeDefinitionLocations(self.importableModules)
  if locations.isNone: return
  for location in locations.get:
    let lsp = self.definitionLocationToLspLocation(lineNumbers, m, location)
    if lsp.isSome: result.add lsp.get

# -- Hover ----------------------------------------------------------------------

proc hoverForPattern(pattern: TypedPattern, lineNumbers: LineNumbers, module: LspModule): Hover =
  let documentation = pattern.getDocumentation.get("")
  var printer = newPrinter(module.ast.names)
  let typ = printer.printType(pattern.typ)
  markdown("```gleam\n" & typ & "\n```\n" & documentation, pattern.location, lineNumbers)

func getFunctionType(fun: TypedFunction): Type =
  fnType(fun.arguments.mapIt(it.typ), fun.returnType)

proc hoverForFunctionHead(fun: TypedFunction, lineNumbers: LineNumbers, module: LspModule): Hover =
  var printer = newPrinter(module.ast.names)
  let formattedType = printer.printType(getFunctionType(fun))
  markdown("```gleam\n" & formattedType & "\n```\n" & docOf(fun.documentation),
           fun.location, lineNumbers)

proc hoverForFunctionArgument(argument: TypedArg, lineNumbers: LineNumbers,
                              module: LspModule): Hover =
  var printer = newPrinter(module.ast.names)
  markdown("```gleam\n" & printer.printType(argument.typ) & "\n```", argument.location, lineNumbers)

proc hoverForAnnotation(location: SrcSpan, annotationType: Type,
                        typeConstructor: Option[TypeConstructor], lineNumbers: LineNumbers,
                        module: LspModule): Hover =
  let documentation =
    if typeConstructor.isSome: typeConstructor.get.documentation.get("") else: ""
  # If a user is hovering an annotation, it's not very useful to show the
  # local representation of that type, since that's probably what they see
  # in the source code anyway. So here, we print the raw type,
  # which is probably more helpful.
  var printer = newPrinter(module.ast.names)
  let typ = printer.printTypeWithoutAliases(annotationType)
  markdown("```gleam\n" & typ & "\n```\n" & documentation, location, lineNumbers)

proc hoverForLabel(location: SrcSpan, typ: Type, documentation: Option[string],
                   lineNumbers: LineNumbers, module: LspModule): Hover =
  var printer = newPrinter(module.ast.names)
  let printed = printer.printType(typ)
  let contents =
    if documentation.isSome: "```gleam\n" & printed & "\n```\n" & documentation.get
    else: "```gleam\n" & printed & "\n```"
  markdown(contents, location, lineNumbers)

proc hoverForModuleConstant(constant: TypedModuleConstant, lineNumbers: LineNumbers,
                            module: LspModule): Hover =
  var printer = newPrinter(module.ast.names)
  let typ = printer.printType(constant.typ)
  markdown("```gleam\n" & typ & "\n```\n" & docOf(constant.documentation),
           constant.location, lineNumbers)

proc hoverForConstant(constant: TypedConstant, lineNumbers: LineNumbers, module: LspModule): Hover =
  var printer = newPrinter(module.ast.names)
  markdown("```gleam\n" & printer.printType(constant.typ) & "\n```", constant.location, lineNumbers)

proc hoverForClauseGuard(guard: TypedClauseGuard, lineNumbers: LineNumbers,
                         module: LspModule): Hover =
  var printer = newPrinter(module.ast.names)
  markdown("```gleam\n" & printer.printType(guard.typ) & "\n```", guard.location, lineNumbers)

proc hoverForStringPrefixPatternVariable(location: SrcSpan, lineNumbers: LineNumbers,
                                         module: LspModule): Hover =
  var printer = newPrinter(module.ast.names)
  markdown("```gleam\n" & printer.printType(stringType()) & "\n```", location, lineNumbers)

func formatHexdocsLinkSection(packageName, moduleName: string, name: Option[string]): string =
  let packageName = packageName.replace('_', '-')
  let link =
    if name.isSome: "https://" & packageName & ".hexdocs.pm/" & moduleName & ".html#" & name.get
    else: "https://" & packageName & ".hexdocs.pm/" & moduleName & ".html"
  "\nView on [HexDocs](" & link & ")"

func getHexdocsLinkSection(moduleName, name: string, ast: TypedModule,
                           hexDeps: HashSet[string]): Option[string] =
  for i in ast.definitions.imports:
    if i.module == moduleName and i.package in hexDeps:
      return some(formatHexdocsLinkSection(i.package, moduleName, some(name)))

func getExprQualifiedName(expression: TypedExpr): Option[(string, string)] =
  case expression.kind
  of teVar:
    let v = expression.vVar
    if not v.constructor.publicity.isImportable: return
    case v.constructor.variant.kind
    of vcModuleFn: some((v.constructor.variant.vModuleFn.module, v.name))
    of vcModuleConstant: some((v.constructor.variant.vModuleConstant.module, v.name))
    else: none((string, string))
  of teModuleSelect:
    some((expression.vModuleSelect.moduleName, expression.vModuleSelect.label))
  else: none((string, string))

proc hoverForExpression(expression: TypedExpr, position: ExpressionPosition,
                        lineNumbers: LineNumbers, module: LspModule,
                        hexDeps: HashSet[string]): Hover =
  let documentation = expression.getDocumentation.get("")
  var linkSection = ""
  let qualified = getExprQualifiedName(expression)
  if qualified.isSome:
    linkSection = getHexdocsLinkSection(qualified.get[0], qualified.get[1], module.ast,
                                        hexDeps).get("")

  # Show the type of the hovered node to the user
  var printer = newPrinter(module.ast.names)
  let typ = printer.printType(expression.typ)

  # If the expression is a record update and there's record fields that are
  # begin implicitly updated, then we want to list them in the hover.
  var unchangedRecordUpdateFields = ""
  if position.kind == epUpdatedRecord and
      position.vUpdatedRecord.unchangedRecordFields.len > 0:
    var lines: seq[string]
    for (label, t) in position.vUpdatedRecord.unchangedRecordFields:
      lines.add "- `" & label & ": " & printer.printType(t) & "`"
    unchangedRecordUpdateFields = "Unchanged record fields:\n" & lines.join("\n")

  let description = [documentation, unchangedRecordUpdateFields, linkSection]
    .filterIt(it.len > 0).join("\n\n")
  markdown("```gleam\n" & typ & "\n```\n" & description, expression.location, lineNumbers)

proc hoverForImportedValue(value: ValueConstructor, location: SrcSpan,
                           lineNumbers: LineNumbers,
                           hexModuleImportedFrom: Option[ModuleInterface], name: string,
                           module: LspModule): Hover =
  let documentation = value.getDocumentation.get("")
  let linkSection =
    if hexModuleImportedFrom.isSome:
      formatHexdocsLinkSection(hexModuleImportedFrom.get.package,
                               hexModuleImportedFrom.get.name, some(name))
    else: ""
  # Show the type of the hovered node to the user
  var printer = newPrinter(module.ast.names)
  let typ = printer.printType(value.typ)
  markdown("```gleam\n" & typ & "\n```\n" & documentation & linkSection, location, lineNumbers)

func hoverForModule(module: ModuleInterface, location: SrcSpan, lineNumbers: LineNumbers,
                    hexDeps: HashSet[string]): Hover =
  let documentation = module.documentation.join("\n")
  let linkSection =
    if module.package in hexDeps: formatHexdocsLinkSection(module.package, module.name,
                                                           none(string))
    else: ""
  markdown("```gleam\n" & module.name & "\n```\n" & documentation & "\n" & linkSection,
           location, lineNumbers)

func hoverForCustomType(typ: TypedCustomType, lineNumbers: LineNumbers): Hover =
  markdown("```gleam\n" & typ.name & "\n```\n" & docOf(typ.documentation),
           typ.fullLocation, lineNumbers)

proc hoverForConstructor(constructor: TypedRecordConstructor, lineNumbers: LineNumbers,
                         module: LspModule): Hover =
  var printer = newPrinter(module.ast.names)
  var arguments: seq[string]
  for argument in constructor.arguments:
    if argument.label.isSome:
      arguments.add argument.label.get[1] & ": " & printer.printType(argument.typ)
    else:
      arguments.add printer.printType(argument.typ)
  let constructorDoc =
    if arguments.len == 0: constructor.name
    else: constructor.name & "(" & arguments.join(", ") & ")"
  markdown("```gleam\n" & constructorDoc & "\n```\n" & docOf(constructor.documentation),
           constructor.location, lineNumbers)

proc hover*(self: LspProject, moduleName: string, position: Position): Option[Hover] =
  let found = self.nodeAtPosition(moduleName, position)
  if found.isNone: return
  let (node, module) = found.get
  template lines: untyped = module.lineNumbers  # read in place

  case node.kind
  of loStatement: none(Hover) # TODO: hover for statement
  of loModuleFunction: some(hoverForFunctionHead(node.vModuleFunction[], lines, module))
  of loModuleConstant: some(hoverForModuleConstant(node.vModuleConstant[], lines, module))
  of loConstant: some(hoverForConstant(node.vConstant[], lines, module))
  of loModuleImport:
    let i = node.vModuleImport
    if i.module notin self.importableModules: return
    some(hoverForModule(self.importableModules[i.module], i.location, lines, self.hexDeps))
  of loModuleCustomType: some(hoverForCustomType(node.vModuleCustomType[], lines))
  of loModuleTypeAlias: none(Hover)
  of loVariantConstructorDefinition:
    some(hoverForConstructor(node.vVariantConstructorDefinition[], lines, module))
  of loUnqualifiedImport:
    let i = node.vUnqualifiedImport
    if i.module notin self.importableModules: return
    template moduleInterface: untyped = self.importableModules[i.module]  # no copy
    if i.isType:
      if i.name notin moduleInterface.types: return
      let constructor = moduleInterface.types[i.name]
      some(hoverForAnnotation(i.location, constructor.typ, some(constructor), lines, module))
    else:
      if i.name notin moduleInterface.values: return
      let m =
        if moduleInterface.package in self.hexDeps: some(moduleInterface)
        else: none(ModuleInterface)
      some(hoverForImportedValue(moduleInterface.values[i.name], i.location, lines, m,
                                 i.name, module))
  of loPattern: some(hoverForPattern(node.vPattern[], lines, module))
  of loPatternSpread:
    let spread = node.vPatternSpread
    var printer = newPrinter(module.ast.names)
    let unused = spread.pattern[].unusedArguments.get(PatternUnusedArguments())
    let positional = unused.positional.mapIt("- `" & printer.printType(it) & "`").join("\n")
    let labelled = unused.labelled.mapIt("- `" & it[0] & ": " & printer.printType(it[1]) & "`")
      .join("\n")
    let content =
      if positional.len == 0 and labelled.len > 0:
        "Unused labelled fields:\n" & labelled
      elif positional.len > 0 and labelled.len == 0:
        "Unused positional fields:\n" & positional
      else:
        "Unused positional fields:\n" & positional & "\n\nUnused labelled fields:\n" & labelled
    var hover = markdown(content, spread.spreadLocation, lines)
    hover.markup = true
    some(hover)
  of loStringPrefixPatternPrefixAlias:
    let alias = node.vStringPrefixPatternPrefixAlias
    let nameLocation = initSrcSpan(alias.nameStartPosition, alias.location.stop)
    some(hoverForStringPrefixPatternVariable(nameLocation, lines, module))
  of loStringPrefixPatternSuffix:
    some(hoverForStringPrefixPatternVariable(node.vStringPrefixPatternSuffix.location, lines,
                                             module))
  of loExpression:
    some(hoverForExpression(node.vExpression.expression[], node.vExpression.position, lines,
                            module, self.hexDeps))
  of loArg: some(hoverForFunctionArgument(node.vArg[], lines, module))
  of loFunctionBody: none(Hover)
  of loAnnotation:
    let a = node.vAnnotation
    let typeConstructor = typeConstructorFromModules(self.importableModules, a.typ)
    some(hoverForAnnotation(a.ast[].location, a.typ, typeConstructor, lines, module))
  of loLabel:
    some(hoverForLabel(node.vLabel.location, node.vLabel.fieldType, none(string), lines, module))
  of loRecordLabelDefinition:
    let l = node.vRecordLabelDefinition
    some(hoverForLabel(l.location, l.fieldType, none(string), lines, module))
  of loRecordLabelUsage:
    let l = node.vRecordLabelUsage
    some(hoverForLabel(l.location, l.fieldType, none(string), lines, module))
  of loFunctionLabelDefinition:
    let l = node.vFunctionLabelDefinition
    some(hoverForLabel(l.location, l.fieldType, none(string), lines, module))
  of loFunctionLabelUsage:
    let l = node.vFunctionLabelUsage
    some(hoverForLabel(l.location, l.fieldType, none(string), lines, module))
  of loRecordAccessLabel:
    let l = node.vRecordAccessLabel
    some(hoverForLabel(l.location, l.fieldType, l.documentation, lines, module))
  of loModuleName:
    let m = node.vModuleName
    if m.moduleName notin self.importableModules: return
    some(hoverForModule(self.importableModules[m.moduleName], m.location, lines, self.hexDeps))
  of loClauseGuard: some(hoverForClauseGuard(node.vClauseGuard[], lines, module))
  of loTypeVariable: none(Hover)

# -- References and document highlight ----------------------------------------------

type FindReferencesSearchScope* = enum
  fsAllModules
  fsCurrentModule


func toLocation(location: SpanLocation): Location =
  Location(path: location.path, range: srcSpanToLspRange(location.span, location.lineNumbers))

proc findReferencesInScope*(self: LspProject, moduleName: string, position: Position,
                            searchScope: FindReferencesSearchScope): Option[seq[Location]] =
  let found = self.nodeAtPosition(moduleName, position)
  if found.isNone: return
  let (node, sourceModule) = found.get
  template lines: untyped = sourceModule.lineNumbers  # read in place
  let byteIndex = lines.byteIndex(position)
  let referenced = referenceForAstNode(node, sourceModule.name)
  if referenced.isNone: return
  let r = referenced.get

  proc inModule(locations: proc (module: ModuleInterface,
                                 source: ModuleSourceInformation): seq[SpanLocation]):
      Option[seq[Location]] =
    if sourceModule.name notin self.importableModules: return
    let source = ModuleSourceInformation(path: sourceModule.path, lineNumbers: lines)
    some(locations(self.importableModules[sourceModule.name], source).map(toLocation))

  case r.kind
  of rfLocalVariable:
    let v = r.vLocalVariable
    if not v.location.contains(byteIndex): return
    if v.origin.isSome and v.origin.get.syntax.kind == vsGenerated: return
    let variableReferences = newFindVariableReferences(v.definitionLocation, v.name)
      .findInModule(sourceModule.ast)
    var referenceLocations = @[Location(path: sourceModule.path,
                                        range: srcSpanToLspRange(v.definitionLocation, lines))]
    for reference in variableReferences.sortedReferences:
      referenceLocations.add Location(path: sourceModule.path,
                                      range: srcSpanToLspRange(reference.location, lines))
    some(referenceLocations)
  of rfModuleValue:
    let v = r.vModuleValue
    if not v.location.contains(byteIndex): return
    case searchScope
    of fsAllModules:
      some(findModuleReferences(v.module, v.name, self.importableModules, self.sources,
                                laValue).map(toLocation))
    of fsCurrentModule:
      inModule(proc (m: ModuleInterface, s: ModuleSourceInformation): seq[SpanLocation] =
        findModuleReferencesInModule(v.module, v.name, m, s, laValue))
  of rfModuleType:
    let t = r.vModuleType
    case searchScope
    of fsAllModules:
      some(findModuleReferences(t.module, t.name, self.importableModules, self.sources,
                                laType).map(toLocation))
    of fsCurrentModule:
      inModule(proc (m: ModuleInterface, s: ModuleSourceInformation): seq[SpanLocation] =
        findModuleReferencesInModule(t.module, t.name, m, s, laType))
  of rfLabel:
    let l = r.vLabel
    case searchScope
    of fsAllModules:
      some(findLabelReferences(l.owner, l.label, self.importableModules, self.sources)
        .map(toLocation))
    of fsCurrentModule:
      inModule(proc (m: ModuleInterface, s: ModuleSourceInformation): seq[SpanLocation] =
        findLabelReferencesInModule(l.owner, l.label, m, s))
  of rfModuleName, rfTypeVariable: none(seq[Location])

proc findReferences*(self: LspProject, moduleName: string,
                     position: Position): Option[seq[Location]] =
  self.findReferencesInScope(moduleName, position, fsAllModules)

proc documentHighlight*(self: LspProject, moduleName: string,
                        position: Position): Option[seq[Range]] =
  let references = self.findReferencesInScope(moduleName, position, fsCurrentModule)
  if references.isNone: return
  some(references.get.mapIt(it.range))

# -- Signature help ---------------------------------------------------------------

proc signatureHelp*(self: LspProject, moduleName: string,
                    position: Position): Option[SignatureHelp] =
  let found = self.nodeAtPosition(moduleName, position)
  if found.isNone: return
  let (node, module) = found.get
  case node.kind
  of loExpression: forExpression(node.vExpression.expression[], module.ast)
  else: none(SignatureHelp)

# -- Rename --------------------------------------------------------------------------

func isSamePackage(self: LspProject, currentModule: LspModule, moduleName: string): bool =
  # We can't rename values from other packages if we are not aliasing an unqualified import.
  if moduleName notin self.importableModules: return false
  self.importableModules[moduleName].package == currentModule.ast.typeInfo.package

proc prepareRename*(self: LspProject, moduleName: string, position: Position): Option[Range] =
  ## Upstream answers a `PrepareRenameResult::Range`.
  let found = self.nodeAtPosition(moduleName, position)
  if found.isNone: return
  let (node, currentModule) = found.get
  template lines: untyped = currentModule.lineNumbers  # read in place
  let byteIndex = lines.byteIndex(position)
  let referenced = referenceForAstNode(node, currentModule.name)
  if referenced.isNone: return
  let r = referenced.get
  template success(location: SrcSpan): Option[Range] = some(srcSpanToLspRange(location, currentModule.lineNumbers))

  case r.kind
  of rfLocalVariable:
    let v = r.vLocalVariable
    if not v.location.contains(byteIndex): return
    if v.origin.isNone: return success(v.location)
    let syntax = v.origin.get.syntax
    case syntax.kind
    of vsGenerated: none(Range)
    of vsVariable:
      success(initSrcSpan(v.location.start, v.location.start + syntax.vVariable.len))
    of vsLabelShorthand:
      success(initSrcSpan(v.location.start, v.location.start + syntax.vLabelShorthand.len))
    of vsAssignmentPattern: success(v.location)
  of rfModuleValue, rfModuleType:
    let (module, location, nameStart, targetKind) =
      if r.kind == rfModuleValue:
        (r.vModuleValue.module, r.vModuleValue.location, r.vModuleValue.nameStart,
         r.vModuleValue.targetKind)
      else:
        (r.vModuleType.module, r.vModuleType.location, r.vModuleType.nameStart,
         r.vModuleType.targetKind)
    if not location.contains(byteIndex): return
    # We can't rename types or values from other packages if we are not aliasing an unqualified import.
    let renameAllowed =
      case targetKind
      of rtQualified: self.isSamePackage(currentModule, module)
      of rtUnqualified, rtDefinition: true
    # The location field is sometimes larger than the location of the
    # actual name: in `import m.{type Wibble as Wobble}`, location covers
    # `type Wibble as Wobble` but the name is just `Wobble`. In every case
    # the name is at the very end of the location span.
    if renameAllowed: success(initSrcSpan(nameStart, location.stop)) else: none(Range)
  of rfModuleName:
    let m = r.vModuleName
    # Since the location contains the full module name (e.g. `wibble/wobble/woo`),
    # we just want to include the last segment so we get a rename of the string
    # `woo`, as that's the being referenced in module access expressions.
    success(initSrcSpan(m.location.stop - m.moduleAlias.len, m.location.stop))
  of rfTypeVariable: success(r.vTypeVariable.location)
  of rfLabel:
    # For a label written using the shorthand syntax the location spans the
    # whole `label:`, so we trim it down to just the label.
    let l = r.vLabel
    if not self.isSamePackage(currentModule, l.owner.module): return
    success(initSrcSpan(l.location.start, l.location.start + l.label.len))

proc rename*(self: LspProject, moduleName: string, position: Position,
             newName: string): RenameResult =
  let found = self.nodeAtPosition(moduleName, position)
  if found.isNone: return RenameOutcome(kind: roNoRenames).intoResult
  let (node, module) = found.get
  template lines: untyped = module.lineNumbers  # read in place
  let referenced = referenceForAstNode(node, module.name)
  if referenced.isNone: return RenameOutcome(kind: roNoRenames).intoResult
  let r = referenced.get
  let path = module.path

  case r.kind
  of rfLocalVariable:
    let v = r.vLocalVariable
    var renameKind = vrVariable
    if v.origin.isSome:
      case v.origin.get.syntax.kind
      of vsGenerated: return RenameOutcome(kind: roNoRenames).intoResult
      of vsLabelShorthand: renameKind = vrLabelShorthand
      of vsAssignmentPattern, vsVariable: discard
    renameLocalVariable(module, lines, path, newName, v.definitionLocation, v.name,
                        renameKind).intoResult
  of rfModuleValue:
    let v = r.vModuleValue
    renameModuleEntity(path, newName, module, self.importableModules, self.sources,
      Renamed(moduleName: v.module, name: v.name, nameKind: v.nameKind,
              targetKind: v.targetKind, layer: laValue)).intoResult
  of rfModuleType:
    let t = r.vModuleType
    renameModuleEntity(path, newName, module, self.importableModules, self.sources,
      Renamed(moduleName: t.module, name: t.name, nameKind: nmType,
              targetKind: t.targetKind, layer: laType)).intoResult
  of rfModuleName:
    renameModuleAlias(module, lines, path, newName, r.vModuleName.moduleName).intoResult
  of rfTypeVariable:
    let t = r.vTypeVariable
    renameTypeVariable(module, lines, path, newName, t.location, t.name).intoResult
  of rfLabel:
    let l = r.vLabel
    renameLabel(newName, l.owner, l.label, self.importableModules, self.sources).intoResult

proc renameFiles*(self: LspProject, renames: seq[(string, string)]): WorkspaceEdit =
  ## Triggers after the renaming of one or more `.gleam` files, updating any
  ## imports to those modules. Here a rename is given by the module names.
  for (oldName, newName) in renames:
    renameModuleOccurrences(oldName, newName, self.importableModules, self.sources,
                            result.changes)

# -- Completion ------------------------------------------------------------------------

proc completion*(self: LspProject, moduleName: string, position: Position,
                 src: string): Option[seq[CompletionItem]] =
  ## Upstream `LanguageServerEngine::completion`. `src` is the buffer, which
  ## may differ from the code of the last compiled module.
  if moduleName notin self.modules: return
  let module = self.modules[moduleName]
  var completer = newCompleter(src, position, CompletionProject(
    importableModules: self.importableModules, packageName: self.packageName,
    dependencies: self.dependencies, devDependencies: self.devDependencies), module)
  let byteIndex = completer.moduleLineNumbers.byteIndex(position)

  # No completions inside a comment.
  if module.extra.isWithinComment(byteIndex): return

  # An import being written is handled apart from the rest.
  let imports = completer.importCompletions()
  if imports.isSome: return imports

  let found = module.ast.findNode(byteIndex)
  if found.isNone: return
  let node = found.get

  case node.kind
  of loPatternSpread, loPattern, loStringPrefixPatternPrefixAlias,
     loStringPrefixPatternSuffix: none(seq[CompletionItem])
  of loExpression:
    template expression: untyped = node.vExpression.expression[]  # read in place
    template position: untyped = node.vExpression.position
    case expression.kind
    # No completions while typing inside a string.
    of teString: none(seq[CompletionItem])
    of teCall:
      some(completer.completionValues() &
           completer.completionLabels(expression.vCall.fun[], expression.vCall.arguments))
    of teRecordUpdate:
      some(completer.completionValues() &
           completer.completionLabels(expression.vRecordUpdate.constructor[],
                                      expression.vRecordUpdate.arguments))
    of teRecordAccess:
      completer.expectedType = some(expression.vRecordAccess.typ)
      some(completer.completionValues() &
           completer.completionFieldAccessors(expression.vRecordAccess.record[].typ))
    else:
      if position.kind == epArgumentOrLabel:
        let p = position.vArgumentOrLabel
        some(completer.completionValues() &
             completer.completionLabels(p.calledFunction[], p.functionArguments[]))
      elif position.kind == epExpression and expression.kind == teFn:
        # Inside a function's body the expected type is not the function's.
        some(completer.completionValues())
      else:
        completer.expectedType = some(expression.typ)
        some(completer.completionValues())
  of loConstant:
    if node.vConstant.kind == coString: none(seq[CompletionItem])
    else: some(completer.completionValues())
  of loModuleFunction: some(completer.completionTypes())
  of loStatement, loFunctionBody: some(completer.completionValues())
  of loModuleTypeAlias, loModuleCustomType, loVariantConstructorDefinition:
    some(completer.completionTypes())
  of loModuleImport:
    # Unqualified values, when the import completions found nothing.
    let name = node.vModuleImport.module
    if name notin self.importableModules: none(seq[CompletionItem])
    else: some(completer.unqualifiedCompletionsFromModule(self.importableModules[name], true))
  of loModuleConstant: some(completer.completionValues())
  of loUnqualifiedImport, loArg: none(seq[CompletionItem])
  of loAnnotation: some(completer.completionTypes())
  of loLabel, loRecordLabelDefinition, loRecordLabelUsage, loFunctionLabelDefinition,
     loFunctionLabelUsage: none(seq[CompletionItem])
  of loRecordAccessLabel:
    let r = node.vRecordAccessLabel
    completer.expectedType = some(r.fieldType)
    some(completer.completionValues() & completer.completionFieldAccessors(r.recordType))
  of loModuleName:
    if node.vModuleName.layer == laType: some(completer.completionTypes())
    else: some(completer.completionValues())
  of loClauseGuard: some(completer.completionValues())
  of loTypeVariable: none(seq[CompletionItem])

# -- Code actions ----------------------------------------------------------------------

proc codeActions*(self: LspProject, moduleName: string, range: Range): Option[seq[CodeAction]] =
  ## Upstream `LanguageServerEngine::code_actions`, with the actions ported so
  ## far, in upstream's order.
  if moduleName notin self.modules: return
  let module = self.modules[moduleName]
  let lines = initLineNumbers(module.code)
  let params = CodeActionParams(path: module.path, range: range)
  var actions: seq[CodeAction]

  actions.add removeUnusedImports(module, lines, params)
  codeActionFixNames(module, lines, params, self.errors.getOrDefault(module.name), actions)
  codeActionImportModule(module, lines, params, self.errors.getOrDefault(module.name), actions)
  codeActionGenerateType(module, lines, params,
                         self.errors.getOrDefault(module.name), actions)
  codeActionAddMissingPatterns(module, lines, params,
                               self.errors.getOrDefault(module.name), actions)
  actions.add removeUnreachableCaseClauses(module, lines, params)
  actions.add removeRedundantRecordUpdate(module, lines, params)
  actions.add collapseNestedCase(module, lines, params)
  actions.add fixBinaryOperation(module, lines, params)
  actions.add fixTruncatedBitArraySegment(module, lines, params)
  actions.add removePrivateOpaque(module, lines, params)
  actions.add addMissingTypeParameter(module, lines, params)
  codeActionUnusedValues(module, lines, params, actions)
  codeActionConvertQualifiedConstructorToUnqualified(module, self.importableModules, lines,
                                                     params, actions)
  codeActionConvertUnqualifiedConstructorToQualified(module, lines, params, actions)
  codeActionInexhaustiveLetToCase(module, lines, params,
                                  self.errors.getOrDefault(module.name), actions)
  actions.add mergeCaseBranches(module, lines, params)
  actions.add letAssertToCase(module, lines, params)
  actions.add redundantTupleInCaseSubject(module, lines, params)
  actions.add fillInMissingLabelledArgs(module, lines, params)
  actions.add useLabelShorthandSyntax(module, lines, params)
  actions.add convertFromUse(module, lines, params)
  actions.add removeEchos(module, lines, params)
  actions.add convertToUse(module, lines, params)
  actions.add expandFunctionCapture(module, lines, params)
  actions.add fillUnusedFields(module, lines, params)
  actions.add interpolateString(module, lines, params)
  actions.add extractVariable(module, lines, params)
  actions.add extractConstant(module, lines, params)
  actions.add generateFunction(module, self.modules, self.packageName, lines, params)
  actions.add generateVariant(module, self.modules, self.packageName, lines, params)
  actions.add convertToPipe(module, lines, params)
  actions.add convertToFunctionCall(module, lines, params)
  actions.add patternMatchOnValue(module, lines, params, self.importableModules)
  actions.add addOmittedLabels(module, lines, params)
  actions.add inlineVariable(module, lines, params)
  actions.add wrapInBlock(module, lines, params)
  actions.add removeBlock(module, lines, params)
  actions.add extractFunction(module, lines, params)
  generateDynamicDecoder(module, lines, params, self.modules, self.importableModules,
                         self.dependencies, self.devDependencies, actions)
  actions.add wrapInAnonymousFunction(module, lines, params)
  actions.add unwrapAnonymousFunction(module, lines, params)
  generateJsonEncoder(module, lines, params, self.dependencies, self.devDependencies, actions)
  addAnnotations(module, lines, params, actions)
  actions.add annotateTopLevelDefinitions(module, lines, params)
  actions.add replaceUnderscoreWithType(module, lines, params)
  actions.add createUnknownModule(module, self.importableModules, lines, params,
                                  self.errors.getOrDefault(module.name))
  actions.add discardUnusedVariable(module, lines, params)
  codeActionFixDeprecatedPipe(module, lines, params, actions)
  actions.add convertBetweenDocAndRegularComment(module, lines, params)
  actions.add convertIntToDifferentBase(module, lines, params)

  # Preferred actions first, then quick fixes before refactors (a stable sort).
  proc key(action: CodeAction): (int, int) =
    let preferred = if action.isPreferred == some(true): 0 else: 1
    let kind =
      if action.kind.isNone: 7
      else:
        case action.kind.get
        of cakQuickFix: 1
        of cakRefactor, cakRefactorExtract, cakRefactorInline, cakRefactorRewrite: 2
    (preferred, kind)
  actions.sort(proc (a, b: CodeAction): int = cmp(key(a), key(b)))
  if actions.len > 0: some(actions) else: none(seq[CodeAction])

# -- Document symbols and folding ranges -------------------------------------------

type
  SymbolKind* = enum
    ## `lsp_types::SymbolKind`, the ones the engine uses (named as Rust debugs them).
    skClass = "Class", skField = "Field", skConstructor = "Constructor",
    skFunction = "Function", skConstant = "Constant", skEnumMember = "EnumMember"

  DocumentSymbol* = object
    ## `lsp_types::DocumentSymbol`.
    name*: string
    detail*: Option[string]
    kind*: SymbolKind
    deprecatedTag*: bool ## `tags`: `Some([Deprecated])` or `None`.
    range*: Range
    selectionRange*: Range
    children*: Option[seq[DocumentSymbol]]

  FoldingRangeKind* = enum
    frNone = "none", frImports = "imports", frComment = "comment"

  FoldingRange* = object
    ## `lsp_types::FoldingRange`, the fields the engine sets.
    startLine*: int
    endLine*: int
    kind*: FoldingRangeKind

func getDocMarkerPosition(contentPos: int): int =
  ## A doc comment's content starts after its `///`.
  max(contentPos - 3, 0)

func startWithDoc(documentation: Option[(int, string)], start: int): int =
  if documentation.isSome: getDocMarkerPosition(documentation.get[0]) else: start

proc customTypeSymbol(customType: TypedCustomType, lines: LineNumbers,
                      module: LspModule): DocumentSymbol =
  var constructors: seq[DocumentSymbol]
  for constructor in customType.constructors:
    # Labelled arguments are fields.
    var arguments: seq[DocumentSymbol]
    for argument in constructor.arguments:
      if argument.label.isNone: continue
      let span = initSrcSpan(startWithDoc(argument.doc, argument.location.start),
                             argument.location.stop)
      var printer = newPrinter(module.ast.names)
      arguments.add DocumentSymbol(name: argument.label.get[1],
        detail: some(printer.printType(argument.typ)), kind: skField,
        range: srcSpanToLspRange(span, lines),
        selectionRange: srcSpanToLspRange(argument.label.get[0], lines))
    let span = initSrcSpan(startWithDoc(constructor.documentation, constructor.location.start),
                           constructor.location.stop)
    constructors.add DocumentSymbol(name: constructor.name,
      kind: (if constructor.arguments.len == 0: skEnumMember else: skConstructor),
      deprecatedTag: constructor.deprecation.isDeprecated,
      range: srcSpanToLspRange(span, lines),
      selectionRange: srcSpanToLspRange(constructor.nameLocation, lines),
      children: (if arguments.len == 0: none(seq[DocumentSymbol]) else: some(arguments)))
  # From the documentation to the end of the constructors.
  let span = initSrcSpan(startWithDoc(customType.documentation, customType.location.start),
                         customType.endPosition)
  DocumentSymbol(name: customType.name, kind: skClass,
    deprecatedTag: customType.deprecation.isDeprecated,
    range: srcSpanToLspRange(span, lines),
    selectionRange: srcSpanToLspRange(customType.nameLocation, lines),
    children: (if constructors.len == 0: none(seq[DocumentSymbol]) else: some(constructors)))

proc documentSymbol*(self: LspProject, moduleName: string): seq[DocumentSymbol] =
  ## Upstream `LanguageServerEngine::document_symbol`: functions, type aliases,
  ## custom types and constants, each spanning its documentation too.
  if moduleName notin self.modules: return
  let module = self.modules[moduleName]
  let lines = initLineNumbers(module.code)
  for function in module.ast.definitions.functions:
    let span = initSrcSpan(startWithDoc(function.documentation, function.location.start),
                           function.endPosition)
    var printer = newPrinter(module.ast.names)
    result.add DocumentSymbol(name: function.name.get[1],
      detail: some(printer.printType(getFunctionType(function))), kind: skFunction,
      deprecatedTag: function.deprecation.isDeprecated,
      range: srcSpanToLspRange(span, lines),
      selectionRange: srcSpanToLspRange(function.name.get[0], lines))
  for alias in module.ast.definitions.typeAliases:
    let span = initSrcSpan(startWithDoc(alias.documentation, alias.location.start),
                           alias.location.stop)
    # The type the alias stands for, not the alias itself.
    var printer = newPrinter(module.ast.names)
    result.add DocumentSymbol(name: alias.alias,
      detail: some(printer.printTypeWithoutAliases(alias.typ)), kind: skClass,
      deprecatedTag: alias.deprecation.isDeprecated,
      range: srcSpanToLspRange(span, lines),
      selectionRange: srcSpanToLspRange(alias.nameLocation, lines))
  for customType in module.ast.definitions.customTypes:
    result.add customTypeSymbol(customType, lines, module)
  for constant in module.ast.definitions.constants:
    let span = initSrcSpan(startWithDoc(constant.documentation, constant.location.start),
                           constant.value[].location.stop)
    var printer = newPrinter(module.ast.names)
    result.add DocumentSymbol(name: constant.name,
      detail: some(printer.printType(constant.typ)), kind: skConstant,
      deprecatedTag: constant.deprecation.isDeprecated,
      range: srcSpanToLspRange(span, lines),
      selectionRange: srcSpanToLspRange(constant.nameLocation, lines))

func lineOf(at: int, lines: LineNumbers): int =
  srcSpanToLspRange(initSrcSpan(at, at), lines).start.line

func importFoldingSpans(imports: seq[TypedImport], code: string,
                        lines: LineNumbers): seq[SrcSpan] =
  ## Runs of two or more imports with nothing but single newlines between.
  if imports.len == 0: return
  var previousLine = lineOf(imports[0].location.start, lines)
  var currentStart = imports[0].location.start
  var currentEnd = imports[0].location.stop
  var currentLen = 1
  for i in 1 ..< imports.len:
    let location = imports[i].location
    let nextLine = lineOf(location.start, lines)
    let separated = nextLine > previousLine + 1
    var codeBetween = false
    for c in code[currentEnd ..< location.start]:
      if c notin Whitespace: codeBetween = true
    if separated or codeBetween:
      if currentLen > 1: result.add initSrcSpan(currentStart, currentEnd)
      currentStart = location.start
      currentEnd = location.stop
      currentLen = 1
    else:
      currentEnd = location.stop
      inc currentLen
    previousLine = nextLine
  if currentLen > 1: result.add initSrcSpan(currentStart, currentEnd)

func commentFoldingSpans(comments: seq[SrcSpan], code: string, lines: LineNumbers,
                         prefix: string): seq[SrcSpan] =
  ## Runs of comment lines, from the comment marker to the end of the line.
  if comments.len == 0: return
  var parts: seq[(int, int, int)]
  for span in comments:
    let line = srcSpanToLspRange(span, lines).start.line
    let start = if line < lines.lineStarts.len: lines.lineStarts[line] else: 0
    let stop = if line + 1 < lines.lineStarts.len: max(lines.lineStarts[line + 1] - 1, 0)
               else: lines.length
    # From the marker, so that code before it on the line is not folded.
    let found = code[start ..< stop].find(prefix)
    parts.add (start + max(found, 0), line, stop)
  var (currentStart, currentLine, currentEnd) = parts[0]
  var currentLen = 1
  for i in 1 ..< parts.len:
    let (start, line, stop) = parts[i]
    let separated = line > currentLine + 1
    var codeBetween = false
    if currentEnd < start:
      for c in code[currentEnd ..< start]:
        if c notin Whitespace: codeBetween = true
    if separated or codeBetween:
      if currentLen > 1: result.add initSrcSpan(currentStart, currentEnd)
      currentStart = start
      currentEnd = stop
      currentLen = 1
    else:
      currentEnd = stop
      inc currentLen
    currentLine = line
  if currentLen > 1: result.add initSrcSpan(currentStart, currentEnd)

proc foldingRange*(self: LspProject, moduleName: string): seq[FoldingRange] =
  ## Upstream `LanguageServerEngine::folding_range`.
  if moduleName notin self.modules: return
  let module = self.modules[moduleName]
  let lines = initLineNumbers(module.code)
  proc add(ranges: var seq[FoldingRange], span: SrcSpan, kind: FoldingRangeKind) =
    let range = srcSpanToLspRange(span, lines)
    # Only what spans more than one line folds.
    if range.start.line < range.stop.line:
      ranges.add FoldingRange(startLine: range.start.line, endLine: range.stop.line, kind: kind)
  let definitions = module.ast.definitions
  for span in importFoldingSpans(definitions.imports, module.code, lines):
    result.add(span, frImports)
  for t in definitions.customTypes: result.add(t.fullLocation, frNone)
  for c in definitions.constants:
    result.add(initSrcSpan(c.location.start, c.value[].location.stop), frNone)
  for a in definitions.typeAliases: result.add(a.location, frNone)
  for f in definitions.functions:
    if f.bodyStart.isSome: result.add(initSrcSpan(f.bodyStart.get, f.endPosition), frNone)
  for span in commentFoldingSpans(module.extra.docComments, module.code, lines, "///"):
    result.add(span, frComment)
  for span in commentFoldingSpans(module.extra.moduleComments, module.code, lines, "////"):
    result.add(span, frComment)
  for span in commentFoldingSpans(module.extra.comments, module.code, lines, "//"):
    result.add(span, frComment)
  # Rust's `sort_by_key` is stable.
  result.sort(proc (a, b: FoldingRange): int = cmp(a.startLine, b.startLine))

# -- The engine with its compiler (`LanguageServerEngine`) ---------------------------

from ../error as crateerror import nil
import ../[build, config, manifest, paths, warning]
import ../build/project_compiler
from std/os import relativePath, isAbsolute
import ./[compiler, feedback, files, progress]
export compiler, feedback

type
  Response*[T] = object
    ## `Response<T>`: the result of a request, the warnings the compile it
    ## caused emitted, and which modules it compiled.
    isOk*: bool
    value*: T
    error*: crateerror.Error ## when not `isOk`
    warnings*: seq[warning.Warning]
    compilation*: Compilation

  LanguageServerEngine* = ref object
    paths*: ProjectPaths
    compiler*: LspProjectCompiler
      ## A compiler for the project that supports repeat compilation of the root
      ## package.
      ## In the event the project config changes this will need to be
      ## discarded and reloaded to handle any changes to dependencies.
    modulesCompiledSinceLastFeedback: seq[string]
    compiledSinceLastFeedback: bool
    error*: Option[crateerror.Error]
    progressReporter: ProgressReporter
      ## Used to publish progress notifications to the client without waiting for
      ## the usual request-response loop.
    hexDeps*: HashSet[string]
      ## Used to know if to show the "View on HexDocs" link
      ## when hovering on an imported value
    view: LspProject
      ## What the answers read (`project`), made once per compile: making it
      ## copies the typed modules, too slow to do for every request.
    viewIsFresh: bool

proc newLanguageServerEngine*(config: PackageConfig, progressReporter: ProgressReporter,
                              io: FileSystemProxy, paths: ProjectPaths): LanguageServerEngine =
  ## Raises `CompileFailure`.
  let inner = LanguageServerIO(io.inner)
  let locker = inner.makeLocker(paths, config.target)

  # Download dependencies to ensure they are up-to-date for this new
  # configuration and new instance of the compiler
  progressReporter.dependencyDownloadingStarted()
  var manifest: Manifest
  var failure: ref crateerror.CompileFailure
  try: manifest = inner.downloadDependencies(paths)
  except crateerror.CompileFailure as e: failure = e
  progressReporter.dependencyDownloadingFinished()

  # NOTE: This must come after the progress reporter has finished!
  if failure != nil: raise failure

  let compiler = newLspProjectCompiler(manifest, config, paths, io, locker)

  var hexDeps: HashSet[string]
  for name, package in compiler.projectCompiler.packages:
    if package.source.kind == mpsHex:
      hexDeps.incl name

  LanguageServerEngine(modulesCompiledSinceLastFeedback: @[], compiledSinceLastFeedback: false,
    progressReporter: progressReporter, compiler: compiler, paths: paths,
    error: none(crateerror.Error), hexDeps: hexDeps)

proc compile(self: LanguageServerEngine): Option[crateerror.Error] =
  ## Compile the project if we are in one. Otherwise do nothing. Returns the
  ## error, if any.
  self.compiledSinceLastFeedback = true

  self.progressReporter.compilationStarted()
  let outcome = self.compiler.compile()
  self.progressReporter.compilationFinished()

  # Register which modules have changed, and return the error, if present.
  result = case outcome.kind
    of ocOk:
      self.modulesCompiledSinceLastFeedback.add outcome.vOk
      none(crateerror.Error)
    of ocPartialFailure:
      self.modulesCompiledSinceLastFeedback.add outcome.partial
      some(outcome.errors)
    of ocTotalFailure: some(outcome.vTotalFailure)

  self.error = result
  self.viewIsFresh = false

proc takeWarnings(self: LanguageServerEngine): seq[warning.Warning] = self.compiler.takeWarnings()

proc respond*[T](self: LanguageServerEngine, error: Option[crateerror.Error], value: T): Response[T] =
  ## `respond`, after its handler ran: the handler's result, then the
  ## warnings and what was compiled since the last response.
  let warnings = self.takeWarnings()
  # TODO: test. Ensure hover doesn't report as compiled
  let compilation =
    if self.compiledSinceLastFeedback:
      let modules = move self.modulesCompiledSinceLastFeedback
      self.modulesCompiledSinceLastFeedback = @[]
      self.compiledSinceLastFeedback = false
      compiled(modules)
    else:
      notCompiled()
  if error.isSome:
    Response[T](isOk: false, error: error.get, warnings: warnings, compilation: compilation)
  else:
    Response[T](isOk: true, value: value, warnings: warnings, compilation: compilation)

proc compilePlease*(self: LanguageServerEngine): Response[Unit] =
  let error = self.compile()
  self.respond(error, Unit())

proc relativeToRoot(self: LanguageServerEngine, path: string): string =
  ## A path of the project as the answers write it: relative to the root, the
  ## part of a URI after the root.
  if path.isAbsolute: relativePath(path, self.paths.root) else: path

proc buildView(self: LanguageServerEngine): LspProject =
  ## What the answers of the engine read, taken from the compiler: the modules
  ## of the root package, where every module is, the interfaces, and the
  ## type errors of the last compile (upstream these are fields of the
  ## engine and of its `LspProjectCompiler`).
  let compiler = self.compiler.projectCompiler
  let package = compiler.config.name
  for name, module in self.compiler.modules:
    result.modules[name] = LspModule(name: name, build: module,
      path: self.relativeToRoot(module.inputPath), package: package, origin: module.origin,
      lineNumbers: self.compiler.sources[name].lineNumbers)
  for name, source in self.compiler.sources:
    result.sources[name] = ModuleSourceInformation(path: self.relativeToRoot(source.path),
                                                   lineNumbers: source.lineNumbers)
  result.sharedImportableModules = compiler.getImportableModules()
  result.hexDeps = self.hexDeps
  result.packageName = package
  for name in compiler.config.dependencies.keys: result.dependencies.incl name
  for name in compiler.config.devDependencies.keys: result.devDependencies.incl name
  if self.error.isSome and self.error.get.kind == crateerror.ekType:
    for name, failed in self.error.get.vType.failedModules:
      result.errors[name] = failed.errors

proc project*(self: LanguageServerEngine): lent LspProject =
  ## `buildView`, made again only after a compile.
  if not self.viewIsFresh:
    self.view = self.buildView()
    self.viewIsFresh = true
  self.view

proc moduleNameForPath*(self: LanguageServerEngine, path: string): Option[string] =
  ## `module_name_for_uri`: the module a file of the project holds, from its
  ## path under the root (the directory `src`, `test` or `dev` left out).
  let root = self.paths.root
  var rest: string
  if root == "/": rest = path.strip(leading = true, trailing = false, chars = {'/'})
  elif path.startsWith(root & "/"): rest = path[root.len + 1 .. ^1]
  elif path == root: rest = ""
  else: return none(string)
  let components = rest.split('/').filterIt(it.len > 0)
  if components.len <= 1: return none(string)
  let name = components[1 .. ^1].join("/")
  if not name.endsWith(".gleam"): return none(string)
  some(name[0 ..< name.len - ".gleam".len])
