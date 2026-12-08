## port-of: compiler-core/src/docs/printer.rs
## port-status: verified
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2025 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-core/src/docs/printer.rs.

## Prints the definitions of a module as its documentation page shows them:
## `pub fn wibble(list: List(Int)) -> Int`, with the keywords, names and
## variables wrapped in highlight.js's colour classes, and each type linked
## to its own page.
##
## Upstream calls it `Printer`; here it is `DocsPrinter`, since the type
## checker's `Printer` (typ/printer.nim) is imported next to it.

import std/[algorithm, options, sets, strutils, tables]
import ../[ast, pretty, typ]
import ../hexpm/version
import ../typ/printer except Printer
import ./[model, source_links]
from ./model import nil

type DocsTypeConstructor = model.TypeConstructor

type
  PrintOptions* = object
    printHighlighting*: bool
    printHtml*: bool

  ColourClass = enum
    ccVariable, ccTitle, ccKeyword, ccComment

  DocsPrinter* = ref object
    options: PrintOptions
    names: Names
    package: string
    module: string
    printedTypeVariables: Table[uint64, string]
      ## Type variables which don't have annotated names and we have generated
      ## names for.
    printedTypeVariableNames: HashSet[string]
      ## Names of type variables that we have generated or printed in a given
      ## definition. This ensures that we have no duplicate generated names.
    nextTypeVariableId: uint64
      ## An incrementing number used to generate the next type variable name.
      ## `0` becomes `a`, `1` becomes `b`, etc.
    dependencies: Table[string, Dependency]

const
  MAX_COLUMNS = 65
  INDENT = 2

func allPrintOptions*(): PrintOptions =
  PrintOptions(printHighlighting: true, printHtml: true)

proc print(doc: Document): string = doc.toPrettyString(MAX_COLUMNS)

proc newDocsPrinter*(package, module: string, names: Names,
                     dependencies: Table[string, Dependency]): DocsPrinter =
  DocsPrinter(options: allPrintOptions(), names: names, package: package, module: module,
              dependencies: dependencies)

proc setOptions*(self: DocsPrinter, options: PrintOptions) =
  self.options = options

# --- colours and links ------------------------------------------------------------

proc colourSpan(self: DocsPrinter, name: Document, colourClass: ColourClass): Document =
  if not self.options.printHighlighting:
    return name
  let openTag = case colourClass
    of ccVariable: zeroWidthOpenVariableColourSpan
    of ccTitle: zeroWidthOpenTitleColourSpan
    of ccKeyword: zeroWidthOpenKeywordColourSpan
    of ccComment: zeroWidthOpenCommentColourSpan
  name.surround(openTag, zeroWidthClosedSpanTagDocument)

proc keyword(self: DocsPrinter, keyword: Document): Document =
  self.colourSpan(keyword, ccKeyword)

proc comment(self: DocsPrinter, name: Document): Document =
  self.colourSpan(name, ccComment)

proc title(self: DocsPrinter, name: Document | string): Document =
  self.colourSpan(name.toDoc, ccTitle)

proc variable(self: DocsPrinter, name: Document | string): Document =
  self.colourSpan(name.toDoc, ccVariable)

proc link(self: DocsPrinter, href: string, name: Document, title: Option[string]): Document =
  if not self.options.printHtml:
    return name
  let openingTag =
    if title.isSome: "<a href=\"" & href & "\" title=\"" & title.get & "\">"
    else: "<a href=\"" & href & "\">"
  name.surround(zeroWidthStr(openingTag), zeroWidthClosedATagDocument)

proc spanWithTitle(self: DocsPrinter, name: Document, title: string): Document =
  if not self.options.printHtml:
    return name
  name.surround(zeroWidthStr("<span title=\"" & title & "\">"),
                zeroWidthClosedSpanTagDocument)

# --- type variables ---------------------------------------------------------------

proc nextLetter(self: DocsPrinter): string =
  ## Copied from the `next_letter` method of the `type_::printer`.
  const alphabetLength = 26'u64
  var chars: seq[char]
  var rest = self.nextTypeVariableId
  while true:
    let n = rest mod alphabetLength
    rest = rest div alphabetLength
    chars.add char(n + uint64('a'))
    if rest == 0: break
    dec rest
  inc self.nextTypeVariableId
  for i in countdown(chars.high, 0): result.add chars[i]

