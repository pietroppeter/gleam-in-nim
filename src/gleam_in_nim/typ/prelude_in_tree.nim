## port-part-of: compiler-core/src/type_/prelude.rs
## (the builders of the prelude types that the functions of the syntax tree call)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/type_/prelude.rs.

## The types of Gleam's prelude that the tree's own functions build: the type
## of `1` is `Int` whoever asks.
##
## This file is included by `ast.nim`, like `typ/in_tree.nim` and for the same
## reason (decision 0013). The rest of `prelude.rs` comes with the `types`
## step.
##
## The builders of a type with arguments (`listType`, `resultType`,
## `fnType`, `namedType`) and of the variables (`genericVar`, `unboundVar`,
## `linkType`) are here too, for `typ.nim`.
##
## Upstream these are `type_::int()`, `type_::bool()` and so on. `int`, `bool`,
## `float` and `string` are types in Nim, so every builder here ends with
## `Type`: `intType()`, `boolType()`.

const
  BIT_ARRAY = "BitArray"
  BOOL = "Bool"
  FLOAT = "Float"
  INT = "Int"
  LIST* = "List"
  NIL = "Nil"
  RESULT = "Result"
  STRING = "String"
  UTF_CODEPOINT = "UtfCodepoint"

  PRELUDE_PACKAGE_NAME* = ""
  PRELUDE_MODULE_NAME* = "gleam"

func isPreludeModule*(module: string): bool =
  module == PRELUDE_MODULE_NAME

func preludeType(name: string, inferredVariant = none(int), arguments: seq[Type] = @[]): Type =
  ## Not upstream: what its builders repeat.
  Type(
    kind: tpNamed,
    vNamed: TypeNamed(
      publicity: Publicity(kind: pbPublic),
      package: PRELUDE_PACKAGE_NAME,
      module: PRELUDE_MODULE_NAME,
      name: name,
      arguments: arguments,
      inferredVariant: inferredVariant,
    ),
  )

func intType*(): Type =
  preludeType(INT)

func floatType*(): Type =
  preludeType(FLOAT)

func boolWithVariant*(variant: Option[bool]): Type =
  let variant =
    if variant.isNone:
      none(int)
    elif variant.get:
      some(0)
    else:
      some(1)
  preludeType(BOOL, variant)

func boolType*(): Type =
  boolWithVariant(none(bool))

func stringType*(): Type =
  preludeType(STRING)

func nilType*(): Type =
  preludeType(NIL)

func tupleType*(elements: seq[Type]): Type =
  Type(kind: tpTuple, vTuple: TypeTuple(elements: elements))

func bitArrayType*(): Type =
  preludeType(BIT_ARRAY)

func listType*(t: Type): Type =
  ## Upstream `type_::list` and `Type::list`.
  preludeType(LIST, arguments = @[t])

func resultWithVariant*(a, e: Type, variantIndex: Option[int]): Type =
  preludeType(RESULT, variantIndex, @[a, e])

func resultType*(a, e: Type): Type =
  ## Upstream `type_::result`: `result` is Nim's return variable.
  resultWithVariant(a, e, none(int))

func fnType*(arguments: seq[Type], returns: Type): Type =
  ## Upstream `type_::fn_`.
  Type(kind: tpFn, vFn: TypeFn(arguments: arguments, returns: returns))

func namedType*(
    package, module, name: string, publicity: Publicity, arguments: seq[Type]
): Type =
  ## Upstream `type_::named`.
  Type(
    kind: tpNamed,
    vNamed: TypeNamed(
      publicity: publicity,
      package: package,
      module: module,
      name: name,
      arguments: arguments,
      inferredVariant: none(int),
    ),
  )

func utfCodepointType*(): Type =
  preludeType(UTF_CODEPOINT)

func varType(v: TypeVarObj): Type =
  ## Not upstream: a `Type::Var` around a new variable.
  let variable = TypeVar()
  variable[] = v
  Type(kind: tpVar, vVar: TypeVarFields(typ: variable))

func genericVar*(id: uint64): Type =
  varType(TypeVarObj(kind: tvGeneric, vGeneric: TypeVarGeneric(id: id)))

func unboundVar*(id: uint64): Type =
  varType(TypeVarObj(kind: tvUnbound, vUnbound: TypeVarUnbound(id: id)))

func linkType*(typ: Type): Type =
  ## Upstream `type_::link`, which only the tests use.
  varType(TypeVarObj(kind: tvLink, vLink: TypeVarLink(typ: typ)))
