## port-of: compiler-core/src/type_/error.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/type_/error.rs.

## The errors and warnings of the type checker, as data. The sentences shown
## to a person are written from them in `error.rs` (roadmap step `type-errors`).
##
## `VariableOrigin` and its enums are in `typ/error_in_tree.nim`, included by
## `ast.nim` because the tree holds them (decision 0013): this module imports
## `ast` and so has them too. The two tests at the bottom of upstream's file
## are in `tests/test_typ_error.nim`.
##
## One type of `type_.rs` is here, `FieldAccessUsage`: an error holds it, and
## `type_.rs` (the `types` step) will import this module, not the other way
## round.
##
## `TypeFailure` is not upstream: it is how the files of the type checker
## write a `Result<T, Error>` (the porting guide's errors), and they all
## import this module.

import std/[algorithm, options, strutils]
import pkg/bigints
import ../[ast, bit_array, build, exhaustiveness, rust_enum, src_span]
import ../hexpm/version
import ../parse/literals
import ./printer

export bit_array

type
  Problems* = object
    ## Errors and warnings discovered when compiling a module.
    errors: seq[Error]
    warnings: seq[Warning]

  FieldAccessUsage* = enum
    fauMethodCall
      ## Used as `thing.field()`
    fauRecordUpdate
      ## Used internally when trying to access a field when performing record updates.
      ## The `infer_record_update` function uses this to determine which fields exist
      ## on a certain record to know whether a certain record update updates correct fields.
      ## Without this distinction, we get confusing error messages in certain cases.
    fauOther
      ## Used as `thing.field`


  UnknownField* = enum
    ufAppearsInAVariant
      ## The field we're trying to access appears in at least a variant, so it
      ## can be useful to explain why it cannot be accessed and how to fix it
      ## (adding it to all variants/making sure it has the same type/making sure
      ## it's in the same position).
    ufAppearsInAnImpossibleVariant
      ## The field we are trying to access appears in a variant, but we can
      ## infer that the value we are accessing on is never the one that this
      ## value is, so we can give information accordingly.
    ufTrulyUnknown
      ## The field is not in any of the variants, this might truly be a typo and
      ## there's no need to add further explanations.
    ufNoFields
      ## The type that the user is trying to access has no fields whatsoever,
      ## such as Int or fn(..) -> _

  ModuleSuggestionKind* = enum
    msImportable
      ## A module which which has a similar name, and an
      ## exported value matching the one being accessed
    msImported
      ## A module already imported in the current scope

  ModuleSuggestion* = object
    case kind*: ModuleSuggestionKind
    of msImportable:
      vImportable*: string
    of msImported:
      vImported*: string

  ErrorKind* = enum
    erInvalidImport
    erBitArraySegmentError
    erUnknownLabels
    erUnknownVariable
    erUnknownType
    erQualifiedTypeMissingName
      ## This happens when someone writes `module_name.` with no type name after
      ## it.
    erUnknownModule
    erUnknownModuleType
    erUnknownModuleValue
    erModuleAliasUsedAsName
    erNotFn
    erUnknownRecordField
    erIncorrectArity
    erUnsafeRecordUpdate
    erUnnecessarySpreadOperator
    erIncorrectTypeArity
    erCouldNotUnify
    erRecursiveType
    erDuplicateName
    erDuplicateImport
    erDuplicateTypeName
    erDuplicateArgument
    erDuplicateField
    erPrivateTypeLeak
    erUnexpectedLabelledArg
    erPositionalArgumentAfterLabelled
    erIncorrectNumClausePatterns
    erNonLocalClauseGuardVariable
    erExtraVarInAlternativePattern
    erMissingVarInAlternativePattern
    erDuplicateVarInPattern
    erOutOfBoundsTupleIndex
    erNotATuple
    erNotATupleUnbound
    erRecordAccessUnknownType
    erRecordUpdateInvalidConstructor
    erUnexpectedTypeHole
    erReservedModuleName
    erKeywordInModuleName
    erNotExhaustivePatternMatch
    erArgumentNameAlreadyUsed
      ## A function was defined with multiple arguments with the same name
      ##
      ## # Examples
      ##
      ## ```gleam
      ## fn main(x, x) { Nil }
      ## ```
      ## ```gleam
      ## fn main() {
      ## fn(x, x) { Nil }
      ## }
      ## ```
    erUnlabelledAfterlabelled
      ## A function was defined with an unlabelled argument after a labelled one.
    erRecursiveTypeAlias
      ## A type alias was defined directly or indirectly in terms of itself, which would
      ## cause it to expand to infinite size.
      ## e.g.
      ## type ForkBomb = #(ForkBomb, ForkBomb)
    erExternalMissingAnnotation
      ## A function has been given an external implementation but not all the
      ## type annotations have been given. The annotations are required as we
      ## cannot infer the types of external implementations.
    erNoImplementation
      ## A function has been given without either a Gleam implementation or an
      ## external one.
    erUnsupportedExpressionTarget
      ## A function/constant that is used doesn't have an implementation for the
      ## current compilation target.
    erInvalidExternalJavascriptModule
      ## A function's JavaScript implementation has been given but it does not
      ## have a valid module name.
    erInvalidExternalJavascriptFunction
      ## A function's JavaScript implementation has been given but it does not
      ## have a valid function name.
    erInexhaustiveCaseExpression
      ## A case expression is missing one or more patterns to match all possible
      ## values of the type.
    erMissingCaseBody
      ## A case expression is missing its body.
    erInexhaustiveLetAssignment
      ## Let assignment's pattern does not match all possible values of the type.
    erUnusedTypeAliasParameter
      ## A type alias has a type variable but it is not used in the definition.
      ##
      ## For example, here `unused` is not used
      ##
      ## ```gleam
      ## pub type Wibble(unused) =
      ## Int
      ## ```
    erDuplicateTypeParameter
      ## A definition has two type parameters with the same name.
      ##
      ## ```gleam
      ## pub type Wibble(a, a) =
      ## Int
      ## ```
      ## ```gleam
      ## pub type Wibble(a, a) {
      ## Wibble
      ## }
      ## ```
    erUnsupportedPublicFunctionTarget
      ## A public function doesn't have an implementation for the current target.
      ## This is only raised when compiling a package with `TargetSupport::Enforced`, which is
      ## typically the root package, deps not being enforced.
      ##
      ## For example, if compiling to Erlang:
      ##
      ## ```gleam
      ## @external(javascript, "one", "two")
      ## pub fn wobble() -> Int
      ## ```
    erNotFnInUse
      ## When there's something that is not a function to the left of the `<-`
      ## operator in a use expression:
      ##
      ## For example:
      ##
      ## ```gleam
      ## use <- "wibble"
      ## todo
      ## ```
    erUseFnIncorrectArity
      ## When the function to the right hand side of `<-` in a `use` expression
      ## is called with the wrong number of arguments (given already takes into
      ## account the use callback passed to the function).
    erUseCallbackIncorrectArity
      ## When on the left hand side of `<-` in a `use` expression there is the
      ## wrong number of patterns.
      ##
      ## For example:
      ##
      ## ```gleam
      ## use _, _ <- result.try(res)
      ## todo
      ## ```
    erUseFnDoesntTakeCallback
      ## When on the right hand side of use there is a function that doesn't take
      ## a callback function as its last argument.
      ##
      ## For example:
      ##
      ## ```gleam
      ## use <- io.println
      ## ```
    erBadName
      ## When the name assigned to a variable or function doesn't follow the gleam
      ## naming conventions.
      ##
      ## For example:
      ##
      ## ```gleam
      ## let myBadName = 42
      ## ```
    erAllVariantsDeprecated
      ## Occurs when all the variant types of a custom type are deprecated
      ##
      ## ```gleam
      ## type Wibble {
      ## @deprecated("1")
      ## Wobble1
      ## @deprecated("1")
      ## Wobble1
      ## }
      ## ```
    erDeprecatedVariantOnDeprecatedType
      ## Occurs when any varient of a custom type is deprecated while
      ## the custom type itself is deprecated
    erLiteralFloatOutOfRange
      ## Occurs when a literal floating point has a value that is outside of the
      ## range representable by floats: -1.7976931348623157e308 to
      ## 1.7976931348623157e308.
    erEchoWithNoFollowingExpression
      ## When the echo keyword is not followed by an expression to be printed.
      ## The only place where echo is allowed to appear on its own is as a step
      ## of a pipeline, otherwise omitting the expression will result in this
      ## error. For example:
      ##
      ## ```gleam
      ## call(echo, 1, 2)
      ## //   ^^^^ Error!
      ## ```
    erStringConcatenationWithAddInt
      ## When someone tries concatenating two string values using the `+` operator.
      ##
      ## ```gleam
      ## "aaa" + "bbb"
      ## //    ^ We wont to suggest using `<>` instead!
      ## ```
    erFloatOperatorOnInts
      ## When someone tries using an int operator on two floats.
      ##
      ## ```gleam
      ## 1 +. 3
      ## //^ We wont to suggest using `+` instead!
      ## ```
    erIntOperatorOnFloats
      ## When someone tries using an int operator on two floats.
      ##
      ## ```gleam
      ## 1.2 + 1.0
      ## //  ^ We wont to suggest using `+.` instead!
      ## ```
    erDoubleVariableAssignmentInBitArray
    erNonUtf8StringAssignmentInBitArray
    erPrivateOpaqueType
      ## This happens when a private type is marked as opaque. Only public types
      ## can be opaque.
      ##
      ## ```gleam
      ## opaque type Wibble {
      ## Wobble
      ## }
      ## ```
    erSrcImportingDevDependency
    erTypeUsedAsAConstructor
      ## This happens when a type has no type parameters (for example `Int`) but
      ## it is being used as a constructor: `Int()`, `Bool(a, b)`.
    erExternalTypeWithConstructors
      ## The `@external` annotation on custom types can only be used for external
      ## types, types with no constructors.
    erLowercaseBoolPattern
    erRecordUpdateVariantWithNoFields
      ## When we try writing a record update using a variant that has no
      ## labelled fields.
      ##
      ## ```gleam
      ## pub type Wibble {
      ## Wibble(Int, String)
      ## }
      ##
      ## Wibble(..one)
      ## //^^^^ Wibble has no fields, record update makes no sense here!
      ## ```
    erTodoConstant
      ## When a constant contains a todo.
      ## Unlike todo _expressions_, todo constants are a compile time error: we
      ## want the developer to take care of them before they can run their code.
    erInvalidConstantBinaryOperator
      ## This happens when we use an invalid binary operator in a constant.
      ## For example as of Gleam 1.18 float addition is not supported:
      ##
      ## ```gleam
      ## pub const wibble = 1.1 +. 1.3
      ## //                     ^^ Error!
      ## ```
    erPrivateValueUse
      ## This happens when we try to use a private value from another module
      ## from the same package. From another package an "unknown value"
      ## error is unsed instead, to avoid sharing information about the
      ## internals of the other package.
    erPrivateTypeUse
      ## This happens when we try to use a private type from another module
      ## from the same package. From another package an "unknown type"
      ## error is unsed instead, to avoid sharing information about the
      ## internals of the other package.

  ErrorInvalidImport* = object of StructVariant
    location*: SrcSpan
    importingModule*: string
    importedModule*: string
    kind*: InvalidImportKind

  ErrorBitArraySegmentError* = object of StructVariant
    error*: ErrorType
    location*: SrcSpan

  ErrorUnknownLabels* = object of StructVariant
    unknown*: seq[(string, SrcSpan)]
    valid*: seq[string]
    supplied*: seq[string]

  ErrorUnknownVariable* = object of StructVariant
    location*: SrcSpan
    name*: string
    variables*: seq[string]
    discardedLocation*: Option[SrcSpan]
      ## If there's a discarded variable with the same name in the same scope
      ## this will contain its location.
    typeWithNameInScope*: bool
    possibleModules*: seq[string]
      ## Filled with the name of imported modules when the module has public value
      ## with the same name as this variable

  ErrorUnknownType* = object of StructVariant
    location*: SrcSpan
    name*: string
    hint*: UnknownTypeHint
    parameterNames*: seq[string]

  ErrorQualifiedTypeMissingName* = object of StructVariant
    location*: SrcSpan

  ErrorUnknownModule* = object of StructVariant
    location*: SrcSpan
    name*: string
    suggestions*: seq[ModuleSuggestion]

  ErrorUnknownModuleType* = object of StructVariant
    location*: SrcSpan
    name*: string
    moduleName*: string
    typeConstructors*: seq[string]
    valueWithSameName*: bool

  ErrorUnknownModuleValue* = object of StructVariant
    location*: SrcSpan
    name*: string
    moduleName*: string
    valueConstructors*: seq[string]
    typeWithSameName*: bool
    context*: ModuleValueUsageContext

  ErrorModuleAliasUsedAsName* = object of StructVariant
    location*: SrcSpan
    name*: string

  ErrorNotFn* = object of StructVariant
    location*: SrcSpan
    typ*: Type

  ErrorUnknownRecordField* = object of StructVariant
    location*: SrcSpan
    typ*: Type
    label*: string
    fields*: seq[string]
    usage*: FieldAccessUsage
    unknownField*: UnknownField

  ErrorIncorrectArity* = object of StructVariant
    location*: SrcSpan
    expected*: int
    context*: IncorrectArityContext
    given*: int
    labels*: seq[string]

  ErrorUnsafeRecordUpdate* = object of StructVariant
    location*: SrcSpan
    reason*: UnsafeRecordUpdateReason

  ErrorUnnecessarySpreadOperator* = object of StructVariant
    location*: SrcSpan
    arity*: int

  ErrorIncorrectTypeArity* = object of StructVariant
    location*: SrcSpan
    name*: string
    expected*: int
    given*: int

  ErrorCouldNotUnify* = object of StructVariant
    location*: SrcSpan
    situation*: Option[UnifyErrorSituation]
    expected*: Type
    given*: Type

  ErrorRecursiveType* = object of StructVariant
    location*: SrcSpan

  ErrorDuplicateName* = object of StructVariant
    locationA*: SrcSpan
    locationB*: SrcSpan
    name*: string

  ErrorDuplicateImport* = object of StructVariant
    location*: SrcSpan
    previousLocation*: SrcSpan
    name*: string

  ErrorDuplicateTypeName* = object of StructVariant
    location*: SrcSpan
    previousLocation*: SrcSpan
    name*: string

  ErrorDuplicateArgument* = object of StructVariant
    location*: SrcSpan
    label*: string

  ErrorDuplicateField* = object of StructVariant
    location*: SrcSpan
    label*: string

  ErrorPrivateTypeLeak* = object of StructVariant
    location*: SrcSpan
    leaked*: Type

  ErrorUnexpectedLabelledArg* = object of StructVariant
    location*: SrcSpan
    label*: string
    kind*: UnexpectedLabelledArgKind

  ErrorPositionalArgumentAfterLabelled* = object of StructVariant
    location*: SrcSpan

  ErrorIncorrectNumClausePatterns* = object of StructVariant
    location*: SrcSpan
    expected*: int
    given*: int

  ErrorNonLocalClauseGuardVariable* = object of StructVariant
    location*: SrcSpan
    name*: string

  ErrorExtraVarInAlternativePattern* = object of StructVariant
    location*: SrcSpan
    name*: string

  ErrorMissingVarInAlternativePattern* = object of StructVariant
    location*: SrcSpan
    name*: string

  ErrorDuplicateVarInPattern* = object of StructVariant
    location*: SrcSpan
    name*: string

  ErrorOutOfBoundsTupleIndex* = object of StructVariant
    location*: SrcSpan
    index*: uint64
    size*: int

  ErrorNotATuple* = object of StructVariant
    location*: SrcSpan
    given*: Type

  ErrorNotATupleUnbound* = object of StructVariant
    location*: SrcSpan

  ErrorRecordAccessUnknownType* = object of StructVariant
    location*: SrcSpan

  ErrorRecordUpdateInvalidConstructor* = object of StructVariant
    location*: SrcSpan

  ErrorUnexpectedTypeHole* = object of StructVariant
    location*: SrcSpan

  ErrorReservedModuleName* = object of StructVariant
    name*: string

  ErrorKeywordInModuleName* = object of StructVariant
    name*: string
    keyword*: string

  ErrorNotExhaustivePatternMatch* = object of StructVariant
    location*: SrcSpan
    unmatched*: seq[string]
    kind*: PatternMatchKind

  ErrorArgumentNameAlreadyUsed* = object of StructVariant
    location*: SrcSpan
    name*: string

  ErrorUnlabelledAfterlabelled* = object of StructVariant
    location*: SrcSpan

  ErrorRecursiveTypeAlias* = object of StructVariant
    location*: SrcSpan
    cycle*: seq[string]

  ErrorExternalMissingAnnotation* = object of StructVariant
    location*: SrcSpan
    kind*: MissingAnnotation

  ErrorNoImplementation* = object of StructVariant
    location*: SrcSpan

  ErrorUnsupportedExpressionTarget* = object of StructVariant
    location*: SrcSpan
    target*: Target

  ErrorInvalidExternalJavascriptModule* = object of StructVariant
    location*: SrcSpan
    module*: string
    name*: string

  ErrorInvalidExternalJavascriptFunction* = object of StructVariant
    location*: SrcSpan
    function*: string
    name*: string

  ErrorInexhaustiveCaseExpression* = object of StructVariant
    location*: SrcSpan
    missing*: seq[string]

  ErrorMissingCaseBody* = object of StructVariant
    location*: SrcSpan

  ErrorInexhaustiveLetAssignment* = object of StructVariant
    location*: SrcSpan
    missing*: seq[string]

  ErrorUnusedTypeAliasParameter* = object of StructVariant
    location*: SrcSpan
    name*: string

  ErrorDuplicateTypeParameter* = object of StructVariant
    location*: SrcSpan
    name*: string

  ErrorUnsupportedPublicFunctionTarget* = object of StructVariant
    target*: Target
    name*: string
    location*: SrcSpan

  ErrorNotFnInUse* = object of StructVariant
    location*: SrcSpan
    typ*: Type

  ErrorUseFnIncorrectArity* = object of StructVariant
    location*: SrcSpan
    expected*: int
    given*: int

  ErrorUseCallbackIncorrectArity* = object of StructVariant
    callLocation*: SrcSpan
    patternLocation*: SrcSpan
    expected*: int
    given*: int

  ErrorUseFnDoesntTakeCallback* = object of StructVariant
    location*: SrcSpan
    actualType*: Option[Type]

  ErrorBadName* = object of StructVariant
    location*: SrcSpan
    kind*: Named
    name*: string

  ErrorAllVariantsDeprecated* = object of StructVariant
    location*: SrcSpan

  ErrorDeprecatedVariantOnDeprecatedType* = object of StructVariant
    location*: SrcSpan

  ErrorLiteralFloatOutOfRange* = object of StructVariant
    location*: SrcSpan

  ErrorEchoWithNoFollowingExpression* = object of StructVariant
    location*: SrcSpan

  ErrorStringConcatenationWithAddInt* = object of StructVariant
    location*: SrcSpan

  ErrorFloatOperatorOnInts* = object of StructVariant
    operator*: BinOp
    location*: SrcSpan

  ErrorIntOperatorOnFloats* = object of StructVariant
    operator*: BinOp
    location*: SrcSpan

  ErrorDoubleVariableAssignmentInBitArray* = object of StructVariant
    location*: SrcSpan

  ErrorNonUtf8StringAssignmentInBitArray* = object of StructVariant
    location*: SrcSpan

  ErrorPrivateOpaqueType* = object of StructVariant
    location*: SrcSpan

  ErrorSrcImportingDevDependency* = object of StructVariant
    importingModule*: string
    importedModule*: string
    package*: string
    location*: SrcSpan

  ErrorTypeUsedAsAConstructor* = object of StructVariant
    location*: SrcSpan
    name*: string

  ErrorExternalTypeWithConstructors* = object of StructVariant
    location*: SrcSpan

  ErrorLowercaseBoolPattern* = object of StructVariant
    location*: SrcSpan

  ErrorRecordUpdateVariantWithNoFields* = object of StructVariant
    location*: SrcSpan

  ErrorTodoConstant* = object of StructVariant
    location*: SrcSpan

  ErrorInvalidConstantBinaryOperator* = object of StructVariant
    operatorStart*: int
    operator*: BinOp

  ErrorPrivateValueUse* = object of StructVariant
    location*: SrcSpan
    name*: string
    moduleName*: string

  ErrorPrivateTypeUse* = object of StructVariant
    location*: SrcSpan
    name*: string
    moduleName*: string

  Error* = object
    case kind*: ErrorKind
    of erInvalidImport:
      vInvalidImport*: ErrorInvalidImport
    of erBitArraySegmentError:
      vBitArraySegmentError*: ErrorBitArraySegmentError
    of erUnknownLabels:
      vUnknownLabels*: ErrorUnknownLabels
    of erUnknownVariable:
      vUnknownVariable*: ErrorUnknownVariable
    of erUnknownType:
      vUnknownType*: ErrorUnknownType
    of erQualifiedTypeMissingName:
      vQualifiedTypeMissingName*: ErrorQualifiedTypeMissingName
    of erUnknownModule:
      vUnknownModule*: ErrorUnknownModule
    of erUnknownModuleType:
      vUnknownModuleType*: ErrorUnknownModuleType
    of erUnknownModuleValue:
      vUnknownModuleValue*: ErrorUnknownModuleValue
    of erModuleAliasUsedAsName:
      vModuleAliasUsedAsName*: ErrorModuleAliasUsedAsName
    of erNotFn:
      vNotFn*: ErrorNotFn
    of erUnknownRecordField:
      vUnknownRecordField*: ErrorUnknownRecordField
    of erIncorrectArity:
      vIncorrectArity*: ErrorIncorrectArity
    of erUnsafeRecordUpdate:
      vUnsafeRecordUpdate*: ErrorUnsafeRecordUpdate
    of erUnnecessarySpreadOperator:
      vUnnecessarySpreadOperator*: ErrorUnnecessarySpreadOperator
    of erIncorrectTypeArity:
      vIncorrectTypeArity*: ErrorIncorrectTypeArity
    of erCouldNotUnify:
      vCouldNotUnify*: ErrorCouldNotUnify
    of erRecursiveType:
      vRecursiveType*: ErrorRecursiveType
    of erDuplicateName:
      vDuplicateName*: ErrorDuplicateName
    of erDuplicateImport:
      vDuplicateImport*: ErrorDuplicateImport
    of erDuplicateTypeName:
      vDuplicateTypeName*: ErrorDuplicateTypeName
    of erDuplicateArgument:
      vDuplicateArgument*: ErrorDuplicateArgument
    of erDuplicateField:
      vDuplicateField*: ErrorDuplicateField
    of erPrivateTypeLeak:
      vPrivateTypeLeak*: ErrorPrivateTypeLeak
    of erUnexpectedLabelledArg:
      vUnexpectedLabelledArg*: ErrorUnexpectedLabelledArg
    of erPositionalArgumentAfterLabelled:
      vPositionalArgumentAfterLabelled*: ErrorPositionalArgumentAfterLabelled
    of erIncorrectNumClausePatterns:
      vIncorrectNumClausePatterns*: ErrorIncorrectNumClausePatterns
    of erNonLocalClauseGuardVariable:
      vNonLocalClauseGuardVariable*: ErrorNonLocalClauseGuardVariable
    of erExtraVarInAlternativePattern:
      vExtraVarInAlternativePattern*: ErrorExtraVarInAlternativePattern
    of erMissingVarInAlternativePattern:
      vMissingVarInAlternativePattern*: ErrorMissingVarInAlternativePattern
    of erDuplicateVarInPattern:
      vDuplicateVarInPattern*: ErrorDuplicateVarInPattern
    of erOutOfBoundsTupleIndex:
      vOutOfBoundsTupleIndex*: ErrorOutOfBoundsTupleIndex
    of erNotATuple:
      vNotATuple*: ErrorNotATuple
    of erNotATupleUnbound:
      vNotATupleUnbound*: ErrorNotATupleUnbound
    of erRecordAccessUnknownType:
      vRecordAccessUnknownType*: ErrorRecordAccessUnknownType
    of erRecordUpdateInvalidConstructor:
      vRecordUpdateInvalidConstructor*: ErrorRecordUpdateInvalidConstructor
    of erUnexpectedTypeHole:
      vUnexpectedTypeHole*: ErrorUnexpectedTypeHole
    of erReservedModuleName:
      vReservedModuleName*: ErrorReservedModuleName
    of erKeywordInModuleName:
      vKeywordInModuleName*: ErrorKeywordInModuleName
    of erNotExhaustivePatternMatch:
      vNotExhaustivePatternMatch*: ErrorNotExhaustivePatternMatch
    of erArgumentNameAlreadyUsed:
      vArgumentNameAlreadyUsed*: ErrorArgumentNameAlreadyUsed
    of erUnlabelledAfterlabelled:
      vUnlabelledAfterlabelled*: ErrorUnlabelledAfterlabelled
    of erRecursiveTypeAlias:
      vRecursiveTypeAlias*: ErrorRecursiveTypeAlias
    of erExternalMissingAnnotation:
      vExternalMissingAnnotation*: ErrorExternalMissingAnnotation
    of erNoImplementation:
      vNoImplementation*: ErrorNoImplementation
    of erUnsupportedExpressionTarget:
      vUnsupportedExpressionTarget*: ErrorUnsupportedExpressionTarget
    of erInvalidExternalJavascriptModule:
      vInvalidExternalJavascriptModule*: ErrorInvalidExternalJavascriptModule
    of erInvalidExternalJavascriptFunction:
      vInvalidExternalJavascriptFunction*: ErrorInvalidExternalJavascriptFunction
    of erInexhaustiveCaseExpression:
      vInexhaustiveCaseExpression*: ErrorInexhaustiveCaseExpression
    of erMissingCaseBody:
      vMissingCaseBody*: ErrorMissingCaseBody
    of erInexhaustiveLetAssignment:
      vInexhaustiveLetAssignment*: ErrorInexhaustiveLetAssignment
    of erUnusedTypeAliasParameter:
      vUnusedTypeAliasParameter*: ErrorUnusedTypeAliasParameter
    of erDuplicateTypeParameter:
      vDuplicateTypeParameter*: ErrorDuplicateTypeParameter
    of erUnsupportedPublicFunctionTarget:
      vUnsupportedPublicFunctionTarget*: ErrorUnsupportedPublicFunctionTarget
    of erNotFnInUse:
      vNotFnInUse*: ErrorNotFnInUse
    of erUseFnIncorrectArity:
      vUseFnIncorrectArity*: ErrorUseFnIncorrectArity
    of erUseCallbackIncorrectArity:
      vUseCallbackIncorrectArity*: ErrorUseCallbackIncorrectArity
    of erUseFnDoesntTakeCallback:
      vUseFnDoesntTakeCallback*: ErrorUseFnDoesntTakeCallback
    of erBadName:
      vBadName*: ErrorBadName
    of erAllVariantsDeprecated:
      vAllVariantsDeprecated*: ErrorAllVariantsDeprecated
    of erDeprecatedVariantOnDeprecatedType:
      vDeprecatedVariantOnDeprecatedType*: ErrorDeprecatedVariantOnDeprecatedType
    of erLiteralFloatOutOfRange:
      vLiteralFloatOutOfRange*: ErrorLiteralFloatOutOfRange
    of erEchoWithNoFollowingExpression:
      vEchoWithNoFollowingExpression*: ErrorEchoWithNoFollowingExpression
    of erStringConcatenationWithAddInt:
      vStringConcatenationWithAddInt*: ErrorStringConcatenationWithAddInt
    of erFloatOperatorOnInts:
      vFloatOperatorOnInts*: ErrorFloatOperatorOnInts
    of erIntOperatorOnFloats:
      vIntOperatorOnFloats*: ErrorIntOperatorOnFloats
    of erDoubleVariableAssignmentInBitArray:
      vDoubleVariableAssignmentInBitArray*: ErrorDoubleVariableAssignmentInBitArray
    of erNonUtf8StringAssignmentInBitArray:
      vNonUtf8StringAssignmentInBitArray*: ErrorNonUtf8StringAssignmentInBitArray
    of erPrivateOpaqueType:
      vPrivateOpaqueType*: ErrorPrivateOpaqueType
    of erSrcImportingDevDependency:
      vSrcImportingDevDependency*: ErrorSrcImportingDevDependency
    of erTypeUsedAsAConstructor:
      vTypeUsedAsAConstructor*: ErrorTypeUsedAsAConstructor
    of erExternalTypeWithConstructors:
      vExternalTypeWithConstructors*: ErrorExternalTypeWithConstructors
    of erLowercaseBoolPattern:
      vLowercaseBoolPattern*: ErrorLowercaseBoolPattern
    of erRecordUpdateVariantWithNoFields:
      vRecordUpdateVariantWithNoFields*: ErrorRecordUpdateVariantWithNoFields
    of erTodoConstant:
      vTodoConstant*: ErrorTodoConstant
    of erInvalidConstantBinaryOperator:
      vInvalidConstantBinaryOperator*: ErrorInvalidConstantBinaryOperator
    of erPrivateValueUse:
      vPrivateValueUse*: ErrorPrivateValueUse
    of erPrivateTypeUse:
      vPrivateTypeUse*: ErrorPrivateTypeUse

  UnexpectedLabelledArgKind* = enum
    ulaFunctionParameter
    ulaRecordConstructorArgument

  ModuleValueUsageContext* = enum
    mvuUnqualifiedImport
    mvuModuleAccess

  MissingAnnotation* = enum
    maParameter
    maReturn

  PatternMatchKind* = enum
    pmkCase
    pmkAssignment

  EmptyListCheckKind* = enum
    elcEmpty
    elcNonEmpty

  LiteralCollectionKind* = enum
    lckList
    lckTuple
    lckRecord

  IncorrectArityContext* = enum
    iacPattern
    iacFunction

  InvalidImportKind* = enum
    iikSrcImportingTest
    iikSrcImportingDev
    iikDevImportingTest

  Named* = enum
    nmType
    nmTypeAlias
    nmTypeVariable
    nmCustomTypeVariant
    nmVariable
    nmArgument
    nmLabel
    nmConstant
    nmFunction
    nmDiscard

  WarningKind* = enum
    waTodo
    waImplicitlyDiscardedResult
    waUnusedLiteral
    waUnusedValue
    waNoFieldsRecordUpdate
    waAllFieldsRecordUpdate
    waUnusedType
    waUnusedConstructor
    waUnusedImportedValue
    waUnusedImportedModule
    waUnusedImportedModuleAlias
    waUnusedPrivateModuleConstant
    waUnusedPrivateFunction
    waUnusedVariable
    waUnnecessaryDoubleIntNegation
    waUnnecessaryDoubleBoolNegation
    waInefficientEmptyListCheck
    waTransitiveDependencyImported
    waDeprecatedItem
    waUnreachableCasePattern
    waUnusedDiscardPattern
    waCaseMatchOnLiteralCollection
      ## This happens when someone tries to write a case expression where one of
      ## the subjects is a literal tuple, list or bit array for example:
      ##
      ## ```gleam
      ## case #(wibble, wobble) { ... }
      ## ```
      ##
      ## Matching on a literal collection of elements is redundant since we can
      ## always pass the single items it's made of separated by a comma:
      ##
      ## ```gleam
      ## case wibble, wobble { ... }
      ## ```
    waCaseMatchOnLiteralValue
      ## This happens if someone tries to match on some kind of literal value
      ## like an Int, a String, an empty List etc.
      ##
      ## ```gleam
      ## case #() { ... }
      ## ```
      ##
      ## The whole match becomes redundant since one can already tell beforehand
      ## the structure of the value being matched.
      ##
      ## Note: for non-empty literal collection of values we want to provide a
      ## better error message that suggests to drop the wrapper, for that
      ## we have the `CaseMatchOnLiteralCollection` variant.
    waOpaqueExternalType
      ## This happens when someone defines an external type (with no
      ## constructors) and marks it as opqaue:
      ##
      ## ```gleam
      ## opaque type External
      ## ```
      ##
      ## Since an external type already has no constructors, marking it as
      ## opaque is redundant.
    waRedundantAssertAssignment
    waAssertAssignmentOnImpossiblePattern
    waTodoOrPanicUsedAsFunction
      ## When a `todo` or `panic` is used as a function instead of providing the
      ## error message with the `as` syntax.
      ##
      ## ```gleam
      ## todo("this won't appear in the error message")
      ## ```
    waUnreachableCodeAfterPanic
    waRedundantPipeFunctionCapture
      ## When a function capture is used in a pipe to pipe into the first
      ## argument of a function:
      ##
      ## ```gleam
      ## wibble |> wobble(_, 1)
      ## ^ Redundant and can be removed
      ## ```
    waFeatureRequiresHigherGleamVersion
      ## When the `gleam` range specified in the package's `gleam.toml` is too
      ## low and would include a version that's too low to support this feature.
      ##
      ## For example, let's say that a package is saying `gleam = ">=1.1.0"`
      ## but it is using label shorthand syntax: `wibble(label:)`.
      ## That requires a version that is `>=1.4.0`, so the constraint expressed
      ## in the `gleam.toml` is too permissive and if someone were to run this
      ## code with v1.1.0 they would run into compilation errors since the
      ## compiler cannot know of label shorthands!
    waJavaScriptIntUnsafe
      ## When targeting JavaScript and an `Int` value is specified that lies
      ## outside the range `Number.MIN_SAFE_INTEGER` - `Number.MAX_SAFE_INTEGER`.
    waAssertLiteralBool
      ## When we are trying to use bool assert on a literal boolean. For example:
      ## ```gleam
      ## assert True
      ## ^ The programmer knows this will never panic, so it's useless
      ## ```
    waBitArraySegmentTruncatedValue
      ## When a segment has a constant value that is bigger than its size and we
      ## know for certain is going to be truncated.
    waModuleImportedTwice
      ## In Gleam v1 it is possible to import one module twice using different aliases.
      ## This is deprecated, and likely would be removed in a Gleam v2.
    waTopLevelDefinitionShadowsImport
      ## Top-level definition should not shadow an imported one.
      ## This includes constant or function imports.
    waRedundantComparison
      ## This warning is raised when we perform a comparison that the compiler
      ## can tell is always going to succeed or fail. For example:
      ##
      ## ```gleam
      ## 1 == 1 // This always succeeds
      ## 2 != 2 // This always fails
      ## 1 > 10 // This always fails
      ## a == a // This always succeeds
      ## ```
    waUnusedRecursiveArgument
      ## When a function's argument is only ever used unchanged in recursive
      ## calls. For example:
      ##
      ## ```gleam
      ## pub fn wibble(x, n) {
      ## //            ^ This argument is not needed,
      ## case n {
      ## 0 -> Nil
      ## _ -> wibble(x, n - 1)
      ## //              ^ It's only used in recursive calls!
      ## }
      ## }
      ## ```
    waJavaScriptBitArrayUnsafeInt
      ## This happens when destructuring a bit array integer segment with a size
      ## that is bigger than 52 bits.
      ## ```gleam
      ## <<n:size(125)>>
      ## ```
      ## On the JS target this would try and build an integer with 152 bits,
      ## while the maximum size is 52 bits, resulting in some confusing
      ## truncations.
    waPipeIntoCallWhichReturnsFunction
    waEmptyStringBitArraySegment

  WarningTodo* = object of StructVariant
    kind*: TodoKind
    location*: SrcSpan
    typ*: Type
    names*: ref Names

  WarningImplicitlyDiscardedResult* = object of StructVariant
    location*: SrcSpan

  WarningUnusedLiteral* = object of StructVariant
    location*: SrcSpan

  WarningUnusedValue* = object of StructVariant
    location*: SrcSpan

  WarningNoFieldsRecordUpdate* = object of StructVariant
    location*: SrcSpan

  WarningAllFieldsRecordUpdate* = object of StructVariant
    location*: SrcSpan
      ## The location of the entire redundant record expression.
    recordLocation*: SrcSpan
      ## The location covering the record spread, including any comma that
      ## might come after it:
      ##
      ## ```gleam
      ## Wibble(..wibble, a: 1)
      ## //     ^^^^^^^^^ This!
      ## ```
      ##
      ## You might wonder why include the comma location as well, that's
      ## what's most handy for the language server to suggest automatic
      ## fixes to remove the record!

  WarningUnusedType* = object of StructVariant
    location*: SrcSpan
    imported*: bool
    name*: string

  WarningUnusedConstructor* = object of StructVariant
    location*: SrcSpan
    imported*: bool
    name*: string

  WarningUnusedImportedValue* = object of StructVariant
    location*: SrcSpan
    name*: string

  WarningUnusedImportedModule* = object of StructVariant
    location*: SrcSpan
    name*: string

  WarningUnusedImportedModuleAlias* = object of StructVariant
    location*: SrcSpan
    alias*: string
    moduleName*: string

  WarningUnusedPrivateModuleConstant* = object of StructVariant
    location*: SrcSpan
    name*: string

  WarningUnusedPrivateFunction* = object of StructVariant
    location*: SrcSpan
    name*: string

  WarningUnusedVariable* = object of StructVariant
    location*: SrcSpan
    origin*: VariableOrigin

  WarningUnnecessaryDoubleIntNegation* = object of StructVariant
    location*: SrcSpan

  WarningUnnecessaryDoubleBoolNegation* = object of StructVariant
    location*: SrcSpan

  WarningInefficientEmptyListCheck* = object of StructVariant
    location*: SrcSpan
    kind*: EmptyListCheckKind

  WarningTransitiveDependencyImported* = object of StructVariant
    location*: SrcSpan
    module*: string
    package*: string

  WarningDeprecatedItem* = object of StructVariant
    location*: SrcSpan
    message*: string
    layer*: Layer

  WarningUnreachableCasePattern* = object of StructVariant
    location*: SrcSpan
    reason*: UnreachablePatternReason

  WarningUnusedDiscardPattern* = object of StructVariant
    location*: SrcSpan
    name*: string

  WarningCaseMatchOnLiteralCollection* = object of StructVariant
    kind*: LiteralCollectionKind
    location*: SrcSpan

  WarningCaseMatchOnLiteralValue* = object of StructVariant
    location*: SrcSpan

  WarningOpaqueExternalType* = object of StructVariant
    location*: SrcSpan

  WarningRedundantAssertAssignment* = object of StructVariant
    location*: SrcSpan

  WarningAssertAssignmentOnImpossiblePattern* = object of StructVariant
    location*: SrcSpan
    reason*: AssertImpossiblePattern

  WarningTodoOrPanicUsedAsFunction* = object of StructVariant
    kind*: TodoOrPanic
    location*: SrcSpan
    argumentsLocation*: Option[SrcSpan]
    arguments*: int

  WarningUnreachableCodeAfterPanic* = object of StructVariant
    location*: SrcSpan
    panicPosition*: PanicPosition

  WarningRedundantPipeFunctionCapture* = object of StructVariant
    location*: SrcSpan

  WarningFeatureRequiresHigherGleamVersion* = object of StructVariant
    location*: SrcSpan
    minimumRequiredVersion*: Version
    wrongfullyAllowedVersion*: Version
    featureKind*: FeatureKind

  WarningJavaScriptIntUnsafe* = object of StructVariant
    location*: SrcSpan

  WarningAssertLiteralBool* = object of StructVariant
    location*: SrcSpan

  WarningBitArraySegmentTruncatedValue* = object of StructVariant
    truncation*: BitArraySegmentTruncation
    location*: SrcSpan

  WarningModuleImportedTwice* = object of StructVariant
    name*: string
    first*: SrcSpan
    second*: SrcSpan

  WarningTopLevelDefinitionShadowsImport* = object of StructVariant
    location*: SrcSpan
    name*: string

  WarningRedundantComparison* = object of StructVariant
    location*: SrcSpan
    outcome*: ComparisonOutcome

  WarningUnusedRecursiveArgument* = object of StructVariant
    location*: SrcSpan

  WarningJavaScriptBitArrayUnsafeInt* = object of StructVariant
    location*: SrcSpan
    size*: BigInt

  WarningPipeIntoCallWhichReturnsFunction* = object of StructVariant
    location*: SrcSpan

  WarningEmptyStringBitArraySegment* = object of StructVariant
    location*: SrcSpan

  Warning* = object
    case kind*: WarningKind
    of waTodo:
      vTodo*: WarningTodo
    of waImplicitlyDiscardedResult:
      vImplicitlyDiscardedResult*: WarningImplicitlyDiscardedResult
    of waUnusedLiteral:
      vUnusedLiteral*: WarningUnusedLiteral
    of waUnusedValue:
      vUnusedValue*: WarningUnusedValue
    of waNoFieldsRecordUpdate:
      vNoFieldsRecordUpdate*: WarningNoFieldsRecordUpdate
    of waAllFieldsRecordUpdate:
      vAllFieldsRecordUpdate*: WarningAllFieldsRecordUpdate
    of waUnusedType:
      vUnusedType*: WarningUnusedType
    of waUnusedConstructor:
      vUnusedConstructor*: WarningUnusedConstructor
    of waUnusedImportedValue:
      vUnusedImportedValue*: WarningUnusedImportedValue
    of waUnusedImportedModule:
      vUnusedImportedModule*: WarningUnusedImportedModule
    of waUnusedImportedModuleAlias:
      vUnusedImportedModuleAlias*: WarningUnusedImportedModuleAlias
    of waUnusedPrivateModuleConstant:
      vUnusedPrivateModuleConstant*: WarningUnusedPrivateModuleConstant
    of waUnusedPrivateFunction:
      vUnusedPrivateFunction*: WarningUnusedPrivateFunction
    of waUnusedVariable:
      vUnusedVariable*: WarningUnusedVariable
    of waUnnecessaryDoubleIntNegation:
      vUnnecessaryDoubleIntNegation*: WarningUnnecessaryDoubleIntNegation
    of waUnnecessaryDoubleBoolNegation:
      vUnnecessaryDoubleBoolNegation*: WarningUnnecessaryDoubleBoolNegation
    of waInefficientEmptyListCheck:
      vInefficientEmptyListCheck*: WarningInefficientEmptyListCheck
    of waTransitiveDependencyImported:
      vTransitiveDependencyImported*: WarningTransitiveDependencyImported
    of waDeprecatedItem:
      vDeprecatedItem*: WarningDeprecatedItem
    of waUnreachableCasePattern:
      vUnreachableCasePattern*: WarningUnreachableCasePattern
    of waUnusedDiscardPattern:
      vUnusedDiscardPattern*: WarningUnusedDiscardPattern
    of waCaseMatchOnLiteralCollection:
      vCaseMatchOnLiteralCollection*: WarningCaseMatchOnLiteralCollection
    of waCaseMatchOnLiteralValue:
      vCaseMatchOnLiteralValue*: WarningCaseMatchOnLiteralValue
    of waOpaqueExternalType:
      vOpaqueExternalType*: WarningOpaqueExternalType
    of waRedundantAssertAssignment:
      vRedundantAssertAssignment*: WarningRedundantAssertAssignment
    of waAssertAssignmentOnImpossiblePattern:
      vAssertAssignmentOnImpossiblePattern*: WarningAssertAssignmentOnImpossiblePattern
    of waTodoOrPanicUsedAsFunction:
      vTodoOrPanicUsedAsFunction*: WarningTodoOrPanicUsedAsFunction
    of waUnreachableCodeAfterPanic:
      vUnreachableCodeAfterPanic*: WarningUnreachableCodeAfterPanic
    of waRedundantPipeFunctionCapture:
      vRedundantPipeFunctionCapture*: WarningRedundantPipeFunctionCapture
    of waFeatureRequiresHigherGleamVersion:
      vFeatureRequiresHigherGleamVersion*: WarningFeatureRequiresHigherGleamVersion
    of waJavaScriptIntUnsafe:
      vJavaScriptIntUnsafe*: WarningJavaScriptIntUnsafe
    of waAssertLiteralBool:
      vAssertLiteralBool*: WarningAssertLiteralBool
    of waBitArraySegmentTruncatedValue:
      vBitArraySegmentTruncatedValue*: WarningBitArraySegmentTruncatedValue
    of waModuleImportedTwice:
      vModuleImportedTwice*: WarningModuleImportedTwice
    of waTopLevelDefinitionShadowsImport:
      vTopLevelDefinitionShadowsImport*: WarningTopLevelDefinitionShadowsImport
    of waRedundantComparison:
      vRedundantComparison*: WarningRedundantComparison
    of waUnusedRecursiveArgument:
      vUnusedRecursiveArgument*: WarningUnusedRecursiveArgument
    of waJavaScriptBitArrayUnsafeInt:
      vJavaScriptBitArrayUnsafeInt*: WarningJavaScriptBitArrayUnsafeInt
    of waPipeIntoCallWhichReturnsFunction:
      vPipeIntoCallWhichReturnsFunction*: WarningPipeIntoCallWhichReturnsFunction
    of waEmptyStringBitArraySegment:
      vEmptyStringBitArraySegment*: WarningEmptyStringBitArraySegment

  AssertImpossiblePatternKind* = enum
    aipInferredVariant
      ## When `let assert`-ing on a variant that's different from the inferred
      ## one.
      ##
      ## ```gleam
      ## let assert Error(_) = Ok(_)
      ## ```
    aipImpossibleSegments
      ## When `let assert`-ing on a pattern that will never match because it's
      ## matching on impossible segment(s).
      ##
      ## ```gleam
      ## let assert <<-2:unsigned>> = bit_array
      ## ```

  AssertImpossiblePatternImpossibleSegments* = object of StructVariant
    segments*: seq[ImpossibleBitArraySegmentPattern]

  AssertImpossiblePattern* = object
    case kind*: AssertImpossiblePatternKind
    of aipInferredVariant:
      discard
    of aipImpossibleSegments:
      vImpossibleSegments*: AssertImpossiblePatternImpossibleSegments

  FeatureKind* = enum
    fkLabelShorthandSyntax
    fkConstantStringConcatenation
    fkArithmeticInGuards
    fkConcatenateInGuards
    fkUnannotatedUtf8StringSegment
    fkUnannotatedFloatSegment
    fkNestedTupleAccess
    fkInternalAnnotation
    fkAtInJavascriptModules
    fkRecordUpdateVariantInference
    fkRecordAccessVariantInference
    fkLetAssertWithMessage
    fkVariantWithDeprecatedAnnotation
    fkJavaScriptUnalignedBitArray
    fkBoolAssert
    fkExternalCustomType
    fkConstantRecordUpdate
    fkExpressionInSegmentSize
    fkConstantListWithTail

  PanicPosition* = enum
    pnpPreviousFunctionArgument
      ## When the unreachable part is a function argument, this means that one
      ## of the previous arguments must be a panic.
    pnpLastFunctionArgument
      ## When the unreachable part is a function call, this means that its last
      ## argument must be a panic.
    pnpEchoExpression
      ## When the expression to be printed by echo panics.
    pnpPreviousExpression
      ## Any expression that doesn't fall in the previous two categories

  TodoOrPanic* = enum
    topTodo
    topPanic

  UnreachablePatternReasonKind* = enum
    uprDuplicatePattern
      ## The clause is unreachable because a previous pattern
      ## matches the same case.
    uprImpossibleVariant
      ## The clause is unreachable because we have inferred the variant
      ## of the custom type that we are matching on, and this matches
      ## against one of the variants we know it isn't.
    uprImpossibleSegments
      ## The clause is unreachable because it is matching on a pattern segment
      ## that we could tell is never going to match

  UnreachablePatternReason* = object
    case kind*: UnreachablePatternReasonKind
    of uprDuplicatePattern:
      discard
    of uprImpossibleVariant:
      discard
    of uprImpossibleSegments:
      vImpossibleSegments*: seq[ImpossibleBitArraySegmentPattern]

  UnknownValueConstructorErrorKind* = enum
    uvcVariable
    uvcModule
    uvcModuleValue

  UnknownValueConstructorErrorVariable* = object of StructVariant
    name*: string
    variables*: seq[string]
    typeWithNameInScope*: bool
    possibleModules*: seq[string]

  UnknownValueConstructorErrorModule* = object of StructVariant
    name*: string
    suggestions*: seq[ModuleSuggestion]

  UnknownValueConstructorErrorModuleValue* = object of StructVariant
    name*: string
    moduleName*: string
    valueConstructors*: seq[string]
    importedValueAsType*: bool

  UnknownValueConstructorError* = object
    case kind*: UnknownValueConstructorErrorKind
    of uvcVariable:
      vVariable*: UnknownValueConstructorErrorVariable
    of uvcModule:
      vModule*: UnknownValueConstructorErrorModule
    of uvcModuleValue:
      vModuleValue*: UnknownValueConstructorErrorModuleValue

  UnsafeRecordUpdateReasonKind* = enum
    uruUnknownVariant
    uruWrongVariant
    uruIncompatibleFieldTypes

  UnsafeRecordUpdateReasonUnknownVariant* = object of StructVariant
    constructedVariant*: string

  UnsafeRecordUpdateReasonWrongVariant* = object of StructVariant
    constructedVariant*: string
    spreadVariant*: string

  UnsafeRecordUpdateReasonIncompatibleFieldTypes* = object of StructVariant
    constructedVariant*: Type
    recordVariant*: Type
    expectedFieldType*: Type
    recordFieldType*: Type
    field*: RecordField

  UnsafeRecordUpdateReason* = object
    case kind*: UnsafeRecordUpdateReasonKind
    of uruUnknownVariant:
      vUnknownVariant*: UnsafeRecordUpdateReasonUnknownVariant
    of uruWrongVariant:
      vWrongVariant*: UnsafeRecordUpdateReasonWrongVariant
    of uruIncompatibleFieldTypes:
      vIncompatibleFieldTypes*: UnsafeRecordUpdateReasonIncompatibleFieldTypes

  RecordFieldKind* = enum
    rfLabelled
    rfUnlabelled

  RecordField* = object
    case kind*: RecordFieldKind
    of rfLabelled:
      vLabelled*: string
    of rfUnlabelled:
      vUnlabelled*: int

  UnknownTypeHintKind* = enum
    uthAlternativeTypes
    uthValueInScopeWithSameName

  UnknownTypeHint* = object
    case kind*: UnknownTypeHintKind
    of uthAlternativeTypes:
      vAlternativeTypes*: seq[string]
    of uthValueInScopeWithSameName:
      discard

  UnknownTypeConstructorErrorKind* = enum
    utcType
    utcModule
    utcModuleType
    utcPrivateModuleType

  UnknownTypeConstructorErrorType* = object of StructVariant
    name*: string
    hint*: UnknownTypeHint

  UnknownTypeConstructorErrorModule* = object of StructVariant
    name*: string
    suggestions*: seq[ModuleSuggestion]

  UnknownTypeConstructorErrorModuleType* = object of StructVariant
    name*: string
    moduleName*: string
    typeConstructors*: seq[string]
    importedTypeAsValue*: bool

  UnknownTypeConstructorErrorPrivateModuleType* = object of StructVariant
    name*: string
    moduleName*: string

  UnknownTypeConstructorError* = object
    case kind*: UnknownTypeConstructorErrorKind
    of utcType:
      vType*: UnknownTypeConstructorErrorType
    of utcModule:
      vModule*: UnknownTypeConstructorErrorModule
    of utcModuleType:
      vModuleType*: UnknownTypeConstructorErrorModuleType
    of utcPrivateModuleType:
      vPrivateModuleType*: UnknownTypeConstructorErrorPrivateModuleType

  MatchFunTypeErrorKind* = enum
    mftIncorrectArity
    mftNotFn

  MatchFunTypeErrorIncorrectArity* = object of StructVariant
    expected*: int
    given*: int
    arguments*: seq[Type]
    returnType*: Type

  MatchFunTypeErrorNotFn* = object of StructVariant
    typ*: Type

  MatchFunTypeError* = object
    case kind*: MatchFunTypeErrorKind
    of mftIncorrectArity:
      vIncorrectArity*: MatchFunTypeErrorIncorrectArity
    of mftNotFn:
      vNotFn*: MatchFunTypeErrorNotFn

  UnifyErrorSituationKind* = enum
    uesCaseClauseMismatch
      ## Clauses in a case expression were found to return different types.
    uesReturnAnnotationMismatch
      ## A function was found to return a value that did not match its return
      ## annotation.
    uesPipeTypeMismatch
    uesOperator
      ## The operands of a binary operator were incorrect.
    uesListElementMismatch
      ## One of the elements of a list was not the same type as the others.
    uesListTailMismatch
      ## The tail of the list is not the same type as the other elements.
    uesFunctionsMismatch
      ## When two functions cannot be unified.

  UnifyErrorSituationCaseClauseMismatch* = object of StructVariant
    clauseLocation*: SrcSpan

  UnifyErrorSituationFunctionsMismatch* = object of StructVariant
    reason*: FunctionsMismatchReason

  UnifyErrorSituation* = object
    case kind*: UnifyErrorSituationKind
    of uesCaseClauseMismatch:
      vCaseClauseMismatch*: UnifyErrorSituationCaseClauseMismatch
    of uesReturnAnnotationMismatch:
      discard
    of uesPipeTypeMismatch:
      discard
    of uesOperator:
      vOperator*: BinOp
    of uesListElementMismatch:
      discard
    of uesListTailMismatch:
      discard
    of uesFunctionsMismatch:
      vFunctionsMismatch*: UnifyErrorSituationFunctionsMismatch

  FunctionsMismatchReasonKind* = enum
    fmrResults
    fmrArity
    fmrArgument

  FunctionsMismatchReasonResults* = object of StructVariant
    expected*: Type
    given*: Type

  FunctionsMismatchReasonArity* = object of StructVariant
    expected*: int
    given*: int

  FunctionsMismatchReasonArgument* = object of StructVariant
    expected*: Type
    given*: Type
    position*: int

  FunctionsMismatchReason* = object
    case kind*: FunctionsMismatchReasonKind
    of fmrResults:
      vResults*: FunctionsMismatchReasonResults
    of fmrArity:
      vArity*: FunctionsMismatchReasonArity
    of fmrArgument:
      vArgument*: FunctionsMismatchReasonArgument

  UnifyErrorKind* = enum
    uniCouldNotUnify
    uniExtraVarInAlternativePattern
    uniMissingVarInAlternativePattern
    uniDuplicateVarInPattern
    uniRecursiveType

  UnifyErrorCouldNotUnify* = object of StructVariant
    expected*: Type
    given*: Type
    situation*: Option[UnifyErrorSituation]

  UnifyErrorExtraVarInAlternativePattern* = object of StructVariant
    name*: string

  UnifyErrorMissingVarInAlternativePattern* = object of StructVariant
    name*: string

  UnifyErrorDuplicateVarInPattern* = object of StructVariant
    name*: string

  UnifyError* = object
    case kind*: UnifyErrorKind
    of uniCouldNotUnify:
      vCouldNotUnify*: UnifyErrorCouldNotUnify
    of uniExtraVarInAlternativePattern:
      vExtraVarInAlternativePattern*: UnifyErrorExtraVarInAlternativePattern
    of uniMissingVarInAlternativePattern:
      vMissingVarInAlternativePattern*: UnifyErrorMissingVarInAlternativePattern
    of uniDuplicateVarInPattern:
      vDuplicateVarInPattern*: UnifyErrorDuplicateVarInPattern
    of uniRecursiveType:
      discard

