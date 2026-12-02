## port-part-of: compiler-core/src/parse/error.rs
## (only a part of that file is ported so far: when the rest is, this becomes `port-of` with a `port-status`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/parse/error.rs.

## Errors of the lexer and of the parser. The types are ported, and the
## messages of the lexical errors. The messages of the parser's errors
## (`ParseErrorType::details`) are not ported yet.
##
## The lexer's types were ported before the rule for enums with data
## (decision 0010), and keep their own shape: `rustDebugHook` below prints
## them for the comparison with the reference parser.

import std/[options, strformat, strutils, unicode]
import ../[ast, rust_debug, src_span]
import ../diagnostic
import ../error/wrap as core_error
import ./token

type
  InvalidUnicodeEscapeError* = enum
    MissingOpeningBrace ## Expected '{'
    ExpectedHexDigitOrCloseBrace ## Expected hex digit or '}'
    InvalidNumberOfHexDigits ## Expected between 1 and 6 hex digits
    InvalidCodepoint ## Invalid Unicode codepoint

  LexicalErrorKind* = enum
    ## Upstream `LexicalErrorType`.
    BadStringEscape ## String contains an unescaped slash
    InvalidUnicodeEscape ## \u{...} escape sequence is invalid
    DigitOutOfRadix ## 0x012 , 2 is out of radix
    NumTrailingUnderscore ## 1_000_ is not allowed
    RadixIntNoValue ## 0x, 0b, 0o without a value
    MissingExponent ## 1.0e, for example, where there is no exponent
    UnexpectedStringEnd ## Unterminated string literal
    UnrecognizedToken
    InvalidTripleEqual
    MergeConflictIndicator
    UnsupportedProceduralOperator
      ## Operators that commonly exist in procedural language, but do
      ## not exist in Gleam. e.g. `++`, `-=`, `/=`, `%=`, `+=`, `*=`
    VisuallySimilarInvalidCharacter
      ## A character was encountered that visually looks like a correct
      ## character, but in reality it's some other unicode characters.
      ## For example, a non-breaking-space instead of a regular space.

  LexicalErrorType* = object
    case kind*: LexicalErrorKind
    of InvalidUnicodeEscape:
      escape*: InvalidUnicodeEscapeError
    of UnrecognizedToken:
      token*: Rune
    of VisuallySimilarInvalidCharacter:
      name*: string
      correct*: string
    else:
      discard

  LexicalError* = object
    error*: LexicalErrorType
    location*: SrcSpan

