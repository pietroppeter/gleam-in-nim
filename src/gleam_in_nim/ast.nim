## port-part-of: compiler-core/src/ast.rs
## (only a part of that file is ported so far: when the rest is, this becomes `port-of` with a `port-status`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2018 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/ast.rs.

## The syntax tree of Gleam: modules, definitions, statements, patterns,
## constants, type annotations.
##
## The tree is generic, as upstream: `Pattern[T]`, `Statement[T, Expr]`,
## `Definition[T, Expr, PackageName]`. The parser builds it with `Unit` for
## the types (`UntypedPattern = Pattern[Unit]`), the type checker will rebuild
## it with real types (decision 0010).
##
## Ported: every type of the tree, untyped and typed, and what upstream
## implements for them. Not ported yet: `find_node`, `find_statement` and
## `Located`, which wait for the language server; `TypedModule`, which needs
## `type_::ModuleInterface`.
##
## How to read this file next to the Rust one:
##
## - Types come first, functions after, both in upstream order. Nim wants the
##   types that mention each other in one `type` section.
## - `ast/constant.nim`, `ast/untyped.nim` and `ast/typed.nim` are included
##   here, where the types they need are known: upstream they are submodules
##   that start with `use super::*`, and `ast.rs` re-exports their types.
##   Import `ast` and you have them all. The functions of the typed tree are
##   at the end of this file and in `ast/constant_typed.nim` and
##   `ast/typed_functions.nim`, included there.
## - The types that the tree shares with the type checker (`Type`, `TypeVar`,
##   `ValueConstructor` and others, upstream in `type_.rs`) are defined on
##   this side, in `typ/in_tree.nim` and next to the tree types that hold
##   them: Nim modules cannot import each other (decision 0013).
## - An enum with data is written as `rust_enum.nim` says: `kind`, then one
##   `v<Variant>` field. The fields of a struct variant are in an object named
##   after the enum and the variant (`PatternList[T]` for `Pattern::List`).
## - Names changed because Nim cannot spell them, in `fieldRenames` below.
## - `u32` and `usize` are `int`, `Box<T>` is `ref T`, `Vec1<T>` is `seq[T]`,
##   `EcoString` is `string`, `()` is `Unit`.
## - `SpannedString` is upstream in `parse.rs`; it is here because the parser
##   imports this module, and Nim modules cannot import each other.
## - `InvalidExpression` is upstream in `ast/typed.rs`; it is here because
##   `Constant` needs it.
## - There is no `==` on the tree: compare two trees by their `debugRepr`.

import std/[options, sets, strutils, tables]
import pkg/bigints
import ./[build, reference, rust_enum, src_span]
import ./analyse/inferred
import ./parse/literals
import ./typ/printer

export options, bigints, tables
export inferred, build, reference, rust_enum, src_span
export literals, printer

const
  PIPE_VARIABLE* = "_pipe"
  USE_ASSIGNMENT_VARIABLE* = "_use"
  RECORD_UPDATE_VARIABLE* = "_record"
  ASSERT_FAIL_VARIABLE* = "_assert_fail"
  ASSERT_SUBJECT_VARIABLE* = "_assert_subject"
  CAPTURE_VARIABLE* = "_capture"
  BLOCK_VARIABLE* = "_block"

  PIPE_PRECEDENCE*: uint8 = 6

  fieldRenames* = {
    "typ": "type_", "returns": "return_", "stop": "end", "tupl": "tuple", "final": "finally"
  }
    ## The fields whose name is not the upstream one in camelCase: Nim name,
    ## Rust name. `type`, `return`, `end`, `tuple` and `finally` are keywords, and a Nim
    ## identifier cannot end with an underscore.

  methodRenames* =
    {"variableName": "BoundVariable::name", "clauseLocation": "TypedClause::location",
     "checkKind": "RuntimeCheck::kind"}
    ## The functions whose name is not the upstream one in camelCase: Nim name,
    ## Rust method. Upstream the type has a field and a method of the same
    ## name; in Nim `value.name` would always be the field.

type
  # `Publicity` is upstream among the small enums below. It is here because
  # `Type` (in the file included next) has a field of it.
  PublicityKind* = enum
    pbPublic
    pbPrivate
    pbInternal

  PublicityInternal* = object of StructVariant
    attributeLocation*: Option[SrcSpan]

  Publicity* = object
    case kind*: PublicityKind
    of pbPublic, pbPrivate: discard
    of pbInternal: vInternal*: PublicityInternal

include ./typ/fields_in_tree
include ./typ/error_in_tree
include ./typ/expression_in_tree
include ./typ/in_tree

type
  SpannedString* = (SrcSpan, string)

  # -- Function arguments ----------------------------------------------------

  ArgNamesKind* = enum
    agDiscard
    agLabelledDiscard
    agNamed
    agNamedLabelled

  ArgNamesDiscard* = object of StructVariant
    name*: string
    location*: SrcSpan

  ArgNamesLabelledDiscard* = object of StructVariant
    label*: string
    labelLocation*: SrcSpan
    name*: string
    nameLocation*: SrcSpan

  ArgNamesNamed* = object of StructVariant
    name*: string
    location*: SrcSpan

  ArgNamesNamedLabelled* = object of StructVariant
    label*: string
    labelLocation*: SrcSpan
    name*: string
    nameLocation*: SrcSpan

  ArgNames* = object
    case kind*: ArgNamesKind
    of agDiscard: vDiscard*: ArgNamesDiscard
    of agLabelledDiscard: vLabelledDiscard*: ArgNamesLabelledDiscard
    of agNamed: vNamed*: ArgNamesNamed
    of agNamedLabelled: vNamedLabelled*: ArgNamesNamedLabelled

  Arg*[T] = object
    names*: ArgNames
    location*: SrcSpan
    annotation*: Option[TypeAst]
    typ*: T

  # -- Custom types ----------------------------------------------------------

  RecordConstructor*[T] = object
    location*: SrcSpan
    nameLocation*: SrcSpan
    name*: string
    arguments*: seq[RecordConstructorArg[T]]
    documentation*: Option[(int, string)]
    deprecation*: Deprecation

  RecordConstructorArg*[T] = object
    label*: Option[SpannedString]
    ast*: TypeAst
    location*: SrcSpan
    typ*: T
    doc*: Option[(int, string)]

  # -- Type annotations ------------------------------------------------------

  TypeAstConstructor* = object
    location*: SrcSpan
    name*: TypeAstConstructorName
    arguments*: seq[TypeAst]
    startParentheses*: Option[int]

  TypeAstConstructorNameKind* = enum
    tnQualified
      ## ```gleam
      ## pub fn wibble() -> wibble.Wibble
      ## //                 ^^^^^^ module
      ## //                        ^^^^^^ name
      ## ```
    tnUnqualified
      ## ```gleam
      ## pub fn wibble() -> Wibble
      ## //                 ^^^^^^ name
      ## ```

  TypeAstConstructorNameQualified* = object of StructVariant
    module*: string
    moduleLocation*: SrcSpan
    dotLocation*: int
    name*: Option[(string, SrcSpan)]
      ## Notice how the name could be missing, this is an error! However, instead
      ## of treating it like a syntax error we allow parsing it and report it
      ## later. This way the language server can provide better help!

  TypeAstConstructorNameUnqualified* = object of StructVariant
    name*: string
    location*: SrcSpan

  TypeAstConstructorName* = object
    ## This represents a type constructor name, that can either be qualified, or
    ## unqualified.
    case kind*: TypeAstConstructorNameKind
    of tnQualified: vQualified*: TypeAstConstructorNameQualified
    of tnUnqualified: vUnqualified*: TypeAstConstructorNameUnqualified

  TypeAstFn* = object
    location*: SrcSpan
    arguments*: seq[TypeAst]
    returns*: ref TypeAst

  TypeAstVar* = object
    location*: SrcSpan
    name*: string

  TypeAstTuple* = object
    location*: SrcSpan
    elements*: seq[TypeAst]

  TypeAstHole* = object
    location*: SrcSpan
    name*: string

  TypeAstKind* = enum
    tyConstructor
    tyFn
    tyVar
    tyTuple
    tyHole

  TypeAst* = object
    case kind*: TypeAstKind
    of tyConstructor: vConstructor*: TypeAstConstructor
    of tyFn: vFn*: TypeAstFn
    of tyVar: vVar*: TypeAstVar
    of tyTuple: vTuple*: TypeAstTuple
    of tyHole: vHole*: TypeAstHole

  # -- Small enums -----------------------------------------------------------

  Layer* = enum
    laValue ## The default.
    laType

  BinOp* = enum
    # Boolean logic
    boAnd
    boOr
    # Equality
    boEq
    boNotEq
    # Order comparison
    boLtInt
    boLtEqInt
    boLtFloat
    boLtEqFloat
    boGtEqInt
    boGtInt
    boGtEqFloat
    boGtFloat
    # Maths
    boAddInt
    boAddFloat
    boSubInt
    boSubFloat
    boMultInt
    boMultFloat
    boDivInt
    boDivFloat
    boRemainderInt
    # Strings
    boConcatenate

  OperatorKind* = enum
    okBooleanLogic
    okEquality
    okIntComparison
    okFLoatComparison
    okIntMath
    okFloatMath
    okStringConcatenation

  ImplicitCallArgOrigin* = enum
    icUse
      ## The implicit callback argument passed as the last argument to the
      ## function on the right hand side of `use`.
    icPipe
      ## An argument added by the compiler when rewriting a pipe `left |> right`.
    icPatternFieldSpread
      ## An argument added by the compiler to fill in all the missing fields of a
      ## record that are being ignored with the `..` syntax.
    icIncorrectArityUse
      ## An argument used to fill in the missing args when a function on the
      ## right hand side of `use` is being called with the wrong arity.
    icRecordUpdate
      ## An argument added by the compiler to fill in the missing args when using
      ## the record update synax.

  IntOperator* = enum
    ioAdd
    ioSubtract
    ioMultiply
    ioDivide
    ioRemainder

  Endianness* = enum
    enBig
    enLittle

  AssignNameKind* = enum
    anVariable
    anDiscard

  AssignName* = object
    case kind*: AssignNameKind
    of anVariable: vVariable*: string
    of anDiscard: vDiscard*: string

  TodoKindKind* = enum
    tdKeyword
    tdEmptyFunction
    tdIncompleteUse
    tdEmptyBlock

  TodoKindEmptyFunction* = object of StructVariant
    functionLocation*: SrcSpan

  TodoKind* = object
    case kind*: TodoKindKind
    of tdKeyword, tdIncompleteUse, tdEmptyBlock: discard
    of tdEmptyFunction: vEmptyFunction*: TodoKindEmptyFunction

  InvalidExpressionKind* = enum
    ieModuleSelect
    ieUnknownVariable

  InvalidExpressionModuleSelect* = object of StructVariant
    moduleName*: string
    label*: string

  InvalidExpressionUnknownVariable* = object of StructVariant
    name*: string

  InvalidExpression* = object
    ## Upstream in `ast/typed.rs`.
    case kind*: InvalidExpressionKind
    of ieModuleSelect: vModuleSelect*: InvalidExpressionModuleSelect
    of ieUnknownVariable: vUnknownVariable*: InvalidExpressionUnknownVariable

  PipelineAssignmentKindKind* = enum
    pkFirstArgument ## In case `a |> b(c)` is desugared to `b(a, c)`.
    pkHole
      ## In case there's an explicit hole and `a |> b(_, c)` is desugared to
      ## `b(a, c)`.
    pkFunctionCall ## In case `a |> b(c)` is desugared to `b(c)(a)`
    pkEcho ## In case there's an echo in the middle of a pipeline `a |> echo`

  PipelineAssignmentKindFirstArgument* = object of StructVariant
    secondArgument*: Option[SrcSpan]
      ## The location of the second argument of the call, in case there's any:
      ## - `a |> b(c, d)`: here it's `Some` wrapping the location of `c`.
      ## - `a |> b()`: here it's `None`.

  PipelineAssignmentKindHole* = object of StructVariant
    hole*: SrcSpan

  PipelineAssignmentKind* = object
    ## The kind of desugaring that might take place when rewriting a pipeline to
    ## regular assignments.
    case kind*: PipelineAssignmentKindKind
    of pkFirstArgument: vFirstArgument*: PipelineAssignmentKindFirstArgument
    of pkHole: vHole*: PipelineAssignmentKindHole
    of pkFunctionCall, pkEcho: discard

  # -- Calls and records -----------------------------------------------------

  CallArg*[A] = object
    label*: Option[string]
    location*: SrcSpan
    value*: A
    implicit*: Option[ImplicitCallArgOrigin]

  RecordBeingUpdated*[A] = object
    base*: ref A
    location*: SrcSpan

  RecordUpdateArg*[A] = object
    label*: string
    location*: SrcSpan
    value*: A

  DefinitionLocation* = object
    module*: Option[string]
    span*: SrcSpan

  StringPrefixLeftSideAssignment* = object
    name*: string ## Name of the binding.
    nameStartPosition*: int
      ## Start position of the name:
      ##
      ## ```gleam
      ## "prefix" as alias <> suffix
      ## //          ^
      ## ```
    location*: SrcSpan
      ## Full location of the binding:
      ##
      ## ```gleam
      ## "prefix" as alias <> suffix
      ## //      ^^^^^^^^^
      ## ```

  # -- BitArrays -------------------------------------------------------------

  BitArraySegment*[Value, Type] = object
    location*: SrcSpan
    value*: ref Value
    options*: seq[BitArrayOption[Value]]
    typ*: Type

  BitArraySegmentTruncation* = object
    truncatedValue*: BigInt ## The value that would end up being truncated.
    truncatedInto*: BigInt ## What the value would be truncated into.
    valueLocation*: SrcSpan ## The span of the segment's value being truncated.
    segmentBits*: int64 ## The size of the segment.

  BitArrayOptionKind* = enum
    baBytes
    baInt
    baFloat
    baBits
    baUtf8
    baUtf16
    baUtf32
    baUtf8Codepoint
    baUtf16Codepoint
    baUtf32Codepoint
    baSigned
    baUnsigned
    baBig
    baLittle
    baNative
    baSize
    baUnit

  BitArrayOptionLocation* = object of StructVariant
    ## The fields of the fifteen options that are only a location
    ## (`Bytes { location }`, `Int { location }`, ...).
    location*: SrcSpan

  BitArrayOptionSize*[Value] = object of StructVariant
    location*: SrcSpan
    value*: ref Value
    shortForm*: bool

  BitArrayOptionUnit* = object of StructVariant
    location*: SrcSpan
    value*: uint8

  BitArrayOption*[Value] = object
    case kind*: BitArrayOptionKind
    of baBytes: vBytes*: BitArrayOptionLocation
    of baInt: vInt*: BitArrayOptionLocation
    of baFloat: vFloat*: BitArrayOptionLocation
    of baBits: vBits*: BitArrayOptionLocation
    of baUtf8: vUtf8*: BitArrayOptionLocation
    of baUtf16: vUtf16*: BitArrayOptionLocation
    of baUtf32: vUtf32*: BitArrayOptionLocation
    of baUtf8Codepoint: vUtf8Codepoint*: BitArrayOptionLocation
    of baUtf16Codepoint: vUtf16Codepoint*: BitArrayOptionLocation
    of baUtf32Codepoint: vUtf32Codepoint*: BitArrayOptionLocation
    of baSigned: vSigned*: BitArrayOptionLocation
    of baUnsigned: vUnsigned*: BitArrayOptionLocation
    of baBig: vBig*: BitArrayOptionLocation
    of baLittle: vLittle*: BitArrayOptionLocation
    of baNative: vNative*: BitArrayOptionLocation
    of baSize: vSize*: BitArrayOptionSize[Value]
    of baUnit: vUnit*: BitArrayOptionUnit

  # -- Imports, custom types, type aliases -----------------------------------

  Import*[PackageName] = object
    ## Import another Gleam module so the current module can use the types and
    ## values it defines.
    ##
    ## # Example(s)
    ##
    ## ```gleam
    ## import unix/cat
    ## // Import with alias
    ## import animal/cat as kitty
    ## ```
    documentation*: Option[string]
    location*: SrcSpan
    moduleLocation*: SrcSpan
    module*: string
    asName*: Option[(AssignName, SrcSpan)]
    unqualifiedValues*: seq[UnqualifiedImport]
    unqualifiedTypes*: seq[UnqualifiedImport]
    package*: PackageName

  UnqualifiedImport* = object
    location*: SrcSpan
    name*: string
    namePosition*: int
      ## The position of the original name. For example, in `type Wibble as
      ## Wobble`, it points to the start of `Wibble`.
    asName*: Option[string]

  CustomType*[T] = object
    ## A newly defined type with one or more constructors.
    ## Each variant of the custom type can contain different types, so the type is
    ## the product of the types contained by each variant.
    ##
    ## This might be called an algebraic data type (ADT) or tagged union in other
    ## languages and type systems.
    ##
    ##
    ## # Example(s)
    ##
    ## ```gleam
    ## pub type Cat {
    ##   Cat(name: String, cuteness: Int)
    ## }
    ## ```
    location*: SrcSpan
    endPosition*: int
    name*: string
    nameLocation*: SrcSpan
    publicity*: Publicity
    constructors*: seq[RecordConstructor[T]]
    documentation*: Option[(int, string)]
    deprecation*: Deprecation
    opaque*: bool
    parameters*: seq[SpannedString] ## The names of the type parameters.
    typedParameters*: seq[T]
      ## Once type checked this field will contain the type information for the
      ## type parameters.
    externalErlang*: Option[(string, string, SrcSpan)]
    externalJavascript*: Option[(string, string, SrcSpan)]

  TypeAlias*[T] = object
    ## A new name for an existing type
    ##
    ## # Example(s)
    ##
    ## ```gleam
    ## pub type Headers =
    ##   List(#(String, String))
    ## ```
    location*: SrcSpan
    alias*: string
    nameLocation*: SrcSpan
    parameters*: seq[SpannedString]
    typeAst*: TypeAst
    typ*: T
    publicity*: Publicity
    documentation*: Option[(int, string)]
    deprecation*: Deprecation