# ModuleSuggestion

func lastNameComponent*(self: ModuleSuggestion): string =
  let name =
    case self.kind
    of msImported: self.vImported
    of msImportable: self.vImportable
  # Rust's `split('/').next_back()` is never `None`: the part after the last `/`.
  name[name.rfind('/') + 1 .. ^1]

func suggestion*(self: ModuleSuggestion, module: string): string =
  case self.kind
  of msImportable:
    # Add a little extra information if the names don't match
    let name = self.vImportable
    let importedName = self.lastNameComponent
    if module == importedName:
      "Did you mean to import `" & name & "`?"
    else:
      "Did you mean to import `" & name & "` and reference `" & importedName & "`?"
  of msImported:
    "Did you mean `" & self.vImported & "`?"

# Named

func asStr*(self: Named): string =
  case self
  of nmType: "Type"
  of nmTypeAlias: "Type alias"
  of nmTypeVariable: "Type variable"
  of nmCustomTypeVariant: "Type variant"
  of nmVariable: "Variable"
  of nmArgument: "Argument"
  of nmLabel: "Label"
  of nmConstant: "Constant"
  of nmFunction: "Function"
  of nmDiscard: "Discard"

# FeatureKind

func requiredVersion*(self: FeatureKind): Version =
  case self
  of fkInternalAnnotation, fkNestedTupleAccess: Version.new(1, 1, 0)
  of fkAtInJavascriptModules: Version.new(1, 2, 0)
  of fkArithmeticInGuards: Version.new(1, 3, 0)
  of fkConcatenateInGuards: Version.new(1, 15, 0)
  of fkLabelShorthandSyntax, fkConstantStringConcatenation: Version.new(1, 4, 0)
  of fkUnannotatedUtf8StringSegment: Version.new(1, 5, 0)
  of fkRecordUpdateVariantInference, fkRecordAccessVariantInference: Version.new(1, 6, 0)
  of fkVariantWithDeprecatedAnnotation, fkLetAssertWithMessage: Version.new(1, 7, 0)
  of fkJavaScriptUnalignedBitArray: Version.new(1, 9, 0)
  of fkUnannotatedFloatSegment: Version.new(1, 10, 0)
  of fkBoolAssert: Version.new(1, 11, 0)
  of fkExpressionInSegmentSize: Version.new(1, 12, 0)
  of fkExternalCustomType, fkConstantRecordUpdate: Version.new(1, 14, 0)
  of fkConstantListWithTail: Version.new(1, 16, 0)

