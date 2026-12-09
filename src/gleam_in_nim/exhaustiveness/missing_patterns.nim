## port-of: compiler-core/src/exhaustiveness/missing_patterns.rs
## port-status: conformant
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/exhaustiveness/missing_patterns.rs.

## The patterns a `case` does not cover, printed as Gleam: what the error
## for an inexhaustive `case` or `let` lists.
##
## Upstream `missing_patterns.rs` and `printer.rs` use each other (the printer
## prints the `Term`s defined here), and Nim modules cannot, so the printer is
## an include file of this module (`printer.nim`).

import std/[options, sets, strutils, tables]
import ../[exhaustiveness, reinterpret]

type
  VariantField* = object
    label*: Option[string]
    variable*: Variable

  TermKind* = enum
    tmVariant
    tmTuple
    tmInfinite
    tmEmptyList
    tmList

  TermVariant* = object of StructVariant
    variable*: Variable
    name*: string
    module*: string
    fields*: seq[VariantField]

  TermTuple* = object of StructVariant
    variable*: Variable
    elements*: seq[Variable]

  TermInfinite* = object of StructVariant
    variable*: Variable

  TermEmptyList* = object of StructVariant
    variable*: Variable

  TermList* = object of StructVariant
    variable*: Variable
    first*: Variable
    rest*: Variable

  Term* = object
    ## Information about a single constructor/value (aka term) being tested, used
    ## to build a list of names of missing patterns.
    case kind*: TermKind
    of tmVariant: vVariant*: TermVariant
    of tmTuple: vTuple*: TermTuple
    of tmInfinite: vInfinite*: TermInfinite
    of tmEmptyList: vEmptyList*: TermEmptyList
    of tmList: vList*: TermList

func variable*(self: Term): Variable =
  case self.kind
  of tmVariant: self.vVariant.variable
  of tmTuple: self.vTuple.variable
  of tmInfinite: self.vInfinite.variable
  of tmEmptyList: self.vEmptyList.variable
  of tmList: self.vList.variable

include ./printer

type MissingPatternsGenerator = object
  subjects: seq[Variable]
  terms: seq[Term]
  missing: OrderedSet[string] ## `IndexSet`: in the order they were found.
  environment: CaseEnvironment
  printer: Printer

proc newMissingPatternsGenerator(
    subjects: seq[Variable], environment: CaseEnvironment): MissingPatternsGenerator =
  MissingPatternsGenerator(
    subjects: subjects,
    environment: environment,
    printer: newPrinter(environment.currentModule, environment.names.borrow))

func printTerms(self: MissingPatternsGenerator, mapping: Table[int, int]): string =
  self.printer.printTerms(self.subjects, self.terms, mapping)

proc addMissingPatterns(self: var MissingPatternsGenerator, node: Decision)

proc checkToTerm(self: MissingPatternsGenerator, variable: Variable, check: RuntimeCheck): Term =
  case check.kind
  of rcInt, rcFloat, rcString, rcBitArray, rcStringPrefix:
    Term(kind: tmInfinite, vInfinite: TermInfinite(variable: variable))

  of rcTuple:
    Term(kind: tmTuple,
      vTuple: TermTuple(variable: variable, elements: check.vTuple.elements))

  of rcVariant:
    let variant = check.vVariant
    let named = variable.typ.namedTypeName
    doAssert named.isSome, "Should be a named type"
    let (module, typeName) = named.get

    let constructors = self.environment.getConstructorsForType(module, typeName)
    doAssert constructors != nil, "Custom type constructor must have custom type kind"
    doAssert variant.index < constructors[].variants.len,
      "Custom type constructor exist for type"
    let name = constructors[].variants[variant.index].name

    var fields: seq[VariantField]
    for index, fieldVariable in variant.fields:
      let label =
        if index in variant.labels: some(variant.labels[index]) else: none(string)
      fields.add VariantField(label: label, variable: fieldVariable)

    Term(kind: tmVariant, vVariant: TermVariant(
      variable: variable, name: name, module: module, fields: fields))

  of rcNonEmptyList:
    Term(kind: tmList, vList: TermList(
      variable: variable, first: check.vNonEmptyList.first, rest: check.vNonEmptyList.rest))

  of rcEmptyList:
    Term(kind: tmEmptyList, vEmptyList: TermEmptyList(variable: variable))

proc addMissingPatternsAfterCheck(
    self: var MissingPatternsGenerator, variable: Variable, check: RuntimeCheck,
    body: Decision) =
  let term = self.checkToTerm(variable, check)
  self.terms.add term
  self.addMissingPatterns(body)
  discard self.terms.pop

proc addMissingPatterns(self: var MissingPatternsGenerator, node: Decision) =
  case node.kind
  of deRun: discard

  of deGuard: self.addMissingPatterns(node.vGuard.ifFalse[])

  of deFail:
    # At this point the terms stack looks something like this:
    # `[term, term + arguments, term, ...]`. To construct a pattern
    # name from this stack, we first map all variables to their
    # term indexes. This is needed because when a term defines
    # arguments, the terms for those arguments don't necessarily
    # appear in order in the term stack.
    #
    # This mapping is then used when (recursively) generating a
    # pattern name.
    var mapping = initTable[int, int]()
    for index, step in self.terms:
      mapping[step.variable.id] = index
    let pattern = self.printTerms(mapping)

    self.missing.incl pattern

  of deSwitch:
    let switch = node.vSwitch
    for (check, body) in switch.choices:
      self.addMissingPatternsAfterCheck(switch.`var`, check, body)

    let fallbackCheck = switch.fallbackCheck
    case fallbackCheck.kind
    of fcInfiniteCatchAll:
      self.addMissingPatterns(switch.fallback[])
    of fcRuntimeCheck:
      self.addMissingPatternsAfterCheck(
        switch.`var`, fallbackCheck.vRuntimeCheck.check[], switch.fallback[])
    of fcCatchAll:
      for check in fallbackCheck.vCatchAll.ignoredChecks:
        self.addMissingPatternsAfterCheck(switch.`var`, check, switch.fallback[])

proc missingPatterns*(caseResult: CompileCaseResult, environment: CaseEnvironment): seq[string] =
  ## Returns a list of patterns not covered by the match expression.
  let subjects = caseResult.compiledCase.subjectVariables
  var generator = newMissingPatternsGenerator(subjects, environment)
  generator.addMissingPatterns(caseResult.compiledCase.tree)

  for pattern in generator.missing:
    result.add pattern
