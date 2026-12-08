## port-of: language-server/src/completer.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2024 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), language-server/src/completer.rs.

## Completion: the values, types, labels, fields, keywords and modules that
## can be written where the cursor is.
##
## How this differs from the Rust:
##
## - Upstream's `Completer` reads the project compiler; here it gets the parts
##   it reads (`CompletionProject`): the importable modules, the root
##   package's name and its dependencies.
## - A `CompletionItem` holds only the fields completion sets. The label
##   details hold only a description, as upstream's do.

import std/[options, sets, strutils, tables]
import ../[ast, rust_enum, src_span, typ]
import ../parse/literals
import ../typ/[module_interface, prelude, pretty]
import ../ast/visit
import ./[edits, lib]

type
  CompletionItemKind* = enum
    ## `lsp_types::CompletionItemKind`, the ones completion uses.
    cikVariable = "Variable"
    cikConstant = "Constant"
    cikFunction = "Function"
    cikEnumMember = "EnumMember"
    cikConstructor = "Constructor"
    cikClass = "Class"
    cikModule = "Module"
    cikField = "Field"
    cikKeyword = "Keyword"

  CompletionItem* = object
    ## `lsp_types::CompletionItem`, the fields completion sets.
    label*: string
    kind*: Option[CompletionItemKind]
    detail*: Option[string]
    description*: Option[string] ## `label_details.description`.
    documentation*: Option[string] ## Markdown.
    sortText*: Option[string]
    textEdit*: Option[TextEdit]
    additionalTextEdits*: Option[seq[TextEdit]]

  CompletionProject* = object
    ## The parts of upstream's `LspProjectCompiler` the completer reads.
    importableModules*: Table[string, ModuleInterface]
    packageName*: string
    dependencies*: HashSet[string]
    devDependencies*: HashSet[string]

  CompletionKind = enum
    ## The kind/specificity of completion that is being requested.
    ckKeyword ## A language keyword: `todo`, `panic`, `echo`.
    ckLabel ## A label for a function or type definition.
    ckFieldAccessor ## A field of a record.
    ckLocallyDefined ## Values or types defined in the current module.
    ckImportedModule ## Values or types defined in an already imported module.
    ckPrelude ## Types or values defined in the prelude.
    ckImportableModule ## Types defined in a module that has not been imported.

  TypeMatch = enum
    tmMatching
    tmIncompatible
    tmUnknown

  TypeCompletionContext = enum
    tcUnqualifiedImport ## `import wibble.Wib|` becomes `import wibble.{type Wibble}`.
    tcUnqualifiedImportWithinBraces ## `import wibble.{Wib|}` becomes `type Wibble`.
    tcUnqualifiedType ## `Wob|` becomes `Wobble`.
    tcQualifiedType ## `wobble.W|` becomes `wobble.Wobble`.

  ValueCompletionContext = enum
    vcxUnqualifiedImport
    vcxUnqualifiedImportWithinBraces
    vcxUnqualifiedValue
    vcxQualifiedValue

  CursorSurroundings = object
    ## The text around the cursor: in `wibble.w|ob` the surrounding text is
    ## `wibble.wob`, the text before the cursor `wibble.w`, after it `ob`.
    surroundingText: string
    surroundingTextRange: Range
    textBeforeCursor: string
    textBeforeCursorRange: Range ## What is usually replaced with a completion.
    textAfterCursor: string

  Completer* = object
    src: string ## The direct buffer source code.
    srcLineNumbers*: LineNumbers
    cursorPosition: Position
    compiler: CompletionProject
    module: LspModule
    moduleLineNumbers*: LineNumbers
      ## The line numbers of the latest compiled module, which is not
      ## necessarily the buffer if the module does not compile.
    expectedType*: Option[Type]
      ## The expected type of the value being completed, none when completing a
      ## type annotation or a label.