type
  IncorrectNamePosition* = enum
    ## Where we found an incorrect name.
    inpAsPattern ## After `as`. For example: `as _wibble`.
    inpModule ## As a module in an import: `import _wibble`
    inpFunction ## As a function name: `fn _wibble()`
    inpAttribute ## As an attribute name: `@_wibble`
    inpConstant ## As a constant name: `const _wibble = ...`
    inpTarget ## As a target name: `@external(_wibble, ...)`
    inpVariable ## Used as a variable expression: `let a = _wibble`, `let a = _wibble(10)`

  ParseErrorTypeKind* = enum
    peExpectedEqual ## expect "="
    peExpectedExpr ## after "->" in a case clause
    peExpectedName ## any token used when a Name was expected
    peExpectedPattern ## after ':' where a pattern is expected
    peExpectedType ## after ':' or '->' where a type annotation is expected
    peExpectedUpName ## any token used when a UpName was expected
    peExpectedValue ## no value after "="
    peExpectedDefinition ## after attributes
    peExpectedDeprecationMessage ## after "deprecated"
    peExpectedExternalArguments ## after "@external"
    peExpectedFunctionDefinition ## after function-only attributes
    peExpectedTargetName ## after "@target("
    peExprLparStart ## it seems "(" was used to start an expression
    peExtraSeparator ## #(1,,) <- the 2nd comma is an extra separator
    peIncorrectName ## UpName or DiscardName used when Name was expected
    peIncorrectUpName ## Name or DiscardName used when UpName was expected
    peInvalidBitArraySegment ## <<7:hello>> `hello` is an invalid BitArray segment
    peInvalidBitArrayUnit ## in <<1:unit(x)>> x must be 1 <= x <= 256
    peInvalidTailPattern ## only name and _name are allowed after ".." in list pattern
    peInvalidTupleAccess ## only positive int literals for tuple access
    peLexError
    peNestedBitArrayPattern ## <<<<1>>, 2>>, <<1>> is not allowed in there
    peNoLetBinding ## Bindings and rebinds always require let and must always bind to a value.
    peNoValueAfterEqual ## = <something other than a value>
    peNotConstType ## :fn(), name, _  are not valid const types
    peOpNakedRight ## Operator with no value to the right
    peOpaqueTypeAlias ## Type aliases cannot be opaque
    peTooManyArgHoles ## a function call can have at most 1 arg hole
    peDuplicateAttribute ## an attribute was used more than once
    peUnknownAttribute ## an attribute was used that is not known
    peUnknownTarget ## an unknown target was used
    peListSpreadWithoutElements ## Pointless spread: `[..xs]`
    peListSpreadFollowedByElements ## trying to append something after the spread: `[..xs, x]`
    peListSpreadWithAnotherSpread ## trying to use multiple spreads: `[..xs, ..ys]`
    peUnexpectedLabel ## argument labels were provided, but are not supported in this context
    peUnexpectedEof
    peUnexpectedReservedWord ## reserved word used when a name was expected
    peUnexpectedToken
    peUnexpectedFunction ## a function was used called outside of another function
    peConcatPatternVariableLeftHandSide
      ## A variable was assigned or discarded on the left hand side of a <> pattern
    peConcatPatternVariableWithSuffix
      ## A variable was assigned as infix between prefix and suffix string
      ## patterns using <>
    peListSpreadWithoutTail ## let x = [1, ..]
    peExpectedFunctionBody ## let x = fn()
    peRedundantInternalAttribute ## for a private definition marked as internal
    peInvalidModuleTypePattern ## for patterns that have a dot like: `name.thing`
    peListPatternSpreadFollowedByElements
      ## When there is a pattern after a spread [..rest, pattern]
    peExpectedRecordConstructor
      ## This happens when someone forgets to write the type constructor around
      ## its fields in a custom type definition. For example:
      ##
      ## ```gleam
      ## pub type Wibble {
      ##   String,
      ##   field: Int,
      ##   field_2: a,
      ## }
      ## ```
    peCallInClauseGuard ## case x { _ if f() -> 1 }
    peIfExpression
    peTypeDefinitionNoArguments ## pub type Wibble() { ... }
    peUnknownAttributeRecordVariant
      ## an attribute was used that is not know for a custom type variant
    peIncorrectImportModuleSeparator
      ## a Python-like import was written, such as `import gleam.io`, instead of `import gleam/io`
    peEmptyGuardBlock
      ## This can happen when there's an empty block in a case clause guard.
      ## For example: `_ if a == {}`
    peConstantInsideFunction ## When the use tries to define a constant inside a function
    peFunctionDefinitionAngleGenerics ## fn something<T>() { ... }
    peTypeUsageAngleGenerics ## let a: List<String> = []
    peTypeDefinitionAngleGenerics ## type Something<T> {
    peMissingConstantAsMessage ## `const x = todo as` with no message after the `as`.
    peRecordUpdateAfterFields

  ParseErrorTypeIncorrectName* = object of StructVariant
    kind*: IncorrectNamePosition ## Where we found the incorrect name.

  ParseErrorTypeLexError* = object of StructVariant
    error*: LexicalError

  ParseErrorTypeListSpreadWithAnotherSpread* = object of StructVariant
    firstSpreadLocation*: SrcSpan

  ParseErrorTypeUnexpectedToken* = object of StructVariant
    token*: Token
    expected*: seq[string]
    hint*: Option[string]

  ParseErrorTypeConcatPatternVariableWithSuffix* = object of StructVariant
    name*: string

  ParseErrorTypeExpectedRecordConstructor* = object of StructVariant
    typeName*: string
    public*: bool
    opaque*: bool
    fields*: seq[RecordConstructorArg[Unit]] ## Those are the fields that have been written.

  ParseErrorTypeIncorrectImportModuleSeparator* = object of StructVariant
    module*: string
    item*: string

  ParseErrorTypeTypeUsageAngleGenerics* = object of StructVariant
    module*: Option[string]
    name*: string
    arguments*: seq[TypeAst]

  ParseErrorTypeTypeDefinitionAngleGenerics* = object of StructVariant
    name*: string
    arguments*: seq[string]

  ParseErrorType* = object
    case kind*: ParseErrorTypeKind
    of peIncorrectName: vIncorrectName*: ParseErrorTypeIncorrectName
    of peLexError: vLexError*: ParseErrorTypeLexError
    of peListSpreadWithAnotherSpread:
      vListSpreadWithAnotherSpread*: ParseErrorTypeListSpreadWithAnotherSpread
    of peUnexpectedToken: vUnexpectedToken*: ParseErrorTypeUnexpectedToken
    of peConcatPatternVariableWithSuffix:
      vConcatPatternVariableWithSuffix*: ParseErrorTypeConcatPatternVariableWithSuffix
    of peExpectedRecordConstructor:
      vExpectedRecordConstructor*: ParseErrorTypeExpectedRecordConstructor
    of peIncorrectImportModuleSeparator:
      vIncorrectImportModuleSeparator*: ParseErrorTypeIncorrectImportModuleSeparator
    of peTypeUsageAngleGenerics: vTypeUsageAngleGenerics*: ParseErrorTypeTypeUsageAngleGenerics
    of peTypeDefinitionAngleGenerics:
      vTypeDefinitionAngleGenerics*: ParseErrorTypeTypeDefinitionAngleGenerics
    else: discard

  ParseError* = object
    error*: ParseErrorType
    location*: SrcSpan

