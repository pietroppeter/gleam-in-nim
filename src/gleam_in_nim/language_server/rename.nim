## port-of: language-server/src/rename.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2025 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), language-server/src/rename.rs.

## Renaming: a local variable, a module's function, constant, type or
## constructor, a label, a module alias, a type variable, and the module
## names in imports when a file is renamed.
##
## How this differs from the Rust:
##
## - `RenameTarget` is in `reference.nim`, because `Referenced` holds one.
## - A `WorkspaceEdit` is a table from a module's path to its edits (upstream
##   a `HashMap` from a URI), and `ResponseError` is the message only.
## - Upstream takes the `build::Module`; here an `LspModule` (`lib.nim`).

import std/[options, sequtils, sets, strutils, tables]
import ../[ast, rust_enum, src_span]
import ../reference as core_reference
import ../analyse/name
import ../typ/[error, module_interface]
import ./[edits, lib, reference]

type
  WorkspaceEdit* = object
    changes*: OrderedTable[string, seq[TextEdit]] ## By the path of a module.

  RenameOutcomeKind* = enum
    roInvalidName
    roNoRenames
    roRenamed

  RenameOutcome* = object
    case kind*: RenameOutcomeKind
    of roInvalidName: name*: string
    of roNoRenames: discard
    of roRenamed: edit*: WorkspaceEdit

  RenameResult* = object
    ## Upstream `Result<Option<WorkspaceEdit>, ResponseError>`.
    error*: Option[string] ## The message of the `ResponseError`.
    edit*: Option[WorkspaceEdit]

  Renamed* = object
    moduleName*: string
    name*: string
    nameKind*: Named
    targetKind*: RenameTarget
    layer*: Layer

const INVALID_PARAMS* = -32602
  ## Error code for when a request has invalid params as described in:
  ## https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification/#errorCodes

func workspaceEdit(path: string, edits: seq[TextEdit]): WorkspaceEdit =
  result.changes[path] = edits

func outcomeRenamed(edit: WorkspaceEdit): RenameOutcome = RenameOutcome(kind: roRenamed, edit: edit)

func invalidName(name: string): RenameOutcome = RenameOutcome(kind: roInvalidName, name: name)

func intoResult*(self: RenameOutcome): RenameResult =
  ## Turns the outcome of renaming into a value that's suitable to be used as
  ## a response in the language server engine.
  case self.kind
  of roNoRenames: RenameResult()
  of roRenamed: RenameResult(edit: some(self.edit))
  of roInvalidName: RenameResult(error: some(self.name & " is not a valid name"))

proc isValidName(name: string, kind: Named): bool =
  ## `name::check_name_case(..).is_ok()`: we don't care about the actual error
  ## here, just whether the name is valid.
  try:
    checkNameCase(SrcSpan(), name, kind)
    true
  except TypeFailure:
    false

proc renameLocalVariable*(module: LspModule, lineNumbers: LineNumbers, path, newName: string,
                          definitionLocation: SrcSpan, name: string,
                          kind: VariableReferenceKind): RenameOutcome =
  if not isValidName(newName, nmVariable):
    return invalidName(newName)

  var edits = initTextEdits(lineNumbers)
  let references = newFindVariableReferences(definitionLocation, name).findInModule(module.ast)

  case kind
  of vrVariable: edits.replace(definitionLocation, newName)
  of vrLabelShorthand: edits.insert(definitionLocation.stop, " " & newName)

  for reference in references.sortedReferences:
    case reference.kind
    of vrVariable: edits.replace(reference.location, newName)
    of vrLabelShorthand: edits.insert(reference.location.stop, " " & newName)

  outcomeRenamed(workspaceEdit(path, edits.edits))

proc renameReferencesInModule(module: ModuleInterface, sourceInformation: ModuleSourceInformation,
                              workspaceEdit: var WorkspaceEdit, moduleName, name, newName: string,
                              layer: Layer) =
  let referenceMap =
    case layer
    of laValue: module.references.valueReferences
    of laType: module.references.typeReferences
  if (moduleName, name) notin referenceMap: return

  var edits = initTextEdits(sourceInformation.lineNumbers)
  for reference in referenceMap[(moduleName, name)]:
    case reference.kind.kind
    # If the reference is an alias, the alias name will remain unchanged.
    of rkAlias: discard
    of rkQualified, rkUnqualified, rkImport, rkDefinition:
      edits.replace(reference.location, newName)

  workspaceEdit.changes[sourceInformation.path] = edits.edits