# Error and Warning

func startLocation*(self: Error): int =
  ## Location where the error started
  case self.kind
  of erInvalidImport: self.vInvalidImport.location.start
  of erBitArraySegmentError: self.vBitArraySegmentError.location.start
  of erUnknownLabels:
    # The smallest start among the unknown labels, or 0 when there is none.
    let unknown = self.vUnknownLabels.unknown
    if unknown.len == 0:
      0
    else:
      var smallest = unknown[0][1].start
      for (_, span) in unknown:
        smallest = min(smallest, span.start)
      smallest
  of erUnknownVariable: self.vUnknownVariable.location.start
  of erUnknownType: self.vUnknownType.location.start
  of erQualifiedTypeMissingName: self.vQualifiedTypeMissingName.location.start
  of erUnknownModule: self.vUnknownModule.location.start
  of erUnknownModuleType: self.vUnknownModuleType.location.start
  of erUnknownModuleValue: self.vUnknownModuleValue.location.start
  of erModuleAliasUsedAsName: self.vModuleAliasUsedAsName.location.start
  of erNotFn: self.vNotFn.location.start
  of erUnknownRecordField: self.vUnknownRecordField.location.start
  of erIncorrectArity: self.vIncorrectArity.location.start
  of erUnsafeRecordUpdate: self.vUnsafeRecordUpdate.location.start
  of erUnnecessarySpreadOperator: self.vUnnecessarySpreadOperator.location.start
  of erIncorrectTypeArity: self.vIncorrectTypeArity.location.start
  of erCouldNotUnify: self.vCouldNotUnify.location.start
  of erRecursiveType: self.vRecursiveType.location.start
  of erDuplicateName: self.vDuplicateName.locationA.start
  of erDuplicateImport: self.vDuplicateImport.location.start
  of erDuplicateTypeName: self.vDuplicateTypeName.location.start
  of erDuplicateArgument: self.vDuplicateArgument.location.start
  of erDuplicateField: self.vDuplicateField.location.start
  of erPrivateTypeLeak: self.vPrivateTypeLeak.location.start
  of erUnexpectedLabelledArg: self.vUnexpectedLabelledArg.location.start
  of erPositionalArgumentAfterLabelled: self.vPositionalArgumentAfterLabelled.location.start
  of erIncorrectNumClausePatterns: self.vIncorrectNumClausePatterns.location.start
  of erNonLocalClauseGuardVariable: self.vNonLocalClauseGuardVariable.location.start
  of erExtraVarInAlternativePattern: self.vExtraVarInAlternativePattern.location.start
  of erMissingVarInAlternativePattern: self.vMissingVarInAlternativePattern.location.start
  of erDuplicateVarInPattern: self.vDuplicateVarInPattern.location.start
  of erOutOfBoundsTupleIndex: self.vOutOfBoundsTupleIndex.location.start
  of erNotATuple: self.vNotATuple.location.start
  of erNotATupleUnbound: self.vNotATupleUnbound.location.start
  of erRecordAccessUnknownType: self.vRecordAccessUnknownType.location.start
  of erRecordUpdateInvalidConstructor: self.vRecordUpdateInvalidConstructor.location.start
  of erUnexpectedTypeHole: self.vUnexpectedTypeHole.location.start
  of erReservedModuleName: 0
  of erKeywordInModuleName: 0
  of erNotExhaustivePatternMatch: self.vNotExhaustivePatternMatch.location.start
  of erArgumentNameAlreadyUsed: self.vArgumentNameAlreadyUsed.location.start
  of erUnlabelledAfterlabelled: self.vUnlabelledAfterlabelled.location.start
  of erRecursiveTypeAlias: self.vRecursiveTypeAlias.location.start
  of erExternalMissingAnnotation: self.vExternalMissingAnnotation.location.start
  of erNoImplementation: self.vNoImplementation.location.start
  of erUnsupportedExpressionTarget: self.vUnsupportedExpressionTarget.location.start
  of erInvalidExternalJavascriptModule: self.vInvalidExternalJavascriptModule.location.start
  of erInvalidExternalJavascriptFunction: self.vInvalidExternalJavascriptFunction.location.start
  of erInexhaustiveCaseExpression: self.vInexhaustiveCaseExpression.location.start
  of erMissingCaseBody: self.vMissingCaseBody.location.start
  of erInexhaustiveLetAssignment: self.vInexhaustiveLetAssignment.location.start
  of erUnusedTypeAliasParameter: self.vUnusedTypeAliasParameter.location.start
  of erDuplicateTypeParameter: self.vDuplicateTypeParameter.location.start
  of erUnsupportedPublicFunctionTarget: self.vUnsupportedPublicFunctionTarget.location.start
  of erNotFnInUse: self.vNotFnInUse.location.start
  of erUseFnIncorrectArity: self.vUseFnIncorrectArity.location.start
  of erUseCallbackIncorrectArity: self.vUseCallbackIncorrectArity.patternLocation.start
  of erUseFnDoesntTakeCallback: self.vUseFnDoesntTakeCallback.location.start
  of erBadName: self.vBadName.location.start
  of erAllVariantsDeprecated: self.vAllVariantsDeprecated.location.start
  of erDeprecatedVariantOnDeprecatedType: self.vDeprecatedVariantOnDeprecatedType.location.start
  of erLiteralFloatOutOfRange: self.vLiteralFloatOutOfRange.location.start
  of erEchoWithNoFollowingExpression: self.vEchoWithNoFollowingExpression.location.start
  of erStringConcatenationWithAddInt: self.vStringConcatenationWithAddInt.location.start
  of erFloatOperatorOnInts: self.vFloatOperatorOnInts.location.start
  of erIntOperatorOnFloats: self.vIntOperatorOnFloats.location.start
  of erDoubleVariableAssignmentInBitArray: self.vDoubleVariableAssignmentInBitArray.location.start
  of erNonUtf8StringAssignmentInBitArray: self.vNonUtf8StringAssignmentInBitArray.location.start
  of erPrivateOpaqueType: self.vPrivateOpaqueType.location.start
  of erSrcImportingDevDependency: self.vSrcImportingDevDependency.location.start
  of erTypeUsedAsAConstructor: self.vTypeUsedAsAConstructor.location.start
  of erExternalTypeWithConstructors: self.vExternalTypeWithConstructors.location.start
  of erLowercaseBoolPattern: self.vLowercaseBoolPattern.location.start
  of erRecordUpdateVariantWithNoFields: self.vRecordUpdateVariantWithNoFields.location.start
  of erTodoConstant: self.vTodoConstant.location.start
  of erInvalidConstantBinaryOperator: self.vInvalidConstantBinaryOperator.operatorStart
  of erPrivateValueUse: self.vPrivateValueUse.location.start
  of erPrivateTypeUse: self.vPrivateTypeUse.location.start