func rustDebugHook*(x: LexicalErrorType, indent: string, into: var string) =
  ## `LexicalErrorType` as Rust's `{:#?}` prints it.
  const step = "    "
  case x.kind
  of InvalidUnicodeEscape:
    into.add "InvalidUnicodeEscape(\n" & indent & step & $x.escape & ",\n" & indent & ")"
  of UnrecognizedToken:
    into.add "UnrecognizedToken {\n" & indent & step & "token: " & rustChar(x.token) & ",\n" &
      indent & "}"
  of VisuallySimilarInvalidCharacter:
    into.add "VisuallySimilarInvalidCharacter {\n" & indent & step & "name: " &
      rustString(x.name) & ",\n" & indent & step & "correct: " & rustString(x.correct) & ",\n" &
      indent & "}"
  else:
    into.add $x.kind

func rustDebugHook*(x: Token, indent: string, into: var string) =
  ## `Token` as Rust's `{:#?}` prints it.
  const step = "    "
  let name = ($x.kind)[2 .. ^1]
  template field(label, value: string) =
    into.add indent & step & label & ": " & value & ",\n"
  case x.kind
  of tkName, tkUpName, tkDiscardName:
    into.add name & " {\n"
    field("name", rustString(x.name))
    into.add indent & "}"
  of tkInt:
    into.add name & " {\n"
    field("value", rustString(x.intText))
    field("int_value", $x.intValue)
    into.add indent & "}"
  of tkFloat:
    into.add name & " {\n"
    field("value", rustString(x.floatText))
    field("float_value", "LiteralFloatValue(\n" & indent & step & step & rustFloat(x.floatValue) &
      ",\n" & indent & step & ")")
    into.add indent & "}"
  of tkString:
    into.add name & " {\n"
    field("value", rustString(x.value))
    into.add indent & "}"
  of tkCommentDoc:
    into.add name & " {\n"
    field("content", rustString(x.content))
    into.add indent & "}"
  else:
    into.add name

func `==`*(a, b: LexicalErrorType): bool =
  if a.kind != b.kind:
    return false
  case a.kind
  of InvalidUnicodeEscape:
    a.escape == b.escape
  of UnrecognizedToken:
    a.token == b.token
  of VisuallySimilarInvalidCharacter:
    a.name == b.name and a.correct == b.correct
  else:
    true

func `==`*(a, b: LexicalError): bool =
  a.error == b.error and a.location == b.location

