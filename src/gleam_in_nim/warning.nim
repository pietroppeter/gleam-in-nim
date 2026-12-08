## port-part-of: compiler-core/src/warning.rs
## (the `Warning` enum, `DeprecatedSyntaxWarning`, the emitters and the messages: `to_diagnostic`, `pretty`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/warning.rs.

## Warnings: the ones the parser gives (syntax that still parses but is
## deprecated), the type checker's (wrapped in `wkType` with the module they
## are about) and the build's, the emitters that collect them, and the message
## each one prints.

import std/[options, strformat]
import ./[ast, build, diagnostic, rust_enum, src_span, termcolor, typ]
import ./error/wrap
import ./hexpm/version
import ./typ/[error as typerror, type_printer]

type
  DeprecatedSyntaxWarningKind* = enum
    dsDeprecatedListPrepend
      ## If someone uses the deprecated syntax to append to a list:
      ## `["a"..["b", "c"]]`, notice how there's no comma!
    dsDeprecatedListPattern
      ## If someone uses the deprecated syntax to pattern match on a list:
      ## ```gleam
      ## case list {
      ##   [first..rest] -> todo
      ##   //   ^^ notice there's no comma!
      ##   _ ->
      ## }
      ## ```
    dsDeprecatedListCatchAllPattern
      ## If someone uses the deprecated syntax to match on all lists instead of
      ## a common `_`:
      ## ```gleam
      ## case list {
      ##   [..] -> todo
      ## //^^^^ this matches on all lists so a `_` should be used instead!
      ##   _ ->
      ## }
      ## ```
    dsDeprecatedListSpreadAsVariablePattern
      ## If someone uses the deprecated syntax to match on all lists and bind
      ## them to a name: `[..name]`.
    dsDeprecatedRecordSpreadPattern
      ## If a record pattern has a spread that is not preceded by a comma:
      ## ```gleam
      ## case wibble {
      ##   Wibble(arg1: name ..) -> todo
      ## //                  ^^ this should be preceded by a comma!
      ## }
      ## ```
    dsDeprecatedEmptyClauseGuard
      ## If a guard has an empty clause : `_ if -> todo`
    dsDeprecatedTargetShorthand

  DeprecatedSyntaxWarningLocation* = object of StructVariant
    ## The fields of the five warnings that are only a location.
    location*: SrcSpan

  DeprecatedSyntaxWarningDeprecatedListSpreadAsVariablePattern* = object of StructVariant
    location*: SrcSpan
    name*: string

  DeprecatedSyntaxWarningDeprecatedTargetShorthand* = object of StructVariant
    target*: Target
    location*: SrcSpan

  DeprecatedSyntaxWarning* = object
    case kind*: DeprecatedSyntaxWarningKind
    of dsDeprecatedListPrepend: vDeprecatedListPrepend*: DeprecatedSyntaxWarningLocation
    of dsDeprecatedListPattern: vDeprecatedListPattern*: DeprecatedSyntaxWarningLocation
    of dsDeprecatedListCatchAllPattern:
      vDeprecatedListCatchAllPattern*: DeprecatedSyntaxWarningLocation
    of dsDeprecatedListSpreadAsVariablePattern:
      vDeprecatedListSpreadAsVariablePattern*:
        DeprecatedSyntaxWarningDeprecatedListSpreadAsVariablePattern
    of dsDeprecatedRecordSpreadPattern:
      vDeprecatedRecordSpreadPattern*: DeprecatedSyntaxWarningLocation
    of dsDeprecatedEmptyClauseGuard: vDeprecatedEmptyClauseGuard*: DeprecatedSyntaxWarningLocation
    of dsDeprecatedTargetShorthand:
      vDeprecatedTargetShorthand*: DeprecatedSyntaxWarningDeprecatedTargetShorthand