func precedence*(self: BinOp): uint8
  # Defined with the other functions, below; the two included files call it.

include ./exhaustiveness/in_tree
include ./ast/constant

type
  UntypedArg* = Arg[Unit]
  UntypedImport* = Import[Unit]
  UntypedCustomType* = CustomType[Unit]
  UntypedTypeAlias* = TypeAlias[Unit]

type
  # -- Clause guards ---------------------------------------------------------

  ClauseGuardKind* = enum
    cgBlock
    cgBinaryOperator
    cgNot
    cgVar
    cgTupleIndex
    cgFieldAccess
    cgModuleSelect
    cgConstant
    cgInvalid

  ClauseGuardBlock*[Type] = object of StructVariant
    location*: SrcSpan
    value*: ref ClauseGuard[Type]

  ClauseGuardBinaryOperator*[Type] = object of StructVariant
    location*: SrcSpan
    operator*: BinOp
    operatorStart*: int
      ## This is where the operator starts in the code. For example:
      ## ```gleam
      ## _ if 1.0 >=. 2.3 -> todo
      ## //       ^ Here!
      ## ```
    left*: ref ClauseGuard[Type]
    right*: ref ClauseGuard[Type]

  ClauseGuardNot*[Type] = object of StructVariant
    location*: SrcSpan
    expression*: ref ClauseGuard[Type]

  ClauseGuardVar*[Type] = object of StructVariant
    location*: SrcSpan
    typ*: Type
    name*: string
    definitionLocation*: SrcSpan
    origin*: VariableOrigin

  ClauseGuardTupleIndex*[Type] = object of StructVariant
    location*: SrcSpan
    index*: uint64
    typ*: Type
    tupl*: ref ClauseGuard[Type]

  ClauseGuardFieldAccess*[Type] = object of StructVariant
    labelLocation*: SrcSpan
    index*: Option[uint64]
    label*: string
    typ*: Type
    container*: ref ClauseGuard[Type]

  ClauseGuardModuleSelect*[Type] = object of StructVariant
    location*: SrcSpan
    fieldStart*: int
    definitionLocation*: SrcSpan
    typ*: Type
    label*: string
    moduleName*: string
    moduleAlias*: string
    literal*: Constant[Type]

  ClauseGuardInvalid*[Type] = object of StructVariant
    location*: SrcSpan
    typ*: Type

  ClauseGuard*[Type] = object
    case kind*: ClauseGuardKind
    of cgBlock: vBlock*: ClauseGuardBlock[Type]
    of cgBinaryOperator: vBinaryOperator*: ClauseGuardBinaryOperator[Type]
    of cgNot: vNot*: ClauseGuardNot[Type]
    of cgVar: vVar*: ClauseGuardVar[Type]
    of cgTupleIndex: vTupleIndex*: ClauseGuardTupleIndex[Type]
    of cgFieldAccess: vFieldAccess*: ClauseGuardFieldAccess[Type]
    of cgModuleSelect: vModuleSelect*: ClauseGuardModuleSelect[Type]
    of cgConstant: vConstant*: Constant[Type]
    of cgInvalid: vInvalid*: ClauseGuardInvalid[Type]

  # -- Patterns --------------------------------------------------------------

  PatternKind* = enum
    paInt
    paFloat
    paString
    paVariable
      ## The creation of a variable.
      ## e.g. `assert [this_is_a_var, .._] = x`
    paBitArraySize
      ## The specified size of a bit array. This can either be a literal integer,
      ## a reference to a variable, or a maths expression.
      ## e.g. `let assert <<y:size(somevar)>> = x`
    paAssign
      ## A name given to a sub-pattern using the `as` keyword.
      ## e.g. `assert #(1, [_, _] as the_list) = x`
    paDiscard
      ## A pattern that binds to any value but does not assign a variable.
      ## Always starts with an underscore.
    paList
    paConstructor
      ## The constructor for a custom type. Starts with an uppercase letter.
    paTuple
    paBitArray
    paStringPrefix # "prefix" <> variable
    paInvalid
      ## A placeholder pattern used to allow module analysis to continue
      ## even when there are type errors. Should never end up in generated code.

  PatternInt* = object of StructVariant
    location*: SrcSpan
    value*: string
    intValue*: BigInt

  PatternFloat* = object of StructVariant
    location*: SrcSpan
    value*: string
    floatValue*: LiteralFloatValue

  PatternString* = object of StructVariant
    location*: SrcSpan
    value*: string

  PatternVariable*[Type] = object of StructVariant
    location*: SrcSpan
    name*: string
    typ*: Type
    origin*: VariableOrigin

  PatternAssign*[Type] = object of StructVariant
    name*: string
    location*: SrcSpan
    pattern*: ref Pattern[Type]

  PatternDiscard*[Type] = object of StructVariant
    name*: string
    location*: SrcSpan
    typ*: Type

  PatternList*[Type] = object of StructVariant
    location*: SrcSpan
    elements*: seq[Pattern[Type]]
    tail*: Option[ref TailPattern[Type]]
    typ*: Type ## The type of the list, so this is going to be `List(something)`.

  PatternConstructorFields*[Type] = object of StructVariant
    ## The fields of `Pattern::Constructor`. Not `PatternConstructor`: that is
    ## the name of a type of `type_.rs`, the one of the `constructor` field.
    location*: SrcSpan
    nameLocation*: SrcSpan
    name*: string
    arguments*: seq[CallArg[Pattern[Type]]]
    module*: Option[(string, SrcSpan)]
    constructor* {.exportc: "constructor_".}: Inferred[PatternConstructor]
    spread*: Option[SrcSpan]
    typ*: Type

  PatternTuple*[Type] = object of StructVariant
    location*: SrcSpan
    elements*: seq[Pattern[Type]]

  PatternBitArray*[Type] = object of StructVariant
    location*: SrcSpan
    segments*: seq[BitArraySegment[Pattern[Type], Type]]

  PatternStringPrefix* = object of StructVariant
    location*: SrcSpan
    leftLocation*: SrcSpan
    leftSideAssignment*: Option[StringPrefixLeftSideAssignment]
    rightLocation*: SrcSpan
    leftSideString*: string
    rightSideAssignment*: AssignName
      ## The variable on the right hand side of the `<>`.

  PatternInvalid*[Type] = object of StructVariant
    location*: SrcSpan
    typ*: Type

  Pattern*[Type] = object
    case kind*: PatternKind
    of paInt: vInt*: PatternInt
    of paFloat: vFloat*: PatternFloat
    of paString: vString*: PatternString
    of paVariable: vVariable*: PatternVariable[Type]
    of paBitArraySize: vBitArraySize*: BitArraySize[Type]
    of paAssign: vAssign*: PatternAssign[Type]
    of paDiscard: vDiscard*: PatternDiscard[Type]
    of paList: vList*: PatternList[Type]
    of paConstructor: vConstructor*: PatternConstructorFields[Type]
    of paTuple: vTuple*: PatternTuple[Type]
    of paBitArray: vBitArray*: PatternBitArray[Type]
    of paStringPrefix: vStringPrefix*: PatternStringPrefix
    of paInvalid: vInvalid*: PatternInvalid[Type]

  MultiPattern*[Type] = seq[Pattern[Type]]

  BitArraySizeKind* = enum
    bsInt
    bsVariable
    bsBinaryOperator
    bsBlock

  BitArraySizeInt* = object of StructVariant
    location*: SrcSpan
    value*: string
    intValue*: BigInt

  BitArraySizeVariable*[Type] = object of StructVariant
    location*: SrcSpan
    name*: string
    constructor* {.exportc: "constructor_".}: Option[ref ValueConstructor]
    typ*: Type

  BitArraySizeBinaryOperator*[Type] = object of StructVariant
    location*: SrcSpan
    operator*: IntOperator
    left*: ref BitArraySize[Type]
    right*: ref BitArraySize[Type]

  BitArraySizeBlock*[Type] = object of StructVariant
    location*: SrcSpan
    inner*: ref BitArraySize[Type]

  BitArraySize*[Type] = object
    case kind*: BitArraySizeKind
    of bsInt: vInt*: BitArraySizeInt
    of bsVariable: vVariable*: BitArraySizeVariable[Type]
    of bsBinaryOperator: vBinaryOperator*: BitArraySizeBinaryOperator[Type]
    of bsBlock: vBlock*: BitArraySizeBlock[Type]

  TailPattern*[Type] = object
    ## The pattern one can use to match on the rest of a list:
    location*: SrcSpan
      ## The entire location of the pattern, covering the `..` as well.
    pattern*: Pattern[Type]
      ## The name assigned to the rest of the list being matched:
      ##
      ## ```gleam
      ## [wibble, ..]
      ## //       ^^ no name
      ##
      ## [wibble, ..rest]
      ## //       ^^^^^^ a variable name
      ##
      ## [wibble, .._rest]
      ## //       ^^^^^^^ a discarded name
      ## ```


  # -- Statements ------------------------------------------------------------

  AssignmentKindKind* = enum
    akLet ## let x = ...
    akGenerated
      ## This is a let assignment generated by the compiler for intermediate
      ## variables needed by record updates and `use`.
      ## Like a regular `Let` assignment this can never fail.
    akAssert ## let assert x = ...

  AssignmentKindAssert*[Expression] = object of StructVariant
    location*: SrcSpan
      ## The src byte span of the `let assert`
      ##
      ## ```gleam
      ## let assert Wibble = todo
      ## ^^^^^^^^^^
      ## ```
    assertKeywordStart*: int
      ## The byte index of the start of `assert`
      ##
      ## ```gleam
      ## let assert Wibble = todo
      ##     ^
      ## ```
    message*: Option[Expression]
      ## The message given to the assertion:
      ##
      ## ```gleam
      ## let asset Ok(a) = something() as "This will never fail"
      ##                                  ^^^^^^^^^^^^^^^^^^^^^^
      ## ```

  AssignmentKind*[Expression] = object
    case kind*: AssignmentKindKind
    of akLet, akGenerated: discard
    of akAssert: vAssert*: AssignmentKindAssert[Expression]

  StatementKind* = enum
    stExpression ## A bare expression that is not assigned to any variable.
    stAssignment ## Assigning an expression to variables using a pattern.
    stUse ## A `use` expression.
    stAssert ## A bool assertion.

  Statement*[TypeT, ExpressionT] = object
    ## A statement with in a function body.
    case kind*: StatementKind
    of stExpression: vExpression*: ExpressionT
    of stAssignment: vAssignment*: ref Assignment[TypeT, ExpressionT]
    of stUse: vUse*: Use[TypeT, ExpressionT]
    of stAssert: vAssert*: Assert[ExpressionT]

  Use*[TypeT, ExpressionT] = object
    call*: ref ExpressionT
      ## In an untyped use this is the expression with the untyped code of the
      ## callback function.
      ##
      ## In a typed use this is the typed function call the use expression
      ## desugars to.
    location*: SrcSpan
      ## This is the location of the whole use line, starting from the `use`
      ## keyword and ending with the function call on the right hand side of
      ## `<-`.
      ##
      ## ```gleam
      ## use a <- result.try(result)
      ## ^^^^^^^^^^^^^^^^^^^^^^^^^^^
      ## ```
    rightHandSideLocation*: SrcSpan
      ## This is the location of the expression on the right hand side of the use
      ## arrow.
      ##
      ## ```gleam
      ## use a <- result.try(result)
      ##          ^^^^^^^^^^^^^^^^^^
      ## ```
    assignmentsLocation*: SrcSpan
      ## This is the SrcSpan of the patterns you find on the left hand side of
      ## `<-` in a use expression.
      ##
      ## ```gleam
      ## use pattern1, pattern2 <- todo
      ##     ^^^^^^^^^^^^^^^^^^
      ## ```
      ##
      ## In case there's no patterns it will be corresponding to the SrcSpan of
      ## the `use` keyword itself.
    assignments*: seq[UseAssignment[TypeT]]
      ## The patterns on the left hand side of `<-` in a use expression.

  UseAssignment*[TypeT] = object
    location*: SrcSpan
    pattern*: Pattern[TypeT]
    annotation*: Option[TypeAst]

  Assignment*[TypeT, ExpressionT] = object
    location*: SrcSpan
    value*: ExpressionT
    pattern*: Pattern[TypeT]
    kind*: AssignmentKind[ExpressionT]
    compiledCase*: CompiledCase
    annotation*: Option[TypeAst]
      ## This will be true for assignments that are automatically generated by
      ## the compiler.

  Assert*[Expression] = object
    location*: SrcSpan
    value*: Expression
    message*: Option[Expression]

  Clause*[Expr, Type] = object
    location*: SrcSpan
    pattern*: MultiPattern[Type]
    alternativePatterns*: seq[MultiPattern[Type]]
    guard*: Option[ClauseGuard[Type]]
    then*: Expr

  # -- Definitions and modules -----------------------------------------------

  Function*[T, Expr] = object
    ## A function definition
    ##
    ## Note that an anonymous function will have `None` as the name field, while a
    ## named function will have `Some`.
    ##
    ## # Example(s)
    ##
    ## ```gleam
    ## // Public function
    ## pub fn wobble() -> String { ... }
    ## // Private function
    ## fn wibble(x: Int) -> Int { ... }
    ## // Anonymous function
    ## fn(x: Int) { ... }
    ## ```
    location*: SrcSpan
    bodyStart*: Option[int]
    endPosition*: int
    name*: Option[SpannedString]
    arguments*: seq[Arg[T]]
    body*: seq[Statement[T, Expr]]
    publicity*: Publicity
    deprecation*: Deprecation
    returnAnnotation*: Option[TypeAst]
    returnType*: T
    documentation*: Option[(int, string)]
    externalErlang*: Option[(string, string, SrcSpan)]
    externalJavascript*: Option[(string, string, SrcSpan)]
    implementations*: Implementations
    purity*: Purity

  ModuleConstant*[T] = object
    ## A certain fixed value that can be used in multiple places
    ##
    ## # Example(s)
    ##
    ## ```gleam
    ## pub const start_year = 2101
    ## pub const end_year = 2111
    ## ```
    documentation*: Option[(int, string)]
    location*: SrcSpan
      ## The location of the constant, starting at the "(pub) const" keywords and
      ## ending after the ": Type" annotation, or (without an annotation) after its name.
    publicity*: Publicity
    name*: string
    nameLocation*: SrcSpan
    annotation*: Option[TypeAst]
    value*: ref Constant[T]
    typ*: T
    deprecation*: Deprecation
    implementations*: Implementations

  DefinitionKind* = enum
    dfFunction
    dfTypeAlias
    dfCustomType
    dfImport
    dfModuleConstant

  Definition*[T, Expr, PackageName] = object
    case kind*: DefinitionKind
    of dfFunction: vFunction*: Function[T, Expr]
    of dfTypeAlias: vTypeAlias*: TypeAlias[T]
    of dfCustomType: vCustomType*: CustomType[T]
    of dfImport: vImport*: Import[PackageName]
    of dfModuleConstant: vModuleConstant*: ModuleConstant[T]

  Module*[Info, Definitions] = object
    name*: string
    documentation*: seq[string]
    typeInfo*: Info
    definitions*: Definitions
    names*: Names
    unusedDefinitionPositions*: HashSet[int]
      ## The source byte locations of definition that are unused.
      ## This is used in code generation to know when definitions can be safely omitted.