func location*(self: Warning): SrcSpan =
  case self.kind
  of waTodo: self.vTodo.location
  of waImplicitlyDiscardedResult: self.vImplicitlyDiscardedResult.location
  of waUnusedLiteral: self.vUnusedLiteral.location
  of waUnusedValue: self.vUnusedValue.location
  of waNoFieldsRecordUpdate: self.vNoFieldsRecordUpdate.location
  of waAllFieldsRecordUpdate: self.vAllFieldsRecordUpdate.location
  of waUnusedType: self.vUnusedType.location
  of waUnusedConstructor: self.vUnusedConstructor.location
  of waUnusedImportedValue: self.vUnusedImportedValue.location
  of waUnusedImportedModule: self.vUnusedImportedModule.location
  of waUnusedImportedModuleAlias: self.vUnusedImportedModuleAlias.location
  of waUnusedPrivateModuleConstant: self.vUnusedPrivateModuleConstant.location
  of waUnusedPrivateFunction: self.vUnusedPrivateFunction.location
  of waUnusedVariable: self.vUnusedVariable.location
  of waUnnecessaryDoubleIntNegation: self.vUnnecessaryDoubleIntNegation.location
  of waUnnecessaryDoubleBoolNegation: self.vUnnecessaryDoubleBoolNegation.location
  of waInefficientEmptyListCheck: self.vInefficientEmptyListCheck.location
  of waTransitiveDependencyImported: self.vTransitiveDependencyImported.location
  of waDeprecatedItem: self.vDeprecatedItem.location
  of waUnreachableCasePattern: self.vUnreachableCasePattern.location
  of waUnusedDiscardPattern: self.vUnusedDiscardPattern.location
  of waCaseMatchOnLiteralCollection: self.vCaseMatchOnLiteralCollection.location
  of waCaseMatchOnLiteralValue: self.vCaseMatchOnLiteralValue.location
  of waOpaqueExternalType: self.vOpaqueExternalType.location
  of waRedundantAssertAssignment: self.vRedundantAssertAssignment.location
  of waAssertAssignmentOnImpossiblePattern: self.vAssertAssignmentOnImpossiblePattern.location
  of waTodoOrPanicUsedAsFunction: self.vTodoOrPanicUsedAsFunction.location
  of waUnreachableCodeAfterPanic: self.vUnreachableCodeAfterPanic.location
  of waRedundantPipeFunctionCapture: self.vRedundantPipeFunctionCapture.location
  of waFeatureRequiresHigherGleamVersion: self.vFeatureRequiresHigherGleamVersion.location
  of waJavaScriptIntUnsafe: self.vJavaScriptIntUnsafe.location
  of waAssertLiteralBool: self.vAssertLiteralBool.location
  of waBitArraySegmentTruncatedValue: self.vBitArraySegmentTruncatedValue.location
  of waModuleImportedTwice: self.vModuleImportedTwice.second
  of waTopLevelDefinitionShadowsImport: self.vTopLevelDefinitionShadowsImport.location
  of waRedundantComparison: self.vRedundantComparison.location
  of waUnusedRecursiveArgument: self.vUnusedRecursiveArgument.location
  of waJavaScriptBitArrayUnsafeInt: self.vJavaScriptBitArrayUnsafeInt.location
  of waPipeIntoCallWhichReturnsFunction: self.vPipeIntoCallWhichReturnsFunction.location
  of waEmptyStringBitArraySegment: self.vEmptyStringBitArraySegment.location