type
  WarningKind* = enum
    wkType
    wkInvalidSource
    wkDeprecatedSyntax
    wkEmptyModule
    wkDetachedDocComment

  WarningType* = object of StructVariant
    path*: string
    src*: string
    warning*: ref typerror.Warning

  WarningInvalidSource* = object of StructVariant
    path*: string

  WarningDeprecatedSyntax* = object of StructVariant
    path*: string
    src*: string
    warning*: DeprecatedSyntaxWarning

  WarningEmptyModule* = object of StructVariant
    path*: string
    name*: string

  WarningDetachedDocComment* = object of StructVariant
    path*: string
    src*: string
    location*: SrcSpan

  Warning* = object
    ## A warning of any stage; the type checker's are `typ/error.Warning`,
    ## wrapped in `wkType` with the module they are in.
    case kind*: WarningKind
    of wkType: vType*: WarningType
    of wkInvalidSource: vInvalidSource*: WarningInvalidSource
    of wkDeprecatedSyntax: vDeprecatedSyntax*: WarningDeprecatedSyntax
    of wkEmptyModule: vEmptyModule*: WarningEmptyModule
    of wkDetachedDocComment: vDetachedDocComment*: WarningDetachedDocComment

# -- The emitters ----------------------------------------------------------------

type
  WarningEmitterIO* = ref object of RootObj
    ## Upstream's trait `WarningEmitterIO`: where emitted warnings go.

  NullWarningEmitterIO* = ref object of WarningEmitterIO

  VectorWarningEmitterIO* = ref object of WarningEmitterIO
    warnings*: seq[Warning]

  WarningEmitter* = ref object
    count: int
      ## The number of warnings emitted.
      ## In the context of the project compiler this is the count for the root
      ## package only, the count is reset back to zero after the dependencies are
      ## compiled.
    emitter: WarningEmitterIO

  TypeWarningEmitter* = object
    modulePath: string
    moduleSrc: string
    emitter: WarningEmitter

method emitWarning*(self: WarningEmitterIO, warning: Warning) {.base.} =
  raiseAssert "WarningEmitterIO.emitWarning is not implemented"

method emitWarning*(self: NullWarningEmitterIO, warning: Warning) = discard

method emitWarning*(self: VectorWarningEmitterIO, warning: Warning) =
  self.warnings.add warning

proc newVectorWarningEmitterIO*(): VectorWarningEmitterIO = VectorWarningEmitterIO()

proc take*(self: VectorWarningEmitterIO): seq[Warning] =
  result = move self.warnings
  self.warnings = @[]

proc reset*(self: VectorWarningEmitterIO) = self.warnings.setLen 0

proc pop*(self: VectorWarningEmitterIO): Option[Warning] =
  if self.warnings.len == 0: none(Warning) else: some(self.warnings.pop())

proc newWarningEmitter*(emitter: WarningEmitterIO): WarningEmitter =
  WarningEmitter(count: 0, emitter: emitter)

proc nullWarningEmitter*(): WarningEmitter =
  ## Upstream `WarningEmitter::null`.
  newWarningEmitter(NullWarningEmitterIO())

proc resetCount*(self: WarningEmitter) = self.count = 0

proc count*(self: WarningEmitter): int = self.count

proc emit*(self: WarningEmitter, warning: Warning) =
  inc self.count
  self.emitter.emitWarning(warning)

proc vectorWarningEmitter*(): (WarningEmitter, VectorWarningEmitterIO) =
  ## Upstream `WarningEmitter::vector`.
  let io = newVectorWarningEmitterIO()
  (newWarningEmitter(io), io)

proc newTypeWarningEmitter*(modulePath, moduleSrc: string,
                            emitter: WarningEmitter): TypeWarningEmitter =
  TypeWarningEmitter(modulePath: modulePath, moduleSrc: moduleSrc, emitter: emitter)

proc nullTypeWarningEmitter*(): TypeWarningEmitter =
  ## Upstream `TypeWarningEmitter::null`.
  TypeWarningEmitter(modulePath: "", moduleSrc: "", emitter: nullWarningEmitter())

proc emit*(self: TypeWarningEmitter, warning: typerror.Warning) =
  let boxed = new typerror.Warning
  boxed[] = warning
  self.emitter.emit Warning(kind: wkType, vType: WarningType(
    path: self.modulePath, src: self.moduleSrc, warning: boxed))