include ./ast/untyped
include ./ast/typed

type
  TypedArg* = Arg[Type]
  TypedRecordConstructor* = RecordConstructor[Type]
  TypedRecordConstructorArg* = RecordConstructorArg[Type]
  TypedFunction* = Function[Type, TypedExpr]
  TypedImport* = Import[string]
  TypedModuleConstant* = ModuleConstant[Type]
  TypedCustomType* = CustomType[Type]
  TypedTypeAlias* = TypeAlias[Type]
  TypedDefinition* = Definition[Type, TypedExpr, string]
  TypedMultiPattern* = MultiPattern[Type]
  TypedClause* = Clause[TypedExpr, Type]
  TypedClauseGuard* = ClauseGuard[Type]
  TypedPattern* = Pattern[Type]
  TypedBitArraySize* = BitArraySize[Type]
  TypedTailPattern* = TailPattern[Type]
  TypedExprBitArraySegment* = BitArraySegment[TypedExpr, Type]
  TypedConstantBitArraySegment* = BitArraySegment[TypedConstant, Type]
  TypedPatternBitArraySegment* = BitArraySegment[TypedPattern, Type]
  TypedConstantBitArraySegmentOption* = BitArrayOption[TypedConstant]
  TypedUse* = Use[Type, TypedExpr]
  TypedUseAssignment* = UseAssignment[Type]
  TypedStatement* = Statement[Type, TypedExpr]
  TypedAssignment* = Assignment[Type, TypedExpr]
  TypedAssert* = Assert[TypedExpr]
  TypedCallArg* = CallArg[TypedExpr]

  TypedDefinitions* = object
    imports*: seq[TypedImport]
    constants*: seq[TypedModuleConstant]
    customTypes*: seq[TypedCustomType]
    typeAliases*: seq[TypedTypeAlias]
    functions*: seq[TypedFunction]

  BoundVariableNameKind* = enum
    bvShorthandLabel ## A record's labelled field introduced with the shorthand syntax.
    bvListTail
    bvRegular ## Any other variable name.

  BoundVariableNameShorthandLabel* = object of StructVariant
    name*: string

  BoundVariableNameListTail* = object of StructVariant
    name*: string
    tailLocation*: SrcSpan
      ## The location of the whole tail, from the `..` prefix until the end of the variable.

  BoundVariableNameRegular* = object of StructVariant
    name*: string

  BoundVariableName* = object
    case kind*: BoundVariableNameKind
    of bvShorthandLabel: vShorthandLabel*: BoundVariableNameShorthandLabel
    of bvListTail: vListTail*: BoundVariableNameListTail
    of bvRegular: vRegular*: BoundVariableNameRegular

  BoundVariable* = object
    ## A variable bound inside a pattern.
    name*: BoundVariableName
    location*: SrcSpan
    typ*: Type

  PatternUnusedArguments* = object
    positional*: seq[Type]
    labelled*: seq[(string, Type)]

type
  UntypedClauseGuard* = ClauseGuard[Unit]
  UntypedPattern* = Pattern[Unit]
  UntypedMultiPattern* = MultiPattern[Unit]
  UntypedTailPattern* = TailPattern[Unit]
  UntypedPatternBitArraySegment* = BitArraySegment[UntypedPattern, Unit]
  UntypedUseAssignment* = UseAssignment[Unit]
  UntypedModuleConstant* = ModuleConstant[Unit]
  UntypedConstantBitArraySegment* = BitArraySegment[UntypedConstant, Unit]
  UntypedFunction* = Function[Unit, UntypedExpr]
  UntypedDefinition* = Definition[Unit, UntypedExpr, Unit]
  UntypedStatement* = Statement[Unit, UntypedExpr]
  UntypedUse* = Use[Unit, UntypedExpr]
  UntypedAssignment* = Assignment[Unit, UntypedExpr]
  UntypedAssert* = Assert[UntypedExpr]
  UntypedClause* = Clause[UntypedExpr, Unit]
  UntypedRecordUpdateArg* = RecordUpdateArg[UntypedExpr]
  UntypedExprBitArraySegment* = BitArraySegment[UntypedExpr, Unit]

  TargetedDefinition* = object
    ## The `@target(erlang)` and `@target(javascript)` attributes can be used to
    ## mark a definition as only being for a specific target.
    ##
    ## ```gleam
    ## const x: Int = 1
    ##
    ## @target(erlang)
    ## pub fn main(a) { ...}
    ## ```
    definition*: UntypedDefinition
    target*: Option[Target]

  UntypedModule* = Module[Unit, seq[TargetedDefinition]]

  GroupedDefinitions* = object
    functions*: seq[UntypedFunction]
    constants*: seq[UntypedModuleConstant]
    customTypes*: seq[UntypedCustomType]
    imports*: seq[UntypedImport]
    typeAliases*: seq[UntypedTypeAlias]

# ---------------------------------------------------------------------------
# Functions, in upstream order.
# ---------------------------------------------------------------------------

func erlangName*[Info, Definitions](self: Module[Info, Definitions]): string =
  moduleErlangName(self.name)

