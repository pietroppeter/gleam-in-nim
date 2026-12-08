## port-part-of: compiler-core/src/error.rs
## (`FailedModule`, `failed_module_diagnostics` and the helpers it uses: the messages of the type errors)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2019 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/error.rs.

## The messages of the type checker's errors: the arm `Error::Type` of
## `Error::to_diagnostics`, which is upstream's longest function. In a module
## of its own so that `error.nim` stays a list of arms; it exports what
## `error.nim` needs.
##
## Each error becomes one `Diagnostic`. Upstream writes every one of them out
## in full; here `at` builds the location, which is always in the module that
## failed, and `diagnostic` the rest, so an arm is its text and its labels.

import std/[algorithm, options, sequtils, strformat, strutils, unicode]
import ../[ast, build, diagnostic, src_span, strings, typ]
import ../typ/[error, printer, type_printer]
import ./[edit_distance, wrap]

type FailedModule* = object
  ## A module for which type checking failed.
  path*: string
  src*: string
  errors*: seq[error.Error]
  names*: Names

# -- Helpers -------------------------------------------------------------------

func commaSeparatedList(items: seq[string]): string =
  case items.len
  of 0: ""
  of 2: items[0] & " and " & items[1]
  else:
    items[0 ..< ^1].join(", ") & ", and " & items[^1]

proc editDistanceWithSubstrings(a, b: string, limit: int): Option[int] =
  let n = a.runeLen
  let m = b.runeLen

  # Check one isn't less than half the length of the other. If this is true then there is a
  # big difference in length.
  let bigLenDiff = (n * 2) < m or (m * 2) < n
  let lenDiff = abs(m - n)
  let distance = editDistance(a, b, limit + lenDiff)
  if distance.isNone:
    return none(int)

  # This is the crux, subtracting length difference means exact substring matches will now be 0
  var score = distance.get - lenDiff

  # If the score is 0 but the words have different lengths then it's a substring match not a full
  # word match
  score =
    if score == 0 and lenDiff > 0 and not bigLenDiff:
      1 # Exact substring match, but not a total word match so return non-zero
    elif not bigLenDiff:
      # Not a big difference in length, discount cost of length difference
      score + (lenDiff + 1) div 2
    else:
      # A big difference in length, add back the difference in length to the score
      score + lenDiff

  if score <= limit: some(score) else: none(int)

proc didYouMean*(name: string, options: seq[string]): Option[string] =
  ## Returns a "Did you mean ...?" suggestion using the string from `options`
  ## that's most similar to `name`.

  # If only one option is given, return that option.
  # This seems to solve the `unknown_variable_3` test.
  if options.len == 1:
    return some(&"Did you mean `{options[0]}`?")

  # Check for case-insensitive matches.
  # This solves the comparison to small and single character terms,
  # such as the test on `type_vars_must_be_declared`.
  for option in options:
    if option.toLowerAscii == name.toLowerAscii:
      return some(&"Did you mean `{option}`?")

  # Calculate the threshold as one third of the name's length, with a minimum of 1.
  let threshold = max(name.runeLen div 3, 1)

  # Filter and sort options based on edit distance.
  var best = none((string, int))
  for option in options.filterIt(it != CAPTURE_VARIABLE).sorted:
    let distance = editDistanceWithSubstrings(option, name, threshold)
    # `min_by_key` keeps the first of equal keys.
    if distance.isSome and (best.isNone or distance.get < best.get[1]):
      best = some((option, distance.get))
  best.map(proc (b: (string, int)): string = &"Did you mean `{b[0]}`?")

func toOrdinal(value: int): string =
  # All numbers starting with 1 end in `th` (11th, 12th, 13th, etc.)
  if value div 10 == 1: return &"{value}th"
  case value mod 10
  of 1: &"{value}st"
  of 2: &"{value}nd"
  of 3: &"{value}rd"
  else: &"{value}th"

func at(m: FailedModule, text: Option[string], span: SrcSpan,
    extraLabels: seq[ExtraLabel] = @[]): Option[Location] =
  ## The location of a diagnostic: always in the module that failed.
  some(Location(label: Label(text: text, span: span), path: m.path, src: m.src,
    extraLabels: extraLabels))

func at(m: FailedModule, text: string, span: SrcSpan,
    extraLabels: seq[ExtraLabel] = @[]): Option[Location] =
  m.at(some(text), span, extraLabels)

func at(m: FailedModule, span: SrcSpan, extraLabels: seq[ExtraLabel] = @[]): Option[Location] =
  m.at(none(string), span, extraLabels)

func extra(text: string, span: SrcSpan): ExtraLabel =
  ExtraLabel(label: Label(text: some(text), span: span))

func diagnostic(title, text: string, location: Option[Location],
    hint = none(string)): Diagnostic =
  Diagnostic(title: title, text: text, hint: hint, level: Level.Error, location: location)

proc writeCycle(buffer: var string, cycle: seq[string]) =
  buffer.add "\n    ┌─────┐\n"
  for index, name in cycle:
    if index != 0:
      buffer.add "    │     ↓\n"
    buffer.add "    │     "
    buffer.add name
    buffer.add '\n'
  buffer.add "    └─────┘\n"

func hintNumericMessage(alt: string, typ: string): string =
  &"The {alt} operator can be used with {typ}s\n"

func hintStringMessage(): string =
  wrap("Strings can be joined using the `<>` operator.")

func hintAlternativeOperator(op: BinOp, given: Type): Option[string] =
  if given.isFloat:
    case op
    of boAddInt: return some(hintNumericMessage("+.", "Float"))
    of boDivInt: return some(hintNumericMessage("/.", "Float"))
    of boGtEqInt: return some(hintNumericMessage(">=.", "Float"))
    of boGtInt: return some(hintNumericMessage(">.", "Float"))
    of boLtEqInt: return some(hintNumericMessage("<=.", "Float"))
    of boLtInt: return some(hintNumericMessage("<.", "Float"))
    of boMultInt: return some(hintNumericMessage("*.", "Float"))
    of boSubInt: return some(hintNumericMessage("-.", "Float"))
    else: discard
  if given.isInt:
    case op
    of boAddFloat: return some(hintNumericMessage("+", "Int"))
    of boDivFloat: return some(hintNumericMessage("/", "Int"))
    of boGtEqFloat: return some(hintNumericMessage(">=", "Int"))
    of boGtFloat: return some(hintNumericMessage(">", "Int"))
    of boLtEqFloat: return some(hintNumericMessage("<=", "Int"))
    of boLtFloat: return some(hintNumericMessage("<", "Int"))
    of boMultFloat: return some(hintNumericMessage("*", "Int"))
    of boSubFloat: return some(hintNumericMessage("-", "Int"))
    else: discard
  if given.isString and op in {boAddInt, boAddFloat}:
    return some(hintStringMessage())
  none(string)