func sortText(kind: CompletionKind, label: string, typeMatch: TypeMatch): string =
  ## More specific kinds of completions are placed before less specific ones.
  let priority = ord(kind)
  case typeMatch
  # Types matching what is expected come first: they are more likely to be
  # what the user wants.
  of tmMatching: "0" & $priority & "_" & label
  of tmIncompatible, tmUnknown: $priority & "_" & label

func selectedModule(self: CursorSurroundings): Option[string] =
  let dot = self.surroundingText.find('.')
  if dot >= 0: some(self.surroundingText[0 ..< dot]) else: none(string)

func toTextEdit(self: CursorSurroundings, newText: string): Option[TextEdit] =
  ## The text edit to obtain a proposed completion. If the completion is a
  ## more complete version of the text around the cursor (`jso|Json` and
  ## `json.Json`), the whole of it is replaced; otherwise only what comes
  ## before the cursor.
  let fits = newText.startsWith(self.textBeforeCursor) and
    newText[self.textBeforeCursor.len .. ^1].endsWith(self.textAfterCursor)
  if fits: some(TextEdit(range: self.surroundingTextRange, newText: newText))
  else: some(TextEdit(range: self.textBeforeCursorRange, newText: newText))

proc newCompleter*(src: string, position: Position, compiler: CompletionProject,
                   module: LspModule): Completer =
  Completer(src: src, srcLineNumbers: initLineNumbers(src), cursorPosition: position,
            compiler: compiler, module: module,
            moduleLineNumbers: initLineNumbers(module.code))

func rootPackageName(self: Completer): string = self.compiler.packageName

func getModuleInterface(self: Completer, name: string): Option[ModuleInterface] =
  if name in self.compiler.importableModules: some(self.compiler.importableModules[name])
  else: none(ModuleInterface)

proc getPhraseSurroundingForCompletion(self: Completer,
                                       validPhraseChar: proc (c: char): bool): CursorSurroundings =
  let cursor = self.srcLineNumbers.byteIndex(self.cursorPosition)
  # The part of the phrase before the cursor: after the last character that
  # is not part of it. A byte of a multi-byte character is never part of it.
  var before = ""
  if cursor <= self.src.len:
    var i = cursor - 1
    while i >= 0 and validPhraseChar(self.src[i]): dec i
    if i >= 0: before = self.src[i + 1 ..< cursor]
  # The part of the phrase after the cursor.
  var after = ""
  if cursor <= self.src.len:
    var i = cursor
    while i < self.src.len and validPhraseChar(self.src[i]): inc i
    if i < self.src.len: after = self.src[cursor ..< i]

  let textBeforeCursorRange = Range(
    start: Position(line: self.cursorPosition.line,
                    character: self.cursorPosition.character - before.len),
    stop: self.cursorPosition)
  let surroundingTextRange = Range(
    start: textBeforeCursorRange.start,
    stop: Position(line: self.cursorPosition.line,
                   character: self.cursorPosition.character + after.len))
  CursorSurroundings(surroundingText: before & after,
                     surroundingTextRange: surroundingTextRange,
                     textBeforeCursor: before,
                     textBeforeCursorRange: textBeforeCursorRange,
                     textAfterCursor: after)

proc getPhraseSurroundingCompletion(self: Completer): CursorSurroundings =
  ## A continuous phrase here is a name or type name that may have a dot in it.
  result = self.getPhraseSurroundingForCompletion(proc (c: char): bool =
    c.isAlphaNumeric or c == '.' or c == '_')
  # In list tails and record updates the phrase would start with `..`, which
  # is neither a module access nor a name: drop the two dots.
  if result.textBeforeCursor.startsWith(".."):
    result.textBeforeCursor = result.textBeforeCursor[2 .. ^1]
    result.textBeforeCursorRange.start.character += 2
    result.surroundingText = result.surroundingText[2 .. ^1]
    result.surroundingTextRange.start.character += 2