func isFor*(self: TargetedDefinition, target: Target): bool =
  self.target.isNone or self.target.get == target

iterator iterDefinitions*(self: UntypedModule, target: Target): lent UntypedDefinition =
  for definition in self.definitions:
    if definition.isFor(target):
      yield definition.definition

func dependencies*(self: UntypedModule, target: Target): seq[(string, SrcSpan)] =
  for definition in self.iterDefinitions(target):
    case definition.kind
    of dfImport:
      result.add (definition.vImport.module, definition.vImport.location)
    of dfFunction, dfTypeAlias, dfCustomType, dfModuleConstant:
      discard

func getLabel*(self: ArgNames): Option[(string, SrcSpan)] =
  case self.kind
  of agDiscard, agNamed:
    none((string, SrcSpan))
  of agLabelledDiscard:
    some((self.vLabelledDiscard.label, self.vLabelledDiscard.labelLocation))
  of agNamedLabelled:
    some((self.vNamedLabelled.label, self.vNamedLabelled.labelLocation))

func getVariableName*(self: ArgNames): Option[string] =
  case self.kind
  of agDiscard, agLabelledDiscard:
    none(string)
  of agNamedLabelled:
    some(self.vNamedLabelled.name)
  of agNamed:
    some(self.vNamed.name)

func setType*[A, B](self: Arg[A], t: B): Arg[B] =
  Arg[B](typ: t, names: self.names, location: self.location, annotation: self.annotation)

func getVariableName*[A](self: Arg[A]): Option[string] =
  self.names.getVariableName

func isCaptureHole*[A](self: Arg[A]): bool =
  case self.names.kind
  of agNamed:
    self.names.vNamed.name == CAPTURE_VARIABLE
  of agDiscard, agLabelledDiscard, agNamedLabelled:
    false

func putDoc*[A](self: var RecordConstructor[A], newDoc: (int, string)) =
  self.documentation = some(newDoc)

func putDoc*[T](self: var RecordConstructorArg[T], newDoc: (int, string)) =
  self.doc = some(newDoc)

func isQualified*(self: TypeAstConstructorName): bool =
  case self.kind
  of tnQualified: true
  of tnUnqualified: false

func moduleName*(self: TypeAstConstructorName): Option[string] =
  case self.kind
  of tnQualified:
    some(self.vQualified.module)
  of tnUnqualified:
    none(string)

func name*(self: TypeAstConstructorName): Option[string] =
  case self.kind
  of tnUnqualified:
    some(self.vUnqualified.name)
  of tnQualified:
    if self.vQualified.name.isSome:
      some(self.vQualified.name.get[0])
    else:
      none(string)

func nameLocation*(self: TypeAstConstructorName): Option[SrcSpan] =
  case self.kind
  of tnUnqualified:
    some(self.vUnqualified.location)
  of tnQualified:
    if self.vQualified.name.isSome:
      some(self.vQualified.name.get[1])
    else:
      none(SrcSpan)

func isLogicallyEqual(self, other: TypeAstConstructorName): bool =
  if self.kind == tnQualified and other.kind == tnQualified:
    let name = self.vQualified.name
    let otherName = other.vQualified.name
    self.vQualified.module == other.vQualified.module and (
      if name.isSome and otherName.isSome:
        name.get[0] == otherName.get[0]
      else:
        name.isNone and otherName.isNone
    )
  elif self.kind == tnUnqualified and other.kind == tnUnqualified:
    self.vUnqualified.name == other.vUnqualified.name
  else:
    false

func location*(self: TypeAst): SrcSpan =
  case self.kind
  of tyFn: self.vFn.location
  of tyVar: self.vVar.location
  of tyHole: self.vHole.location
  of tyTuple: self.vTuple.location
  of tyConstructor: self.vConstructor.location

func isLogicallyEqual*(self, other: TypeAst): bool =
  func allEqual(a, b: seq[TypeAst]): bool =
    if a.len != b.len:
      return false
    for i in 0 ..< a.len:
      if not a[i].isLogicallyEqual(b[i]):
        return false
    true

  case self.kind
  of tyConstructor:
    other.kind == tyConstructor and
      self.vConstructor.name.isLogicallyEqual(other.vConstructor.name) and
      allEqual(self.vConstructor.arguments, other.vConstructor.arguments)
  of tyFn:
    other.kind == tyFn and allEqual(self.vFn.arguments, other.vFn.arguments) and
      self.vFn.returns[].isLogicallyEqual(other.vFn.returns[])
  of tyVar:
    other.kind == tyVar and self.vVar.name == other.vVar.name
  of tyTuple:
    other.kind == tyTuple and allEqual(self.vTuple.elements, other.vTuple.elements)
  of tyHole:
    other.kind == tyHole and self.vHole.name == other.vHole.name

func print*(self: TypeAst, buffer: var string) =
  ## Generates an annotation corresponding to the type.
  case self.kind
  of tyVar:
    buffer.add self.vVar.name
  of tyHole:
    buffer.add self.vHole.name
  of tyTuple:
    buffer.add "#("
    for i, element in self.vTuple.elements:
      element.print(buffer)
      if i < self.vTuple.elements.len - 1:
        buffer.add ", "
    buffer.add ')'
  of tyFn:
    buffer.add "fn("
    for i, argument in self.vFn.arguments:
      argument.print(buffer)
      if i < self.vFn.arguments.len - 1:
        buffer.add ", "
    buffer.add ')'
    buffer.add " -> "
    self.vFn.returns[].print(buffer)
  of tyConstructor:
    let constructor = self.vConstructor
    case constructor.name.kind
    of tnUnqualified:
      buffer.add constructor.name.vUnqualified.name
    of tnQualified:
      buffer.add constructor.name.vQualified.module
      buffer.add '.'
      if constructor.name.vQualified.name.isSome:
        buffer.add constructor.name.vQualified.name.get[0]

    if constructor.arguments.len != 0:
      buffer.add '('
      for i, argument in constructor.arguments:
        argument.print(buffer)
        if i < constructor.arguments.len - 1:
          buffer.add ", "
      buffer.add ')'

func isPrivate*(self: Publicity): bool =
  self.kind == pbPrivate

func isInternal*(self: Publicity): bool =
  self.kind == pbInternal

func isPublic*(self: Publicity): bool =
  self.kind == pbPublic

func isImportable*(self: Publicity): bool =
  case self.kind
  of pbInternal, pbPublic: true
  of pbPrivate: false

func `==`*(a, b: Publicity): bool =
  ## Upstream's derived `PartialEq`: the location of `@internal` counts too.
  a.kind == b.kind and
    (a.kind != pbInternal or a.vInternal.attributeLocation == b.vInternal.attributeLocation)

func fullLocation*[T, E](self: Function[T, E]): SrcSpan =
  initSrcSpan(self.location.start, self.endPosition)

func usedName*[T](self: Import[T]): Option[string] =
  if self.asName.isSome:
    let name = self.asName.get[0]
    case name.kind
    of anVariable:
      some(name.vVariable)
    of anDiscard:
      none(string)
  else:
    # `"".split('/')` yields one empty string in Rust as in Nim.
    some(self.module.split('/')[^1])

func aliasLocation*[T](self: Import[T]): Option[SrcSpan] =
  if self.asName.isSome:
    some(self.asName.get[1])
  else:
    none(SrcSpan)

func fullLocation*[T](self: CustomType[T]): SrcSpan =
  ## The `location` field of a `CustomType` is only the location of `pub type
  ## TheName`. This method returns a `SrcSpan` that includes the entire type
  ## definition.
  initSrcSpan(self.location.start, self.endPosition)

func location*[A, B, C](self: Definition[A, B, C]): SrcSpan =
  case self.kind
  of dfFunction: self.vFunction.location
  of dfImport: self.vImport.location
  of dfTypeAlias: self.vTypeAlias.location
  of dfCustomType: self.vCustomType.location
  of dfModuleConstant: self.vModuleConstant.location

func isImport*[A, B, C](self: Definition[A, B, C]): bool =
  ## Returns `true` if the definition is `Import`.
  self.kind == dfImport

func isFunction*[A, B, C](self: Definition[A, B, C]): bool =
  ## Returns `true` if the module statement is `Function`.
  self.kind == dfFunction

func isCustomType*[A, B, C](self: Definition[A, B, C]): bool =
  ## Returns `true` if the module statement is `CustomType`.
  self.kind == dfCustomType

func getDoc*[A, B, C](self: Definition[A, B, C]): Option[string] =
  let doc =
    case self.kind
    of dfImport:
      return none(string)
    of dfFunction:
      self.vFunction.documentation
    of dfTypeAlias:
      self.vTypeAlias.documentation
    of dfCustomType:
      self.vCustomType.documentation
    of dfModuleConstant:
      self.vModuleConstant.documentation
  if doc.isSome:
    some(doc.get[1])
  else:
    none(string)

func isInternal*[A, B, C](self: Definition[A, B, C]): bool =
  case self.kind
  of dfFunction: self.vFunction.publicity.isInternal
  of dfCustomType: self.vCustomType.publicity.isInternal
  of dfModuleConstant: self.vModuleConstant.publicity.isInternal
  of dfTypeAlias: self.vTypeAlias.publicity.isInternal
  of dfImport: false

func usedName*(self: UnqualifiedImport): string =
  if self.asName.isSome: self.asName.get else: self.name

func nameLocation*(self: UnqualifiedImport): SrcSpan =
  ## The location of the original name, excluding the potential `as ...`
  ## clause or the `type` keyword. For example, in `type Wibble as Wobble`,
  ## it covers `Wibble`.
  initSrcSpan(self.namePosition, self.namePosition + self.name.len)

func isValue*(self: Layer): bool =
  ## Returns `true` if the layer is `Value`.
  self == laValue

func precedence*(self: BinOp): uint8 =
  # Ensure that this matches the other precedence function for guards
  case self
  of boOr: 1
  of boAnd: 2
  of boEq, boNotEq: 3
  of boLtInt, boLtEqInt, boLtFloat, boLtEqFloat, boGtEqInt, boGtInt, boGtEqFloat,
      boGtFloat: 4
  of boConcatenate: 5
  # Pipe is 6
  of boAddInt, boAddFloat, boSubInt, boSubFloat: 7
  of boMultInt, boMultFloat, boDivInt, boDivFloat, boRemainderInt: 8

func name*(self: BinOp): string =
  case self
  of boAnd: "&&"
  of boOr: "||"
  of boLtInt: "<"
  of boLtEqInt: "<="
  of boLtFloat: "<."
  of boLtEqFloat: "<=."
  of boEq: "=="
  of boNotEq: "!="
  of boGtEqInt: ">="
  of boGtInt: ">"
  of boGtEqFloat: ">=."
  of boGtFloat: ">."
  of boAddInt: "+"
  of boAddFloat: "+."
  of boSubInt: "-"
  of boSubFloat: "-."
  of boMultInt: "*"
  of boMultFloat: "*."
  of boDivInt: "/"
  of boDivFloat: "/."
  of boRemainderInt: "%"
  of boConcatenate: "<>"

func operatorKind*(self: BinOp): OperatorKind =
  case self
  of boConcatenate: okStringConcatenation
  of boEq, boNotEq: okEquality
  of boAnd, boOr: okBooleanLogic
  of boLtInt, boLtEqInt, boGtEqInt, boGtInt: okIntComparison
  of boLtFloat, boLtEqFloat, boGtEqFloat, boGtFloat: okFLoatComparison
  of boAddInt, boSubInt, boMultInt, boRemainderInt, boDivInt: okIntMath
  of boAddFloat, boSubFloat, boMultFloat, boDivFloat: okFloatMath

func canBeGroupedWith*(self, other: BinOp): bool =
  self.operatorKind == other.operatorKind

func isFloatOperator*(self: BinOp): bool =
  case self
  of boLtFloat, boLtEqFloat, boGtEqFloat, boGtFloat, boAddFloat, boSubFloat,
      boMultFloat, boDivFloat:
    true
  of boAnd, boOr, boEq, boNotEq, boLtInt, boLtEqInt, boGtEqInt, boGtInt, boAddInt,
      boSubInt, boMultInt, boDivInt, boRemainderInt, boConcatenate:
    false

func isBoolOperator*(self: BinOp): bool =
  case self
  of boAnd, boOr:
    true
  of boEq, boNotEq, boLtInt, boLtEqInt, boLtFloat, boLtEqFloat, boGtEqInt, boGtInt,
      boGtEqFloat, boGtFloat, boAddInt, boAddFloat, boSubInt, boSubFloat, boMultInt,
      boMultFloat, boDivInt, boDivFloat, boRemainderInt, boConcatenate:
    false