func withUnifyErrorSituation*(self: sink Error, newSituation: UnifyErrorSituation): Error =
  result = self
  if result.kind == erCouldNotUnify:
    result.vCouldNotUnify.situation = some(newSituation)

func isTodo*(self: Warning): bool =
  self.kind == waTodo

# The `Err` of the type checker

type
  TypeFailure* = object of CatchableError
    ## The `Err` of a `Result<T, Error>` of the type checker. A proc that
    ## returns such a `Result` upstream raises it here; a proc that looks at
    ## the `Result` upstream catches it.
    error*: Error

proc fail*(error: Error) {.noreturn.} =
  ## Upstream's `return Err(error)`.
  raise (ref TypeFailure)(msg: "type error", error: error)

# Problems

func initProblems*(): Problems =
  Problems()

proc sort*(self: var Problems) =
  ## Sort the warnings and errors by their location.
  # Rust's `sort_by_key` is stable, and so is Nim's `sort`.
  self.errors.sort(proc(a, b: Error): int = cmp(a.startLocation, b.startLocation))
  self.warnings.sort(proc(a, b: Warning): int = cmp(a.location.start, b.location.start))

proc error*(self: var Problems, error: Error) =
  ## Register an error.
  self.errors.add error

proc warning*(self: var Problems, warning: Warning) =
  ## Register a warning.
  self.warnings.add warning