proc getPhraseSurroundingCompletionForImport(self: Completer): CursorSurroundings =
  ## For unqualified imports the phrase may hold spaces but no dots, so that
  ## `type MyType` is one phrase.
  self.getPhraseSurroundingForCompletion(proc (c: char): bool =
    c.isAlphaNumeric or c == '_' or c == ' ' or c == '\t')

func isSuggestableImport(self: Completer, publicity: Publicity, deprecation: Deprecation,
                         package: string): bool =
  ## Whether something should be suggested for import, from its publicity and
  ## deprecation.
  if deprecation.isDeprecated: return false
  case publicity.kind
  of pbPrivate: false
  # Internal types are skipped unless defined in the root package.
  of pbInternal: package == self.rootPackageName
  of pbPublic: true

func matchType(expectedType: Option[Type], typ: Type): TypeMatch =
  if expectedType.isNone: return tmUnknown
  let expected = expectedType.get
  # An unbound expected type matches everything, which says nothing.
  if expected.isUnbound: return tmUnknown
  # Functions returning the expected type are likely to be called.
  let fn = typ.fnTypes
  if fn.isSome and expected.sameAs(fn.get[1]): return tmMatching
  if expected.sameAs(typ): tmMatching else: tmIncompatible

proc printType(typ: Type): string =
  var printer = initPrinter()
  printer.prettyPrint(typ, 0)

proc typeCompletion(module: Option[string], name: string, typ: TypeConstructor,
                    cursorSurrounding: CursorSurroundings,
                    context: TypeCompletionContext, priority: CompletionKind): CompletionItem =
  let label = if module.isSome: module.get & "." & name else: name
  let kind = if typ.typ.isVariable: cikVariable else: cikClass
  let completionText =
    case context
    of tcUnqualifiedImport: "{type " & label & "}"
    of tcUnqualifiedImportWithinBraces: "type " & label
    of tcQualifiedType, tcUnqualifiedType: label
  CompletionItem(label: label, kind: some(kind), detail: some("Type"),
                 sortText: some(sortText(priority, label, tmUnknown)),
                 textEdit: cursorSurrounding.toTextEdit(completionText))

proc valueCompletion(self: Completer, moduleQualifier: Option[string], moduleName, name: string,
                     value: ValueConstructor, cursorSurrounding: CursorSurroundings,
                     context: ValueCompletionContext, priority: CompletionKind): CompletionItem =
  let typeMatch = matchType(self.expectedType, value.typ)
  let label = if moduleQualifier.isSome: moduleQualifier.get & "." & name else: name
  let kind =
    case value.variant.kind
    of vcLocalVariable: cikVariable
    of vcModuleConstant: cikConstant
    of vcModuleFn: cikFunction
    of vcRecord: (if value.variant.vRecord.arity == 0: cikEnumMember else: cikConstructor)
  let completionText =
    case context
    of vcxUnqualifiedImport: "{" & label & "}"
    of vcxUnqualifiedImportWithinBraces, vcxQualifiedValue, vcxUnqualifiedValue: label
  CompletionItem(label: label, kind: some(kind), detail: some(printType(value.typ)),
                 description: some(moduleName),
                 documentation: value.getDocumentation,
                 sortText: some(sortText(priority, label, typeMatch)),
                 textEdit: cursorSurrounding.toTextEdit(completionText))

proc fieldCompletion(self: Completer, label: string, typ: Type): CompletionItem =
  let typeMatch = matchType(self.expectedType, typ)
  CompletionItem(label: label, kind: some(cikField), detail: some(printType(typ)),
                 sortText: some(sortText(ckFieldAccessor, label, typeMatch)))

func keywordCompletion(self: Completer, keyword: string,
                       cursorSurrounding: CursorSurroundings): CompletionItem =
  CompletionItem(label: keyword, kind: some(cikKeyword),
                 sortText: some(sortText(ckKeyword, keyword, tmMatching)),
                 textEdit: cursorSurrounding.toTextEdit(keyword))