func isIntOperator*(self: BinOp): bool =
  case self
  of boLtInt, boLtEqInt, boGtEqInt, boGtInt, boAddInt, boSubInt, boMultInt, boDivInt,
      boRemainderInt:
    true
  of boAnd, boOr, boEq, boNotEq, boLtFloat, boLtEqFloat, boGtEqFloat, boGtFloat,
      boAddFloat, boSubFloat, boMultFloat, boDivFloat, boConcatenate:
    false

func floatEquivalent*(self: BinOp): Option[BinOp] =
  case self
  of boLtInt: some(boLtFloat)
  of boLtEqInt: some(boLtEqFloat)
  of boGtEqInt: some(boGtEqFloat)
  of boGtInt: some(boGtFloat)
  of boAddInt: some(boAddFloat)
  of boSubInt: some(boSubFloat)
  of boMultInt: some(boMultFloat)
  of boDivInt: some(boDivFloat)
  of boAnd, boOr, boEq, boNotEq, boLtFloat, boLtEqFloat, boGtEqFloat, boGtFloat,
      boAddFloat, boSubFloat, boMultFloat, boDivFloat, boRemainderInt, boConcatenate:
    none(BinOp)

func intEquivalent*(self: BinOp): Option[BinOp] =
  case self
  of boLtFloat: some(boLtInt)
  of boLtEqFloat: some(boLtEqInt)
  of boGtEqFloat: some(boGtEqInt)
  of boGtFloat: some(boGtInt)
  of boAddFloat: some(boAddInt)
  of boSubFloat: some(boSubInt)
  of boMultFloat: some(boMultInt)
  of boDivFloat: some(boDivInt)
  of boAnd, boOr, boEq, boNotEq, boLtInt, boLtEqInt, boGtEqInt, boGtInt, boAddInt,
      boSubInt, boMultInt, boDivInt, boRemainderInt, boConcatenate:
    none(BinOp)

func size*(self: BinOp): int =
  ## This returns how many characters this operator takes.
  case self
  of boLtInt, boGtInt, boRemainderInt, boMultInt, boAddInt, boSubInt, boDivInt:
    1
  of boAnd, boOr, boEq, boNotEq, boLtEqInt, boGtEqInt, boLtFloat, boGtFloat, boAddFloat,
      boSubFloat, boMultFloat, boDivFloat, boConcatenate:
    2
  of boLtEqFloat, boGtEqFloat:
    3

func isImplicit*[A](self: CallArg[A]): bool =
  self.implicit.isSome

func isUseImplicitCallback*[A](self: CallArg[A]): bool =
  self.implicit.isSome and self.implicit.get in {icUse, icIncorrectArityUse}

func isCaptureHole*(self: CallArg[UntypedExpr]): bool =
  case self.value.kind
  of ueVar:
    self.value.vVar.name == CAPTURE_VARIABLE
  of ueInt, ueFloat, ueString, ueBlock, ueFn, ueList, ueCall, ueBinOp, uePipeline,
      ueCase, ueFieldAccess, ueTuple, ueTupleIndex, ueTodo, uePanic, ueEcho, ueBitArray,
      ueRecordUpdate, ueNegateBool, ueNegateInt:
    false

func labelShorthandName*[T](self: CallArg[T]): Option[string] =
  ## If the call arg is defined using a label shorthand, this will return the
  ## label name.
  mixin location
  if not self.isImplicit and self.location == self.value.location:
    self.label
  else:
    none(string)

func usesLabelShorthand*[T](self: CallArg[T]): bool =
  self.labelShorthandName.isSome

func labelLocation*[T](self: CallArg[T]): Option[SrcSpan] =
  ## The location of this argument's label, if it has one. For the label
  ## shorthand syntax this spans the whole `label:`, otherwise it is just
  ## the label itself.
  if self.label.isNone:
    return none(SrcSpan)
  let label = self.label.get
  if self.usesLabelShorthand:
    some(self.location)
  else:
    some(initSrcSpan(self.location.start, self.location.start + label.len))

func labelSyntax*[T](self: CallArg[T]): LabelSyntax =
  if self.usesLabelShorthand: lsShorthand else: lsLonghand

func usesLabelShorthand*[A](self: RecordUpdateArg[A]): bool =
  mixin location
  self.value.location == self.location

func labelLocation*[A](self: RecordUpdateArg[A]): SrcSpan =
  ## The location of this argument's label. For the label shorthand syntax
  ## this spans the whole `label:`, otherwise it is just the label itself.
  if self.usesLabelShorthand:
    self.location
  else:
    initSrcSpan(self.location.start, self.location.start + self.label.len)

func labelSyntax*[A](self: RecordUpdateArg[A]): LabelSyntax =
  if self.usesLabelShorthand: lsShorthand else: lsLonghand

func patternCount*[A, B](self: Clause[A, B]): int =
  1 + self.alternativePatterns.len

func location*[A](self: ClauseGuard[A]): SrcSpan =
  case self.kind
  of cgConstant: self.vConstant.location
  of cgBinaryOperator: self.vBinaryOperator.location
  of cgNot: self.vNot.location
  of cgVar: self.vVar.location
  of cgTupleIndex: self.vTupleIndex.location
  of cgModuleSelect: self.vModuleSelect.location
  of cgInvalid: self.vInvalid.location
  of cgBlock: self.vBlock.location
  of cgFieldAccess:
    self.vFieldAccess.container[].location.merge(self.vFieldAccess.labelLocation)

func binOpName*[A](self: ClauseGuard[A]): Option[BinOp] =
  case self.kind
  of cgBinaryOperator:
    some(self.vBinaryOperator.operator)
  of cgConstant, cgInvalid, cgVar, cgNot, cgTupleIndex, cgFieldAccess, cgModuleSelect,
      cgBlock:
    none(BinOp)

func precedence*[A](self: ClauseGuard[A]): uint8 =
  # Ensure that this matches the other precedence function for guards
  let name = self.binOpName
  if name.isSome:
    name.get.precedence
  else:
    high(uint8)

func precedence*(self: IntOperator): uint8 =
  case self
  of ioAdd, ioSubtract: 7
  of ioMultiply, ioDivide, ioRemainder: 8

func toBinOp*(self: IntOperator): BinOp =
  case self
  of ioAdd: boAddInt
  of ioSubtract: boSubInt
  of ioMultiply: boMultInt
  of ioDivide: boDivInt
  of ioRemainder: boRemainderInt

func location*[T](self: BitArraySize[T]): SrcSpan =
  case self.kind
  of bsInt: self.vInt.location
  of bsVariable: self.vVariable.location
  of bsBinaryOperator: self.vBinaryOperator.location
  of bsBlock: self.vBlock.location

func compileTimeNumber*[T](self: BitArraySize[T]): Option[BigInt] =
  case self.kind
  of bsInt:
    some(self.vInt.intValue)
  of bsBlock:
    self.vBlock.inner[].compileTimeNumber
  of bsVariable, bsBinaryOperator:
    none(BigInt)

func nonZeroCompileTimeNumber*[T](self: BitArraySize[T]): bool =
  let number = self.compileTimeNumber
  number.isSome and number.get != initBigInt(0)

func syntacticallyEq*[T](self, other: BitArraySize[T]): bool =
  case self.kind
  of bsInt:
    other.kind == bsInt and self.vInt.intValue == other.vInt.intValue
  of bsVariable:
    other.kind == bsVariable and self.vVariable.name == other.vVariable.name
  of bsBinaryOperator:
    other.kind == bsBinaryOperator and
      self.vBinaryOperator.operator == other.vBinaryOperator.operator and
      self.vBinaryOperator.left[].syntacticallyEq(other.vBinaryOperator.left[]) and
      self.vBinaryOperator.right[].syntacticallyEq(other.vBinaryOperator.right[])
  of bsBlock:
    other.kind == bsBlock and self.vBlock.inner[].syntacticallyEq(other.vBlock.inner[])

func name*(self: AssignName): string =
  case self.kind
  of anVariable: self.vVariable
  of anDiscard: self.vDiscard

func toArgNames*(self: AssignName, location: SrcSpan): ArgNames =
  case self.kind
  of anVariable:
    ArgNames(kind: agNamed, vNamed: ArgNamesNamed(name: self.vVariable, location: location))
  of anDiscard:
    ArgNames(
      kind: agDiscard, vDiscard: ArgNamesDiscard(name: self.vDiscard, location: location)
    )

func assignedName*(self: AssignName): Option[string] =
  case self.kind
  of anVariable:
    some(self.vVariable)
  of anDiscard:
    none(string)

func location*[A](self: Pattern[A]): SrcSpan =
  case self.kind
  of paAssign:
    initSrcSpan(self.vAssign.pattern[].location.start, self.vAssign.location.stop)
  of paInt: self.vInt.location
  of paVariable: self.vVariable.location
  of paList: self.vList.location
  of paFloat: self.vFloat.location
  of paDiscard: self.vDiscard.location
  of paString: self.vString.location
  of paTuple: self.vTuple.location
  of paConstructor: self.vConstructor.location
  of paStringPrefix: self.vStringPrefix.location
  of paBitArray: self.vBitArray.location
  of paInvalid: self.vInvalid.location
  of paBitArraySize: self.vBitArraySize.location

func isDiscard*[A](self: Pattern[A]): bool =
  ## Returns `true` if the pattern is `Discard`.
  self.kind == paDiscard

func isVariable*[A](self: Pattern[A]): bool =
  self.kind == paVariable

func isString*[A](self: Pattern[A]): bool =
  self.kind == paString

func isAssert*[Expression](self: AssignmentKind[Expression]): bool =
  ## Returns `true` if the assignment kind is `Assert`.
  case self.kind
  of akAssert: true
  of akLet, akGenerated: false

func isBig*(self: Endianness): bool =
  self == enBig

func valueUnwrappingAssign*[Type](
    self: BitArraySegment[Pattern[Type], Type]
): Pattern[Type] =
  ## Returns the value of the pattern unwrapping any assign pattern.
  case self.value[].kind
  of paAssign:
    self.value[].vAssign.pattern[]
  of paInt, paFloat, paString, paVariable, paBitArraySize, paDiscard, paList,
      paConstructor, paTuple, paBitArray, paStringPrefix, paInvalid:
    self.value[]

func hasOption[Value, Type](
    self: BitArraySegment[Value, Type], kind: BitArrayOptionKind
): bool =
  for option in self.options:
    if option.kind == kind:
      return true
  false

func hasNativeOption*[Value, Type](self: BitArraySegment[Value, Type]): bool =
  self.hasOption(baNative)

func hasUtf16CodepointOption*[Value, Type](self: BitArraySegment[Value, Type]): bool =
  self.hasOption(baUtf16Codepoint)

func hasUtf32CodepointOption*[Value, Type](self: BitArraySegment[Value, Type]): bool =
  self.hasOption(baUtf32Codepoint)

func hasUtf16Option*[Value, Type](self: BitArraySegment[Value, Type]): bool =
  self.hasOption(baUtf16)

func hasUtf32Option*[Value, Type](self: BitArraySegment[Value, Type]): bool =
  self.hasOption(baUtf32)

func endianness*[Value, Type](self: BitArraySegment[Value, Type]): Endianness =
  if self.hasOption(baLittle): enLittle else: enBig

func signed*[Value, Type](self: BitArraySegment[Value, Type]): bool =
  self.hasOption(baSigned)

func size*[Value, Type](self: BitArraySegment[Value, Type]): Option[ref Value] =
  for option in self.options:
    if option.kind == baSize:
      return some(option.vSize.value)
  none(ref Value)

func unit*[Value, Type](self: BitArraySegment[Value, Type]): uint8 =
  ## Returns the unit of `size` in the bit array segment. The `unit` option
  ## overrides the `bytes` option, so if a segment has both, the unit is what
  ## is specified in `unit`, not 8.
  var hasBytesOption = false

  for option in self.options:
    case option.kind
    of baUnit:
      return option.vUnit.value
    of baBytes:
      hasBytesOption = true
    of baInt, baFloat, baBits, baUtf8, baUtf16, baUtf32, baUtf8Codepoint,
        baUtf16Codepoint, baUtf32Codepoint, baSigned, baUnsigned, baBig, baLittle,
        baNative, baSize:
      discard

  if hasBytesOption: 8 else: 1

func hasBitsOption*[Value, Type](self: BitArraySegment[Value, Type]): bool =
  self.hasOption(baBits)

func hasBytesOption*[Value, Type](self: BitArraySegment[Value, Type]): bool =
  self.hasOption(baBytes)

func truncate*(literalValue: BigInt, segmentBits: int64): BigInt =
  ## As Björn said, when a value is smaller than the segment's size it will be
  ## truncated, only taking the first `n` bits:
  ##
  ## > It will be silently truncated. In general, when storing value an integer
  ## > `I` into a segment of size `N`, the actual value stored will be
  ## > `I band ((1 bsl N) - 1)`.
  ##
  ## <https://erlangforums.com/t/what-happens-when-a-bit-array-segment-size-is-smaller-than-its-value/4650/2?u=giacomocavalieri>
  ##
  ## Thank you Björn!
  literalValue and ((initBigInt(1) shl int(segmentBits)) - initBigInt(1))