proc takeErrors*(self: var Problems): seq[Error] =
  ## Take all the errors, leaving an empty vector in its place.
  move(self.errors)

proc takeWarnings*(self: var Problems): seq[Warning] =
  ## Take all the warnings, leaving an empty vector in its place.
  move(self.warnings)

# From the errors of lookups to type errors

func convertGetValueConstructorError*(
    e: UnknownValueConstructorError, location: SrcSpan, moduleLocation: Option[SrcSpan]
): Error =
  case e.kind
  of uvcVariable:
    let v = e.vVariable
    Error(kind: erUnknownVariable, vUnknownVariable: ErrorUnknownVariable(
      location: location,
      name: v.name,
      variables: v.variables,
      discardedLocation: none(SrcSpan),
      typeWithNameInScope: v.typeWithNameInScope,
      possibleModules: v.possibleModules,
    ))
  of uvcModule:
    let v = e.vModule
    Error(kind: erUnknownModule, vUnknownModule: ErrorUnknownModule(
      location: moduleLocation.get(location),
      name: v.name,
      suggestions: v.suggestions,
    ))
  of uvcModuleValue:
    let v = e.vModuleValue
    Error(kind: erUnknownModuleValue, vUnknownModuleValue: ErrorUnknownModuleValue(
      location: location,
      name: v.name,
      moduleName: v.moduleName,
      valueConstructors: v.valueConstructors,
      typeWithSameName: v.importedValueAsType,
      context: mvuModuleAccess,
    ))