proc typeVariable(self: DocsPrinter, id: uint64): string =
  let named = self.names.getTypeVariable(id)
  if named.isSome:
    return named.get
  if id in self.printedTypeVariables:
    return self.printedTypeVariables[id]
  while true:
    let name = self.nextLetter()
    if name notin self.printedTypeVariableNames:
      self.printedTypeVariableNames.incl name
      self.printedTypeVariables[id] = name
      return name

proc registerLocalTypeVariableNames(self: DocsPrinter, typ: Type) =
  ## Walk a type and register all the type variable names which occur within
  ## it. This is to ensure that when generating type variable names for
  ## unannotated arguments, we don't print any that clash with existing names.
  ##
  ## We preregister all names before actually printing anything, because we
  ## could run into code like this:
  ##
  ## ```gleam
  ## pub fn wibble(_, _: a) -> b {}
  ## ```
  ##
  ## If we did not preregister the type variables in this case, we would end
  ## up printing `fn wibble(_: a, _: a) -> b` which is not correct.
  case typ.kind
  of tpNamed:
    for argument in typ.vNamed.arguments: self.registerLocalTypeVariableNames(argument)
  of tpFn:
    for argument in typ.vFn.arguments: self.registerLocalTypeVariableNames(argument)
    self.registerLocalTypeVariableNames(typ.vFn.returns)
  of tpVar:
    let variable = typ.vVar.typ
    case variable.kind
    of tvLink: self.registerLocalTypeVariableNames(variable.vLink.typ)
    of tvUnbound, tvGeneric:
      let id = if variable.kind == tvUnbound: variable.vUnbound.id else: variable.vGeneric.id
      let name = self.names.getTypeVariable(id)
      if name.isSome: self.printedTypeVariableNames.incl name.get
  of tpTuple:
    for element in typ.vTuple.elements: self.registerLocalTypeVariableNames(element)

# --- documents --------------------------------------------------------------------

proc wrapArguments(arguments: seq[Document]): Document =
  openParenBreakDocument
    .append(join(arguments, commaBreakDocument))
    .nestIfBroken(INDENT)
    .append(trailingCommaBreakDocument)
    .append(closeParenDocument)

proc typeArguments(arguments: seq[Document]): Document =
  emptyBreakDocument
    .append(join(arguments, commaBreakDocument))
    .nestIfBroken(INDENT)
    .append(trailingCommaBreakDocument)
    .group()
    .surround(openParenDocument, closeParenDocument)

proc namedTypeName(self: DocsPrinter, publicity: Publicity,
                   package, module, name: string): Document =
  # There's no documentation page for the prelude
  if package == PRELUDE_PACKAGE_NAME and module == PRELUDE_MODULE_NAME:
    return self.title(name)

  # Internal types don't get linked
  if not publicity.isPublic:
    return docvec(self.comment(internalAttributeSpaceDocument), self.title(name))

  # Linking to a type within the same page
  if package == self.package and module == self.module:
    return self.link("#" & name, self.title(name), none(string))

  # Linking to a module within the package
  if package == self.package:
    # If we are linking to the current package, we might be viewing the
    # documentation locally and so we need to generate a relative link.
    var modulePath = module.split('/')
    var currentModule = self.module.split('/')

    # The documentation page for the final segment of the module is just
    # an html file by itself, so it doesn't form part of the path and doesn't
    # need to be backtracked using `..`.
    let moduleName = modulePath.pop()
    discard currentModule.pop()

    # The two modules might have some sharer part of the path, which we
    # don't need to traverse back through. However, if the two modules are
    # something like `gleam/a/wibble/wobble` and `gleam/b/wibble/wobble`,
    # the `wibble` folders are two different folders despite being at the
    # same position with the same name.
    var encounteredDifferentPath = false
    var path: seq[string]
    var next = 0 # the next segment of `modulePath` to walk

    # Calculate how far backwards in the directory tree we need to walk
    for segment in currentModule:
      # If this is still part of the shared path, we can just skip it:
      # no need to go back and forth through the same directory in the
      # path!
      if not encounteredDifferentPath and next < modulePath.len and
          modulePath[next] == segment:
        inc next
      else:
        encounteredDifferentPath = true
        path.add ".."

    # Once we have walked backwards, we walk forwards again to the correct
    # page.
    path.add modulePath[next .. ^1]
    path.add moduleName

    let qualifiedName = docvec(self.variable(moduleName), dotDocument, self.title(name))
    let title = module & ".{type " & name & "}"
    return self.link(path.join("/") & ".html#" & name, qualifiedName, some(title))

  let moduleName = module.rsplit('/', maxsplit = 1)[^1]
  let qualifiedName = docvec(self.variable(moduleName), dotDocument, self.title(name))
  let title = module & ".{type " & name & "}"

  # We can't reliably link to documentation if the type is from a path
  # or git dependency
  if package in self.dependencies and self.dependencies[package].kind == dkHex:
    let version = self.dependencies[package].version
    self.link("https://" & package.replace('_', '-') & ".hexdocs.pm/" & $version & "/" &
              module & ".html#" & name, qualifiedName, some(title))
  else:
    self.spanWithTitle(qualifiedName, title)

