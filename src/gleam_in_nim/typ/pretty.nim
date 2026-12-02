## port-of: compiler-core/src/type_/pretty.rs
## port-status: verified
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/type_/pretty.rs.

## A printer of types as Gleam writes them, `fn(a, Int) -> List(a)`, with
## letters for the type variables in the order they are met. It knows no
## module names: a type is qualified with its module only when another type
## of the same name, from another module, was printed before it. (The
## printer that the error messages use, with the names of the imports, is
## `type_/printer.rs`.)
##
## Upstream builds the document in an arena; the port of the pretty printer
## has none (see `pretty.nim`). `imbl::HashMap` is a `Table`: it is only
## looked up, never iterated.

import std/[strutils, tables]
import ../typ
import ../pretty as pretty_arena

const INDENT = 2

type Printer* = object
  names: Table[uint64, string]
  uid: uint64
  printedTypes: Table[string, string]
    ## A mapping of printd type names to the module that they are defined in.

proc initPrinter*(): Printer =
  ## Upstream `Printer::new`.
  Printer()

proc withNames*(self: var Printer, names: Table[uint64, string]) =
  self.names = names

proc print(self: var Printer, typ: Type): Document

proc prettyPrint*(self: var Printer, typ: Type, initialIndent: int): string =
  ## Render a Type as a well formatted string.
  toDoc(" ".repeat(initialIndent))
    .append(self.print(typ))
    .nest(initialIndent)
    .toPrettyString(80)

proc nameClashesIfUnqualified(self: var Printer, typ: string, module: string): bool =
  if typ notin self.printedTypes:
    false
  elif module == self.printedTypes[typ]:
    false
  else:
    true

proc nextLetter(self: var Printer): string =
  const alphabetLength = 26'u64
  const charOffset = 97'u64
  var chars: seq[char]
  var n: uint64
  var rest = self.uid
  while true:
    n = rest mod alphabetLength
    rest = rest div alphabetLength
    chars.add char(n + charOffset)
    if rest == 0:
      break
    rest -= 1
  self.uid += 1
  for i in countdown(chars.high, 0):
    result.add chars[i]

proc genericTypeVar*(self: var Printer, id: uint64): Document =
  if id in self.names:
    let n = self.names[id]
    self.printedTypes[n] = ""
    toDoc(n)
  else:
    let n = self.nextLetter()
    self.names[id] = n
    self.printedTypes[n] = ""
    toDoc(n)

proc typeVarDoc(self: var Printer, typ: TypeVar): Document =
  case typ.kind
  of tvLink: self.print(typ.vLink.typ)
  of tvUnbound: self.genericTypeVar(typ.vUnbound.id)
  of tvGeneric: self.genericTypeVar(typ.vGeneric.id)

proc argumentsToGleamDoc(self: var Printer, arguments: seq[Type]): Document =
  if arguments.len == 0:
    return emptyDocument
  var docs: seq[Document]
  for typ in arguments:
    docs.add self.print(typ).group
  let arguments = docs.join(commaBreakDocument)
  emptyBreakDocument.append(arguments).nest(INDENT).append(trailingCommaBreakDocument).group

proc qualifyTypeName(module: string, typeName: string): Document =
  docvec(module, ".", typeName)

proc print(self: var Printer, typ: Type): Document =
  case typ.kind
  of tpNamed:
    let (name, module, arguments) = (typ.vNamed.name, typ.vNamed.module, typ.vNamed.arguments)
    let doc =
      if self.nameClashesIfUnqualified(name, module):
        qualifyTypeName(module, name)
      else:
        self.printedTypes[name] = module
        toDoc(name)
    if arguments.len == 0:
      doc
    else:
      docvec(
        doc, openParenDocument, self.argumentsToGleamDoc(arguments), closeParenDocument
      )
  of tpFn:
    fnOpenParenDocument
      .append(self.argumentsToGleamDoc(typ.vFn.arguments))
      .append(closeParenSlimArrowDocument)
      .append(breakableSpaceDocument.append(self.print(typ.vFn.returns)).nest(INDENT).group)
  of tpVar:
    self.typeVarDoc(typ.vVar.typ)
  of tpTuple:
    self.argumentsToGleamDoc(typ.vTuple.elements).surround(
      openTupleDocument, closeParenDocument
    )
