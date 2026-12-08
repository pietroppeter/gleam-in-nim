## port-of: compiler-core/src/docs.rs
## port-status: verified
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-core/src/docs.rs.

## The HTML documentation of a package, as `gleam docs build` writes it and
## HexDocs serves it: a page per public module, a page per Markdown file
## (the README, and the pages of `[documentation]` in gleam.toml), the search
## index, and the styles, scripts and fonts the pages use.
##
## The types the printer fills and the Markdown helpers are in
## `docs/model.nim`, so `docs/printer.nim` can import them (Nim modules do
## not import each other in a circle); the templates are interpreted by
## `docs/askama.nim`.

import std/[algorithm, json, options, strutils, tables, times]
import ./[ast, build, config, error, http_uri, io, paths]
import ./build/module, ./hexpm/version
import ./docs/[askama, model, printer, source_links]

export model, printer, source_links

type
  DocContext* = enum
    dcHexPublish
    dcBuild

  DocumentationConfig* = object
    packageConfig*: PackageConfig
    dependencies*: Table[string, Dependency]
    analysed*: seq[BuildModule]
    docsPages*: seq[DocsPage]
    renderingTimestamp*: Time
    context*: DocContext

  Link = object
    name: string
    path: string

  SearchItemType* = enum
    ## The type of item a search result is.
    sitValue = "value"
    sitModule = "module"
    sitPage = "page"
    sitType = "type"

  SearchItem* = object
    ## A single item that can appear as a search result
    typ*: SearchItemType ## The type of item this is: Value, Type, Module, or other Page
    parentTitle*: string ## The title of the module or package containing this search item
    title*: string ## The title of this item
    content*: string
      ## Markdown text which describes this item, containing documentation from
      ## doc comments, as well as rendered definitions of types and values.
    reference*: string
      ## The relative URL to the documentation for this search item, for example
      ## `gleam/option.html#Option`

  SearchData* = object
    ## Search data for use by Hexdocs search, as well as the search built-in to
    ## generated documentation
    items*: seq[SearchItem]
    ## `programming_language`: always `"gleam"`, upstream's only variant.

const
  layoutTemplate = staticRead("templates/documentation_layout.html")
  moduleTemplate = staticRead("templates/documentation_module.html")
  pageTemplate = staticRead("templates/documentation_page.html")

  textAssets = [
    ("css/atom-one-light.min.css", staticRead("templates/docs-css/atom-one-light.min.css")),
    ("css/atom-one-dark.min.css", staticRead("templates/docs-css/atom-one-dark.min.css")),
    ("css/index.css", staticRead("templates/docs-css/index.css")),
    # highlightjs:
    ("js/highlight.min.js", staticRead("templates/docs-js/highlight.min.js")),
    ("js/highlightjs-gleam.js", staticRead("templates/docs-js/highlightjs-gleam.js")),
    ("js/highlightjs-erlang.min.js", staticRead("templates/docs-js/highlightjs-erlang.min.js")),
    ("js/highlightjs-elixir.min.js", staticRead("templates/docs-js/highlightjs-elixir.min.js")),
    ("js/highlightjs-javascript.min.js",
      staticRead("templates/docs-js/highlightjs-javascript.min.js")),
    ("js/highlightjs-typescript.min.js",
      staticRead("templates/docs-js/highlightjs-typescript.min.js")),
    # lunr.min.js, search-data.json and index.js
    ("js/lunr.min.js", staticRead("templates/docs-js/lunr.min.js")),
  ]
  indexJs = staticRead("templates/docs-js/index.js")

  fontNames = [
    "karla-v23-regular-latin-ext.woff2",
    "karla-v23-regular-latin.woff2",
    "karla-v23-bold-latin-ext.woff2",
    "karla-v23-bold-latin.woff2",
    "ubuntu-mono-v15-regular-cyrillic-ext.woff2",
    "ubuntu-mono-v15-regular-cyrillic.woff2",
    "ubuntu-mono-v15-regular-greek-ext.woff2",
    "ubuntu-mono-v15-regular-greek.woff2",
    "ubuntu-mono-v15-regular-latin-ext.woff2",
    "ubuntu-mono-v15-regular-latin.woff2",
    "ubuntu-mono-v15-regular-box.woff2",
  ]