func hintWrapValueInResult(expected: Type, given: Type): Option[string] =
  let expected = collapseLinks(expected)
  let types = expected.resultTypes
  if types.isNone:
    return none(string)
  let (expectedOkType, expectedErrorType) = types.get

  # Unbound type variables are trivially matched by `same_as` to any other type,
  # leading to confusing hints. Any `given` type could match one of the `expected`
  # type variables, leading to false positives for the wrap hint.
  if not expectedOkType.isUnbound and given.sameAs(expectedOkType):
    some("Did you mean to wrap this in an `Ok`?")
  elif not expectedErrorType.isUnbound and given.sameAs(expectedErrorType):
    some("Did you mean to wrap this in an `Error`?")
  else:
    none(string)

# -- The errors ----------------------------------------------------------------

proc failedModuleDiagnostic(m: FailedModule, error: error.Error): Diagnostic

proc failedModuleDiagnostics*(failedModule: FailedModule): seq[Diagnostic] =
  ## Upstream: `failed_module_diagnostics`, one diagnostic per error.
  for error in failedModule.errors:
    result.add failedModuleDiagnostic(failedModule, error)

proc failedModuleDiagnostic(m: FailedModule, error: error.Error): Diagnostic =
  let names = m.names
  case error.kind
  of erLiteralFloatOutOfRange:
    let e = error.vLiteralFloatOutOfRange
    diagnostic("Float outside of valid range",
      wrap("This float value is too large to be represented by " &
        "a floating point type: float values must be in the range -1.7976931348623157e308 " &
        "- 1.7976931348623157e308."),
      m.at(e.location))

  of erInvalidImport:
    let e = error.vInvalidImport
    let importingModule = e.importingModule
    let importedModule = e.importedModule
    case e.kind
    of iikSrcImportingTest:
      let text = wrap(&"The application module `{importingModule}` " &
        &"is importing the test module `{importedModule}`.\n\n" &
        "Test modules are not included in production builds so application " &
        &"modules cannot import them. Perhaps move the `{importedModule}` " &
        "module to the src directory.")
      diagnostic("App importing test module", text, m.at("Imported here", e.location))
    of iikSrcImportingDev:
      let text = wrap(&"The application module `{importingModule}` " &
        &"is importing the development module `{importedModule}`.\n\n" &
        "Development modules are not included in production builds so application " &
        &"modules cannot import them. Perhaps move the `{importedModule}` " &
        "module to the src directory.")
      diagnostic("App importing dev module", text, m.at("Imported here", e.location))
    of iikDevImportingTest:
      let text = wrap(&"The development module `{importingModule}` " &
        &"is importing the test module `{importedModule}`.\n\n" &
        "Test modules should only contain test-related code, and not general development " &
        &"code. Perhaps move the `{importedModule}` module to the dev directory.")
      diagnostic("Dev importing test module", text, m.at("Imported here", e.location))

  of erUnknownLabels:
    let e = error.vUnknownLabels
    let otherLabels = e.valid.filterIt(it notin e.supplied)
    let title = if e.unknown.len > 1: "Unknown labels" else: "Unknown label"
    var labels: seq[Label]
    for (label, location) in e.unknown:
      let text = didYouMean(label, otherLabels).get("Unexpected label")
      labels.add Label(text: some(text), span: location)
    doAssert labels.len > 0, "Unknown labels first label"
    let extraLabels = labels[1 .. ^1].mapIt(ExtraLabel(label: it))
    let text =
      if e.valid.len == 0:
        "This constructor does not accept any labelled arguments."
      elif otherLabels.len == 0:
        "You have already supplied all the labelled arguments that this\n" &
          "constructor accepts."
      else:
        var labelText = "It accepts these labels:\n"
        for label in otherLabels.sorted:
          labelText.add "\n    "
          labelText.add label
        labelText
    diagnostic(title, text, some(Location(label: labels[0], path: m.path, src: m.src,
      extraLabels: extraLabels)))

  of erUnexpectedLabelledArg:
    let e = error.vUnexpectedLabelledArg
    let kind = case e.kind
      of ulaFunctionParameter: "function"
      of ulaRecordConstructorArgument: "record constructor"
    let text = &"This argument has been given a label but the {kind} does\n" &
      &"not expect any. Please remove the label `{e.label}`."
    diagnostic("Unexpected labelled argument", text, m.at(e.location))

  of erPositionalArgumentAfterLabelled:
    let e = error.vPositionalArgumentAfterLabelled
    let text = wrap("This unlabeled argument has been " &
      "supplied after a labelled argument.\n" &
      "Once a labelled argument has been supplied all following arguments must\n" &
      "also be labelled.")
    diagnostic("Unexpected positional argument", text, m.at(e.location))

  of erDuplicateImport:
    let e = error.vDuplicateImport
    let text = &"`{e.name}` has been imported multiple times.\n" &
      "Names in a Gleam module must be unique so one will need to be renamed."
    diagnostic("Duplicate import", text, m.at("Reimported here", e.location,
      @[extra("First imported here", e.previousLocation)]))

  of erDuplicateName:
    let e = error.vDuplicateName
    let (firstLocation, secondLocation) =
      if e.locationA.start < e.locationB.start: (e.locationA, e.locationB)
      else: (e.locationB, e.locationA)
    let text = &"`{e.name}` has been defined multiple times.\n" &
      "Names in a Gleam module must be unique so one will need to be renamed."
    diagnostic("Duplicate definition", text, m.at("Redefined here", secondLocation,
      @[extra("First defined here", firstLocation)]))

  of erDuplicateTypeName:
    let e = error.vDuplicateTypeName
    let text = &"The type `{e.name}` has been defined multiple times.\n" &
      "Names in a Gleam module must be unique so one will need to be renamed."
    diagnostic("Duplicate type definition", text, m.at("Redefined here", e.location,
      @[extra("First defined here", e.previousLocation)]))

  of erDuplicateField:
    let e = error.vDuplicateField
    let text = &"The label `{e.label}` has already been defined. Rename this label."
    diagnostic("Duplicate label", text, m.at(e.location))

  of erDuplicateArgument:
    let e = error.vDuplicateArgument
    let text = &"The labelled argument `{e.label}` has already been supplied."
    diagnostic("Duplicate argument", text, m.at(e.location))

  of erRecursiveType:
    let e = error.vRecursiveType
    let text = wrap("I don't know how to work out what type this " &
      "value has. It seems to be defined in terms of itself.")
    diagnostic("Recursive type", text, m.at(e.location),
      hint = some("Add some type annotations and try again."))

  of erNotFn:
    let e = error.vNotFn
    var printer = newPrinter(names)
    let text = "This value is being called as a function but its type is:\n\n    " &
      printer.printType(e.typ)
    diagnostic("Type mismatch", text, m.at(e.location))

  of erUnknownRecordField:
    let e = error.vUnknownRecordField
    let variants = e.unknownField
    var printer = newPrinter(names)

    # Give a hint about what type this value has.
    var text = "The value being accessed has this type:\n\n    " & printer.printType(e.typ) & "\n"

    # Give a hint about what record fields this value has, if any.
    if e.fields.len == 0:
      if variants == ufNoFields:
        text.add "\nIt does not have any fields."
      else:
        text.add "\nIt does not have fields that are common across all variants."
    else:
      text.add "\nIt has these accessible fields:\n"
    for field in e.fields.sorted:
      text.add "\n    ."
      text.add field

    case variants
    of ufAppearsInAVariant:
      let msg = wrap("Note: The field you are trying to access is " &
        "not defined consistently across all variants of this custom type. To fix this, " &
        "ensure that all variants include the field with the same name, position, and " &
        "type.")
      text.add "\n\n"
      text.add msg
    of ufAppearsInAnImpossibleVariant:
      let msg = wrap("Note: The field exists in this custom type " &
        "but is not defined for the current variant. Ensure that you are accessing the " &
        "field on a variant where it is valid.")
      text.add "\n\n"
      text.add msg
    of ufTrulyUnknown, ufNoFields:
      discard

    # Give a hint about Gleam not having OOP methods if it
    # looks like they might be trying to call one.
    case e.usage
    of fauMethodCall:
      let msg = wrap("Gleam is not object oriented, so if you are trying " &
        "to call a method on this value you may want to use the function syntax instead.")
      text.add "\n\n"
      text.add msg
      text.add "\n\n    "
      text.add e.label
      text.add "(value)"
    of fauOther, fauRecordUpdate:
      discard

    let label = didYouMean(e.label, e.fields).get("This field does not exist")
    diagnostic("Unknown record field", text, m.at(label, e.location))

  of erCouldNotUnify:
    let e = error.vCouldNotUnify
    let situation = e.situation
    if situation.isSome and situation.get.kind == uesOperator:
      let op = situation.get.vOperator
      var printer = newPrinter(names)
      let text = &"The {op.name} operator expects arguments of this type:\n\n" &
        &"    {printer.printType(e.expected)}\n\n" &
        "But this argument has this type:\n\n" &
        &"    {printer.printType(e.given)}"
      diagnostic("Type mismatch", text, m.at(e.location),
        hint = hintAlternativeOperator(op, e.given))

    elif situation.isSome and situation.get.kind == uesPipeTypeMismatch:
      # Remap the pipe function type into just the type expected by the pipe.
      let fnExpected = e.expected.fnTypes
      let expected =
        if fnExpected.isSome and fnExpected.get[0].len > 0: some(fnExpected.get[0][0])
        else: none(Type)

      # Remap the argument as well, if it's a function.
      let fnGiven = e.given.fnTypes
      let given =
        if fnGiven.isSome and fnGiven.get[0].len > 0: fnGiven.get[0][0]
        else: e.given

      var printer = newPrinter(names)
      let expectedText =
        if expected.isSome: printer.printType(expected.get)
        else: "    No arguments"
      let text = "The argument is:\n\n" &
        &"    {printer.printType(given)}\n\n" &
        "But function expects:\n\n" &
        &"    {expectedText}"
      diagnostic("Type mismatch", text,
        m.at("This function does not accept the piped type", e.location))

    else:
      var printer = newPrinter(names)
      var text = ""
      if situation.isSome:
        let description = situation.get.description
        if description.isSome:
          text = description.get & "\n\n"
      text.add "Expected type:\n\n    "
      text.add printer.printType(e.expected)
      text.add "\n\nFound type:\n\n    "
      text.add printer.printType(e.given)

      # When the mismatch error comes from a case clause we want to highlight the
      # entire branch (pattern included) when reporting the error; in addition,
      # if the error could be resolved just by wrapping the value in an `Ok`
      # or `Error` we want to add an additional label with this hint below the
      # offending value.
      # In all other cases we just highlight the offending expression, optionally
      # adding the wrapping hint if it makes sense.
      let (mainMessageLocation, mainMessageText) =
        if situation.isSome and situation.get.kind == uesCaseClauseMismatch:
          (situation.get.vCaseClauseMismatch.clauseLocation, none(string))
        else:
          (e.location, hintWrapValueInResult(e.expected, e.given))
      diagnostic("Type mismatch", text, m.at(mainMessageText, mainMessageLocation))

  of erIncorrectTypeArity:
    let e = error.vIncorrectTypeArity
    let givenNumber = e.given
    let expected = case e.expected
      of 0: "no type arguments"
      of 1: "1 type argument"
      else: &"{e.expected} type arguments"
    let given = if givenNumber == 0: "none" else: $givenNumber
    let text = wrap(&"`{e.name}` requires {expected} but {given} where provided.")
    diagnostic("Incorrect arity", text,
      m.at(&"Expected {expected}, got {givenNumber}", e.location))

  of erTypeUsedAsAConstructor:
    let e = error.vTypeUsedAsAConstructor
    let text = wrap(&"`{e.name}` is a type with no parameters, but here it's " &
      "being used as a type constructor.")
    diagnostic("Type used as a type constructor", text,
      m.at("You can remove this", e.location))

  of erIncorrectArity:
    let e = error.vIncorrectArity
    let text =
      if e.labels.len == 0:
        ""
      else:
        let subject = case e.context
          of iacPattern: "pattern"
          of iacFunction: "call"
        let labels = e.labels.mapIt(&"  - {it}").sorted.join("\n")
        &"This {subject} accepts these additional labelled arguments:\n\n{labels}"
    let expected = case e.expected
      of 0: "no arguments"
      of 1: "1 argument"
      else: &"{e.expected} arguments"
    let label = &"Expected {expected}, got {e.given}"
    diagnostic("Incorrect arity", text, m.at(label, e.location))

  of erUnnecessarySpreadOperator:
    let e = error.vUnnecessarySpreadOperator
    let text = wrap(&"This record has {e.arity} fields and you have already " &
      "assigned variables to all of them.")
    diagnostic("Unnecessary spread operator", text, m.at(e.location))

  of erUnsafeRecordUpdate:
    let e = error.vUnsafeRecordUpdate
    let reason = e.reason
    case reason.kind
    of uruUnknownVariant:
      let constructedVariant = reason.vUnknownVariant.constructedVariant
      let text = wrap("This value cannot be used to build an updated " &
        &"`{constructedVariant}` as it could be some other variant.\n\n" &
        "Consider pattern matching on it with a case expression and then " &
        "constructing a new record with its values.")
      diagnostic("Unsafe record update", text,
        m.at(&"I'm not sure this is always a `{constructedVariant}`", e.location))
    of uruWrongVariant:
      let constructedVariant = reason.vWrongVariant.constructedVariant
      let spreadVariant = reason.vWrongVariant.spreadVariant
      let text = wrap(&"This value is a `{spreadVariant}` so " &
        &"it cannot be used to build a `{constructedVariant}`, even if they share some fields.\n\n" &
        "Note: If you want to change one variant of a type into another, you should " &
        "specify all fields explicitly instead of using the record update syntax.")
      diagnostic("Incorrect record update", text,
        m.at(&"This is a `{spreadVariant}`", e.location))
    of uruIncompatibleFieldTypes:
      let r = reason.vIncompatibleFieldTypes
      var printer = newPrinter(names)
      let expectedFieldType = printer.printType(r.expectedFieldType)
      let recordFieldType = printer.printType(r.recordFieldType)
      let recordVariant = printer.printType(r.recordVariant)
      let text = case r.field.kind
        of rfLabelled:
          let label = r.field.vLabelled
          wrap(&"The `{label}` field " &
            &"of this value is a `{recordFieldType}`, but the arguments given to the record " &
            &"update indicate that it should be a `{expectedFieldType}`.\n\n" &
            "Note: If the same type variable is used for multiple fields, all those fields " &
            "need to be updated at the same time if their type changes.")
        of rfUnlabelled:
          wrap(&"The {toOrdinal(r.field.vUnlabelled + 1)} field " &
            &"of this value is a `{recordFieldType}`, but the arguments given to the record " &
            &"update indicate that it should be a `{expectedFieldType}`.\n\n" &
            "Note: Unlabelled fields cannot be updated in a record update, so either add " &
            "a label or use a record constructor.")
      diagnostic("Incomplete record update", text,
        m.at(&"This is a `{recordVariant}`", e.location))

  of erQualifiedTypeMissingName:
    let e = error.vQualifiedTypeMissingName
    diagnostic("Invalid type", "", m.at("This is not a valid type", e.location))

  of erUnknownType:
    let e = error.vUnknownType
    let name = e.name
    let labelText = case e.hint.kind
      of uthAlternativeTypes: didYouMean(name, e.hint.vAlternativeTypes)
      of uthValueInScopeWithSameName: none(string)

    var text = wrap(&"The type `{name}` is not defined or imported in this module.")

    case e.hint.kind
    of uthValueInScopeWithSameName:
      let hint = wrap(&"There is a value in scope with the name `{name}`, " &
        "but no type in scope with that name.")
      text.add '\n'
      text.add hint
    of uthAlternativeTypes:
      discard

    diagnostic("Unknown type", text, m.at(labelText, e.location))

  of erUnknownVariable:
    let e = error.vUnknownVariable
    let name = e.name
    let title = "Unknown variable"

    if e.discardedLocation.isSome:
      let ignoredLocation = e.discardedLocation.get
      Diagnostic(
        title: title,
        text: "",
        hint: some(wrap(&"Change `_{name}` to `{name}` or reference another variable")),
        level: Level.Error,
        location: m.at("So this is not in scope", e.location,
          @[extra("This value is discarded", ignoredLocation)]),
      )
    else:
      let text =
        if e.typeWithNameInScope:
          wrap(&"`{name}` is a type, it cannot be used as a value.")
        else:
          var text =
            if name.len > 0 and name.runeAt(0).isUpper:
              wrap(&"The custom type variant constructor `{name}` is not in scope here.")
            else:
              wrap(&"The name `{name}` is not in scope here.")

          # If there are some suggestions about public values in imported
          # modules put a "did you mean" text after the main message
          if e.possibleModules.len > 0:
            let message =
              if e.possibleModules.len == 1: "\nDid you mean:\n\n"
              else: "\nDid you mean one of these:\n\n"
            text.add message
            for moduleName in e.possibleModules:
              text.add "  - "
              text.add moduleName
              text.add '.'
              text.add name
              text.add '\n'
          text
      diagnostic(title, text, m.at(didYouMean(name, e.variables), e.location))

  of erPrivateTypeLeak:
    let e = error.vPrivateTypeLeak
    var printer = newPrinter(names)

    # TODO: be more precise.
    # - is being returned by this public function
    # - is taken as an argument by this public function
    # - is taken as an argument by this public enum constructor
    # etc
    let text = wrap("The following type is private, but is " &
      "being used by this public export.\n\n" &
      &"    {printer.printType(e.leaked)}\n\n" &
      "Private types can only be used within the module that defines them.")
    diagnostic("Private type used in public interface", text, m.at(e.location))

  of erUnknownModule:
    let e = error.vUnknownModule
    diagnostic("Unknown module", &"No module has been found with the name `{e.name}`.",
      m.at(e.location),
      hint = if e.suggestions.len > 0: some(e.suggestions[0].suggestion(e.name))
             else: none(string))

  of erUnknownModuleType:
    let e = error.vUnknownModuleType
    let name = e.name
    let importedTypeAsValue = e.valueWithSameName
    let text =
      if importedTypeAsValue:
        &"`{name}` is only a value, it cannot be imported as a type."
      else:
        &"The module `{e.moduleName}` does not have a `{name}` type."
    let label =
      if importedTypeAsValue: some(&"Did you mean `{name}`?")
      else: didYouMean(name, e.typeConstructors)
    diagnostic("Unknown module type", text, m.at(label, e.location))

  of erUnknownModuleValue:
    let e = error.vUnknownModuleValue
    let name = e.name
    let moduleName = e.moduleName
    let importedValueAsType = e.typeWithSameName
    let text =
      if importedValueAsType:
        case e.context
        of mvuUnqualifiedImport:
          wrap(&"`{name}` is only a type, it cannot be imported as a value.")
        of mvuModuleAccess:
          wrap(&"{moduleName}.{name} is a type constructor, it cannot be used as a value")
      else:
        wrap(&"The module `{moduleName}` does not have a `{name}` value.")
    let label =
      if importedValueAsType and e.context == mvuUnqualifiedImport:
        some(&"Did you mean `type {name}`?")
      else:
        didYouMean(name, e.valueConstructors)
    diagnostic("Unknown module value", text, m.at(label, e.location))

  of erModuleAliasUsedAsName:
    let e = error.vModuleAliasUsedAsName
    let text = wrap("Modules are not values, so you cannot assign them " &
      "to variables, pass them to functions, or anything else that you would do with a value.")
    diagnostic(&"Module `{e.name}` used as a value", text, m.at(e.location))

  of erIncorrectNumClausePatterns:
    let e = error.vIncorrectNumClausePatterns
    let expected = e.expected
    let given = e.given
    let subject = if expected == 1: "subject" else: "subjects"
    let pattern = if expected == 1: "pattern" else: "patterns"
    let text = wrap(&"This case expression has {expected} {subject}, " &
      &"but this pattern matches {given}.\n" &
      "Each clause must have a pattern for every subject value.")
    let hint =
      if expected == 1: some("Did you mean to match on alternative patterns using `|`?")
      else: none(string)
    diagnostic("Incorrect number of patterns", text,
      m.at(&"Expected {expected} {pattern}, got {given}", e.location), hint = hint)

  of erNonLocalClauseGuardVariable:
    let e = error.vNonLocalClauseGuardVariable
    let text = wrap("Variables used in guards must be either defined in the " &
      "function, or be an argument to the function. The variable " &
      &"`{e.name}` is not defined locally.")
    diagnostic("Invalid guard variable", text, m.at("Is not locally defined", e.location))

  of erExtraVarInAlternativePattern:
    let e = error.vExtraVarInAlternativePattern
    let text = wrap("All alternative patterns must define the same variables as " &
      &"the initial pattern. This variable `{e.name}` has not been previously defined.")
    diagnostic("Extra alternative pattern variable", text,
      m.at("Has not been previously defined", e.location))

  of erMissingVarInAlternativePattern:
    let e = error.vMissingVarInAlternativePattern
    let text = wrap("All alternative patterns must define the same variables " &
      &"as the initial pattern, but the `{e.name}` variable is missing.")
    diagnostic("Missing alternative pattern variable", text,
      m.at("This does not define all required variables", e.location))

  of erDuplicateVarInPattern:
    let e = error.vDuplicateVarInPattern
    let text = wrap("Variables can only be used once per pattern. This " &
      &"variable `{e.name}` appears multiple times.\n" &
      "If you used the same variable twice deliberately in order to check for equality " &
      "please use a guard clause instead.\n" &
      "e.g. (x, y) if x == y -> ...")
    diagnostic("Duplicate variable in pattern", text,
      m.at("This has already been used", e.location))

  of erOutOfBoundsTupleIndex:
    let e = error.vOutOfBoundsTupleIndex
    if e.size == 0:
      diagnostic("Out of bounds tuple index",
        "This tuple has no elements so it cannot be indexed at all.", m.at(e.location))
    else:
      let text = wrap(&"The index being accessed for this tuple is {e.index}, but this " &
        &"tuple has {e.size} elements so the highest valid index is {e.size - 1}.")
      diagnostic("Out of bounds tuple index", text,
        m.at("This index is too large", e.location))

  of erNotATuple:
    let e = error.vNotATuple
    var printer = newPrinter(names)
    let text = "To index into this value it needs to be a tuple, " &
      "however it has this type:\n\n" &
      &"    {printer.printType(e.given)}"
    diagnostic("Type mismatch", text, m.at("This is not a tuple", e.location))

  of erNotATupleUnbound:
    let e = error.vNotATupleUnbound
    let text = wrap("To index into a tuple we need to " &
      "know its size, but we don't know anything about this type yet. " &
      "Please add some type annotations so we can continue.")
    diagnostic("Type mismatch", text, m.at("What type is this?", e.location))

  of erRecordAccessUnknownType:
    let e = error.vRecordAccessUnknownType
    let text = wrap("In order to access a record field " &
      "we need to know what type it is, but I can't tell " &
      "the type here. Try adding type annotations to your " &
      "function and try again.")
    diagnostic("Unknown type for record access", text,
      m.at("I don't know what type this is", e.location))

  of erBitArraySegmentError:
    let e = error.vBitArraySegmentError
    let err = e.error
    var (label, extra) = case err.kind
      of baeConflictingTypeOptions:
        ("This is an extra type specifier",
          @[&"Hint: This segment already has the type {err.vConflictingTypeOptions.existingType}."])
      of baeConflictingSignednessOptions:
        ("This is an extra signedness specifier",
          @["Hint: This segment already has a " &
            &"signedness of {err.vConflictingSignednessOptions.existingSigned}."])
      of baeConflictingEndiannessOptions:
        ("This is an extra endianness specifier",
          @["Hint: This segment already has an " &
            &"endianness of {err.vConflictingEndiannessOptions.existingEndianness}."])
      of baeConflictingSizeOptions:
        ("This is an extra size specifier", @["Hint: This segment already has a size."])
      of baeConflictingUnitOptions:
        ("This is an extra unit specifier",
          @["Hint: A BitArray segment can have at most 1 unit."])
      of baeFloatWithSize:
        ("Invalid float size", @["Hint: floats have an exact size of 16/32/64 bits."])
      of baeInvalidEndianness:
        ("This option is invalid here",
          @[wrap("Hint: signed and unsigned " &
            "can only be used with int, float, utf16 and utf32 types.")])
      of baeOptionNotAllowedInValue:
        ("This option is only allowed in BitArray patterns",
          @["Hint: This option has no effect in BitArray values."])
      of baeSignednessUsedOnNonInt:
        ("Signedness is only valid with int types",
          @[&"Hint: This segment has a type of {err.vSignednessUsedOnNonInt.typ}"])
      of baeTypeDoesNotAllowSize:
        ("Size cannot be specified here",
          @[&"Hint: {err.vTypeDoesNotAllowSize.typ} segments have an automatic size."])
      of baeTypeDoesNotAllowUnit:
        ("Unit cannot be specified here",
          @[wrap(&"Hint: {err.vTypeDoesNotAllowUnit.typ} segments " &
            "are sized based on their value and cannot have a unit.")])
      of baeVariableUtfSegmentInPattern:
        ("This cannot be a variable",
          @[wrap("Hint: in patterns utf8, utf16, and " &
            "utf32  must be an exact string.")])
      of baeSegmentMustHaveSize:
        ("This segment has no size",
          @[wrap("Hint: Bit array segments without " &
            "a size are only allowed at the end of a bin pattern.")])
      of baeUnitMustHaveSize:
        ("This needs an explicit size",
          @["Hint: If you specify unit() you must also specify size()."])
      of baeConstantSizeNotPositive:
        ("A constant size must be a positive number", newSeq[string]())
      of baeOptionNotSupportedForTarget:
        let target = err.vOptionNotSupportedForTarget.target.asPresentableStr
        case err.vOptionNotSupportedForTarget.option
        of usoNativeEndianness:
          ("Unsupported endianness",
            @[wrap(&"The {target} target does not support the `native` " &
              "endianness option.")])
        of usoUtfCodepointPattern:
          ("UTF-codepoint pattern matching is not supported",
            @[wrap(&"The {target} target does not support " &
              "UTF-codepoint pattern matching.")])
    extra.add "See: https://tour.gleam.run/data-types/bit-arrays/"
    let text = extra.join("\n")
    diagnostic("Invalid bit array segment", text, m.at(label, e.location))

  of erRecordUpdateInvalidConstructor:
    let e = error.vRecordUpdateInvalidConstructor
    diagnostic("Invalid record constructor",
      "Only record constructors can be used with the update syntax.",
      m.at("This is not a record constructor", e.location))

  of erRecordUpdateVariantWithNoFields:
    let e = error.vRecordUpdateVariantWithNoFields
    diagnostic("Invalid record constructor",
      wrap("Only constructors with at least one labelled " &
        "field can be used with the update syntax."),
      m.at("This constructor has no labelled fields", e.location))

  of erUnexpectedTypeHole:
    let e = error.vUnexpectedTypeHole
    diagnostic("Unexpected type hole",
      "We need to know the exact type here so type holes cannot be used.",
      m.at("I need to know what this is", e.location))

  of erReservedModuleName:
    let e = error.vReservedModuleName
    let text = &"The module name `{e.name}` is reserved.\n" &
      "Try a different name for this module."
    diagnostic("Reserved module name", text, none(Location))

  of erKeywordInModuleName:
    let e = error.vKeywordInModuleName
    let text = wrap(&"The module name `{e.name}` contains the keyword `{e.keyword}`, " &
      "so importing it would be a syntax error.\n" &
      "Try a different name for this module.")
    diagnostic("Invalid module name", text, none(Location))

  of erNotExhaustivePatternMatch:
    let e = error.vNotExhaustivePatternMatch
    var text = case e.kind
      of pmkCase:
        "This case expression does not match all possibilities.\n" &
          "Each constructor must have a pattern that matches it or\n" &
          "else it could crash."
      of pmkAssignment:
        "This assignment does not match all possibilities.\n" &
          "Either use a case expression with patterns for each possible\n" &
          "value, or use `let assert` rather than `let`."
    text.add "\n\nThese values are not matched:\n\n"
    for unmatched in e.unmatched:
      text.add "  - "
      text.add unmatched
      text.add '\n'
    diagnostic("Not exhaustive pattern match", text, m.at(e.location))

  of erArgumentNameAlreadyUsed:
    let e = error.vArgumentNameAlreadyUsed
    diagnostic("Argument name already used",
      &"Two `{e.name}` arguments have been defined for this function.", m.at(e.location))

  of erUnlabelledAfterlabelled:
    let e = error.vUnlabelledAfterlabelled
    diagnostic("Unlabelled argument after labelled argument",
      wrap("All unlabelled arguments must come before any labelled arguments."),
      m.at(e.location))

  of erRecursiveTypeAlias:
    let e = error.vRecursiveTypeAlias
    var text = "This type alias is defined in terms of itself.\n"
    writeCycle(text, e.cycle)
    text.add "If we tried to compile this recursive type it would expand\n" &
      "forever in a loop, and we'd never get the final type."
    diagnostic("Type cycle", text, m.at(e.location))

  of erExternalMissingAnnotation:
    let e = error.vExternalMissingAnnotation
    let kind = case e.kind
      of maParameter: "parameter"
      of maReturn: "return"
    let text = &"A {kind} annotation is missing from this function.\n\n" &
      "Functions with external implementations must have type annotations\n" &
      "so we can tell what type of values they accept and return."
    diagnostic("Missing type annotation", text, m.at(e.location))

  of erNoImplementation:
    let e = error.vNoImplementation
    let text = "We can't compile this function as it doesn't have an\n" &
      "implementation. Add a body or an external implementation\n" &
      "using the `@external` attribute."
    diagnostic("Function without an implementation", text, m.at(e.location))

  of erInvalidExternalJavascriptModule:
    let e = error.vInvalidExternalJavascriptModule
    let text = wrap(&"The function `{e.name}` has an external JavaScript " &
      &"implementation but the module path `{e.module}` is not valid.")
    diagnostic("Invalid JavaScript module", text, m.at(e.location))

  of erInvalidExternalJavascriptFunction:
    let e = error.vInvalidExternalJavascriptFunction
    let text = wrap(&"The function `{e.name}` has an external JavaScript " &
      &"implementation but the function name `{e.function}` is not valid.")
    diagnostic("Invalid JavaScript function", text, m.at(e.location))

  of erInexhaustiveLetAssignment:
    let e = error.vInexhaustiveLetAssignment
    var text = wrap("This assignment uses a pattern that does not " &
      "match all possible values. If one of the other values " &
      "is used then the assignment will crash.\n\n" &
      "The missing patterns are:\n")
    for missing in e.missing:
      text.add "\n    "
      text.add missing
    diagnostic("Inexhaustive pattern", text, m.at(e.location),
      hint = some("Use a more general pattern or use `let assert` instead."))

  of erInexhaustiveCaseExpression:
    let e = error.vInexhaustiveCaseExpression
    var text = wrap("This case expression does not have a pattern " &
      "for all possible values. If it is run on one of the " &
      "values without a pattern then it will crash.\n\n" &
      "The missing patterns are:\n")
    for missing in e.missing:
      text.add "\n    "
      text.add missing
    diagnostic("Inexhaustive patterns", text, m.at(e.location))

  of erMissingCaseBody:
    let e = error.vMissingCaseBody
    diagnostic("Missing case body", wrap("This case expression is missing its body."),
      m.at(e.location))

  of erUnsupportedExpressionTarget:
    let e = error.vUnsupportedExpressionTarget
    let target = case e.target
      of tgErlang: "Erlang"
      of tgJavaScript: "JavaScript"
    let text = wrap("This value is not available as it is defined using externals, " &
      &"and there is no implementation for the {target} target.")
    diagnostic("Unsupported target", text, m.at(e.location),
      hint = some(wrap("Did you mean to build for a different target?")))

  of erUnsupportedPublicFunctionTarget:
    let e = error.vUnsupportedPublicFunctionTarget
    let target = case e.target
      of tgErlang: "Erlang"
      of tgJavaScript: "JavaScript"
    let text = wrap(&"The `{e.name}` function is public but doesn't have an " &
      &"implementation for the {target} target. All public functions of a package " &
      "must be able to compile for a module to be valid.")
    diagnostic("Unsupported target", text, m.at(e.location))

  of erUnusedTypeAliasParameter:
    let e = error.vUnusedTypeAliasParameter
    diagnostic("Unused type parameter",
      wrap(&"The type variable `{e.name}` is unused. It can be safely removed."),
      m.at(e.location))

  of erDuplicateTypeParameter:
    let e = error.vDuplicateTypeParameter
    let text = wrap(&"This definition has multiple type parameters named `{e.name}`.\n" &
      "Rename or remove one of them.")
    diagnostic("Duplicate type parameter", text, m.at(e.location))

  of erNotFnInUse:
    let e = error.vNotFnInUse
    var printer = newPrinter(names)
    let text = wrap("In a use expression, there should be a function on " &
      "the right hand side of `<-`, but this value has type:\n\n" &
      &"    {printer.printType(e.typ)}\n\n" &
      "See: https://tour.gleam.run/advanced-features/use/")
    diagnostic("Type mismatch", text, m.at(e.location))

  of erUseFnDoesntTakeCallback, erUseFnIncorrectArity:
    let noArguments =
      if error.kind == erUseFnDoesntTakeCallback:
        error.vUseFnDoesntTakeCallback.actualType.isNone
      else:
        error.vUseFnIncorrectArity.expected == 0 and error.vUseFnIncorrectArity.given == 1
    if noArguments:
      let location =
        if error.kind == erUseFnDoesntTakeCallback: error.vUseFnDoesntTakeCallback.location
        else: error.vUseFnIncorrectArity.location
      let text = wrap("The function on the right of `<-` here " &
        "takes no arguments, but it has to take at least " &
        "one argument, a callback function.\n\n" &
        "See: https://tour.gleam.run/advanced-features/use/")
      diagnostic("Incorrect arity", text, m.at("Expected no arguments, got 1", location))

    elif error.kind == erUseFnIncorrectArity:
      let e = error.vUseFnIncorrectArity
      let expected = e.expected
      let given = e.given
      let expectedString = case expected
        of 0: "no arguments"
        of 1: "1 argument"
        else: &"{expected} arguments"
      let suppliedArguments = given - 1
      let suppliedArgumentsString = case suppliedArguments
        of 0: "no arguments"
        of 1: "1 argument"
        else: &"{given} arguments"
      let label = &"Expected {expectedString}, got {given}"
      var text = &"The function on the right of `<-` here takes {expectedString}.\n"

      if expected > given:
        if suppliedArguments == 0:
          text.add "The only argument that was supplied is the `use` callback function.\n"
        else:
          text.add "You supplied "
          text.add suppliedArgumentsString
          text.add " and the final one is the `use` callback function.\n"
      else:
        text.add "All the arguments have already been supplied, " &
          "so it cannot take the `use` callback function as a final argument.\n"

      text.add "\nSee: https://tour.gleam.run/advanced-features/use/"
      diagnostic("Incorrect arity", wrap(text), m.at(label, e.location))

    else:
      let e = error.vUseFnDoesntTakeCallback
      var printer = newPrinter(names)
      let text = wrap("The function on the right hand side of `<-` " &
        "has to take a callback function as its last argument. " &
        "But the last argument of this function has type:\n\n" &
        &"    {printer.printType(e.actualType.get)}\n\n" &
        "See: https://tour.gleam.run/advanced-features/use/")
      diagnostic("Type mismatch", wrap(text), m.at(e.location))

  of erUseCallbackIncorrectArity:
    let e = error.vUseCallbackIncorrectArity
    let given = e.given
    let expected = case e.expected
      of 0: "no arguments"
      of 1: "1 argument"
      else: &"{e.expected} arguments"
    let specified = case given
      of 0: "none were provided"
      of 1: "1 was provided"
      else: &"{given} were provided"
    let text = wrap(&"This function takes a callback that expects {expected}. " &
      &"But {specified} on the left hand side of `<-`.\n\n" &
      "See: https://tour.gleam.run/advanced-features/use/")
    diagnostic("Incorrect arity", text, m.at(e.callLocation,
      @[extra(&"Expected {expected}, got {given}", e.patternLocation)]))

  of erBadName:
    let e = error.vBadName
    let kindStr = e.kind.asStr
    let label = &"This is not a valid {kindStr.toLowerAscii} name"
    let hint = case e.kind
      of nmType, nmTypeAlias, nmCustomTypeVariant:
        &"{kindStr} names start with an uppercase " &
          "letter and contain only lowercase letters, numbers, " &
          "and uppercase letters.\n" &
          &"Try: {toUpperCamelCase(e.name)}"
      of nmVariable, nmTypeVariable, nmArgument, nmLabel, nmConstant, nmFunction:
        &"{kindStr} names start with a lowercase letter " &
          "and contain a-z, 0-9, or _.\n" &
          &"Try: {toSnakeCase(e.name)}"
      of nmDiscard:
        &"{kindStr} names start with _ and contain " &
          "a-z, 0-9, or _.\n" &
          &"Try: _{toSnakeCase(e.name)}"
    diagnostic(&"Invalid {kindStr.toLowerAscii} name", "", m.at(label, e.location),
      hint = some(hint))

  of erAllVariantsDeprecated:
    let e = error.vAllVariantsDeprecated
    let text = "Consider deprecating the type as a whole.\n\n" &
      "  @deprecated(\"message\")\n" &
      "  type Wibble {\n" &
      "    Wobble1\n" &
      "    Wobble2\n" &
      "  }\n"
    diagnostic("All variants of custom type deprecated.", text, m.at(e.location))

  of erDeprecatedVariantOnDeprecatedType:
    let e = error.vDeprecatedVariantOnDeprecatedType
    let text = wrap("This custom type has already been deprecated, so deprecating " &
      "one of its variants does nothing.\n" &
      "Consider removing the deprecation attribute on the variant.")
    diagnostic("Custom type already deprecated", text, m.at(e.location))

  of erEchoWithNoFollowingExpression:
    let e = error.vEchoWithNoFollowingExpression
    diagnostic("Invalid echo use",
      wrap("The `echo` keyword should be followed by a value to print."),
      m.at("I was expecting a value after this", e.location))

  of erStringConcatenationWithAddInt:
    let e = error.vStringConcatenationWithAddInt
    diagnostic("Type mismatch",
      wrap("The + operator can only be used on Ints.\n" &
        "To join two strings together you can use the <> operator."),
      m.at("Use <> instead", e.location))

  of erIntOperatorOnFloats:
    let e = error.vIntOperatorOnFloats
    diagnostic("Type mismatch",
      wrap(&"The {e.operator.name} operator can only be used on Ints."),
      m.at(e.operator.floatEquivalent.map(proc (op: BinOp): string = &"Use {op.name} instead"),
        e.location))

  of erFloatOperatorOnInts:
    let e = error.vFloatOperatorOnInts
    diagnostic("Type mismatch",
      wrap(&"The {e.operator.name} operator can only be used on Floats."),
      m.at(e.operator.intEquivalent.map(proc (op: BinOp): string = &"Use {op.name} instead"),
        e.location))

  of erDoubleVariableAssignmentInBitArray:
    let e = error.vDoubleVariableAssignmentInBitArray
    diagnostic("Double variable assignment",
      wrap("This pattern assigns to two different variables " &
        "at once, which is not possible in bit arrays."),
      m.at(e.location), hint = some(wrap("Remove the `as` assignment.")))

  of erNonUtf8StringAssignmentInBitArray:
    let e = error.vNonUtf8StringAssignmentInBitArray
    diagnostic("Non UTF-8 string assignment",
      wrap("This pattern assigns a non UTF-8 string to a " &
        "variable in a bit array. This is planned to be supported in the future, but we are " &
        "unsure of the desired behaviour. Please go to https://github.com/gleam-lang/gleam/issues/4566 " &
        "and explain your usecase for this pattern, and how you would expect it to behave."),
      m.at(e.location))

  of erPrivateOpaqueType:
    let e = error.vPrivateOpaqueType
    diagnostic("Private opaque type", wrap("Only a public type can be opaque."),
      m.at("You can safely remove this.", e.location))

  of erSrcImportingDevDependency:
    let e = error.vSrcImportingDevDependency
    diagnostic("App importing dev dependency",
      wrap(&"The application module `{e.importingModule}` is " &
        &"importing the module `{e.importedModule}`, but `{e.package}`, the package it " &
        "belongs to, is a dev dependency.\n\n" &
        "Dev dependencies are not included in production builds so application " &
        &"modules should not import them. Perhaps change `{e.package}` to a regular dependency."),
      m.at(e.location))

  of erExternalTypeWithConstructors:
    let e = error.vExternalTypeWithConstructors
    diagnostic("External type with constructors",
      wrap("This type is annotated with the `@external` annotation, " &
        "but it has constructors. The `@external` annotation is only for external types " &
        "with no constructors."),
      m.at(e.location), hint = some("Remove the `@external` annotation"))

  of erLowercaseBoolPattern:
    let e = error.vLowercaseBoolPattern
    diagnostic("Lowercase bool pattern", "", m.at("This is not a bool", e.location),
      hint = some("In Gleam bool literals are `True` and `False`.\n" &
        "See: https://tour.gleam.run/basics/bools/"))

  of erTodoConstant:
    let e = error.vTodoConstant
    diagnostic("Constant todo found",
      wrap("This code will crash if it is run. " &
        "Be sure to finish it before running your program."),
      m.at("This code is incomplete", e.location))

  of erInvalidConstantBinaryOperator:
    let e = error.vInvalidConstantBinaryOperator
    diagnostic("Unsupported operator in constant expression",
      wrap("This operator is currently not supported in constants."),
      m.at(SrcSpan(start: e.operatorStart, stop: e.operatorStart + e.operator.size)))

  of erPrivateValueUse:
    let e = error.vPrivateValueUse
    diagnostic("Use of private value",
      wrap(&"`{e.moduleName}` does define `{e.name}`, but it is private " &
        "and cannot be accessed by other modules."),
      m.at(e.location))

  of erPrivateTypeUse:
    let e = error.vPrivateTypeUse
    diagnostic("Use of private type",
      wrap(&"`{e.moduleName}` does define `{e.name}`, but it is private " &
        "and cannot be accessed by other modules."),
      m.at(e.location))