proc addImport(module: LspModule, moduleName, unqualifiedImport: string,
               edits: var TextEdits) =
  let lineNumbers = module.ast.typeInfo.lineNumbers
  let positionOfFirstImportIfPresent =
    positionOfFirstDefinitionIfImport(module.ast.definitions, lineNumbers)
  let firstIsImport = positionOfFirstImportIfPresent.isSome
  let importLocation = positionOfFirstImportIfPresent.get(Position())

  let afterImportNewlines = addNewlinesAfterImport(importLocation, firstIsImport, lineNumbers,
                                                   module.code)
  let newlines = if afterImportNewlines == nlSingle: "\n" else: "\n\n"

  edits.edits.add TextEdit(range: Range(start: importLocation, stop: importLocation),
    newText: "import " & moduleName & ".{" & unqualifiedImport & "}" & newlines)

proc aliasReferencesInModule(path, newName: string, module: LspModule,
                             moduleName, name: string, layer: Layer): RenameOutcome =
  let references = module.ast.typeInfo.references
  let referenceMap =
    case layer
    of laValue: references.valueReferences
    of laType: references.typeReferences
  if (moduleName, name) notin referenceMap:
    return RenameOutcome(kind: roNoRenames)

  var edits = initTextEdits(module.ast.typeInfo.lineNumbers)
  var foundImport = false

  for reference in referenceMap[(moduleName, name)]:
    case reference.kind.kind
    of rkQualified, rkDefinition: discard
    of rkUnqualified, rkAlias:
      edits.replace(reference.location, newName)
    of rkImport:
      let aliasLocation = reference.kind.vImport
      # If old name is equal to original name, we can just remove
      # alias part.
      if name == newName:
        edits.delete(aliasLocation)
      else:
        edits.replace(aliasLocation, " as " & newName)
      foundImport = true

  # If we didn't find the import for the aliased type or value, then this is
  # a prelude value and we need to add the import so we can alias it.
  # We skip this if the existing name matches the new name so we don't
  # unnecessarily import the prelude.
  if not foundImport and name != newName:
    let unqualifiedImport =
      case layer
      of laValue: name & " as " & newName
      of laType: "type " & name & " as " & newName

    var found = false
    for i in module.ast.definitions.imports:
      if i.module == moduleName:
        let (position, newText) = insertUnqualifiedImport(i, module.code, unqualifiedImport)
        edits.insert(position, newText)
        found = true
        break
    if not found:
      addImport(module, moduleName, unqualifiedImport, edits)

  outcomeRenamed(workspaceEdit(path, edits.edits))

proc renameModuleEntity*(path, newName: string, currentModule: LspModule,
                         modules: Table[string, ModuleInterface],
                         sources: Table[string, ModuleSourceInformation],
                         renamed: Renamed): RenameOutcome =
  if not isValidName(newName, renamed.nameKind):
    return invalidName(newName)

  # When renaming an unqualified import, instead of renaming the original
  # value, we simply want to alias it in the current module.
  # It's an unqualified import if we are referencing it using unqualified
  # syntax, and it is from a different module.
  if renamed.targetKind == rtUnqualified and renamed.moduleName != currentModule.name:
    return aliasReferencesInModule(path, newName, currentModule, renamed.moduleName,
                                   renamed.name, renamed.layer)

  var edit = WorkspaceEdit()
  for module in modules.values:
    if module.name == renamed.moduleName or
        renamed.moduleName in module.references.importedModules:
      if module.name notin sources: continue
      renameReferencesInModule(module, sources[module.name], edit, renamed.moduleName,
                               renamed.name, newName, renamed.layer)
  outcomeRenamed(edit)

proc renameLabelReferencesInModule(module: ModuleInterface,
                                   sourceInformation: ModuleSourceInformation,
                                   workspaceEdit: var WorkspaceEdit, key: LabelKey,
                                   label, newName: string) =
  let definitions = module.references.labelDefinitions
  let references = module.references.labelReferences
  if key notin definitions and key notin references: return

  var edits = initTextEdits(sourceInformation.lineNumbers)

  # The definitions of the field are renamed along with its references. A
  # field shared between multiple variants has a definition in each, and
  # they are all renamed together so that code accessing the shared field
  # keeps compiling.
  for definition in definitions.getOrDefault(key):
    edits.replace(definition.location, newName)

  for reference in references.getOrDefault(key):
    case reference.syntax
    # A label written using shorthand syntax (`wibble:`) relies on the
    # field and the variable sharing a name. Renaming the field alone
    # would break that, so we expand the shorthand and keep the original
    # name as the value: `wibble:` becomes `new_name: wibble`.
    of lsShorthand: edits.replace(reference.location, newName & ": " & label)
    of lsLonghand: edits.replace(reference.location, newName)

  workspaceEdit.changes[sourceInformation.path] = edits.edits

