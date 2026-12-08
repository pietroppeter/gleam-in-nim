## port-part-of: compiler-core/src/type_/prelude.rs
## (`PreludeType` and `build_prelude`; the builders of the types are in `typ/prelude_in_tree.nim`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/type_/prelude.rs.

## The prelude: the module `gleam` that every module sees without importing
## it, with `Int`, `Bool`, `List`, `Result` and the rest, and the values
## `True`, `False`, `Nil`, `Ok` and `Error`. It is built in code, not
## parsed from a source.

import std/[options, tables]
import ../[ast, build, src_span, typ, uid]
import ../hexpm/version
import ./module_interface

type PreludeType* = enum
  ptBitArray
  ptBool
  ptFloat
  ptInt
  ptList
  ptNil
  ptResult
  ptString
  ptUtfCodepoint

func name*(self: PreludeType): string =
  case self
  of ptBitArray: "BitArray"
  of ptBool: "Bool"
  of ptFloat: "Float"
  of ptInt: "Int"
  of ptList: "List"
  of ptNil: "Nil"
  of ptResult: "Result"
  of ptString: "String"
  of ptUtfCodepoint: "UtfCodepoint"

func preludeTypeConstructor(typ: Type, parameters: seq[Type] = @[]): TypeConstructor =
  ## Not upstream, which writes the same `TypeConstructor` nine times.
  TypeConstructor(
    origin: SrcSpan(),
    parameters: parameters,
    typ: typ,
    module: PRELUDE_MODULE_NAME,
    publicity: Publicity(kind: pbPublic),
    deprecation: Deprecation(kind: dpNotDeprecated),
    documentation: none(string),
  )

func value(variant: ValueConstructorVariant, typ: Type): ValueConstructor =
  ValueConstructor(
    publicity: Publicity(kind: pbPublic),
    deprecation: Deprecation(kind: dpNotDeprecated),
    variant: variant,
    typ: typ,
  )

func record(name: string, arity, variantsCount, variantIndex: int): ValueConstructorVariant =
  ValueConstructorVariant(kind: vcRecord, vRecord: ValueConstructorVariantRecord(
    documentation: none(string),
    module: PRELUDE_MODULE_NAME,
    name: name,
    fieldMap: none(FieldMap),
    arity: arity,
    location: SrcSpan(),
    variantsCount: variantsCount,
    variantIndex: variantIndex,
  ))

func variantConstructor(name: string, parameters: seq[TypeValueConstructorField] = @[]): TypeValueConstructor =
  TypeValueConstructor(
    name: name,
    parameters: parameters,
    documentation: none(string),
    deprecation: Deprecation(kind: dpNotDeprecated),
  )

func field(typ: Type): TypeValueConstructorField =
  TypeValueConstructorField(typ: typ, label: none(string), documentation: none(string))

proc buildPrelude*(ids: UniqueIdGenerator): ModuleInterface =
  var prelude = ModuleInterface(
    name: PRELUDE_MODULE_NAME,
    package: "",
    origin: orSrc,
    isInternal: false,
    # prelude doesn't have real src
    srcPath: "",
    # prelude doesn't have real line numbers
    lineNumbers: initLineNumbers(""),
    minimumRequiredVersion: Version.new(0, 1, 0),
    containsEcho: false,
  )

  for t in PreludeType:
    case t
    of ptBitArray:
      prelude.types[t.name] = preludeTypeConstructor(bitArrayType())

    of ptBool:
      prelude.typesValueConstructors[t.name] = TypeVariantConstructors(
        typeParametersIds: @[],
        variants: @[variantConstructor("True"), variantConstructor("False")],
        opaque: opNotOpaque,
      )
      prelude.values["True"] = value(record("True", 0, 2, 0), boolWithVariant(some(true)))
      prelude.values["False"] = value(record("False", 0, 2, 1), boolWithVariant(some(false)))
      prelude.types[t.name] = preludeTypeConstructor(boolType())

    of ptFloat:
      prelude.types[t.name] = preludeTypeConstructor(floatType())

    of ptInt:
      prelude.types[t.name] = preludeTypeConstructor(intType())

    of ptList:
      let listParameter = genericVar(ids.next())
      prelude.types[t.name] = preludeTypeConstructor(listType(listParameter), @[listParameter])

    of ptNil:
      prelude.values[t.name] = value(record(t.name, 0, 1, 0), nilType())
      prelude.types[t.name] = preludeTypeConstructor(nilType())
      prelude.typesValueConstructors[t.name] = TypeVariantConstructors(
        typeParametersIds: @[],
        variants: @[variantConstructor("Nil")],
        opaque: opNotOpaque,
      )

    of ptResult:
      let resultValueId = ids.next()
      let resultErrorId = ids.next()
      let resultValue = genericVar(resultValueId)
      let resultError = genericVar(resultErrorId)
      prelude.types[t.name] = preludeTypeConstructor(
        resultType(resultValue, resultError), @[resultValue, resultError])
      prelude.typesValueConstructors[t.name] = TypeVariantConstructors(
        typeParametersIds: @[resultValueId, resultErrorId],
        variants: @[
          variantConstructor("Ok", @[field(resultValue)]),
          variantConstructor("Error", @[field(resultError)]),
        ],
        opaque: opNotOpaque,
      )
      block:
        let ok = genericVar(ids.next())
        let error = genericVar(ids.next())
        prelude.values["Ok"] = value(record("Ok", 1, 2, 0),
          fnType(@[ok], resultWithVariant(ok, error, some(0))))
      block:
        let ok = genericVar(ids.next())
        let error = genericVar(ids.next())
        prelude.values["Error"] = value(record("Error", 1, 2, 1),
          fnType(@[error], resultWithVariant(ok, error, some(1))))

    of ptString:
      prelude.types[t.name] = preludeTypeConstructor(stringType())

    of ptUtfCodepoint:
      prelude.types[t.name] = preludeTypeConstructor(utfCodepointType())
      prelude.typesValueConstructors[t.name] = TypeVariantConstructors(
        typeParametersIds: @[], variants: @[], opaque: opNotOpaque)

  prelude