func value*[A](self: BitArrayOption[A]): Option[ref A] =
  case self.kind
  of baSize:
    some(self.vSize.value)
  of baBytes, baInt, baFloat, baBits, baUtf8, baUtf16, baUtf32, baUtf8Codepoint,
      baUtf16Codepoint, baUtf32Codepoint, baSigned, baUnsigned, baBig, baLittle,
      baNative, baUnit:
    none(ref A)

func location*[A](self: BitArrayOption[A]): SrcSpan =
  case self.kind
  of baBytes: self.vBytes.location
  of baInt: self.vInt.location
  of baFloat: self.vFloat.location
  of baBits: self.vBits.location
  of baUtf8: self.vUtf8.location
  of baUtf16: self.vUtf16.location
  of baUtf32: self.vUtf32.location
  of baUtf8Codepoint: self.vUtf8Codepoint.location
  of baUtf16Codepoint: self.vUtf16Codepoint.location
  of baUtf32Codepoint: self.vUtf32Codepoint.location
  of baSigned: self.vSigned.location
  of baUnsigned: self.vUnsigned.location
  of baBig: self.vBig.location
  of baLittle: self.vLittle.location
  of baNative: self.vNative.location
  of baSize: self.vSize.location
  of baUnit: self.vUnit.location

func label*[A](self: BitArrayOption[A]): string =
  case self.kind
  of baBytes: "bytes"
  of baInt: "int"
  of baFloat: "float"
  of baBits: "bits"
  of baUtf8: "utf8"
  of baUtf16: "utf16"
  of baUtf32: "utf32"
  of baUtf8Codepoint: "utf8_codepoint"
  of baUtf16Codepoint: "utf16_codepoint"
  of baUtf32Codepoint: "utf32_codepoint"
  of baSigned: "signed"
  of baUnsigned: "unsigned"
  of baBig: "big"
  of baLittle: "little"
  of baNative: "native"
  of baSize: "size"
  of baUnit: "unit"

func isTypeOption*[A](self: BitArrayOption[A]): bool =
  case self.kind
  of baBytes, baInt, baFloat, baBits, baUtf8, baUtf16, baUtf32, baUtf8Codepoint,
      baUtf16Codepoint, baUtf32Codepoint:
    true
  of baSigned, baUnsigned, baBig, baLittle, baNative, baSize, baUnit:
    false

func hasTypeOption*[Value, Type](self: BitArraySegment[Value, Type]): bool =
  for option in self.options:
    if option.isTypeOption:
      return true
  false

func syntacticallyEq*[A](
    self, other: BitArrayOption[A], compareSizes: proc(a, b: A): bool {.noSideEffect.}
): bool =
  if self.kind != other.kind:
    return false
  case self.kind
  of baBytes, baInt, baFloat, baBits, baUtf8, baUtf16, baUtf32, baUtf8Codepoint,
      baUtf16Codepoint, baUtf32Codepoint, baSigned, baUnsigned, baBig, baLittle, baNative:
    true
  of baUnit:
    self.vUnit.value == other.vUnit.value
  of baSize:
    self.vSize.shortForm == other.vSize.shortForm and
      compareSizes(self.vSize.value[], other.vSize.value[])

func len*(self: GroupedDefinitions): int =
  self.functions.len + self.constants.len + self.imports.len + self.customTypes.len +
    self.typeAliases.len

func add(self: var GroupedDefinitions, statement: UntypedDefinition) =
  case statement.kind
  of dfImport: self.imports.add statement.vImport
  of dfFunction: self.functions.add statement.vFunction
  of dfTypeAlias: self.typeAliases.add statement.vTypeAlias
  of dfCustomType: self.customTypes.add statement.vCustomType
  of dfModuleConstant: self.constants.add statement.vModuleConstant

func initGroupedDefinitions*(
    definitions: openArray[UntypedDefinition]
): GroupedDefinitions =
  ## Upstream `GroupedDefinitions::new`.
  for definition in definitions:
    result.add definition

proc takeGroupedDefinitions*(self: var UntypedModule, target: Target): GroupedDefinitions =
  ## `GroupedDefinitions::new(module.into_iter_definitions(target))`: moves the
  ## definitions out of the module, as upstream does, instead of copying them.
  for targeted in self.definitions.mitems:
    if targeted.isFor(target):
      template d: untyped = targeted.definition
      case d.kind
      of dfImport: result.imports.add move d.vImport
      of dfFunction: result.functions.add move d.vFunction
      of dfTypeAlias: result.typeAliases.add move d.vTypeAlias
      of dfCustomType: result.customTypes.add move d.vCustomType
      of dfModuleConstant: result.constants.add move d.vModuleConstant
  self.definitions.setLen 0

func isExpression*[T, E](self: Statement[T, E]): bool =
  ## Returns `true` if the statement is `Expression`.
  self.kind == stExpression

func isUse*[T, E](self: Statement[T, E]): bool =
  self.kind == stUse

func location*(self: UntypedStatement): SrcSpan =
  case self.kind
  of stExpression:
    self.vExpression.location
  of stAssignment:
    self.vAssignment.location
  of stUse:
    self.vUse.location.merge(self.vUse.call[].location)
  of stAssert:
    self.vAssert.location

func startByteIndex*(self: UntypedStatement): int =
  case self.kind
  of stExpression:
    self.vExpression.startByteIndex
  of stAssignment:
    self.vAssignment.location.start
  of stUse:
    self.vUse.location.start
  of stAssert:
    self.vAssert.location.start

# ---------------------------------------------------------------------------
# The typed tree: what upstream implements for the `Typed*` types, in
# upstream order. Not here: `find_node` and `find_statement`, which wait for
# the language server (see `ast/typed.nim`), and `TypedModule`, which needs
# `type_::ModuleInterface` and is defined with it.
# ---------------------------------------------------------------------------

include ./typ/prelude_in_tree
include ./typ/in_tree_functions

template pairwiseAll*(xs, ys: untyped, predicate: untyped): bool =
  ## Checks that two sequences have the same number of items and that
  ## `predicate` holds for all pairs of items: inside it, `one` is the item of
  ## `xs` and `other` the item of `ys`. Upstream a function that takes a
  ## closure, in `ast/typed.rs`.
  block:
    let left {.cursor.} = xs
    let right {.cursor.} = ys
    var all = left.len == right.len
    if all:
      for index in 0 ..< left.len:
        template one(): untyped {.inject, used.} =
          left[index]

        template other(): untyped {.inject, used.} =
          right[index]

        if not predicate:
          all = false
          break
    all

template optionsAre(a, b: untyped, predicate: untyped): bool =
  ## Not upstream: its `match (a, b)` on two options, true when both are none,
  ## or both are some and `predicate` holds for `one` and `other`.
  block:
    let left {.cursor.} = a
    let right {.cursor.} = b
    var equal = left.isSome == right.isSome
    if equal and left.isSome:
      template one(): untyped {.inject, used.} =
        left.get

      template other(): untyped {.inject, used.} =
        right.get

      equal = predicate
    equal

# Defined in the two files included at the end.
func typ*(self: TypedConstant): Type
func definitionLocation*(self: TypedConstant): Option[DefinitionLocation]
func referencedVariables*(self: TypedConstant): HashSet[string]
func syntacticallyEq*(self, other: TypedConstant): bool
func isPrintln*(self: TypedExpr): bool
func location*(self: TypedExpr): SrcSpan
func typeDefiningLocation*(self: TypedExpr): SrcSpan
func definitionLocation*(self: TypedExpr): Option[DefinitionLocation]
func typ*(self: TypedExpr): Type
func isPureValueConstructor*(self: TypedExpr): bool
func lastLocation*(self: TypedExpr): SrcSpan
func syntacticallyEq*(self, other: TypedExpr): bool

func mainFunction*(self: TypedFunction): Option[TypedFunction] =
  if self.name.isSome and self.name.get[1] == "main":
    some(self)
  else:
    none(TypedFunction)

func isCaptureHole*(self: CallArg[TypedExpr]): bool =
  case self.value.kind
  of teVar:
    self.value.vVar.name == CAPTURE_VARIABLE
  of teInt, teFloat, teString, teBlock, tePipeline, teFn, teList, teCall, teBinOp, teCase,
      teRecordAccess, tePositionalAccess, teModuleSelect, teTuple, teTupleIndex, teTodo,
      tePanic, teEcho, teBitArray, teRecordUpdate, teNegateBool, teNegateInt, teInvalid:
    false

# -- Patterns ---------------------------------------------------------------

func syntacticallyEq*(self, other: TypedPattern): bool

func syntacticallyEq*(self, other: TypedPatternBitArraySegment): bool =
  self.value[].syntacticallyEq(other.value[]) and
    pairwiseAll(
      self.options,
      other.options,
      one.syntacticallyEq(
        other,
        proc(size, otherSize: TypedPattern): bool {.noSideEffect.} =
          size.syntacticallyEq(otherSize),
      ),
    )

func syntacticallyEq*(self, other: TypedPattern): bool =
  case self.kind
  of paInt:
    other.kind == paInt and self.vInt.intValue == other.vInt.intValue
  of paFloat:
    other.kind == paFloat and self.vFloat.floatValue == other.vFloat.floatValue
  of paString:
    other.kind == paString and self.vString.value == other.vString.value
  of paVariable:
    other.kind == paVariable and self.vVariable.name == other.vVariable.name
  of paBitArraySize:
    other.kind == paBitArraySize and
      self.vBitArraySize.syntacticallyEq(other.vBitArraySize)
  of paAssign:
    other.kind == paAssign and self.vAssign.name == other.vAssign.name and
      self.vAssign.pattern[].syntacticallyEq(other.vAssign.pattern[])
  of paDiscard:
    other.kind == paDiscard and self.vDiscard.name == other.vDiscard.name
  of paList:
    if other.kind != paList:
      return false
    let tailsAreEqual = optionsAre(
      self.vList.tail, other.vList.tail, one.pattern.syntacticallyEq(other.pattern)
    )
    tailsAreEqual and
      pairwiseAll(self.vList.elements, other.vList.elements, one.syntacticallyEq(other))
  of paConstructor:
    if other.kind != paConstructor:
      return false
    let modulesAreEqual = optionsAre(
      self.vConstructor.module, other.vConstructor.module, one[0] == other[0]
    )
    modulesAreEqual and self.vConstructor.name == other.vConstructor.name and
      pairwiseAll(
        self.vConstructor.arguments,
        other.vConstructor.arguments,
        one.label == other.label and one.value.syntacticallyEq(other.value),
      )
  of paTuple:
    other.kind == paTuple and
      pairwiseAll(self.vTuple.elements, other.vTuple.elements, one.syntacticallyEq(other))
  of paBitArray:
    other.kind == paBitArray and
      pairwiseAll(
        self.vBitArray.segments, other.vBitArray.segments, one.syntacticallyEq(other)
      )
  of paStringPrefix:
    if other.kind != paStringPrefix:
      return false
    let a = self.vStringPrefix
    let b = other.vStringPrefix
    let leftSideAssignmentsAreEqual =
      optionsAre(a.leftSideAssignment, b.leftSideAssignment, one.name == other.name)
    let rightSideAssignmentsAreEqual =
      a.rightSideAssignment.kind == b.rightSideAssignment.kind and
      a.rightSideAssignment.name == b.rightSideAssignment.name
    a.leftSideString == b.leftSideString and leftSideAssignmentsAreEqual and
      rightSideAssignmentsAreEqual
  of paInvalid:
    false

func variableName*(self: BoundVariable): string =
  ## Upstream `BoundVariable::name()`. Not `name` here: the field has that
  ## name, and in Nim `variable.name` is always the field.
  case self.name.kind
  of bvShorthandLabel: self.name.vShorthandLabel.name
  of bvListTail: self.name.vListTail.name
  of bvRegular: self.name.vRegular.name

func definitionLocation*(self: TypedPattern): Option[DefinitionLocation] =
  case self.kind
  of paInt, paFloat, paString, paVariable, paBitArraySize, paAssign, paDiscard, paList,
      paTuple, paBitArray, paStringPrefix, paInvalid:
    none(DefinitionLocation)
  of paConstructor:
    self.vConstructor.constructor.definitionLocation

func getDocumentation*(self: TypedPattern): Option[string] =
  case self.kind
  of paInt, paFloat, paString, paVariable, paBitArraySize, paAssign, paDiscard, paList,
      paTuple, paBitArray, paStringPrefix, paInvalid:
    none(string)
  of paConstructor:
    self.vConstructor.constructor.getDocumentation