proc renameLabel*(newName: string, owner: LabelOwner, label: string,
                  modules: Table[string, ModuleInterface],
                  sources: Table[string, ModuleSourceInformation]): RenameOutcome =
  ## Renames a record field or function argument label across the whole project.
  ##
  ## Unlike module entities, labels are never imported or qualified, so every
  ## reference is simply replaced with the new name. The one special case is the
  ## label shorthand syntax (`wibble:`), which is expanded so the implicit value
  ## variable keeps its original name.
  if not isValidName(newName, nmLabel):
    return invalidName(newName)

  var edit = WorkspaceEdit()
  let key = LabelKey(owner: owner, label: label)

  # A label can be referenced in a module that doesn't import the module it
  # is defined in: a record value can be obtained transitively through
  # another module and have its fields accessed. So every module has to be
  # searched.
  for module in modules.values:
    if module.name notin sources: continue
    renameLabelReferencesInModule(module, sources[module.name], edit, key, label, newName)

  outcomeRenamed(edit)

proc renameModuleAlias*(module: LspModule, lineNumbers: LineNumbers, path, newName: string,
                        moduleName: string): RenameOutcome =
  if not isValidName(newName, nmVariable):
    return invalidName(newName)

  var edits = initTextEdits(lineNumbers)
  let originalModuleName = moduleName.split('/')[^1]

  let moduleReferences = module.ast.typeInfo.references.moduleReferences
  if moduleName notin moduleReferences:
    return outcomeRenamed(workspaceEdit(path, edits.edits))

  for reference in moduleReferences[moduleName]:
    case reference.kind
    of mnrImport:
      edits.insert(reference.vImport.importEnd, " as " & newName)
    of mnrAliasedImport:
      let aliasLocation = reference.vAliasedImport.aliasLocation
      if newName == originalModuleName:
        edits.delete(initSrcSpan(aliasLocation.start - 1, aliasLocation.stop))
      else:
        edits.replace(aliasLocation, "as " & newName)
    of mnrModuleSelect:
      edits.replace(reference.vModuleSelect, newName)
    of mnrAliasedModuleSelect:
      edits.replace(reference.vAliasedModuleSelect, newName)

  outcomeRenamed(workspaceEdit(path, edits.edits))

proc renameTypeVariable*(module: LspModule, lineNumbers: LineNumbers, path, newName: string,
                         location: SrcSpan, name: string): RenameOutcome =
  if not isValidName(newName, nmTypeVariable):
    return invalidName(newName)

  var edits = initTextEdits(lineNumbers)
  for reference in findTypeVariableReferencesInModule(module.ast, location, name):
    edits.replace(reference, newName)

  outcomeRenamed(workspaceEdit(path, edits.edits))

proc renameModuleOccurrences*(oldName, newName: string, modules: Table[string, ModuleInterface],
                              sources: Table[string, ModuleSourceInformation],
                              changes: var OrderedTable[string, seq[TextEdit]]) =
  for part in newName.split('/'):
    if not isValidName(part, nmVariable):
      return

  let lastComponentOfNewName = newName.split('/')[^1]

  for module in modules.values:
    if oldName notin module.references.importedModules: continue
    if module.name notin sources: continue
    if oldName notin module.references.moduleReferences: continue
    let sourceInformation = sources[module.name]

    var edits = initTextEdits(sourceInformation.lineNumbers)
    for reference in module.references.moduleReferences[oldName]:
      case reference.kind
      of mnrImport:
        edits.replace(reference.vImport.moduleLocation, newName)
      of mnrAliasedImport:
        let r = reference.vAliasedImport
        edits.replace(r.moduleLocation, newName)
        # If we've imported a module using an alias, for example
        # `import wibble as wobble`, and we then rename the file
        # to `wobble.gleam`, the alias is no longer needed as the
        # name is already `wobble`.
        if r.alias == lastComponentOfNewName:
          edits.delete(initSrcSpan(r.aliasLocation.start - 1, r.aliasLocation.stop))
      # If we've imported a module using an alias, we don't touch the
      # alias, so any expressions referencing the alias name don't need
      # to change.
      of mnrAliasedModuleSelect: discard
      of mnrModuleSelect:
        edits.replace(reference.vModuleSelect, lastComponentOfNewName)

    changes.mgetOrPut(sourceInformation.path, @[]).add edits.edits