proc readFonts(): seq[string] {.compileTime.} =
  for name in fontNames: result.add staticRead("templates/docs-fonts/" & name)

const fonts = readFonts()

func toBytes(s: string): seq[byte] =
  result = newSeq[byte](s.len)
  for i, c in s: result[i] = byte(c)

# --- small helpers ----------------------------------------------------------------

func pageUnnest*(path: string): string =
  let trimmed = if path.startsWith('/'): path[1 .. ^1] else: path
  var parts: seq[string]
  for _ in trimmed.split('/')[1 .. ^1]: parts.add ".."
  let unnest = parts.join("/")
  if unnest.len == 0: "." else: unnest

func importSynonyms(parent, child: string): string =
  "Synonyms:\n" & parent & "." & child & "\n" & parent & " " & child

func cmp(a, b: Link): int =
  result = cmp(a.name, b.name)
  if result == 0: result = cmp(a.path, b.path)

func components(path: string): seq[string] =
  if path.startsWith('/'): result.add "/"
  for part in path.split('/'):
    if part.len > 0 and part != ".": result.add part

func startsWithPath(path, prefix: string): bool =
  ## `Utf8Path::starts_with`, by components.
  let a = components(path)
  let b = components(prefix)
  a.len >= b.len and a[0 ..< b.len] == b

# --- search data ------------------------------------------------------------------

func searchItemForPage*(package, path, content: string): SearchItem =
  SearchItem(typ: sitPage, parentTitle: package, title: package, content: content,
             reference: path)

func searchItemForType*(module: string, typ: TypeDefinition): SearchItem =
  var constructors: seq[string]
  for constructor in typ.constructors:
    var arguments: seq[string]
    for argument in constructor.arguments:
      arguments.add argument.name & "\n" & argument.textDocumentation
    constructors.add constructor.rawDefinition & "\n" & constructor.textDocumentation &
      "\n" & arguments.join("\n")
  SearchItem(
    typ: sitType,
    parentTitle: module,
    title: typ.name,
    content: typ.rawDefinition & "\n" & typ.textDocumentation & "\n" &
      constructors.join("\n") & "\n" & importSynonyms(module, typ.name),
    reference: module & ".html#" & typ.name)

func searchItemForValue*(module: string, value: DocsValues): SearchItem =
  SearchItem(
    typ: sitValue,
    parentTitle: module,
    title: value.name,
    content: value.rawDefinition & "\n" & value.textDocumentation & "\n" &
      importSynonyms(module, value.name),
    reference: module & ".html#" & value.name)

func searchItemForModule*(module: BuildModule): SearchItem =
  SearchItem(
    typ: sitModule,
    parentTitle: module.name,
    title: module.name,
    content: module.ast.documentation.join("\n"),
    reference: module.name & ".html")

func addJsonString(output: var string, s: string) =
  ## serde_json's string escaping.
  const hex = "0123456789abcdef"
  output.add '"'
  for c in s:
    case c
    of '"': output.add "\\\""
    of '\\': output.add "\\\\"
    of '\b': output.add "\\b"
    of '\f': output.add "\\f"
    of '\n': output.add "\\n"
    of '\r': output.add "\\r"
    of '\t': output.add "\\t"
    of '\0' .. '\x07', '\x0b', '\x0e' .. '\x1f':
      output.add "\\u00"
      output.add hex[ord(c) shr 4]
      output.add hex[ord(c) and 15]
    else: output.add c
  output.add '"'

func toJson*(data: SearchData): string =
  ## `serde_json::to_string(&SearchData)`: compact, fields in declaration order.
  result = "{\"items\":["
  for i, item in data.items:
    if i > 0: result.add ','
    result.add "{\"type\":"
    result.addJsonString($item.typ)
    result.add ",\"parentTitle\":"
    result.addJsonString(item.parentTitle)
    result.add ",\"title\":"
    result.addJsonString(item.title)
    result.add ",\"doc\":"
    result.addJsonString(item.content)
    result.add ",\"ref\":"
    result.addJsonString(item.reference)
    result.add '}'
  result.add "],\"proglang\":\"gleam\"}"