proc typeDoc(self: DocsPrinter, typ: Type, printMode: PrintMode): Document =
  case typ.kind
  of tpNamed:
    let named = typ.vNamed
    var name: Document
    if printMode == pmExpandAliases and named.package == self.package:
      # If we are printing a type for a type alias, and the alias
      # is reexporting an internal type, we want to show that it
      # is aliasing that internal type, rather than showing it as
      # aliasing itself.
      name = self.namedTypeName(named.publicity, named.package, named.module, named.name)
    else:
      # If we are printing a type alias which aliases an internal
      # type from a different package, we still want to print the
      # public name for that type. If we are not printing a type
      # alias at all, we also want to use the public name.
      #
      # If we are using a reexported internal type, we want to
      # print it public name, whether it is from this package
      # or otherwise.
      let reexport = self.names.reexportAlias(named.module, named.name)
      if reexport.isSome:
        let (module, alias) = reexport.get
        name = self.namedTypeName(Publicity(kind: pbPublic), named.package, module, alias)
      else:
        name = self.namedTypeName(named.publicity, named.package, named.module, named.name)

    if named.arguments.len == 0:
      name
    else:
      var arguments: seq[Document]
      for argument in named.arguments: arguments.add self.typeDoc(argument, pmNormal)
      name.append(typeArguments(arguments))
  of tpFn:
    let keyword = self.keyword(fnDocument)
    var arguments: seq[Document]
    for argument in typ.vFn.arguments: arguments.add self.typeDoc(argument, pmNormal)
    let argumentsDoc = typeArguments(arguments)
    docvec(keyword, argumentsDoc, spaceRightArrowSpaceDocument,
           self.typeDoc(typ.vFn.returns, pmNormal))
  of tpTuple:
    var elements: seq[Document]
    for element in typ.vTuple.elements: elements.add self.typeDoc(element, pmNormal)
    docvec(hashtagDocument, typeArguments(elements))
  of tpVar:
    let variable = typ.vVar.typ
    case variable.kind
    of tvLink: self.typeDoc(variable.vLink.typ, pmNormal)
    of tvUnbound: self.variable(self.typeVariable(variable.vUnbound.id))
    of tvGeneric: self.variable(self.typeVariable(variable.vGeneric.id))

proc recordConstructor*(self: DocsPrinter, constructor: TypedRecordConstructor): Document =
  if constructor.arguments.len == 0:
    return self.title(constructor.name)
  var arguments: seq[Document]
  for argument in constructor.arguments:
    if argument.label.isSome:
      let label = argument.label.get[1]
      arguments.add self.variable(label)
        .append(colonSpaceDocument)
        .append(self.typeDoc(argument.typ, pmNormal))
    else:
      arguments.add self.typeDoc(argument.typ, pmNormal)
  let argumentsDoc = wrapArguments(arguments)
  docvec(self.title(constructor.name), argumentsDoc).group()