func addImportToCompletion(item: var CompletionItem, importLocation: Position,
                           moduleFullName: string, insertNewlines: Newlines) =
  item.additionalTextEdits = some(@[getImportEdit(importLocation, moduleFullName, insertNewlines)])

# -- Imports ------------------------------------------------------------------------

proc unqualifiedCompletionsFromModule*(self: Completer, moduleBeingImportedFrom: ModuleInterface,
                                       withinBraces: bool): seq[CompletionItem] =
  ## The completions for unqualified imports from a module.
  let cursorSurroundings = self.getPhraseSurroundingCompletionForImport()

  # Values and types that have already been imported.
  var alreadyImportedTypes, alreadyImportedValues: HashSet[string]
  for `import` in self.module.ast.definitions.imports:
    if `import`.module == moduleBeingImportedFrom.name:
      for unqualified in `import`.unqualifiedTypes: alreadyImportedTypes.incl unqualified.name
      for unqualified in `import`.unqualifiedValues: alreadyImportedValues.incl unqualified.name

  for name, typ in moduleBeingImportedFrom.types:
    if not self.isSuggestableImport(typ.publicity, typ.deprecation,
                                    moduleBeingImportedFrom.package): continue
    if name in alreadyImportedTypes: continue
    result.add typeCompletion(none(string), name, typ, cursorSurroundings,
      if withinBraces: tcUnqualifiedImportWithinBraces else: tcUnqualifiedImport,
      ckImportedModule)

  for name, value in moduleBeingImportedFrom.values:
    if not self.isSuggestableImport(value.publicity, value.deprecation,
                                    moduleBeingImportedFrom.package): continue
    if name in alreadyImportedValues: continue
    result.add self.valueCompletion(none(string), moduleBeingImportedFrom.name, name, value,
      cursorSurroundings,
      if withinBraces: vcxUnqualifiedImportWithinBraces else: vcxUnqualifiedImport,
      ckImportedModule)

proc completableModulesForImport(self: Completer): seq[(string, ModuleInterface)] =
  ## The modules that can be imported and have not been imported yet.
  var directDepPackages = self.compiler.dependencies
  # In tests direct dev dependencies can be imported too.
  if self.module.origin != orSrc:
    directDepPackages.incl self.compiler.devDependencies
  var alreadyImported: HashSet[string]
  for `import` in self.module.ast.definitions.imports: alreadyImported.incl `import`.module

  for name, module in self.compiler.importableModules:
    # You cannot import yourself.
    if name == self.module.name: continue
    # Different origin directories get different import completions.
    let allowed =
      case self.module.origin
      of orSrc: module.origin == orSrc # src/ can import from src/
      of orDev: module.origin != orTest # dev/ can import from src/ or dev/
      of orTest: true # test/ can import from anywhere
    if not allowed: continue
    # Internal modules of other packages can be imported, but it is not
    # recommended.
    if not (module.package == self.rootPackageName or not module.isInternal): continue
    # A module cannot be imported twice.
    if name in alreadyImported: continue
    # Modules of dependencies of dependencies can be imported, but it is not
    # recommended.
    let isRootOrPrelude = module.package == self.rootPackageName or module.package.len == 0
    if not (isRootOrPrelude or module.package in directDepPackages): continue
    result.add (name, module)

proc completeModulesForImport(self: Completer, start, stop: Position): seq[CompletionItem] =
  for (name, _) in self.completableModulesForImport:
    result.add CompletionItem(label: name, kind: some(cikModule),
      textEdit: some(TextEdit(range: Range(start: start, stop: stop), newText: name)))

