## port-of: compiler-core/src/javascript/import.rs
## port-status: conformant
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/javascript/import.rs.

## A collection of JavaScript import statements from Gleam imports and from
## external functions, to be rendered into a JavaScript module.
##
## `JavaScriptCodegenTarget` and `INDENT` are upstream in `javascript.rs`;
## they are here so that this module, which `javascript.nim` imports, can
## use them.
import std/[algorithm, options, sets, tables]
import ../pretty

const INDENT* = 2

type
  JavaScriptCodegenTarget* = enum
    jtJavaScript
    jtTypeScriptDeclarations

  Member* = object
    name*: string
    alias*: Option[Document]

  Import = object
    path: string
    aliases: HashSet[string]
    unqualified: seq[Member]

  Imports* = object
    imports: Table[string, Import]
    exports: HashSet[string]

proc newImports*(): Imports = Imports()

proc registerExport*(self: var Imports, name: string) =
  self.exports.incl name

proc registerModule*(self: var Imports, path: string, aliases: openArray[string],
    unqualifiedImports: openArray[Member]) =
  if path notin self.imports:
    self.imports[path] = Import(path: path)
  for alias in aliases: self.imports[path].aliases.incl alias
  for member in unqualifiedImports: self.imports[path].unqualified.add member

proc intoDoc(self: Member): Document =
  if self.alias.isNone: self.name.toDoc
  else: docvec(self.name, spaceAsSpaceDocument, self.alias.get)

proc intoDoc(self: Import, codegenTarget: JavaScriptCodegenTarget): Document =
  let path = self.path.toDoc
  let importModifier =
    if codegenTarget == jtTypeScriptDeclarations: typeSpaceDocument
    else: emptyDocument
  var aliases: seq[string]
  for alias in self.aliases: aliases.add alias
  var aliasImports: seq[Document]
  for alias in aliases.sorted:
    aliasImports.add docvec(importSpaceDocument, importModifier, timesSpaceAsSpaceDocument,
      alias, spaceFromSpaceDoubleQuoteDocument, path, doubleQuoteSemicolonDocument,
      lineDocument)
  let aliasImportsDoc = concat(aliasImports)

  if self.unqualified.len == 0:
    return aliasImportsDoc
  var members: seq[Document]
  for member in self.unqualified: members.add member.intoDoc
  let membersDoc = docvec(
    docvec(breakableSpaceDocument, join(members, commaBreakDocument)).nest(INDENT),
    trailingCommaOrSpaceBreakDocument).group
  docvec(aliasImportsDoc, importSpaceDocument, importModifier, openCurlyDocument, membersDoc,
    closeCurlySpaceFromSpaceDoubleQuoteDocument, path, doubleQuoteSemicolonDocument,
    lineDocument)

proc intoDoc*(self: Imports, codegenTarget: JavaScriptCodegenTarget): Document =
  var paths: seq[string]
  for path in self.imports.keys: paths.add path
  var importDocs: seq[Document]
  for path in paths.sorted: importDocs.add self.imports[path].intoDoc(codegenTarget)
  let imports = concat(importDocs)

  if self.exports.len == 0:
    return imports
  var exports: seq[string]
  for name in self.exports: exports.add name
  var names: seq[Document]
  for name in exports.sorted: names.add name.toDoc
  let namesDoc = docvec(
    docvec(breakableSpaceDocument, join(names, commaBreakDocument)).nest(INDENT),
    trailingCommaOrSpaceBreakDocument).group
  let exportKeyword =
    case codegenTarget
    of jtJavaScript: exportSpaceOpenCurlyDocument
    of jtTypeScriptDeclarations: exportTypeSpaceOpenCurlyDocument
  docvec(imports, lineDocument, exportKeyword, namesDoc, closeCurlySemicolonDocument,
    lineDocument)

proc isEmpty*(self: Imports): bool =
  self.imports.len == 0 and self.exports.len == 0

proc filterUnusedVariants*(self: var Imports, unused: openArray[(string, string)]) =
  ## Remove variants which are imported in Gleam code, but not needed to be
  ## imported because singleton constants are used instead.
  for (path, name) in unused:
    if path in self.imports:
      for index, member in self.imports[path].unqualified:
        if member.name == name:
          self.imports[path].unqualified.delete(index)
          break