# --- package information ----------------------------------------------------------

proc packageInformationAsJson*(config: PackageConfig): string =
  ## `PackageInformation`, the `package-interface.json`'s sibling that HexDocs
  ## reads: the package's gleam.toml, as JSON.
  let info = %*{"gleam.toml": config.toJson}
  info.pretty(2)

proc generateJsonPackageInformation*(path: string, config: PackageConfig): OutputFile =
  OutputFile(path: path, content: Content(kind: ckText,
                                          vText: packageInformationAsJson(config)))

# --- the templates ----------------------------------------------------------------

func linkValue(link: Link): Value =
  obj({"name": str(link.name), "path": str(link.path)})

func linksValue(links: seq[Link]): Value =
  var items: seq[Value]
  for link in links: items.add linkValue(link)
  list(items)

func typeValue(typ: TypeDefinition): Value =
  var constructors: seq[Value]
  for constructor in typ.constructors:
    var arguments: seq[Value]
    for argument in constructor.arguments:
      arguments.add obj({"name": str(argument.name), "doc": str(argument.doc)})
    constructors.add obj({
      "definition": str(constructor.definition),
      "documentation": str(constructor.documentation),
      "arguments": list(arguments)})
  obj({
    "name": str(typ.name),
    "definition": str(typ.definition),
    "documentation": str(typ.documentation),
    "constructors": list(constructors),
    "source_url": str(typ.sourceUrl),
    "deprecation_message": str(typ.deprecationMessage),
    "opaque": flag(typ.opaque)})

func valueValue(value: DocsValues): Value =
  obj({
    "name": str(value.name),
    "definition": str(value.definition),
    "documentation": str(value.documentation),
    "source_url": str(value.sourceUrl),
    "deprecation_message": str(value.deprecationMessage)})

var parsedTemplates {.threadvar.}: Table[string, Template]

proc templates(): Table[string, Template] =
  if parsedTemplates.len == 0:
    parsedTemplates["documentation_layout.html"] = parseTemplate(layoutTemplate)
    parsedTemplates["documentation_module.html"] = parseTemplate(moduleTemplate)
    parsedTemplates["documentation_page.html"] = parseTemplate(pageTemplate)
  parsedTemplates

proc renderTemplate(name: string, context: Table[string, Value]): string =
  let all = templates()
  all[name].render(all, context)

# --- generate_html ----------------------------------------------------------------