func typ*(self: TypedPattern): Type =
  case self.kind
  of paInt:
    intType()
  of paFloat:
    floatType()
  of paString:
    stringType()
  of paBitArray:
    bitArrayType()
  of paStringPrefix:
    stringType()
  of paVariable:
    self.vVariable.typ
  of paList:
    self.vList.typ
  of paConstructor:
    self.vConstructor.typ
  of paInvalid:
    self.vInvalid.typ
  of paAssign:
    self.vAssign.pattern[].typ
  of paBitArraySize:
    # Bit array sizes should always be integers
    intType()
  of paDiscard:
    self.vDiscard.typ
  of paTuple:
    var elements: seq[Type]
    for element in self.vTuple.elements:
      elements.add element.typ
    tupleType(elements)

func unusedArguments*(self: TypedPattern): Option[PatternUnusedArguments] =
  if self.kind != paConstructor or self.vConstructor.spread.isNone:
    return none(PatternUnusedArguments)

  var unused: PatternUnusedArguments
  for argument in self.vConstructor.arguments:
    # We only want to display the arguments that were ignored using `..`.
    # Any argument ignored that way is marked as implicit, so if it is
    # not implicit we just ignore it.
    if not argument.isImplicit:
      continue
    let typ = argument.value.typ
    if argument.label.isSome:
      unused.labelled.add (argument.label.get, typ)
    else:
      unused.positional.add typ
  some(unused)

func alwaysMatches*(self: TypedPattern): bool =
  ## Whether the pattern always matches. For example, a tuple or simple
  ## variable assignment always match and can never fail.
  case self.kind
  of paVariable, paDiscard:
    true
  of paAssign:
    self.vAssign.pattern[].alwaysMatches
  of paTuple:
    for element in self.vTuple.elements:
      if not element.alwaysMatches:
        return false
    true
  of paInt, paFloat, paString, paBitArraySize, paList, paConstructor, paBitArray,
      paStringPrefix, paInvalid:
    false

func regular(name: string): BoundVariableName =
  BoundVariableName(kind: bvRegular, vRegular: BoundVariableNameRegular(name: name))

func collectBoundVariables(self: TypedPattern, variables: var seq[BoundVariable]) =
  case self.kind
  of paInt, paFloat, paString, paDiscard, paInvalid:
    discard
  of paVariable:
    variables.add BoundVariable(
      name: regular(self.vVariable.name),
      location: self.vVariable.location,
      typ: self.vVariable.typ,
    )
  of paBitArraySize:
    discard
  of paAssign:
    variables.add BoundVariable(
      name: regular(self.vAssign.name),
      location: self.vAssign.location,
      typ: self.vAssign.pattern[].typ,
    )
    self.vAssign.pattern[].collectBoundVariables(variables)
  of paList:
    for element in self.vList.elements:
      element.collectBoundVariables(variables)
    if self.vList.tail.isSome:
      let tail = self.vList.tail.get
      if tail.pattern.kind == paVariable:
        variables.add BoundVariable(
          name: BoundVariableName(
            kind: bvListTail,
            vListTail: BoundVariableNameListTail(
              name: tail.pattern.vVariable.name, tailLocation: tail.location
            ),
          ),
          location: tail.pattern.vVariable.location,
          typ: self.vList.typ,
        )
  of paConstructor:
    for argument in self.vConstructor.arguments:
      let name = argument.labelShorthandName
      if name.isSome:
        variables.add BoundVariable(
          name: BoundVariableName(
            kind: bvShorthandLabel,
            vShorthandLabel: BoundVariableNameShorthandLabel(name: name.get),
          ),
          location: argument.location,
          typ: argument.value.typ,
        )
      else:
        argument.value.collectBoundVariables(variables)
  of paTuple:
    for element in self.vTuple.elements:
      element.collectBoundVariables(variables)
  of paBitArray:
    for segment in self.vBitArray.segments:
      segment.value[].collectBoundVariables(variables)
  of paStringPrefix:
    if self.vStringPrefix.leftSideAssignment.isSome:
      let left = self.vStringPrefix.leftSideAssignment.get
      variables.add BoundVariable(
        name: regular(left.name),
        location: SrcSpan(start: left.nameStartPosition, stop: left.location.stop),
        typ: stringType(),
      )
    case self.vStringPrefix.rightSideAssignment.kind
    of anVariable:
      variables.add BoundVariable(
        name: regular(self.vStringPrefix.rightSideAssignment.vVariable),
        location: self.vStringPrefix.rightLocation,
        typ: stringType(),
      )
    of anDiscard:
      discard

func boundVariables*(self: TypedPattern): seq[BoundVariable] =
  self.collectBoundVariables(result)

# -- Clause guards ----------------------------------------------------------

func typ*(self: TypedClauseGuard): Type =
  case self.kind
  of cgVar:
    self.vVar.typ
  of cgTupleIndex:
    self.vTupleIndex.typ
  of cgFieldAccess:
    self.vFieldAccess.typ
  of cgModuleSelect:
    self.vModuleSelect.typ
  of cgConstant:
    self.vConstant.typ
  of cgBlock:
    self.vBlock.value[].typ
  of cgInvalid:
    self.vInvalid.typ
  of cgNot:
    boolType()
  of cgBinaryOperator:
    case self.vBinaryOperator.operator
    of boAddInt, boSubInt, boMultInt, boDivInt, boRemainderInt:
      intType()
    of boAddFloat, boSubFloat, boMultFloat, boDivFloat:
      floatType()
    of boConcatenate:
      stringType()
    of boOr, boAnd, boEq, boNotEq, boGtInt, boGtEqInt, boLtInt, boLtEqInt, boGtFloat,
        boGtEqFloat, boLtFloat, boLtEqFloat:
      boolType()

func referencedVariables*(self: TypedClauseGuard): HashSet[string] =
  case self.kind
  of cgVar:
    [self.vVar.name].toHashSet
  of cgBlock:
    self.vBlock.value[].referencedVariables
  of cgNot:
    self.vNot.expression[].referencedVariables
  of cgTupleIndex:
    self.vTupleIndex.tupl[].referencedVariables
  of cgFieldAccess:
    self.vFieldAccess.container[].referencedVariables
  of cgConstant:
    self.vConstant.referencedVariables
  of cgModuleSelect, cgInvalid:
    initHashSet[string]()
  of cgBinaryOperator:
    self.vBinaryOperator.left[].referencedVariables +
      self.vBinaryOperator.right[].referencedVariables

func syntacticallyEq*(self, other: TypedClauseGuard): bool =
  case self.kind
  of cgBlock:
    other.kind == cgBlock and self.vBlock.value[].syntacticallyEq(other.vBlock.value[])
  of cgBinaryOperator:
    other.kind == cgBinaryOperator and
      self.vBinaryOperator.left[].syntacticallyEq(other.vBinaryOperator.left[]) and
      self.vBinaryOperator.right[].syntacticallyEq(other.vBinaryOperator.right[])
  of cgNot:
    other.kind == cgNot and
      self.vNot.expression[].syntacticallyEq(other.vNot.expression[])
  of cgVar:
    other.kind == cgVar and self.vVar.name == other.vVar.name
  of cgTupleIndex:
    other.kind == cgTupleIndex and self.vTupleIndex.index == other.vTupleIndex.index and
      self.vTupleIndex.tupl[].syntacticallyEq(other.vTupleIndex.tupl[])
  of cgFieldAccess:
    other.kind == cgFieldAccess and self.vFieldAccess.label == other.vFieldAccess.label and
      self.vFieldAccess.container[].syntacticallyEq(other.vFieldAccess.container[])
  of cgModuleSelect:
    other.kind == cgModuleSelect and
      self.vModuleSelect.label == other.vModuleSelect.label and
      self.vModuleSelect.moduleAlias == other.vModuleSelect.moduleAlias
  of cgConstant:
    other.kind == cgConstant and self.vConstant.syntacticallyEq(other.vConstant)
  of cgInvalid:
    # An invalid guard is never the same as another one
    false

func definitionLocation*(self: TypedClauseGuard): Option[DefinitionLocation] =
  case self.kind
  of cgBlock, cgBinaryOperator, cgNot, cgTupleIndex, cgInvalid, cgFieldAccess:
    none(DefinitionLocation)
  of cgConstant:
    self.vConstant.definitionLocation
  of cgVar:
    some(DefinitionLocation(module: none(string), span: self.vVar.definitionLocation))
  of cgModuleSelect:
    some(
      DefinitionLocation(
        module: some(self.vModuleSelect.moduleName),
        span: self.vModuleSelect.definitionLocation,
      )
    )

# -- Clauses ----------------------------------------------------------------

func clauseLocation*(self: TypedClause): SrcSpan =
  ## Upstream `TypedClause::location()`: from the first pattern to the end of
  ## the body. Not `location` here: the field has that name, and in Nim
  ## `clause.location` is always the field.
  SrcSpan(
    start: (if self.pattern.len > 0: self.pattern[0].location.start else: 0),
    stop: self.then.location.stop,
  )

iterator patterns*(self: TypedClause): seq[TypedPattern] =
  ## Returns an iterator over all the patterns of a case clause.
  yield self.pattern
  for alternative in self.alternativePatterns:
    yield alternative

func patternLocation*(self: TypedClause): SrcSpan =
  let start = if self.pattern.len > 0: self.pattern[0].location.start else: 0
  let stop =
    if self.alternativePatterns.len > 0 and self.alternativePatterns[^1].len > 0:
      self.alternativePatterns[^1][^1].location.stop
    elif self.pattern.len > 0:
      self.pattern[^1].location.stop
    else:
      0
  SrcSpan(start: start, stop: stop)

func patternAndExpressionAreTheSame(pattern: TypedPattern, expression: TypedExpr): bool =
  ## Returns true if a pattern and an expression are the same: that is the expression
  ## would be building the exact matched value back.
  ## For example, if I had a branch like this:
  ##
  ## ```gleam
  ## [a, b, c] -> [a, b, c]
  ## ```
  ##
  ## The pattern and the expression would indeed be the same. However, if I had
  ## something like this:
  ##
  ## ```gleam
  ## [first, ..rest] -> [first]
  ## ```
  ##
  ## They wouldn't be the same! I'm not building back exactly the value the
  ## pattern can match on.
  if expression.kind == teBlock:
    # A pattern could be the same as a block if the block is wrapping just
    # a single expression that is the same as the pattern itself!
    # If the block has many statements then it can never be the same as a
    # pattern.
    let statements = expression.vBlock.statements
    if statements.len != 1:
      return false
    case statements[0].kind
    of stAssignment, stUse, stAssert:
      return false
    of stExpression:
      return patternAndExpressionAreTheSame(pattern, statements[0].vExpression)

  case pattern.kind
  of paVariable:
    # A pattern and an expression are the same if they're a simple variable
    # with exactly the same name: `x -> x`, `a -> a`
    expression.kind == teVar and pattern.vVariable.name == expression.vVar.name
  # Floats, Ints, and Strings are the same if they are exactly the same
  # literal.
  # `1 -> 1`
  # `1.1 -> 1.1`
  # `"wibble" -> "wibble"`
  of paFloat:
    expression.kind == teFloat and pattern.vFloat.floatValue == expression.vFloat.floatValue
  of paInt:
    expression.kind == teInt and pattern.vInt.intValue == expression.vInt.intValue
  of paString:
    expression.kind == teString and pattern.vString.value == expression.vString.value
  of paStringPrefix:
    # A string prefix is equivalent to building the string back:
    # `"wibble" <> wobble -> "wibble" <> wobble`
    # `"wibble" as a <> wobble -> a <> wobble`
    if expression.kind != teBinOp or expression.vBinOp.operator != boConcatenate:
      return false
    let prefix = pattern.vStringPrefix
    let left = expression.vBinOp.left[]
    let right = expression.vBinOp.right[]
    let leftSideMatches =
      if left.kind == teString:
        left.vString.value == prefix.leftSideString
      elif prefix.leftSideAssignment.isSome and left.kind == teVar:
        prefix.leftSideAssignment.get.name == left.vVar.name
      else:
        false
    let rightSideMatches =
      prefix.rightSideAssignment.kind == anVariable and right.kind == teVar and
      right.vVar.name == prefix.rightSideAssignment.vVariable
    leftSideMatches and rightSideMatches
  of paTuple:
    # Two tuples where each element is equivalent to the other:
    # `#(a, 1, "wibble") -> #(a, 1, "wibble")`
    # `#(a, b) -> #(a, b)`
    expression.kind == teTuple and
      pairwiseAll(
        pattern.vTuple.elements,
        expression.vTuple.elements,
        patternAndExpressionAreTheSame(one, other),
      )
  of paList:
    # Two lists are the same if each element is equivalent to the other:
    # `[] -> []`
    # `[a, b] -> [a, b]`
    # `[1, ..rest] -> [1, ..rest]`
    if expression.kind != teList:
      return false
    let tailsAreTheSame = optionsAre(
      pattern.vList.tail,
      expression.vList.tail,
      patternAndExpressionAreTheSame(one.pattern, other[]),
    )
    tailsAreTheSame and
      pairwiseAll(
        pattern.vList.elements,
        expression.vList.elements,
        patternAndExpressionAreTheSame(one, other),
      )
  of paConstructor:
    let fields = pattern.vConstructor
    if fields.constructor.kind != inKnown or fields.spread.isSome:
      return false
    let patternModule = fields.constructor.vKnown.module
    let patternName = fields.constructor.vKnown.name

    # The module and the name of the record an expression builds, if it is
    # a record constructor (regardless of qualification).
    func record(expression: TypedExpr): Option[(string, string)] =
      if expression.kind == teVar and expression.vVar.constructor.variant.kind == vcRecord:
        let record = expression.vVar.constructor.variant.vRecord
        some((record.module, record.name))
      elif expression.kind == teModuleSelect and
          expression.vModuleSelect.constructor.kind == mvRecord:
        some(
          (
            expression.vModuleSelect.moduleName,
            expression.vModuleSelect.constructor.vRecord.name,
          )
        )
      else:
        none((string, string))

    if expression.kind == teCall:
      # Two constructors are the same if the expression is building exactly
      # the same value being matched on (regardless of qualification).
      # `Ok(a) -> Ok(a)`
      # `Ok(1) -> Ok(1)`
      # `Wibble(a, b, c) -> Wibble(a, b, c)`
      # `Ok(a) -> gleam.Ok(a)`
      # `gleam.Ok(1) -> Ok(1)`
      let built = record(expression.vCall.fun[])
      built.isSome and patternModule == built.get[0] and patternName == built.get[1] and
        pairwiseAll(
          fields.arguments,
          expression.vCall.arguments,
          patternAndExpressionAreTheSame(one.value, other.value),
        )
    else:
      # A pattern for a constructor with no arguments:
      # `Nil -> Nil`
      # `gleam.Nil -> Nil`
      # `Nil -> gleam.Nil`
      # `Wibble -> Wibble`
      let built = record(expression)
      built.isSome and patternModule == built.get[0] and patternName == built.get[1] and
        fields.arguments.len == 0
  of paAssign:
    # An assignment is the same if the corresponding expression is a
    # variable with the same name, or if the inner pattern is the same:
    # `Ok(1) as a -> a`
    # `Ok(1) as a -> Ok(1)`
    if expression.kind == teVar:
      pattern.vAssign.name == expression.vVar.name
    else:
      patternAndExpressionAreTheSame(pattern.vAssign.pattern[], expression)
  of paBitArray, paBitArraySize:
    # Bit arrays are trickier as they can use existing variables in their
    # pattern and shadow existing variables so for now we just ignore
    # those.
    false
  of paDiscard, paInvalid:
    # A discard is never the same as an expression, same goes for an
    # invalid pattern: there's no way to check if it matches an expression!
    false