proc importCompletions*(self: Completer): Option[seq[CompletionItem]] =
  ## If the line being edited is an import, its completions: unqualified
  ## imports after a dot, the modules to import otherwise.
  let startOfLine = self.srcLineNumbers.byteIndex(
    Position(line: self.cursorPosition.line, character: 0))
  let endOfLine = self.srcLineNumbers.byteIndex(
    Position(line: self.cursorPosition.line + 1, character: 0))
  if startOfLine > endOfLine or endOfLine > self.src.len: return
  # Only the line the cursor is on.
  let src = self.src[startOfLine ..< endOfLine]
  if not src.strip(trailing = false).startsWith("import"): return

  let dotIndex = src.find('.')
  if dotIndex >= 0:
    # An unqualified import: the module being imported from.
    if dotIndex < 6: return
    let importingModuleName = src[6 ..< dotIndex].strip
    let importingModule = self.getModuleInterface(importingModuleName)
    if importingModule.isNone: return
    let withinBraces = src[dotIndex + 1 .. ^1].strip(trailing = false).startsWith('{')
    some(self.unqualifiedCompletionsFromModule(importingModule.get, withinBraces))
  else:
    # Where the import completion starts and ends.
    let start = self.srcLineNumbers.lineAndUtf16ColumnNumber(startOfLine)
    let stop = self.srcLineNumbers.lineAndUtf16ColumnNumber(endOfLine - 1)
    some(self.completeModulesForImport(
      Position(line: start.line - 1, character: start.column + 6),
      Position(line: stop.line - 1, character: stop.column - 1)))

# -- Local variables -------------------------------------------------------------------

type LocalCompletion = ref object of Visit
  modName: string
  insertRange: Range
  cursor: int
  completions: OrderedTable[string, CompletionItem]
  expectedType: Option[Type]

proc localValueCompletion(self: LocalCompletion, moduleName, name: string, typ: Type,
                          insertRange: Range): CompletionItem =
  let typeMatch = matchType(self.expectedType, typ)
  CompletionItem(label: name, kind: some(cikVariable), detail: some(printType(typ)),
                 description: some(moduleName),
                 documentation: some("A locally defined variable."),
                 sortText: some(sortText(ckLocallyDefined, name, typeMatch)),
                 textEdit: some(TextEdit(range: insertRange, newText: name)))

proc pushCompletion(self: LocalCompletion, name: string, typ: Type) =
  if name.len == 0 or name.startsWith('_'): return
  # A later variable of the same name shadows the earlier one.
  self.completions.del name
  self.completions[name] = self.localValueCompletion(self.modName, name, typ, self.insertRange)

proc visitFnArguments(self: LocalCompletion, arguments: seq[Arg[Type]]) =
  for argument in arguments:
    let name = argument.getVariableName
    if name.isSome: self.pushCompletion(name.get, argument.typ)

method visitTypedStatement*(self: LocalCompletion, statement: TypedStatement) =
  # Only variables defined before the cursor are suggested.
  if statement.location.start >= self.cursor: return
  procCall Visit(self).visitTypedStatement(statement)

method visitTypedAssignment*(self: LocalCompletion, assignment: TypedAssignment) =
  # With the cursor inside the assignment only the value is visited, so the
  # variables it is defining are not suggested; outside it, only the pattern.
  if assignment.location.contains(self.cursor):
    self.visitTypedExpr(assignment.value)
  else:
    self.visitTypedPattern(assignment.pattern)

method visitTypedExprFn*(self: LocalCompletion, node: TypedExprFn) =
  # After the function's body its variables are out of scope.
  if self.cursor >= node.location.stop: return
  self.visitFnArguments(node.arguments)
  for statement in node.body:
    self.visitTypedStatement(statement)

method visitTypedExprBlock*(self: LocalCompletion, node: TypedExprBlock) =
  # After the block its variables are out of scope.
  if self.cursor >= node.location.stop: return
  procCall Visit(self).visitTypedExprBlock(node)

method visitTypedClause*(self: LocalCompletion, clause: TypedClause) =
  # Code before or after a case clause cannot use its variables.
  if self.cursor < clause.location.start or self.cursor > clause.location.stop: return
  procCall Visit(self).visitTypedClause(clause)