proc customType(self: DocsPrinter, name: string, parameters: seq[SpannedString],
                constructors: seq[TypedRecordConstructor], opaque: bool): Document =
  let arguments =
    if parameters.len == 0: emptyDocument
    else:
      var docs: seq[Document]
      for (_, parameter) in parameters: docs.add self.variable(parameter)
      wrapArguments(docs)

  let typeHead = docvec(
    self.keyword(if opaque: pubOpaqueTypeSpaceDocument else: pubTypeSpaceDocument),
    self.title(name),
    arguments)

  if constructors.len == 0 or opaque:
    return typeHead

  var docs: seq[Document]
  for constructor in constructors:
    docs.add lineDocument.append(self.recordConstructor(constructor)).nest(INDENT)

  docvec(typeHead, spaceOpenCurlyDocument, concat(docs), lineDocument, closeCurlyDocument)

proc typeAlias(self: DocsPrinter, name: string, typ: Type,
               parameters: seq[SpannedString]): Document =
  let parametersDoc =
    if parameters.len == 0: emptyDocument
    else:
      var docs: seq[Document]
      for (_, parameter) in parameters: docs.add self.variable(parameter)
      wrapArguments(docs)

  let keyword = self.keyword(pubTypeSpaceDocument)
  let title = self.title(name)
  docvec(keyword, title, parametersDoc, spaceEqualDocument,
         lineDocument.append(self.typeDoc(typ, pmExpandAliases)).nest(INDENT))

proc constant(self: DocsPrinter, name: string, typ: Type): Document =
  self.registerLocalTypeVariableNames(typ)
  let keyword = self.keyword(pubConstSpaceDocument)
  let title = self.title(name)
  docvec(keyword, title, colonSpaceDocument, self.typeDoc(typ, pmNormal))

proc argumentName(self: DocsPrinter, arg: TypedArg): Document =
  let names = arg.names
  case names.kind
  of agNamed: names.vNamed.name.toDoc
  of agNamedLabelled:
    docvec(names.vNamedLabelled.label.toDoc, spaceDocument, names.vNamedLabelled.name.toDoc)
  of agDiscard:
    # We remove the underscore from discarded function arguments since we don't want to
    # expose this kind of detail: https://github.com/gleam-lang/gleam/issues/2561
    let name = names.vDiscard.name
    let stripped = if name.startsWith('_'): name[1 .. ^1] else: name
    if stripped.len == 0: lowercaseArgDocument else: stripped.toDoc
  of agLabelledDiscard:
    let name = names.vLabelledDiscard.name
    let stripped = if name.startsWith('_'): name[1 .. ^1] else: name
    docvec(names.vLabelledDiscard.label.toDoc, spaceDocument, stripped.toDoc)

proc functionSignature(self: DocsPrinter, name: string, arguments: seq[TypedArg],
                       returnType: Type): Document =
  for argument in arguments:
    self.registerLocalTypeVariableNames(argument.typ)
  self.registerLocalTypeVariableNames(returnType)

  let argumentsDoc =
    if arguments.len == 0: openCloseParenDocument
    else:
      var docs: seq[Document]
      for argument in arguments:
        let name = self.variable(self.argumentName(argument))
        docs.add docvec(name, colonSpaceDocument, self.typeDoc(argument.typ, pmNormal)).group()
      wrapArguments(docs)

  let keyword = self.keyword(pubFnSpaceDocument)
  let title = self.title(name)
  docvec(keyword, title, argumentsDoc, spaceRightArrowSpaceDocument,
         self.typeDoc(returnType, pmNormal)).group()

template raw(self: DocsPrinter, definition: Document): string =
  ## Print a definition without HTML highlighting, such as for search data
  let options = self.options
  # Turn off highlighting for this definition
  self.options = PrintOptions(printHighlighting: false, printHtml: false)
  let printed = print(definition)
  # Restore previous options
  self.options = options
  "```\n" & printed & "\n```"

func deprecationMessage(deprecation: Deprecation): string =
  case deprecation.kind
  of dpNotDeprecated: ""
  of dpDeprecated: deprecation.vDeprecated.message

# --- definitions ------------------------------------------------------------------