func convertGetTypeConstructorError*(
    error: UnknownTypeConstructorError,
    location: SrcSpan,
    moduleLocation: Option[SrcSpan],
    parameterNames: seq[string],
): Error =
  case error.kind
  of utcType:
    let v = error.vType
    Error(kind: erUnknownType, vUnknownType: ErrorUnknownType(
      location: location, name: v.name, hint: v.hint, parameterNames: parameterNames
    ))
  of utcModule:
    let v = error.vModule
    Error(kind: erUnknownModule, vUnknownModule: ErrorUnknownModule(
      location: moduleLocation.get(location), name: v.name, suggestions: v.suggestions
    ))
  of utcModuleType:
    let v = error.vModuleType
    Error(kind: erUnknownModuleType, vUnknownModuleType: ErrorUnknownModuleType(
      location: location,
      name: v.name,
      moduleName: v.moduleName,
      typeConstructors: v.typeConstructors,
      valueWithSameName: v.importedTypeAsValue,
    ))
  of utcPrivateModuleType:
    let v = error.vPrivateModuleType
    Error(kind: erPrivateTypeUse, vPrivateTypeUse: ErrorPrivateTypeUse(
      location: location, name: v.name, moduleName: v.moduleName
    ))

func convertNotFunError*(
    e: MatchFunTypeError, fnLocation: SrcSpan, callLocation: SrcSpan, callKind: CallKind
): Error =
  case callKind.kind
  of ckFunction:
    case e.kind
    of mftIncorrectArity:
      Error(kind: erIncorrectArity, vIncorrectArity: ErrorIncorrectArity(
        labels: @[],
        location: callLocation,
        context: iacFunction,
        expected: e.vIncorrectArity.expected,
        given: e.vIncorrectArity.given,
      ))
    of mftNotFn:
      Error(kind: erNotFn, vNotFn: ErrorNotFn(location: fnLocation, typ: e.vNotFn.typ))
  of ckUse:
    # Upstream binds the `call_location` of `CallKind::Use`, which shadows the
    # argument of the same name.
    let useCallLocation = callKind.vUse.callLocation
    case e.kind
    of mftIncorrectArity:
      Error(kind: erUseFnIncorrectArity, vUseFnIncorrectArity: ErrorUseFnIncorrectArity(
        location: useCallLocation,
        expected: e.vIncorrectArity.expected,
        given: e.vIncorrectArity.given,
      ))
    of mftNotFn:
      Error(kind: erNotFnInUse, vNotFnInUse: ErrorNotFnInUse(
        location: useCallLocation, typ: e.vNotFn.typ
      ))