func toParseErrorInfo*(error: LexicalError): tuple[title: string, extra: seq[string]] =
  ## The message shown for a lexical error, and its extra lines.
  let e = error.error
  case e.kind
  of BadStringEscape:
    ("I don't understand this escape code", @[
      "Hint: Add another backslash before it.",
      "See: https://tour.gleam.run/basics/strings",
    ])
  of DigitOutOfRadix:
    ("This digit is too big for the specified radix", @[])
  of NumTrailingUnderscore:
    ("Numbers cannot have a trailing underscore", @["Hint: remove it."])
  of RadixIntNoValue:
    ("This integer has no value", @[])
  of MissingExponent:
    ("This float is missing an exponent",
      @["Hint: Add an exponent or remove the trailing `e`"])
  of UnexpectedStringEnd:
    ("The string starting here was left open", @[])
  of UnrecognizedToken:
    if e.token == Rune(';'):
      ("Remove this semicolon", @[
        "Hint: Semicolons used to be whitespace and did nothing.",
        "You can safely remove them without your program changing.",
      ])
    elif e.token == Rune('\''):
      ("Unexpected single quote", @["Hint: Strings are written with double quotes."])
    else:
      ("I can't figure out what to do with this character", @["Hint: Is it a typo?"])
  of InvalidUnicodeEscape:
    case e.escape
    of MissingOpeningBrace:
      ("Expected '{' in Unicode escape sequence", @["Hint: Add it."])
    of ExpectedHexDigitOrCloseBrace:
      ("Expected hex digit or '}' in Unicode escape sequence", @[
        "Hint: Hex digits are digits from 0 to 9 and letters from a to f or A to F."
      ])
    of InvalidNumberOfHexDigits:
      ("Expected between 1 and 6 hex digits in Unicode escape sequence", @[])
    of InvalidCodepoint:
      ("Invalid Unicode codepoint", @[])
  of InvalidTripleEqual:
    ("Did you mean `==`?", @[
      "Gleam uses `==` to check for equality between two values.",
      "See: https://tour.gleam.run/basics/equality",
    ])
  of MergeConflictIndicator:
    ("Merge conflict marker found", @[
      """Your code appears to have a merge conflict. Resolve it by removing
the code you do not want to keep.

If you are in a merge, the top chunk is the checked-out code, and the
bottom chunk is the new code being merged.

If you are in a rebase, the top chunk is the code being rebased onto,
and the chunk section is the checked-out code which is being rebased.

More information can be found in the official git documentation:
https://git-scm.com/book/en/v2/Git-Tools-Advanced-Merging#_checking_out_conflicts"""
    ])
  of UnsupportedProceduralOperator:
    ("Unknown operator", @[
      """Gleam is an immutable language and does not have any operators that
change the value of an existing variable. You might want to create a
new variable with the same name as the previous one:

    let wibble = 10
    let blobby = wibble
    let wibble = wibble + 20
    assert wibble == 30
    assert blobby == 10
"""
    ])
  of VisuallySimilarInvalidCharacter:
    ("Unexpected character", @[
      wrap(&"This looks like ascii {e.correct}, but it is actually the unicode {e.name}.")
    ])

type ParseErrorDetails* = object
  text*: string
  labelText*: string
  extraLabels*: seq[ExtraLabel]
  hint*: Option[string]

func initDetails(labelText: string, text = "", hint = none(string)): ParseErrorDetails =
  ## Upstream writes the four fields at every arm; most arms leave `text` and
  ## `extra_labels` empty and `hint` at `None`.
  ParseErrorDetails(text: text, labelText: labelText, hint: hint)