# -- The messages ----------------------------------------------------------------

func at(path, src: string, text: Option[string], span: SrcSpan,
    extraLabels: seq[ExtraLabel] = @[]): Option[Location] =
  ## The location of a warning: always in the module it is about.
  some(Location(label: Label(text: text, span: span), path: path, src: src,
    extraLabels: extraLabels))

func warn(title, text: string, location: Option[Location],
    hint = none(string)): Diagnostic =
  Diagnostic(title: title, text: text, hint: hint, level: Level.Warning, location: location)

func explainImpossibleSegment(segment: ImpossibleBitArraySegmentPattern): string =
  case segment.kind
  of ibsUnrepresentableInteger:
    let size = segment.vUnrepresentableInteger.size
    let humanReadableSize =
      if size == 1: "1 bit"
      elif size == 8: "1 byte"
      elif size mod 8 == 0: &"{size div 8} bytes"
      else: &"{size} bits"
    let sign = if segment.vUnrepresentableInteger.signed: "signed" else: "unsigned"
    &"A {humanReadableSize} {sign} integer will never match this value"

func impossibleSegmentLabels(segments: seq[ImpossibleBitArraySegmentPattern]): seq[ExtraLabel] =
  for segment in segments:
    result.add ExtraLabel(label: Label(text: some(explainImpossibleSegment(segment)),
      span: segment.location))

func pluralise(str: string, quantity: int64): string =
  if quantity == 1: str else: str & "s"

func emptyModuleDiagnostic(path, name: string): Diagnostic =
  warn("Empty module", &"Module '{name}' contains no public definitions.", none(Location),
    hint = some("You can safely remove this module."))

proc typeWarningDiagnostic(path, src: string, warning: typerror.Warning): Diagnostic

proc toDiagnostic*(self: Warning): Diagnostic =
  case self.kind
  of wkInvalidSource:
    let path = self.vInvalidSource.path
    warn("Invalid module name",
      wrap("Module names must begin with a lowercase letter and " &
        "contain only lowercase alphanumeric characters or underscores."),
      none(Location),
      hint = some(wrap(&"Rename `{path}` to be valid, or remove this file from the project source.")))

  of wkDeprecatedSyntax:
    let path = self.vDeprecatedSyntax.path
    let src = self.vDeprecatedSyntax.src
    let warning = self.vDeprecatedSyntax.warning
    template at(text: string, span: SrcSpan): Option[Location] =
      at(path, src, some(text), span)
    case warning.kind
    of dsDeprecatedListPrepend:
      warn("Deprecated prepend syntax",
        wrap("This syntax for prepending to a list is deprecated.\n" &
          "When prepending an item to a list it should be preceded by a comma, " &
          "like this: `[item, ..list]`."),
        at("This spread should be preceded by a comma",
          warning.vDeprecatedListPrepend.location))
    of dsDeprecatedListPattern:
      warn("Deprecated list pattern matching syntax",
        wrap("This syntax for pattern matching on a list is deprecated.\n" &
          "When matching on the rest of a list it should always be preceded by a comma, " &
          "like this: `[item, ..list]`."),
        at("This spread should be preceded by a comma",
          warning.vDeprecatedListPattern.location))
    of dsDeprecatedRecordSpreadPattern:
      warn("Deprecated record pattern matching syntax",
        wrap("This syntax for pattern matching on a record is deprecated."),
        at("This should be preceded by a comma",
          warning.vDeprecatedRecordSpreadPattern.location))
    of dsDeprecatedListCatchAllPattern:
      warn("Deprecated list pattern matching syntax",
        wrap("This syntax for pattern matching on lists is deprecated.\n" &
          "To match on all possible lists, use the `_` catch-all pattern instead."),
        at("Replace this with `_`", warning.vDeprecatedListCatchAllPattern.location))
    of dsDeprecatedListSpreadAsVariablePattern:
      let w = warning.vDeprecatedListSpreadAsVariablePattern
      warn("Deprecated list pattern matching syntax",
        wrap("This syntax for pattern matching on lists is deprecated.\n" &
          &"This spread matches the entire list, so the variable {w.name} can be used as " &
          "the pattern directly instead."),
        at(&"Replace this with `{w.name}`", w.location))
    of dsDeprecatedEmptyClauseGuard:
      warn("Deprecated empty guard syntax",
        wrap("This syntax for an empty guard is deprecated. " &
          "To have a clause without a guard, remove this."),
        at("This can be removed.", warning.vDeprecatedEmptyClauseGuard.location))
    of dsDeprecatedTargetShorthand:
      let w = warning.vDeprecatedTargetShorthand
      let fullName = case w.target
        of tgErlang: "erlang"
        of tgJavaScript: "javascript"
      warn("Deprecated target shorthand syntax",
        wrap("This shorthand target name is deprecated. " &
          &"Use the full name: `{fullName}` instead."),
        at(&"This should be replaced with `{fullName}`", w.location))

  of wkDetachedDocComment:
    let w = self.vDetachedDocComment
    warn("Detached doc comment",
      wrap("This doc comment is followed by a regular " &
        "comment so it is not attached to any definition."),
      at(w.path, w.src, some("This is not attached to a definition"), w.location),
      hint = some("Move the comment above the doc comment"))

  of wkType:
    typeWarningDiagnostic(self.vType.path, self.vType.src, self.vType.warning[])

  of wkEmptyModule:
    emptyModuleDiagnostic(self.vEmptyModule.path, self.vEmptyModule.name)

