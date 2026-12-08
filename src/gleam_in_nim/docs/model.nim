## port-part-of: compiler-core/src/docs.rs
## (the types the type printer fills and the templates show, `Dependency`, and the Markdown helpers)
## port-status: verified
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-core/src/docs.rs.

## What a documentation page says about a type or a value, and how its doc
## comments become HTML.
##
## Upstream keeps these in `docs.rs`, next to `generate_html`, and the type
## printer (`docs/printer.rs`) reaches them through `super::`. Nim modules
## cannot import each other in a circle, so they live here, and both
## `docs.nim` and `docs/printer.nim` import them.

import std/[options, strutils]
import ../hexpm/version
import ../pulldown_cmark/[html, types]

type
  DependencyKind* = enum
    dkHex, dkPath, dkGit

  Dependency* = object
    ## Like `ManifestPackage`, but lighter and cheaper to clone as it is all
    ## that we need for printing documentation.
    version*: Version
    kind*: DependencyKind

  TypeConstructorArg* = object
    name*: string
    doc*: string
    textDocumentation*: string

  TypeConstructor* = object
    definition*: string
    rawDefinition*: string
    documentation*: string
    textDocumentation*: string
    arguments*: seq[TypeConstructorArg]

  TypeDefinition* = object
    name*: string
    definition*: string
    rawDefinition*: string
    documentation*: string
    constructors*: seq[TypeConstructor]
    textDocumentation*: string
    sourceUrl*: string
    deprecationMessage*: string
    opaque*: bool

  DocsValues* = object
    name*: string
    definition*: string
    rawDefinition*: string
    documentation*: string
    textDocumentation*: string
    sourceUrl*: string
    deprecationMessage*: string

  MarkdownSource* = enum
    ## Where a Markdown string to render comes from.
    msComment
      ## The documentation of a definition or a module: each line starts with
      ## the space that followed `///`.
    msStandalone ## A Markdown file, such as a README.md.

func cmpFields[T](a, b: T): int =
  ## `#[derive(Ord)]`: field by field, in the order they are declared.
  for x, y in fields(a, b):
    when x is seq:
      for i in 0 ..< min(x.len, y.len):
        let c = cmpFields(x[i], y[i])
        if c != 0: return c
      let c = cmp(x.len, y.len)
      if c != 0: return c
    else:
      let c = cmp(x, y)
      if c != 0: return c
  0

func cmp*(a, b: TypeConstructorArg): int = cmpFields(a, b)
func cmp*(a, b: TypeConstructor): int = cmpFields(a, b)
func cmp*(a, b: TypeDefinition): int = cmpFields(a, b)
func cmp*(a, b: DocsValues): int = cmpFields(a, b)

proc renderMarkdown*(text: string, source: MarkdownSource): string =
  let text =
    case source
    of msStandalone: text
    of msComment:
      # Doc comments start with "///\s", which can confuse the markdown parser
      # and prevent tables from rendering correctly, so remove that first space.
      var lines = text.split('\n')
      for line in lines.mitems:
        if line.startsWith(' '): line = line[1 .. ^1]
      lines.join("\n")
  renderHtml(text, allOptions)

func textDocumentation*(doc: Option[(int, string)]): string =
  let rawText = if doc.isSome: doc.get[1] else: ""
  # TODO: parse markdown properly and extract the text nodes
  rawText.replace("```gleam", "").replace("```", "")

proc markdownDocumentation*(doc: Option[(int, string)]): string =
  if doc.isSome: renderMarkdown(doc.get[1], msComment) else: ""