proc typeDefinitions*(self: DocsPrinter, sourceLinks: SourceLinker,
                      definitions: TypedDefinitions): seq[TypeDefinition] =
  for customType in definitions.customTypes:
    if not customType.publicity.isPublic:
      continue
    let name = customType.name
    let definition = print(self.customType(name, customType.parameters,
                                           customType.constructors, customType.opaque))
    let rawDefinition = self.raw(self.customType(name, customType.parameters, customType.constructors, customType.opaque))
    let documentation = markdownDocumentation(customType.documentation)
    let textDocumentation = textDocumentation(customType.documentation)
    let deprecationMessage = deprecationMessage(customType.deprecation)
    var constructors: seq[DocsTypeConstructor]
    if not customType.opaque:
      for constructor in customType.constructors:
        let definition = print(self.recordConstructor(constructor))
        let rawDefinition = self.raw(self.recordConstructor(constructor))
        var arguments: seq[TypeConstructorArg]
        for argument in constructor.arguments:
          if argument.label.isNone: continue
          let arg = TypeConstructorArg(
            name: argument.label.get[1].strip(leading = false),
            doc: markdownDocumentation(argument.doc),
            textDocumentation: textDocumentation(argument.doc))
          if arg.doc.len > 0: arguments.add arg
        constructors.add DocsTypeConstructor(
          definition: definition,
          rawDefinition: rawDefinition,
          documentation: markdownDocumentation(constructor.documentation),
          textDocumentation: textDocumentation(constructor.documentation),
          arguments: arguments)
    result.add TypeDefinition(
      name: name,
      definition: definition,
      rawDefinition: rawDefinition,
      documentation: documentation,
      textDocumentation: textDocumentation,
      deprecationMessage: deprecationMessage,
      constructors: constructors,
      sourceUrl: sourceLinks.url(customType.location),
      opaque: customType.opaque)

  for alias in definitions.typeAliases:
    if not alias.publicity.isPublic:
      continue
    let definition = print(self.typeAlias(alias.alias, alias.typ, alias.parameters).group())
    let rawDefinition = self.raw(self.typeAlias(alias.alias, alias.typ, alias.parameters).group())
    result.add TypeDefinition(
      name: alias.alias,
      definition: definition,
      rawDefinition: rawDefinition,
      documentation: markdownDocumentation(alias.documentation),
      textDocumentation: textDocumentation(alias.documentation),
      constructors: @[],
      sourceUrl: sourceLinks.url(alias.location),
      deprecationMessage: deprecationMessage(alias.deprecation),
      opaque: false)

  result.sort(cmp)

proc valueDefinitions*(self: DocsPrinter, sourceLinks: SourceLinker,
                       definitions: TypedDefinitions): seq[DocsValues] =
  for function in definitions.functions:
    if function.name.isNone: continue
    let name = function.name.get[1]
    if not function.publicity.isPublic:
      continue

    # Ensure that any type variables we printed in previous definitions don't
    # affect our printing of this definition. Two type variables in different
    # definitions can have the same name without clashing.
    self.printedTypeVariableNames.clear()
    self.nextTypeVariableId = 0

    let definition = print(self.functionSignature(name, function.arguments,
                                                  function.returnType))
    let rawDefinition = self.raw(self.functionSignature(name, function.arguments, function.returnType))
    result.add DocsValues(
      name: name,
      definition: definition,
      rawDefinition: rawDefinition,
      documentation: markdownDocumentation(function.documentation),
      textDocumentation: textDocumentation(function.documentation),
      sourceUrl: sourceLinks.url(function.location),
      deprecationMessage: deprecationMessage(function.deprecation))

  for constant in definitions.constants:
    if not constant.publicity.isPublic:
      continue
    let definition = print(self.constant(constant.name, constant.typ))
    let rawDefinition = self.raw(self.constant(constant.name, constant.typ))
    result.add DocsValues(
      name: constant.name,
      definition: definition,
      rawDefinition: rawDefinition,
      documentation: markdownDocumentation(constant.documentation),
      textDocumentation: textDocumentation(constant.documentation),
      sourceUrl: sourceLinks.url(constant.location),
      deprecationMessage: deprecationMessage(constant.deprecation))

  result.sort(cmp)
