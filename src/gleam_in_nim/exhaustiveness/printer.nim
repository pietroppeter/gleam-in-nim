## port-of: compiler-core/src/exhaustiveness/printer.rs
## port-status: conformant
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2024 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/exhaustiveness/printer.rs.

# Included by `missing_patterns.nim`, after `Term`: see the top of that file.

type Printer* = object
  names: Borrowed[Names]
    ## Upstream borrows the names; a copy cost a table per `let assert`.
  currentModule: string ## This is the module that is being currently analysed.

func newPrinter*(currentModule: string, names: Borrowed[Names]): Printer =
  Printer(currentModule: currentModule, names: names)

func print(self: Printer, term: Term, terms: seq[Term], mapping: Table[int, int],
    buffer: var string)

func printList(self: Printer, term: Term, terms: seq[Term], mapping: Table[int, int],
    buffer: var string) =
  case term.kind
  of tmInfinite, tmVariant, tmTuple: buffer.add '_'

  of tmEmptyList: discard

  of tmList:
    let list = term.vList
    if list.first.id in mapping:
      self.print(terms[mapping[list.first.id]], terms, mapping, buffer)
    else:
      buffer.add '_'

    if list.rest.id in mapping:
      let rest = terms[mapping[list.rest.id]]
      case rest.kind
      of tmEmptyList: discard
      of tmVariant, tmTuple, tmInfinite, tmList:
        buffer.add ", "
        self.printList(rest, terms, mapping, buffer)
    else:
      buffer.add ", .."

func print(self: Printer, term: Term, terms: seq[Term], mapping: Table[int, int],
    buffer: var string) =
  case term.kind
  of tmVariant:
    let variant = term.vVariant
    let isDefinedInCurrentModule = variant.module == self.currentModule
    let isInternal = variant.variable.typ.namedTypePublicity.get(Publicity(kind: pbPublic)).isInternal

    # We don't want to expose information about an internal type,
    # making it easy to rely on its internal structure.
    # So what we do is we just show a catch all pattern `_` for
    # those.
    # We do this only if the internal type is defined in a
    # different module from the one being analysed, otherwise it's
    # totally fair to want to match on such type.
    if isInternal and not isDefinedInCurrentModule:
      buffer.add '_'
      return

    let context = self.names[].namedConstructor(variant.module, variant.name)
    let (module, name) =
      case context.kind
      of nciQualified: (some(context.vQualified[0]), context.vQualified[1])
      of nciUnqualified: (none(string), context.vUnqualified)
      of nciUnimported:
        let path = context.vUnimported[0]
        (some(path[path.rfind('/') + 1 .. ^1]), context.vUnimported[1])

    if module.isSome:
      buffer.add module.get
      buffer.add '.'
    buffer.add name

    if variant.fields.len == 0:
      return
    buffer.add '('
    for i, field in variant.fields:
      if i != 0:
        buffer.add ", "

      var hasLabel = false

      if field.label.isSome:
        buffer.add field.label.get
        buffer.add ':'
        hasLabel = true

      if field.variable.id in mapping:
        let fieldTerm = terms[mapping[field.variable.id]]
        # If it is an infinite term and this field is labelled, it is generally
        # more useful to print just the label using label shorthand syntax.
        # For example, printing `Person(name:, age:)` instead of
        # `Person(name: _, age: _)`.
        if not (fieldTerm.kind == tmInfinite and hasLabel):
          # If this field has a label, the current buffer looks like `label:`,
          # so we want to print a space before printing the pattern for it.
          # If there is no label, we don't need to print the space.
          if hasLabel:
            buffer.add ' '
          self.print(fieldTerm, terms, mapping, buffer)
      elif not hasLabel:
        buffer.add '_'
    buffer.add ')'

  of tmTuple:
    buffer.add "#("
    for i, variable in term.vTuple.elements:
      if i != 0:
        buffer.add ", "

      if variable.id in mapping:
        self.print(terms[mapping[variable.id]], terms, mapping, buffer)
      else:
        buffer.add '_'
    buffer.add ')'

  of tmInfinite: buffer.add '_'
  of tmEmptyList: buffer.add "[]"
  of tmList:
    buffer.add '['
    self.printList(term, terms, mapping, buffer)
    buffer.add ']'

func printTerms*(self: Printer, subjects: seq[Variable], terms: seq[Term],
    mapping: Table[int, int]): string =
  for i, subject in subjects:
    if i != 0:
      result.add ", "

    if subject.id in mapping:
      self.print(terms[mapping[subject.id]], terms, mapping, result)
    else:
      result.add '_'