method visitTypedPatternVariable*(self: LocalCompletion, node: PatternVariable[Type]) =
  self.pushCompletion(node.name, node.typ)

method visitTypedPatternDiscard*(self: LocalCompletion, node: PatternDiscard[Type]) =
  self.pushCompletion(node.name, node.typ)

method visitTypedPatternStringPrefix*(self: LocalCompletion, node: PatternStringPrefix) =
  if node.leftSideAssignment.isSome:
    self.pushCompletion(node.leftSideAssignment.get.name, stringType())
  self.pushCompletion(node.rightSideAssignment.name, stringType())

method visitTypedPatternAssign*(self: LocalCompletion, node: PatternAssign[Type]) =
  self.visitTypedPattern(node.pattern[])
  self.pushCompletion(node.name, node.pattern[].typ)

proc fnCompletions(self: LocalCompletion, fun: TypedFunction): seq[CompletionItem] =
  ## The completions for a function's arguments and local variables.
  self.visitFnArguments(fun.arguments)
  for statement in fun.body:
    self.visitTypedStatement(statement)
  for item in self.completions.values: result.add item

# -- Types and values ------------------------------------------------------------------

proc completionTypes*(self: Completer): seq[CompletionItem] =
  ## The completions when the context being edited is a type.
  let cursorSurroundings = self.getPhraseSurroundingCompletion()
  let selectedModule = cursorSurroundings.selectedModule

  # Module and prelude types: not once a module select is being typed.
  if selectedModule.isNone:
    for name, typ in self.module.ast.typeInfo.types:
      result.add typeCompletion(none(string), name, typ, cursorSurroundings,
                                tcUnqualifiedType, ckLocallyDefined)
    for typ in PreludeType:
      let label = typ.name
      result.add CompletionItem(label: label, detail: some("Type"), kind: some(cikClass),
                                sortText: some(sortText(ckPrelude, label, tmUnknown)))

  # Qualified types.
  for `import` in self.module.ast.definitions.imports:
    # The module may not be known yet if it has not compiled in this session.
    let found = self.getModuleInterface(`import`.module)
    if found.isNone: continue
    let module = found.get
    let moduleName = `import`.usedName
    if moduleName.isNone: continue

    for name, typ in module.types:
      if not self.isSuggestableImport(typ.publicity, typ.deprecation, module.package): continue
      # With `mymodule.|` typed, only items of `mymodule`.
      if selectedModule.isSome and moduleName.get != selectedModule.get: continue
      result.add typeCompletion(moduleName, name, typ, cursorSurroundings,
                                tcQualifiedType, ckImportedModule)

    # Unqualified types: not once a module select is being typed.
    if selectedModule.isNone:
      for unqualified in `import`.unqualifiedTypes:
        let typ = module.getImportableType(unqualified.name)
        if typ.isSome:
          result.add typeCompletion(none(string), unqualified.usedName, typ.get,
                                    cursorSurroundings, tcUnqualifiedType, ckImportedModule)

  # Importable modules.
  let firstImportPos = positionOfFirstDefinitionIfImport(self.module.ast.definitions,
                                                         self.srcLineNumbers)
  let firstIsImport = firstImportPos.isSome
  let importLocation = firstImportPos.get(Position())
  let afterImportNewlines = addNewlinesAfterImport(importLocation, firstIsImport,
                                                   self.srcLineNumbers, self.src)
  for (moduleFullName, module) in self.completableModulesForImport:
    # Do not try to import the prelude.
    if moduleFullName == "gleam": continue
    let qualifier = moduleFullName.split('/')[^1]
    if selectedModule.isSome and qualifier != selectedModule.get: continue
    for name, typ in module.types:
      if not self.isSuggestableImport(typ.publicity, typ.deprecation, module.package): continue
      var completion = typeCompletion(some(qualifier), name, typ, cursorSurroundings,
                                      tcQualifiedType, ckImportableModule)
      completion.addImportToCompletion(importLocation, moduleFullName, afterImportNewlines)
      result.add completion

