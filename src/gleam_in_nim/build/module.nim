## port-part-of: compiler-core/src/build.rs
## (`Module`, a compiled module of the build, with `attach_doc_and_module_comments`; `Package`, `Compile`, `Codegen`; and the codegen configurations)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-core/src/build.rs.

## A module that the package compiler has analysed: its source, where it came
## from, and its typed syntax tree.
##
## Upstream calls it `build::Module`. The port calls it `BuildModule`, since
## `ast.Module[Info, Definitions]` is the syntax tree and Nim does not tell two
## types of one name apart.

import std/[algorithm, options, strutils, tables, times]
import ../[ast, build, config, src_span]
import ../parse/extra
import ../typ/module_interface

type
  BuildModule* = object
    name*: string
    code*: string
    mtime*: Time
    inputPath*: string
    origin*: Origin
    ast*: TypedModule
    extra*: ModuleExtra
    dependencies*: seq[(string, SrcSpan)]

  ErlangOutput* = enum
    ## Whether the Erlang generator writes the abstract format (`.abstr`) or
    ## Erlang source (`.erl`).
    eoBinary
    eoTextual

  ErlangAppCodegenConfiguration* = object
    includeDevDeps*: bool
    packageNameOverrides*: Table[string, string]
      ## Some packages have a different OTP application name than their package
      ## name, as rebar3 (and Mix?) support this. The .app file must use the
      ## OTP name, not the package name.

  TargetCodegenConfigurationKind* = enum
    tcJavaScript
    tcErlang

  TargetCodegenConfiguration* = object
    case kind*: TargetCodegenConfigurationKind
    of tcJavaScript:
      emitTypescriptDefinitions*: bool
      emitSourceMaps*: bool
      preludeLocation*: string
    of tcErlang:
      appFile*: Option[ErlangAppCodegenConfiguration]
      output*: ErlangOutput

func target*(self: TargetCodegenConfiguration): Target =
  case self.kind
  of tcJavaScript: tgJavaScript
  of tcErlang: tgErlang

func erlangName*(self: BuildModule): string = moduleErlangName(self.name)

func compiledErlangPath*(self: BuildModule): string =
  ## This is where the compiled binary `.abstr` file can be found.
  moduleErlangName(self.name) & ".abstr"

func compiledTextualErlangPath*(self: BuildModule): string =
  ## If compiling to textual Erlang files, this is where the compiled `.erl`
  ## file can be found.
  moduleErlangName(self.name) & ".erl"

# -- Doc comments --------------------------------------------------------------

type
  DocumentableKind = enum
    dkImport, dkConstant, dkCustomType, dkTypeAlias, dkFunction

  Documentable = object
    ## Upstream `DocumentableDefinition`: a definition by reference. Here, the
    ## kind and the index in its list of `TypedDefinitions`.
    kind: DocumentableKind
    index: int
    location: SrcSpan

proc docCommentsBefore(spans: seq[SrcSpan], next: var int, extra: ModuleExtra,
                       byte: int, src: string): (int, seq[string]) =
  ## Upstream `doc_comments_before`: takes the doc comments that start before
  ## `byte`, dropping those followed by a regular comment.
  var comments: seq[string]
  var commentStart = high(int) # upstream `u32::MAX`: only a sentinel, never returned
  while next < spans.len:
    let span = spans[next]
    if span.start > byte: break
    if extra.hasCommentBetween(span.stop, byte):
      # We ignore doc comments that come before a regular comment.
      inc next
      continue
    inc next
    if span.start < commentStart: commentStart = span.start
    comments.add initComment(span, src).content
  (commentStart, comments)

proc putDoc(definitions: var TypedDefinitions, d: Documentable, doc: (int, string)) =
  case d.kind
  of dkImport: discard
  of dkFunction: definitions.functions[d.index].documentation = some(doc)
  of dkTypeAlias: definitions.typeAliases[d.index].documentation = some(doc)
  of dkCustomType: definitions.customTypes[d.index].documentation = some(doc)
  of dkConstant: definitions.constants[d.index].documentation = some(doc)

proc attachDocAndModuleComments*(self: var BuildModule) =
  # Module Comments
  self.ast.documentation = @[]
  for span in self.extra.moduleComments:
    self.ast.documentation.add initComment(span, self.code).content
  self.ast.typeInfo.documentation = self.ast.documentation

  # Order definitions to avoid misassociating doc comments after the
  # order has changed during compilation.
  var definitions: seq[Documentable]
  template collect(list: untyped, k: DocumentableKind) =
    # By index: `pairs` would copy each definition into its tuple.
    for i in 0 ..< self.ast.definitions.list.len:
      definitions.add Documentable(kind: k, index: i,
        location: self.ast.definitions.list[i].location)
  collect(imports, dkImport)
  collect(constants, dkConstant)
  collect(customTypes, dkCustomType)
  collect(typeAliases, dkTypeAlias)
  collect(functions, dkFunction)
  # `sorted_by_key` is a stable sort, by `SrcSpan`'s derived order.
  definitions.sort(proc (a, b: Documentable): int =
    cmp((a.location.start, a.location.stop), (b.location.start, b.location.stop)))

  # Doc Comments
  let spans = self.extra.docComments
  var next = 0
  for definition in definitions:
    let (docsStart, docs) = docCommentsBefore(spans, next, self.extra,
                                              definition.location.start, self.code)
    if docs.len > 0:
      self.ast.definitions.putDoc(definition, (docsStart, docs.join("\n")))

    if definition.kind == dkCustomType:
      template customType: untyped = self.ast.definitions.customTypes[definition.index]
      for c in 0 ..< customType.constructors.len:
        let (docsStart, docs) = docCommentsBefore(spans, next, self.extra,
          customType.constructors[c].location.start, self.code)
        if docs.len > 0:
          customType.constructors[c].putDoc((docsStart, docs.join("\n")))

        for a in 0 ..< customType.constructors[c].arguments.len:
          let (docsStart, docs) = docCommentsBefore(spans, next, self.extra,
            customType.constructors[c].arguments[a].location.start, self.code)
          if docs.len > 0:
            customType.constructors[c].arguments[a].putDoc((docsStart, docs.join("\n")))

# -- What the project compiler asks for and gives back --------------------------

type
  Compile* = enum
    cpAll ## The default compiler behaviour, compile all packages.
    cpDepsOnly ## Only compile the dependency packages, skipping the root package.

  Codegen* = enum
    cgAll
    cgDepsOnly
    cgNone

  Package* = object
    ## A compiled package: its configuration and its modules.
    config*: PackageConfig
    modules*: seq[BuildModule]
    cachedModuleNames*: seq[string]

func shouldCodegen*(self: Codegen, isRootPackage: bool): bool =
  case self
  of cgAll: true
  of cgDepsOnly: not isRootPackage
  of cgNone: false

proc attachDocAndModuleComments*(self: var Package) =
  for module in self.modules.mitems:
    module.attachDocAndModuleComments()