proc generateHtml*(paths: ProjectPaths, documentationConfig: DocumentationConfig,
                   fs: FileSystem): seq[OutputFile] =
  ## Raises `CompileFailure` for upstream's `Err`.
  let config = documentationConfig.packageConfig
  let isHexPublish = documentationConfig.context

  var modules: seq[BuildModule]
  for module in documentationConfig.analysed:
    if module.origin.isSrc and not config.isInternalModule(module.name):
      modules.add module

  let renderingTimestamp = $documentationConfig.renderingTimestamp.toUnix

  # Define user-supplied (or README) pages
  var pages: seq[Link]
  for page in documentationConfig.docsPages:
    pages.add Link(name: page.title, path: page.path)

  var docLinks: seq[Link]
  for docLink in config.links:
    docLinks.add Link(name: docLink.title, path: $docLink.href)

  let url =
    if isHexPublish == dcHexPublish: "https://" & config.name.replace("_", "-") & ".hexdocs.pm"
    else: ""

  # https://github.com/gleam-lang/gleam/issues/3020
  var links = docLinks
  if config.repository.isSome:
    links.add Link(name: "Repository", path: config.repository.get.url)
  if isHexPublish == dcHexPublish:
    links.add Link(name: "Hex", path: "https://hex.pm/packages/" & config.name)

  var files: seq[OutputFile]
  var searchItems: seq[SearchItem]

  var modulesLinks: seq[Link]
  for m in modules:
    modulesLinks.add Link(path: m.name & ".html", name: m.name.split('/').join("<wbr />/"))
  modulesLinks.sort(cmp)

  let root = fs.canonicalise(paths.root)

  let common = {
    "gleam_version": str(CompilerVersion),
    "links": linksValue(links),
    "pages": linksValue(pages),
    "modules": linksValue(modulesLinks),
    "project_name": str(config.name),
    "project_version": str($config.version),
    "rendering_timestamp": str(renderingTimestamp),
    "url": str(url),
  }

  # Generate user-supplied (or README) pages
  for page in documentationConfig.docsPages:
    let path = io.joinPath(paths.root, page.source)
    # Files are not permitted to be read from outside the project root.
    var content = ""
    var canonical = ""
    var found = true
    try:
      canonical = fs.canonicalise(path)
    except CatchableError:
      found = false
    if found:
      if canonical.startsWithPath(root):
        content = fs.read(canonical)
      else:
        raise compileFailure(Error(kind: ekDocumentationPageOutsidePackage,
                                   vDocumentationPageOutsidePackage: canonical))
    let renderedContent = renderMarkdown(content, msStandalone)
    let unnest = pageUnnest(page.path)

    let pagePathWithoutExtension = page.path.withExtension("")
    let pageTitle =
      # The index page, such as README, should not push it's page title
      if pagePathWithoutExtension == "index": config.name & " · v" & $config.version
      # Other page title's should say so
      else: page.title & " · " & config.name & " · v" & $config.version
    let pageMetaDescription =
      if pagePathWithoutExtension == "index": config.description else: ""

    var context = common.toTable
    context["page_title"] = str(pageTitle)
    context["page_meta_description"] = str(pageMetaDescription)
    context["file_path"] = str(page.path)
    context["content"] = str(renderedContent)
    context["unnest"] = str(unnest)

    files.add OutputFile(path: page.path, content: Content(kind: ckText,
      vText: renderTemplate("documentation_page.html", context)))

    searchItems.add searchItemForPage(config.name, page.path, content)

  # Generate module documentation pages
  for module in modules:
    let name = module.name
    let unnest = pageUnnest(module.name)

    # Read module src & create line number lookup structure
    let sourceLinks = newSourceLinker(paths, config, module)

    let documentationContent = module.ast.documentation.join("\n")
    let renderedDocumentation = renderMarkdown(documentationContent, msComment)

    let printer = newDocsPrinter(module.ast.typeInfo.package, module.name,
                                 module.ast.names, documentationConfig.dependencies)

    let types = printer.typeDefinitions(sourceLinks, module.ast.definitions)
    let values = printer.valueDefinitions(sourceLinks, module.ast.definitions)

    for typ in types: searchItems.add searchItemForType(module.name, typ)
    for value in values: searchItems.add searchItemForValue(module.name, value)
    searchItems.add searchItemForModule(module)

    let pageTitle = name & " · " & config.name & " · v" & $config.version
    let path = module.name & ".html"

    var typeValues, valueValues: seq[Value]
    for typ in types: typeValues.add typeValue(typ)
    for value in values: valueValues.add valueValue(value)

    var context = common.toTable
    context["unnest"] = str(unnest)
    context["documentation"] = str(renderedDocumentation)
    context["page_title"] = str(pageTitle)
    context["page_meta_description"] = str("")
    context["module_name"] = str(name)
    context["file_path"] = str(path)
    context["types"] = list(typeValues)
    context["values"] = list(valueValues)

    files.add OutputFile(path: path, content: Content(kind: ckText,
      vText: renderTemplate("documentation_module.html", context)))

  # Render static assets
  for (path, text) in textAssets:
    files.add OutputFile(path: path, content: Content(kind: ckText, vText: text))

  files.add OutputFile(path: "search-data.json", content: Content(kind: ckText,
    vText: SearchData(items: searchItems).toJson))

  files.add OutputFile(path: "js/index.js", content: Content(kind: ckText, vText: indexJs))

  # web fonts:
  for i, name in fontNames:
    files.add OutputFile(path: "fonts/" & name,
                         content: Content(kind: ckBinary, vBinary: toBytes(fonts[i])))

  files