proc completionValues*(self: Completer): seq[CompletionItem] =
  ## The completions when the context being edited is a value.
  let cursorSurroundings = self.getPhraseSurroundingCompletion()
  let selectedModule = cursorSurroundings.selectedModule
  let modName = self.module.name
  let cursor = self.srcLineNumbers.byteIndex(self.cursorPosition)

  # No completions while a number is being typed (some editors ask anyway).
  if parseIntValue(cursorSurroundings.surroundingText).isSome or
      parseLiteralFloat(cursorSurroundings.surroundingText).isSome:
    return

  # Keywords.
  if cursorSurroundings.surroundingText.len > 0:
    for keyword in ["panic", "todo", "echo"]:
      if keyword.startsWith(cursorSurroundings.surroundingText):
        result.add self.keywordCompletion(keyword, cursorSurroundings)

  # Module and prelude values: not once a module select is being typed.
  if selectedModule.isNone:
    # The arguments and local variables of the function the cursor is in.
    for function in self.module.ast.definitions.functions:
      if function.fullLocation.contains(cursor):
        let local = LocalCompletion(modName: modName,
          insertRange: cursorSurroundings.surroundingTextRange, cursor: cursor,
          expectedType: self.expectedType)
        result.add local.fnCompletions(function)
        break

    for name, value in self.module.ast.typeInfo.values:
      # Values of the same module are shown even when internal.
      result.add self.valueCompletion(none(string), modName, name, value, cursorSurroundings,
                                      vcxUnqualifiedValue, ckLocallyDefined)

    proc pushPreludeCompletion(completions: var seq[CompletionItem], label: string,
                               kind: CompletionItemKind, typ: Type) =
      let typeMatch = matchType(self.expectedType, typ)
      if typeMatch == tmIncompatible: return
      completions.add CompletionItem(label: label, detail: some(PRELUDE_MODULE_NAME),
                                     kind: some(kind),
                                     sortText: some(sortText(ckPrelude, label, typeMatch)))

    for typ in PreludeType:
      case typ
      of ptBool:
        result.pushPreludeCompletion("True", cikEnumMember, boolType())
        result.pushPreludeCompletion("False", cikEnumMember, boolType())
      of ptNil:
        result.pushPreludeCompletion("Nil", cikEnumMember, nilType())
      of ptResult:
        result.pushPreludeCompletion("Ok", cikConstructor,
                                     resultType(unboundVar(0), unboundVar(0)))
        result.pushPreludeCompletion("Error", cikConstructor,
                                     resultType(unboundVar(0), unboundVar(0)))
      else: discard

  # Imported modules.
  for `import` in self.module.ast.definitions.imports:
    let found = self.getModuleInterface(`import`.module)
    if found.isNone: continue
    let module = found.get

    # Qualified values.
    for name, value in module.values:
      if not self.isSuggestableImport(value.publicity, value.deprecation, module.package):
        continue
      let usedName = `import`.usedName
      if usedName.isSome:
        if selectedModule.isSome and usedName.get != selectedModule.get: continue
        result.add self.valueCompletion(usedName, modName, name, value, cursorSurroundings,
                                        vcxQualifiedValue, ckImportedModule)

    # Unqualified values: not once a module select is being typed.
    if selectedModule.isNone:
      for unqualified in `import`.unqualifiedValues:
        let value = module.getImportableValue(unqualified.name)
        if value.isSome:
          result.add self.valueCompletion(none(string), modName, unqualified.usedName,
                                          value.get, cursorSurroundings,
                                          vcxUnqualifiedValue, ckImportedModule)

  # Importable modules.
  let firstImportPos = positionOfFirstDefinitionIfImport(self.module.ast.definitions,
                                                         self.srcLineNumbers)
  let firstIsImport = firstImportPos.isSome
  let importLocation = firstImportPos.get(Position())
  let afterImportNewlines = addNewlinesAfterImport(importLocation, firstIsImport,
                                                   self.srcLineNumbers, self.src)
  for (moduleFullName, module) in self.completableModulesForImport:
    if moduleFullName == "gleam": continue
    let qualifier = moduleFullName.split('/')[^1]
    if selectedModule.isSome and qualifier != selectedModule.get: continue
    for name, value in module.values:
      if not self.isSuggestableImport(value.publicity, value.deprecation, module.package):
        continue
      var completion = self.valueCompletion(some(qualifier), moduleFullName, name, value,
                                            cursorSurroundings, vcxQualifiedValue,
                                            ckImportableModule)
      completion.addImportToCompletion(importLocation, moduleFullName, afterImportNewlines)
      result.add completion