proc typeWarningDiagnostic(path, src: string, warning: typerror.Warning): Diagnostic =
  template at(text: string, span: SrcSpan, extraLabels: seq[ExtraLabel] = @[]): Option[Location] =
    at(path, src, some(text), span, extraLabels)
  template at(span: SrcSpan, extraLabels: seq[ExtraLabel] = @[]): Option[Location] =
    at(path, src, none(string), span, extraLabels)
  let removeIt = some("You can safely remove it.")

  case warning.kind
  of waTodo:
    let w = warning.vTodo
    let (title, text) = case w.kind.kind
      of tdKeyword:
        ("Todo found",
          "This code will crash if it is run. Be sure to finish it before\n" &
          "running your program.")
      of tdEmptyBlock:
        ("Incomplete block",
          "A block must always contain at least one expression.\n\n" &
          "A todo expression has been used in place of the missing code,\n" &
          "so this code will crash if it is run. Be sure to finish it before\n" &
          "running your program.")
      of tdEmptyFunction:
        ("Unimplemented function",
          "A function must always have an implementation.\n\n" &
          "A todo expression has been used in place of the missing body,\n" &
          "so this code will crash if it is run. Be sure to finish it before\n" &
          "running your program.")
      of tdIncompleteUse:
        ("Incomplete use expression",
          "A use expression must always be followed by at least one expression.\n\n" &
          "A todo expression has been used in place of the missing code, so\n" &
          "this code will crash if it is run. Be sure to finish it before\n" &
          "running your program.")
    let hint =
      if not w.typ.isVariable:
        var printer = newPrinter(w.names[])
        some(&"I think its type is `{printer.printType(w.typ)}`.\n")
      else:
        none(string)
    warn(title, text, at("This code is incomplete", w.location), hint = hint)

  of waImplicitlyDiscardedResult:
    warn("Unused result value", "",
      at("The Result value created here is unused", warning.vImplicitlyDiscardedResult.location),
      hint = some("If you are sure you don't need it you can assign it to `_`."))

  of waUnusedLiteral:
    warn("Unused literal", "", at("This value is never used", warning.vUnusedLiteral.location),
      hint = removeIt)

  of waNoFieldsRecordUpdate:
    warn("Fieldless record update", "",
      at("This record update doesn't change any fields", warning.vNoFieldsRecordUpdate.location),
      hint = some("Add some fields to change or replace it with the record itself."))

  of waAllFieldsRecordUpdate:
    warn("Redundant record update", "",
      at("This record update specifies all fields", warning.vAllFieldsRecordUpdate.location),
      hint = some("It is better style to use the record creation syntax."))

  of waUnusedType:
    let w = warning.vUnusedType
    let title = if w.imported: "Unused imported type" else: "Unused private type"
    let label =
      if w.imported: "This imported type is never used"
      else: "This private type is never used"
    warn(title, "", at(label, w.location), hint = removeIt)

  of waUnusedConstructor:
    let w = warning.vUnusedConstructor
    let title = if w.imported: "Unused imported item" else: "Unused private constructor"
    let label =
      if w.imported: "This imported constructor is never used"
      else: "This private constructor is never used"
    warn(title, "", at(label, w.location), hint = removeIt)

  of waUnusedImportedModule:
    warn("Unused imported module", "",
      at("This imported module is never used", warning.vUnusedImportedModule.location),
      hint = removeIt)

  of waUnusedImportedModuleAlias:
    let w = warning.vUnusedImportedModuleAlias
    let text = "Hint: You can safely remove it.\n\n" &
      &"    import {w.moduleName} as _\n"
    warn("Unused imported module alias", text, at("This alias is never used", w.location))

  of waUnusedImportedValue:
    warn("Unused imported value", "",
      at("This imported value is never used", warning.vUnusedImportedValue.location),
      hint = removeIt)

  of waUnusedPrivateModuleConstant:
    warn("Unused private constant", "",
      at("This private constant is never used", warning.vUnusedPrivateModuleConstant.location),
      hint = removeIt)

  of waUnusedPrivateFunction:
    warn("Unused private function", "",
      at("This private function is never used", warning.vUnusedPrivateFunction.location),
      hint = removeIt)

  of waUnusedVariable:
    let w = warning.vUnusedVariable
    let parameter = w.origin.isFunctionParameter
    warn(if parameter: "Unused function argument" else: "Unused variable", "",
      at(if parameter: "This argument is never used" else: "This variable is never used",
        w.location),
      hint = w.origin.howToIgnore)

  of waUnusedRecursiveArgument:
    warn("Unused function argument",
      wrap("This argument is passed to the function when recursing, " &
        "but it's never used for anything."),
      at("This argument is never used", warning.vUnusedRecursiveArgument.location))

  of waUnnecessaryDoubleIntNegation:
    warn("Unnecessary double negation (--) on integer", "",
      at("You can safely remove this.", warning.vUnnecessaryDoubleIntNegation.location))

  of waUnnecessaryDoubleBoolNegation:
    warn("Unnecessary double negation (!!) on bool", "",
      at("You can safely remove this.", warning.vUnnecessaryDoubleBoolNegation.location))

  of waInefficientEmptyListCheck:
    let w = warning.vInefficientEmptyListCheck
    let text = wrap("The `list.length` function has to iterate across the whole " &
      "list to calculate the length, which is wasteful if you only " &
      "need to know if the list is empty or not.")
    let hint = case w.kind
      of elcEmpty: "You can use `the_list == []` instead."
      of elcNonEmpty: "You can use `the_list != []` instead."
    warn("Inefficient use of `list.length`", text, at(w.location), hint = some(hint))

  of waTransitiveDependencyImported:
    let w = warning.vTransitiveDependencyImported
    let text = wrap(&"The module `{w.module}` is being imported, but " &
      &"`{w.package}`, the package it belongs to, is not a direct dependency of your " &
      "package.\n" &
      "In a future version of Gleam this may become a compile error.\n\n" &
      "Run this command to add it to your dependencies:\n\n" &
      &"    gleam add {w.package}\n")
    warn("Transitive dependency imported", text, at(w.location))

  of waDeprecatedItem:
    let w = warning.vDeprecatedItem
    let text = wrap(&"It was deprecated with this message: {w.message}")
    let (title, labelText) =
      if w.layer.isValue: ("Deprecated value used", "This value has been deprecated")
      else: ("Deprecated type used", "This type has been deprecated")
    warn(title, text, at(labelText, w.location))

  of waUnreachableCasePattern:
    let w = warning.vUnreachableCasePattern
    let text = case w.reason.kind
      of uprDuplicatePattern:
        wrap("This pattern cannot be reached as a previous " &
          "pattern matches the same values.")
      of uprImpossibleVariant:
        wrap("This pattern cannot be reached as it matches on " &
          "a variant of a type which is never present.")
      of uprImpossibleSegments:
        wrap("This pattern cannot be reached as it contains " &
          "segments that will never match.")
    let extraLabels = case w.reason.kind
      of uprDuplicatePattern, uprImpossibleVariant: newSeq[ExtraLabel]()
      of uprImpossibleSegments: w.reason.vImpossibleSegments.impossibleSegmentLabels
    warn("Unreachable pattern", text, at(w.location, extraLabels),
      hint = some("It can be safely removed."))

  of waCaseMatchOnLiteralCollection:
    let w = warning.vCaseMatchOnLiteralCollection
    let kind = case w.kind
      of lckList: "list"
      of lckTuple: "tuple"
      of lckRecord: "record"
    let text = wrap(&"Instead of building a {kind} and matching on it, " &
      "you can match on its contents directly.\n" &
      "A case expression can take multiple subjects separated by commas like this:\n\n" &
      "    case one_subject, another_subject {\n" &
      "      _, _ -> todo\n" &
      "    }\n\n" &
      "See: https://tour.gleam.run/flow-control/multiple-subjects/")
    warn(&"Redundant {kind}", text, at(&"You can remove this {kind} wrapper", w.location))

  of waCaseMatchOnLiteralValue:
    warn("Match on a literal value",
      wrap("Matching on a literal value is redundant since you " &
        "can already tell which branch is going to match with this value."),
      at("There's no need to pattern match on this value",
        warning.vCaseMatchOnLiteralValue.location))

  of waOpaqueExternalType:
    warn("Opaque external type",
      "This type has no constructors so making it opaque is redundant.",
      at(warning.vOpaqueExternalType.location),
      hint = some("Remove the `opaque` qualifier from the type definition."))

  of waUnusedValue:
    warn("Unused value",
      wrap("This expression computes a value without any side " &
        "effects, but then the value isn't used at all. You might want to assign it to a " &
        "variable, or delete the expression entirely if it's not needed."),
      at("This value is never used", warning.vUnusedValue.location))

  of waRedundantAssertAssignment:
    warn("Redundant assertion",
      wrap("This assertion is redundant since the pattern covers all possibilities."),
      at("You can remove this", warning.vRedundantAssertAssignment.location))

  of waAssertAssignmentOnImpossiblePattern:
    let w = warning.vAssertAssignmentOnImpossiblePattern
    let extraLabels = case w.reason.kind
      of aipInferredVariant: newSeq[ExtraLabel]()
      of aipImpossibleSegments: w.reason.vImpossibleSegments.segments.impossibleSegmentLabels
    warn("Assertion that will always fail",
      wrap("We can tell from the code above that the value will never match " &
        "this pattern and that this code will always crash.\n\n" &
        "Either change the pattern or use `panic` to unconditionally fail."),
      at(w.location, extraLabels))

  of waTodoOrPanicUsedAsFunction:
    let w = warning.vTodoOrPanicUsedAsFunction
    let title = case w.kind
      of topTodo: "Todo used as a function"
      of topPanic: "Panic used as a function"
    let labelLocation = w.argumentsLocation.get(w.location)
    let name = case w.kind
      of topTodo: "todo"
      of topPanic: "panic"
    var text = &"`{name}` is not a function"
    case w.arguments
    of 0:
      text.add ", you can just write `"
      text.add name
      text.add "` instead of `"
      text.add name
      text.add "()`."
    of 1:
      text.add " and will crash before it can do anything with this argument."
    else:
      text.add " and will crash before it can do anything with these arguments."
    let hint =
      if w.arguments == 0: none(string)
      else:
        some(wrap("if you want to display an error message you should write\n" &
          &"`{name} as \"my error message\"`\n" &
          &"See: https://tour.gleam.run/advanced-features/{name}/"))
    warn(title, wrap(text), at(labelLocation), hint = hint)

  of waUnreachableCodeAfterPanic:
    let w = warning.vUnreachableCodeAfterPanic
    let text = case w.panicPosition
      of pnpPreviousExpression:
        "This code is unreachable because it comes after a `panic`."
      of pnpPreviousFunctionArgument:
        "This argument is unreachable because the previous one always panics. " &
          "Your code will crash before reaching this point."
      of pnpLastFunctionArgument:
        "This function call is unreachable because its last argument always panics. " &
          "Your code will crash before reaching this point."
      of pnpEchoExpression:
        "This `echo` won't print anything because the expression it " &
          "should be printing always panics."
    warn("Unreachable code", wrap(text), at(w.location))

  of waRedundantPipeFunctionCapture:
    warn("Redundant function capture",
      wrap("This function capture is redundant since the value is " &
        "already piped as the first argument of this call.\n\n" &
        "See: https://tour.gleam.run/functions/pipelines/"),
      at("You can safely remove this", warning.vRedundantPipeFunctionCapture.location))

  of waFeatureRequiresHigherGleamVersion:
    let w = warning.vFeatureRequiresHigherGleamVersion
    let feature = case w.featureKind
      of fkLabelShorthandSyntax: "The label shorthand syntax was"
      of fkConstantStringConcatenation: "Constant strings concatenation was"
      of fkArithmeticInGuards: "Arithmetic operations in guards were"
      of fkConcatenateInGuards: "String concatenation in guards was"
      of fkUnannotatedUtf8StringSegment:
        "The ability to omit the `utf8` annotation for string segments was"
      of fkUnannotatedFloatSegment:
        "The ability to omit the `float` annotation for float segments was"
      of fkNestedTupleAccess: "The ability to access nested tuple fields was"
      of fkInternalAnnotation: "The `@internal` annotation was"
      of fkAtInJavascriptModules: "The ability to have `@` in a Javascript module's name was"
      of fkRecordUpdateVariantInference:
        "Record updates for custom types when the variant is known was"
      of fkRecordAccessVariantInference:
        "Field access on custom types when the variant is known was"
      of fkLetAssertWithMessage: "Specifying a custom panic message when using let assert was"
      of fkVariantWithDeprecatedAnnotation: "Deprecating individual custom type variants was"
      of fkJavaScriptUnalignedBitArray: "Use of unaligned bit arrays on the JavaScript target was"
      of fkBoolAssert: "The bool `assert` statement was"
      of fkExpressionInSegmentSize: "Expressions in segment sizes were"
      of fkExternalCustomType: "The `@external` annotation on custom types was"
      of fkConstantRecordUpdate: "The record update syntax for constants was"
      of fkConstantListWithTail: "Prepending to a constant list was"
    let minimum = $w.minimumRequiredVersion
    let allowed = $w.wrongfullyAllowedVersion
    warn("Incompatible gleam version range",
      wrap(&"{feature} introduced in version v{minimum}. But the Gleam version range " &
        "specified in your `gleam.toml` would allow this code to run on an earlier " &
        &"version like v{allowed}, resulting in compilation errors!"),
      at(&"This requires a Gleam version >= {minimum}", w.location),
      hint = some(wrap("Remove the version constraint from your `gleam.toml` or update it to be:\n\n" &
        &"    gleam = \">= {minimum}\"")))

  of waJavaScriptIntUnsafe:
    warn("Int is outside JavaScript's safe integer range",
      wrap("This integer value is too large to be represented accurately by " &
        "JavaScript's number type. To avoid this warning integer values must be in the range " &
        "-(2^53 - 1) - (2^53 - 1).\n\n" &
        "See JavaScript's Number.MAX_SAFE_INTEGER and Number.MIN_SAFE_INTEGER properties for more " &
        "information."),
      at("This is not a safe integer value on JavaScript", warning.vJavaScriptIntUnsafe.location))

  of waBitArraySegmentTruncatedValue:
    let t = warning.vBitArraySegmentTruncatedValue.truncation
    let segmentBits = t.segmentBits
    var unit, segmentSize, taken: string
    if segmentBits mod 8 == 0:
      let bytes = segmentBits div 8
      segmentSize = pluralise(&"{bytes} byte", bytes)
      taken = if bytes == 1: "first byte" else: &"first {bytes} bytes"
      unit = "bytes"
    else:
      segmentSize = pluralise(&"{segmentBits} bit", segmentBits)
      taken = if segmentBits == 1: "first bit" else: &"first {segmentBits} bits"
      unit = "bits"
    let text = wrap(&"This segment is {segmentSize} long, but {t.truncatedValue} " &
      &"doesn't fit in that many {unit}. It would be truncated by taking its {taken}, " &
      &"resulting in the value {t.truncatedInto}.")
    warn("Truncated bit array segment", text,
      at(&"You can safely replace this with {t.truncatedInto}", t.valueLocation))

  of waJavaScriptBitArrayUnsafeInt:
    let w = warning.vJavaScriptBitArrayUnsafeInt
    let text = wrap(&"This segment is a {w.size}-bit long int, but on the " &
      "JavaScript target numbers have at most 52 bits. It would be truncated to its " &
      "first 52 bits.")
    warn("Truncated bit array segment", wrap(text), at(w.location),
      hint = some("Did you mean to use the `bytes` segment option?"))

  of waAssertLiteralBool:
    warn("Assertion of a literal value",
      wrap("Asserting on a literal bool is redundant since you " &
        "can already tell whether it will be `True` or `False`."),
      at(warning.vAssertLiteralBool.location))

  of waModuleImportedTwice:
    let w = warning.vModuleImportedTwice
    warn("Duplicate import", &"The {w.name} module has been imported twice.",
      at("Reimported here", w.second,
        @[ExtraLabel(label: Label(text: some("First imported here"), span: w.first))]))

  of waUnusedDiscardPattern:
    let w = warning.vUnusedDiscardPattern
    warn("Unused discard pattern", &"`_ as {w.name}` can be written more concisely as `{w.name}`",
      at(SrcSpan(start: w.location.start - "_ as ".len, stop: w.location.stop)))

  of waTopLevelDefinitionShadowsImport:
    let w = warning.vTopLevelDefinitionShadowsImport
    let text = wrap(&"Definition of {w.name} shadows an imported value.\n" &
      "The imported value could not be used in this module anyway.")
    warn("Shadowed Import", text, at(wrap(&"`{w.name}` is defined here"), w.location),
      hint = some("Either rename the definition or remove the import."))

  of waRedundantComparison:
    let w = warning.vRedundantComparison
    let (verb, value) = case w.outcome
      of cmoAlwaysSucceeds: ("succeeds", "True")
      of cmoAlwaysFails: ("fails", "False")
    warn("Redundant comparison", &"This comparison is redundant since it always {verb}.",
      at(&"This is always `{value}`", w.location))

  of waPipeIntoCallWhichReturnsFunction:
    warn("Deprecated pipe use",
      wrap("This use of pipelines is deprecated, as it creates " &
        "ambiguity in pipe syntax. Currently `a |> b(c)` can desugar to either `b(a, c)` or " &
        "`b(a)(c)` depending on the type of `b`. The latter syntax is deprecated, and should " &
        "not be used."),
      at("This should have an extra set of parentheses",
        warning.vPipeIntoCallWhichReturnsFunction.location),
      hint = some("Add an extra set of parentheses after the call, like `a |> b(c)()`"))

  of waEmptyStringBitArraySegment:
    warn("Empty string segment",
      wrap("This empty string segment is ignored in the pattern, " &
        "so it can be safely removed. Empty string segments are deprecated and will become " &
        "an error in a future version."),
      at("Remove this empty string", warning.vEmptyStringBitArraySegment.location))

proc pretty*(self: Warning, buffer: Buffer) =
  self.toDiagnostic.write(buffer)
  buffer.write "\n"

proc toPrettyString*(self: Warning): string =
  let buffer = Buffer.noColor
  self.pretty(buffer)
  buffer.asString