func returnedSubject*(self: TypedClause): Option[int] =
  ## If the branch is rebuilding exactly one of the matched subjects and
  ## returning it, this will return the index of that subject.
  ##
  ## For example:
  ## - `n -> n`, `1 -> 1`, `Ok(1) -> Ok(1)` all return `Some(0)`
  ## - `"a", n -> n`, `n, m if n == m -> a` all return `Some(1)`
  ## - `_ -> 1`, `Ok(1), _ -> Ok(2)` all return `None`
  # The pattern must not have any alternative patterns.
  if self.alternativePatterns.len > 0:
    return none(int)

  for position, pattern in self.pattern:
    if patternAndExpressionAreTheSame(pattern, self.then):
      return some(position)
  none(int)

func boundVariables*(self: TypedClause): seq[BoundVariable] =
  ## This returns the names of all the variables bound in this case clause.
  ## For example if we had `#(a, b) | c` this will return "a", "b", and "c".
  for patterns in self.patterns:
    for pattern in patterns:
      pattern.collectBoundVariables(result)

func syntacticallyEq*(self, other: TypedClause): bool =
  let patternsAreEqual =
    pairwiseAll(self.pattern, other.pattern, one.syntacticallyEq(other))

  var alternativesAreEqual =
    self.alternativePatterns.len == other.alternativePatterns.len
  if alternativesAreEqual:
    for index in 0 ..< self.alternativePatterns.len:
      if not pairwiseAll(
        self.alternativePatterns[index],
        other.alternativePatterns[index],
        one.syntacticallyEq(other),
      ):
        alternativesAreEqual = false
        break

  let guardsAreEqual = optionsAre(self.guard, other.guard, one.syntacticallyEq(other))

  patternsAreEqual and alternativesAreEqual and guardsAreEqual and
    self.then.syntacticallyEq(other.then)

# -- Bit array segments -----------------------------------------------------

func asIntLiteral*[A](self: Constant[A]): Option[BigInt] =
  ## Upstream `impl bit_array::GetLiteralValue for Constant<A>`, in
  ## `ast/constant.rs`.
  if self.kind == coInt:
    some(self.vInt.intValue)
  else:
    none(BigInt)

func asIntLiteral*(self: TypedPattern): Option[BigInt] =
  ## Upstream `impl GetLiteralValue for ast::TypedPattern`, in `bit_array.rs`.
  case self.kind
  of paInt:
    some(self.vInt.intValue)
  of paBitArraySize:
    if self.vBitArraySize.kind == bsInt:
      some(self.vBitArraySize.vInt.intValue)
    else:
      none(BigInt)
  of paFloat, paString, paVariable, paAssign, paDiscard, paList, paConstructor, paTuple,
      paBitArray, paStringPrefix, paInvalid:
    none(BigInt)

func asIntLiteral*(self: TypedExpr): Option[BigInt] =
  ## Upstream `impl bit_array::GetLiteralValue for TypedExpr`, in
  ## `ast/typed.rs`.
  if self.kind == teInt:
    some(self.vInt.intValue)
  else:
    none(BigInt)

func syntacticallyEq*(self, other: TypedExprBitArraySegment): bool =
  self.value[].syntacticallyEq(other.value[]) and
    pairwiseAll(
      self.options,
      other.options,
      one.syntacticallyEq(
        other,
        proc(size, otherSize: TypedExpr): bool {.noSideEffect.} =
          size.syntacticallyEq(otherSize),
      ),
    )

func bitsSize[TypedValue](self: BitArraySegment[TypedValue, Type]): Option[BigInt] =
  ## If the segment size is a compile-time known constant this returns the
  ## segment size in bits, taking the segment's unit into consideration!
  mixin asIntLiteral
  let segmentSize = self.size
  var size: BigInt
  if segmentSize.isNone:
    size = if self.typ.isInt: initBigInt(8) else: initBigInt(64)
  else:
    let literal = segmentSize.get[].asIntLiteral
    if literal.isNone:
      return none(BigInt)
    size = literal.get

  some(size * initBigInt(int(self.unit)))

func checkForTruncatedValue*[TypedValue](
    self: BitArraySegment[TypedValue, Type]
): Option[BitArraySegmentTruncation] =
  ## For a segment whose value is a `TypedExpr`, a `TypedConstant` or a
  ## `TypedPattern`: upstream, any value that has a type, a location and an
  ## int literal.
  mixin asIntLiteral, location
  # Both the size and the value must be two compile-time known constants.
  let bits = self.bitsSize
  if bits.isNone:
    return none(BitArraySegmentTruncation)
  let segmentBitsOption = toInt[int64](bits.get)
  if segmentBitsOption.isNone:
    return none(BitArraySegmentTruncation)
  let segmentBits = segmentBitsOption.get
  let literal = self.value[].asIntLiteral
  if literal.isNone:
    return none(BitArraySegmentTruncation)
  let literalValue = literal.get
  if segmentBits <= 0:
    return none(BitArraySegmentTruncation)

  let zero = initBigInt(0)
  let one = initBigInt(1)
  # The safe range, its end not included.
  var first, last: BigInt
  if literalValue == zero:
    return none(BitArraySegmentTruncation)
  elif literalValue < zero:
    first = -(one shl int(segmentBits - 1))
    last = (one shl int(segmentBits - 1)) - one
  else:
    first = zero
    last = one shl int(segmentBits)

  if not (first <= literalValue and literalValue < last):
    some(
      BitArraySegmentTruncation(
        truncatedValue: literalValue,
        truncatedInto: truncate(literalValue, segmentBits),
        valueLocation: self.value[].location,
        segmentBits: segmentBits,
      )
    )
  else:
    none(BitArraySegmentTruncation)

func syntacticallyEq*(self, other: TypedConstantBitArraySegment): bool =
  self.value[].syntacticallyEq(other.value[]) and
    pairwiseAll(
      self.options,
      other.options,
      one.syntacticallyEq(
        other,
        proc(size, otherSize: TypedConstant): bool {.noSideEffect.} =
          size.syntacticallyEq(otherSize),
      ),
    )

func referencedVariables(self: BitArrayOption[TypedConstant]): HashSet[string] =
  case self.kind
  of baBytes, baInt, baFloat, baBits, baUtf8, baUtf16, baUtf32, baUtf8Codepoint,
      baUtf16Codepoint, baUtf32Codepoint, baSigned, baUnsigned, baBig, baLittle, baUnit,
      baNative:
    initHashSet[string]()
  of baSize:
    self.vSize.value[].referencedVariables

# -- Statements -------------------------------------------------------------

func callbackArguments*(self: TypedUse): Option[seq[TypedArg]] =
  if self.call[].kind != teCall or self.call[].vCall.arguments.len == 0:
    return none(seq[TypedArg])
  let callback = self.call[].vCall.arguments[^1]
  if callback.value.kind != teFn:
    # The expression might be invalid so we have to return a None here
    return none(seq[TypedArg])
  some(callback.value.vFn.arguments)

func isPrintln*(self: TypedStatement): bool =
  case self.kind
  of stExpression: self.vExpression.isPrintln
  of stAssignment, stUse, stAssert: false

func location*(self: TypedStatement): SrcSpan =
  case self.kind
  of stExpression:
    self.vExpression.location
  of stAssignment:
    self.vAssignment.location
  of stUse:
    # A use statement covers the entire block: `use_.location` covers
    # just the use's first line and not what comes after it.
    self.vUse.location.merge(self.vUse.call[].location)
  of stAssert:
    self.vAssert.location

func lastLocation*(self: TypedStatement): SrcSpan =
  ## Returns the location of the last element of a statement. This means that
  ## if the statement is a use you'll get the location of the last item at
  ## the end of its block.
  case self.kind
  of stExpression: self.vExpression.lastLocation
  of stAssignment: self.vAssignment.value.lastLocation
  of stUse: self.vUse.call[].lastLocation
  of stAssert: self.vAssert.value.lastLocation

func typ*(self: TypedAssignment): Type =
  self.value.typ

func typ*(self: TypedPipelineAssignment): Type =
  self.value[].typ

func typ*(self: TypedStatement): Type =
  case self.kind
  of stExpression: self.vExpression.typ
  of stAssignment: self.vAssignment[].typ
  of stUse: self.vUse.call[].typ
  of stAssert: nilType()

func definitionLocation*(self: TypedStatement): Option[DefinitionLocation] =
  case self.kind
  of stExpression: self.vExpression.definitionLocation
  of stAssignment: none(DefinitionLocation)
  of stUse: self.vUse.call[].definitionLocation
  of stAssert: none(DefinitionLocation)

func typeDefiningLocation*(self: TypedStatement): SrcSpan =
  case self.kind
  of stExpression: self.vExpression.typeDefiningLocation
  of stAssignment: self.vAssignment.location
  of stUse: self.vUse.location
  of stAssert: self.vAssert.location

func isPureValueConstructor*(self: TypedStatement): bool =
  case self.kind
  of stExpression:
    self.vExpression.isPureValueConstructor
  of stAssignment:
    # A let assert is not considered a pure value constructor
    # as it could crash the program!
    not self.vAssignment.kind.isAssert and self.vAssignment.value.isPureValueConstructor
  of stUse:
    self.vUse.call[].isPureValueConstructor
  of stAssert:
    # Assert statements by definition are not pure
    false

func syntacticallyEq*(self, other: TypedStatement): bool =
  case self.kind
  of stExpression:
    other.kind == stExpression and self.vExpression.syntacticallyEq(other.vExpression)
  of stAssignment:
    other.kind == stAssignment and
      self.vAssignment.pattern.syntacticallyEq(other.vAssignment.pattern) and
      self.vAssignment.value.syntacticallyEq(other.vAssignment.value)
  of stUse:
    other.kind == stUse and self.vUse.call[].syntacticallyEq(other.vUse.call[])
  of stAssert:
    if other.kind != stAssert:
      return false
    let messagesAreEqual =
      optionsAre(self.vAssert.message, other.vAssert.message, one.syntacticallyEq(other))
    messagesAreEqual and self.vAssert.value.syntacticallyEq(other.vAssert.value)

include ./ast/constant_typed
include ./ast/typed_functions