# -- Fields and labels -----------------------------------------------------------------

func typeAccessorsFromModules(self: Completer, importableModules: Table[string, ModuleInterface],
                              typ: Type): Option[Table[string, RecordAccessor]] =
  ## The accessors of a type.
  let typ = collapseLinks(typ)
  case typ.kind
  of tpNamed:
    let named = typ.vNamed
    if named.module notin importableModules: return
    template interf: untyped = importableModules[named.module]  # no copy
    if named.name notin interf.accessors: return
    let accessor = interf.accessors[named.name]
    if not (accessor.publicity.isImportable or named.module == self.module.name): return
    some(accessor.accessorsForVariant(named.inferredVariant))
  of tpFn, tpVar, tpTuple: none(Table[string, RecordAccessor])

proc completionFieldAccessors*(self: Completer, typ: Type): seq[CompletionItem] =
  ## The field accessors when the context being edited is a custom type
  ## instance.
  if typ.kind == tpNamed and typ.vNamed.publicity.isInternal and
      typ.vNamed.package != self.module.ast.typeInfo.package:
    # No fields of an internal type of another package: that makes it harder
    # to rely on implementation details without noticing.
    return
  let accessors = self.typeAccessorsFromModules(self.compiler.importableModules, typ)
  if accessors.isNone: return
  for accessor in accessors.get.values:
    result.add self.fieldCompletion(accessor.label, accessor.typ)

func callableFieldMap(self: Completer, expr: TypedExpr,
                      importableModules: Table[string, ModuleInterface]): Option[FieldMap] =
  case expr.kind
  of teVar: expr.vVar.constructor.fieldMap
  of teModuleSelect:
    let s = expr.vModuleSelect
    if s.moduleName notin importableModules: return
    template interf: untyped = importableModules[s.moduleName]  # no copy
    if s.label notin interf.values: return
    interf.values[s.label].fieldMap
  else: none(FieldMap)

proc completionLabels*(self: Completer, fun: TypedExpr,
                       existingArguments: seq[CallArg[TypedExpr]]): seq[CompletionItem] =
  ## The labels that can still be passed to a call.
  let fnTypes = fun.typ.fnTypes
  var alreadyIncludedLabels: seq[string]
  for argument in existingArguments:
    # A record update adds implicit arguments as placeholders; they could
    # still be written, so they are recommended.
    if argument.isImplicit and not argument.isUseImplicitCallback: continue
    if argument.label.isSome: alreadyIncludedLabels.add argument.label.get
  let fieldMap = self.callableFieldMap(fun, self.compiler.importableModules)
  if fieldMap.isNone: return

  for label, argIndex in fieldMap.get.fields:
    if label in alreadyIncludedLabels: continue
    var detail = none(string)
    if fnTypes.isSome and argIndex < fnTypes.get[0].len:
      detail = some(printType(fnTypes.get[0][argIndex]))
    let label = label & ":"
    result.add CompletionItem(label: label, detail: detail, kind: some(cikField),
                              sortText: some(sortText(ckLabel, label, tmUnknown)))