# Unification errors

func isFunType(self: Type): bool =
  ## Upstream's `Type::is_fun`, which `typ.nim` has as `isFun`. This module
  ## cannot import `typ`: upstream's type_.rs re-exports and uses error.rs, so
  ## `typ` will import this module. A copy, then, kept equal to the original.
  case self.kind
  of tpFn: true
  of tpVar:
    let v = self.vVar.typ
    v.kind == tvLink and v.vLink.typ.isFunType
  of tpNamed, tpTuple: false

func couldNotUnify(expected, given: Type, situation: Option[UnifyErrorSituation]): UnifyError =
  UnifyError(kind: uniCouldNotUnify, vCouldNotUnify: UnifyErrorCouldNotUnify(
    expected: expected, given: given, situation: situation
  ))

func flipUnifyError*(e: UnifyError): UnifyError =
  case e.kind
  of uniCouldNotUnify:
    let v = e.vCouldNotUnify
    couldNotUnify(expected = v.given, given = v.expected, situation = v.situation)
  of uniExtraVarInAlternativePattern, uniMissingVarInAlternativePattern,
      uniDuplicateVarInPattern, uniRecursiveType:
    e

func unifyEnclosedType*(e1, e2: Type, error: Option[UnifyError]): Option[UnifyError] =
  ## Upstream's `Result<(), UnifyError>` is `Option[UnifyError]` here: `none`
  ## is `Ok(())`. If types cannot unify, show the type error with the
  ## enclosing types, e1 and e2.
  if error.isSome and error.get.kind == uniCouldNotUnify:
    some(couldNotUnify(e1, e2, error.get.vCouldNotUnify.situation))
  else:
    error

func functionsMismatch(t1, t2: Type, reason: FunctionsMismatchReason): UnifyError =
  couldNotUnify(t1, t2, some(UnifyErrorSituation(
    kind: uesFunctionsMismatch,
    vFunctionsMismatch: UnifyErrorSituationFunctionsMismatch(reason: reason),
  )))

func unifyWrongArity*(t1: Type, arity1: int, t2: Type, arity2: int): UnifyError =
  functionsMismatch(t1, t2, FunctionsMismatchReason(
    kind: fmrArity,
    vArity: FunctionsMismatchReasonArity(expected: arity1, given: arity2),
  ))

func unifyWrongArguments*(
    expected, expectedArg, given, givenArg: Type, position: int
): UnifyError =
  functionsMismatch(expected, given, FunctionsMismatchReason(
    kind: fmrArgument,
    vArgument: FunctionsMismatchReasonArgument(
      expected: expectedArg, given: givenArg, position: position
    ),
  ))

func unifyWrongReturns*(expected, expectedReturn, given, givenReturn: Type): UnifyError =
  functionsMismatch(expected, given, FunctionsMismatchReason(
    kind: fmrResults,
    vResults: FunctionsMismatchReasonResults(expected: expectedReturn, given: givenReturn),
  ))

func description*(self: UnifyErrorSituation): Option[string] =
  case self.kind
  of uesCaseClauseMismatch:
    some("This case clause was found to return a different type than the previous\n" &
      "one, but all case clauses must return the same type.")
  of uesReturnAnnotationMismatch:
    some("The type of this returned value doesn't match the return type\n" &
      "annotation of this function.")
  of uesPipeTypeMismatch:
    some("This function cannot handle the argument sent through the (|>) pipe:")
  of uesOperator:
    none(string)
  of uesListElementMismatch:
    some("All elements of a list must be the same type, but this one doesn't\n" &
      "match the one before it.")
  of uesListTailMismatch:
    some("All elements in a list must have the same type, but the elements of\n" &
      "this list don't match the type of the elements being prepended to it.")
  of uesFunctionsMismatch:
    none(string)

func withUnifyErrorSituation*(self: UnifyError, situation: UnifyErrorSituation): UnifyError =
  case self.kind
  of uniCouldNotUnify:
    couldNotUnify(self.vCouldNotUnify.expected, self.vCouldNotUnify.given, some(situation))
  of uniExtraVarInAlternativePattern, uniMissingVarInAlternativePattern,
      uniDuplicateVarInPattern, uniRecursiveType:
    self

func caseClauseMismatch*(self: UnifyError, clauseLocation: SrcSpan): UnifyError =
  self.withUnifyErrorSituation(UnifyErrorSituation(
    kind: uesCaseClauseMismatch,
    vCaseClauseMismatch: UnifyErrorSituationCaseClauseMismatch(clauseLocation: clauseLocation),
  ))

func listElementMismatch*(self: UnifyError): UnifyError =
  self.withUnifyErrorSituation(UnifyErrorSituation(kind: uesListElementMismatch))

func listTailMismatch*(self: UnifyError): UnifyError =
  self.withUnifyErrorSituation(UnifyErrorSituation(kind: uesListTailMismatch))

func returnAnnotationMismatch*(self: UnifyError): UnifyError =
  self.withUnifyErrorSituation(UnifyErrorSituation(kind: uesReturnAnnotationMismatch))

func operatorSituation*(self: UnifyError, binop: BinOp): UnifyError =
  self.withUnifyErrorSituation(UnifyErrorSituation(kind: uesOperator, vOperator: binop))

func intoError*(self: UnifyError, location: SrcSpan): Error =
  case self.kind
  of uniCouldNotUnify:
    let v = self.vCouldNotUnify
    Error(kind: erCouldNotUnify, vCouldNotUnify: ErrorCouldNotUnify(
      location: location, expected: v.expected, given: v.given, situation: v.situation
    ))
  of uniExtraVarInAlternativePattern:
    Error(kind: erExtraVarInAlternativePattern,
      vExtraVarInAlternativePattern: ErrorExtraVarInAlternativePattern(
        location: location, name: self.vExtraVarInAlternativePattern.name))
  of uniMissingVarInAlternativePattern:
    Error(kind: erMissingVarInAlternativePattern,
      vMissingVarInAlternativePattern: ErrorMissingVarInAlternativePattern(
        location: location, name: self.vMissingVarInAlternativePattern.name))
  of uniDuplicateVarInPattern:
    Error(kind: erDuplicateVarInPattern, vDuplicateVarInPattern: ErrorDuplicateVarInPattern(
      location: location, name: self.vDuplicateVarInPattern.name))
  of uniRecursiveType:
    Error(kind: erRecursiveType, vRecursiveType: ErrorRecursiveType(location: location))

func intoUseUnifyError*(
    self: UnifyError,
    functionLocation, patternLocation, lastStatementLocation, bodyLocation: SrcSpan,
): Error =
  if self.kind == uniCouldNotUnify:
    let v = self.vCouldNotUnify
    # If the expected value is not a function, that means we're trying
    # to pass something that doesn't take a function as callback to the
    # right hand side of use.
    if not v.expected.isFunType:
      return Error(kind: erUseFnDoesntTakeCallback,
        vUseFnDoesntTakeCallback: ErrorUseFnDoesntTakeCallback(
          location: functionLocation, actualType: some(v.expected)))
    if v.situation.isSome and v.situation.get.kind == uesFunctionsMismatch:
      let reason = v.situation.get.vFunctionsMismatch.reason
      case reason.kind
      of fmrResults:
        # If both the expected and given values are functions we can be a
        # bit more specific with the error and highlight the reason of the
        # problem instead of having a generic type mismatch error.
        return Error(kind: erCouldNotUnify, vCouldNotUnify: ErrorCouldNotUnify(
          location: lastStatementLocation,
          expected: reason.vResults.expected,
          given: reason.vResults.given,
          situation: none(UnifyErrorSituation),
        ))
      of fmrArity:
        return Error(kind: erUseCallbackIncorrectArity,
          vUseCallbackIncorrectArity: ErrorUseCallbackIncorrectArity(
            callLocation: functionLocation,
            patternLocation: patternLocation,
            expected: reason.vArity.expected,
            given: reason.vArity.given,
          ))
      of fmrArgument:
        # For this one we just fallback to the generic cannot unify error
        # as it is already plenty clear in a `use` expression.
        return self.intoError(bodyLocation)
  # In all other cases we fallback to the generic cannot unify error.
  self.intoError(bodyLocation)

func convertUnifyError*(e: UnifyError, location: SrcSpan): Error =
  e.intoError(location)

func convertUnifyCallError*(e: UnifyError, location: SrcSpan, kind: ArgumentKind): Error =
  case kind.kind
  of agkUseCallback:
    let v = kind.vUseCallback
    e.intoUseUnifyError(
      v.functionLocation, v.assignmentsLocation, v.lastStatementLocation, location
    )
  of agkRegular:
    convertUnifyError(e, location)

# Literals the targets cannot hold

proc checkJavascriptIntSafety*(intValue: BigInt, location: SrcSpan, problems: var Problems) =
  let jsMinSafeInteger = initBigInt(-9007199254740991'i64)
  let jsMaxSafeInteger = initBigInt(9007199254740991'i64)
  if intValue < jsMinSafeInteger or intValue > jsMaxSafeInteger:
    problems.warning Warning(kind: waJavaScriptIntUnsafe,
      vJavaScriptIntUnsafe: WarningJavaScriptIntUnsafe(location: location))

proc checkFloatSafety*(value: LiteralFloatValue, location: SrcSpan, problems: var Problems) =
  let minFloat = -1.7976931348623157e308
  let maxFloat = 1.7976931348623157e308
  let floatValue = value.value
  if floatValue < minFloat or floatValue > maxFloat:
    problems.error Error(kind: erLiteralFloatOutOfRange,
      vLiteralFloatOutOfRange: ErrorLiteralFloatOutOfRange(location: location))