func details*(self: ParseErrorType): ParseErrorDetails =
  case self.kind
  of peExpectedEqual: initDetails("I was expecting a '=' after this")
  of peExpectedExpr: initDetails("I was expecting an expression after this")
  of peExpectedName: initDetails("I was expecting a name here")
  of peExpectedPattern: initDetails("I was expecting a pattern after this")
  of peExpectedType:
    initDetails("I was expecting a type after this", "See: https://tour.gleam.run/basics/assignments/")
  of peExpectedUpName: initDetails("I was expecting a type name here")
  of peExpectedValue: initDetails("I was expecting a value after this")
  of peExpectedDefinition: initDetails("I was expecting a definition after this")
  of peExpectedDeprecationMessage:
    initDetails("A deprecation attribute must have a string message.",
                "See: https://tour.gleam.run/functions/deprecations/")
  of peExpectedExternalArguments:
    initDetails("This attribute is incomplete",
                hint = some("See https://tour.gleam.run/advanced-features/externals/"))
  of peExpectedFunctionDefinition: initDetails("I was expecting a function definition after this")
  of peExpectedTargetName:
    initDetails("I was expecting a target name after this", "Try `erlang`, `javascript`.")
  of peExtraSeparator: initDetails("This is an extra delimiter", hint = some("Try removing it?"))
  of peExprLparStart:
    initDetails(
      "This parenthesis cannot be understood here",
      hint = some("To group expressions in Gleam, use \"{\" and \"}\"; tuples are created with `#(` and `)`."),
    )
  of peIncorrectName:
    let subject = case self.vIncorrectName.kind
      of inpAsPattern: "A name after `as`"
      of inpModule: "A module name"
      of inpFunction: "A function name"
      of inpAttribute: "An attribute name"
      of inpConstant: "A constant name"
      of inpTarget: "A target name"
      of inpVariable: "A variable name"
    initDetails(
      "I'm expecting a lowercase name here",
      wrap(subject & " must start with a lowercase letter, and can contain a-z, 0-9, or _."),
    )
  of peIncorrectUpName:
    initDetails(
      "I'm expecting a type name here",
      hint = some(wrap("Type names start with a uppercase letter, and can contain a-z, A-Z, or 0-9.")),
    )
  of peInvalidBitArraySegment:
    initDetails(
      "This is not a valid BitArray segment option",
      "See: https://tour.gleam.run/data-types/bit-arrays/",
      some("Valid BitArray segment options are:\n" & wrap(
        "bits, bytes, int, float, utf8, utf16, utf32, utf8_codepoint, " &
        "utf16_codepoint, utf32_codepoint, signed, unsigned, big, little, native, size, unit."
      )),
    )
  of peInvalidBitArrayUnit:
    initDetails(
      "This is not a valid BitArray unit value",
      "See: https://tour.gleam.run/data-types/bit-arrays/",
      some("Unit must be an integer literal >= 1 and <= 256."),
    )
  of peInvalidTailPattern:
    initDetails("This part of a list pattern can only be a name or a discard")
  of peInvalidTupleAccess:
    initDetails(
      "This integer is not valid for tuple access",
      hint = some("Only non negative integer literals like 0, or 1_000 can be used."),
    )
  of peLexError:
    let (labelText, textLines) = self.vLexError.error.toParseErrorInfo()
    initDetails(labelText, textLines.join("\n"))
  of peNestedBitArrayPattern: initDetails("BitArray patterns cannot be nested")
  of peNotConstType:
    initDetails("This type is not allowed in module constants",
                "See: https://tour.gleam.run/basics/constants/")
  of peNoLetBinding:
    initDetails(
      "There must be a 'let' to bind variable to value",
      "See: https://tour.gleam.run/basics/assignments/",
      some("Use let for binding."),
    )
  of peNoValueAfterEqual: initDetails("I was expecting to see a value after this equals sign")
  of peOpaqueTypeAlias:
    initDetails("Type Aliases cannot be opaque", "See: https://tour.gleam.run/basics/type-aliases/")
  of peOpNakedRight:
    initDetails("This operator has no value on its right side",
                hint = some("Remove it or put a value after it."))
  of peTooManyArgHoles:
    initDetails(
      "There is more than 1 argument hole in this function call",
      "See: https://tour.gleam.run/functions/functions/",
      some("Function calls can have at most one argument hole."),
    )
  of peUnexpectedEof: initDetails("The module ended unexpectedly")
  of peListSpreadWithoutElements:
    initDetails(
      "This spread does nothing",
      "See: https://tour.gleam.run/basics/lists/",
      some("Try prepending some elements [1, 2, ..list]."),
    )
  of peListSpreadWithAnotherSpread:
    var d = initDetails(
      "I wasn't expecting a second list here",
      [
        "Lists are immutable and singly-linked, so to join two or more lists",
        "all the elements of the lists would need to be copied into a new list.",
        "This would be slow, so there is no built-in syntax for it.",
      ].join("\n"),
    )
    d.extraLabels = @[ExtraLabel(
      srcInfo: none(tuple[src, path: string]),
      label: Label(
        text: some("You're using a list here"),
        span: self.vListSpreadWithAnotherSpread.firstSpreadLocation,
      ),
    )]
    d
  of peListSpreadFollowedByElements:
    initDetails(
      "I wasn't expecting elements after this",
      [
        "Lists are immutable and singly-linked, so to append items to them",
        "all the elements of a list would need to be copied into a new list.",
        "This would be slow, so there is no built-in syntax for it.",
      ].join("\n"),
      some("Prepend items to the list and then reverse it once you are done."),
    )
  of peListPatternSpreadFollowedByElements:
    initDetails(
      "I wasn't expecting elements after this",
      [
        "Lists are immutable and singly-linked, so to match on the end",
        "of a list would require the whole list to be traversed. This",
        "would be slow, so there is no built-in syntax for it. Pattern",
        "match on the start of the list instead.",
      ].join("\n"),
    )
  of peUnexpectedReservedWord:
    initDetails("This is a reserved word", hint = some("I was expecting to see a name here."))
  of peUnexpectedLabel:
    initDetails("Argument labels are not allowed for anonymous functions",
                "Please remove the argument label.")
  of peUnexpectedToken:
    let token = self.vUnexpectedToken.token
    let found =
      case token.kind
      of tkInt: "an Int"
      of tkFloat: "a Float"
      of tkString: "a String"
      of tkCommentDoc: "a comment"
      of tkDiscardName: "a discard name"
      of tkName, tkUpName: "a name"
      else:
        if token.isReservedWord: "the keyword " & $token
        else: $token

    var messages = @["Found " & found & ", expected one of: "]
    for s in self.vUnexpectedToken.expected: messages.add "- " & s

    initDetails("I was not expecting this", messages.join("\n"), self.vUnexpectedToken.hint)
  of peConcatPatternVariableLeftHandSide:
    initDetails(
      "This must be a string literal",
      [
        "We can't tell what size this prefix should be so we don't know",
        "how to handle this pattern.",
        "",
        "If you want to match one character consider using `pop_grapheme`",
        "from the stdlib's `gleam/string` module.",
      ].join("\n"),
    )
  of peConcatPatternVariableWithSuffix:
    let name = self.vConcatPatternVariableWithSuffix.name
    initDetails(
      "This pattern is not allowed",
      [
        "A string pattern can only match on a literal string prefix.",
        "",
        wrap("Matching on a literal suffix is not possible, because `" & name &
             "` would have an unknown size."),
      ].join("\n"),
    )
  of peUnexpectedFunction: initDetails("Functions can only be called within other functions")
  of peListSpreadWithoutTail:
    initDetails("I was expecting a value after this spread",
                "If a list expression has a spread then a tail must also be given.")
  of peUnknownAttribute:
    initDetails("I don't recognise this attribute",
                hint = some("Try `deprecated`, `external` or `internal` instead."))
  of peDuplicateAttribute:
    initDetails("Duplicate attribute", "This attribute has already been given.")
  of peUnknownTarget: initDetails("I don't recognise this target", "Try `erlang`, `javascript`.")
  of peExpectedFunctionBody: initDetails("This function does not have a body")
  of peRedundantInternalAttribute:
    initDetails(
      "Redundant internal attribute",
      "Only a public definition can be annotated as internal.",
      some("Remove the `@internal` annotation."),
    )
  of peInvalidModuleTypePattern:
    initDetails(
      "Invalid pattern",
      ["I'm expecting a pattern here,", "or a variable to bind a value to, etc."].join("\n"),
      some("A pattern can be a constructor name, a literal value\n" &
           "See: https://tour.gleam.run/flow-control/case-expressions/"),
    )
  of peExpectedRecordConstructor:
    let e = self.vExpectedRecordConstructor
    let (accessor, opaque) =
      if e.public and e.opaque: ("pub ", "opaque ")
      elif e.public: ("pub ", "")
      else: ("", "")

    var fields: seq[string]
    for field in e.fields:
      var typ = ""
      field.ast.print(typ)
      if field.label.isSome: fields.add "    " & field.label.get[1] & ": " & typ & ","
      else: fields.add "    " & typ & ","

    initDetails(
      "I was not expecting this",
      "Each custom type variant must have a constructor:\n\n" &
        accessor & opaque & "type " & e.typeName & " {\n" &
        "  " & e.typeName & "(\n" &
        fields.join("\n") & "\n" &
        "  )\n" &
        "}",
    )
  of peCallInClauseGuard:
    initDetails("Unsupported expression", "Functions cannot be called in clause guards.")
  of peIfExpression:
    initDetails(
      "Gleam doesn't have if expressions",
      [
        "If you want to write a conditional expression you can use a `case`:",
        "",
        "    case condition {",
        "      True -> todo",
        "      False -> todo",
        "    }",
        "",
        "See: https://tour.gleam.run/flow-control/case-expressions/",
      ].join("\n"),
    )
  of peTypeDefinitionNoArguments:
    initDetails(
      "I was expecting generic parameters here",
      "A generic type must have at least a generic parameter.",
      some("If a type is not generic you should omit the `()`."),
    )
  of peUnknownAttributeRecordVariant:
    initDetails("This attribute cannot be used on a variant.",
                hint = some("Did you mean `@deprecated`?"))
  of peIncorrectImportModuleSeparator:
    let e = self.vIncorrectImportModuleSeparator
    initDetails(
      "I was expecting either `/` or `.{` here.",
      [
        "Perhaps you meant one of:",
        "",
        "    import " & e.module & "/" & e.item,
        "    import " & e.module & ".{item}",
      ].join("\n"),
    )
  of peEmptyGuardBlock: initDetails("A clause guard block cannot be empty")
  of peMissingConstantAsMessage:
    initDetails("I was expecting to see a constant expression after this `as`")
  of peConstantInsideFunction:
    initDetails(
      "Constants are not allowed inside functions",
      wrap("All variables are immutable in Gleam, so constants inside functions are not necessary."),
      some("Either move this into the global scope or use `let` binding instead."),
    )
  of peFunctionDefinitionAngleGenerics:
    initDetails(
      "I was expecting `(` here.",
      """Generic function type variables do not need to be predeclared like they
would be in some other languages, instead they are written with lowercase
names.

    fn example(argument: generic) -> generic

See: https://tour.gleam.run/functions/generic-functions/""",
    )
  of peTypeUsageAngleGenerics:
    let e = self.vTypeUsageAngleGenerics
    var arguments: seq[string]
    for argument in e.arguments:
      var argumentString = ""
      argument.print(argumentString)
      arguments.add argumentString
    let typeArguments = arguments.join(", ")
    let replacementType =
      if e.module.isSome: e.module.get & "." & e.name & "(" & typeArguments & ")"
      else: e.name & "(" & typeArguments & ")"

    initDetails(
      "I was expecting `(` here.",
      "Type parameters use lowercase names and are surrounded by parentheses.\n\n" &
        "    " & replacementType & "\n\n" &
        "See: https://tour.gleam.run/data-types/generic-custom-types/",
    )
  of peTypeDefinitionAngleGenerics:
    let e = self.vTypeDefinitionAngleGenerics
    let commaSeparatedArguments = e.arguments.join(", ")

    initDetails(
      "I was expecting `(` here.",
      "Type parameters use lowercase names and are surrounded by parentheses.\n\n" &
        "    type " & e.name & "(" & commaSeparatedArguments & ") {\n\n" &
        "See: https://tour.gleam.run/data-types/generic-custom-types/",
    )
  of peRecordUpdateAfterFields:
    initDetails(
      "I wasn't expecting a record update here",
      """When updating a record, the previous record comes before the fields to change

    let record = Record(field1:, field2:)
    let updated_record = Record(..record, field1: "new_value")

See: https://tour.gleam.run/data-types/record-updates/""",
    )
