## port-of: compiler-core/src/bit_array.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/bit_array.rs.

## The checks of the options of a bit array segment (`<<x:int-size(8)-big>>`),
## and the type they give the segment's value.
##
## Upstream's functions return `Result<Arc<Type>, Error>`; here they raise
## `BitArrayFailure`, which carries the same `location` and `error`.

import std/options
import pkg/bigints
import ./[ast, build, rust_enum, src_span]

type
  ErrorTypeKind* = enum
    baeConflictingEndiannessOptions
    baeConflictingSignednessOptions
    baeConflictingSizeOptions
    baeConflictingTypeOptions
    baeConflictingUnitOptions
    baeFloatWithSize
    baeInvalidEndianness
    baeOptionNotAllowedInValue
    baeSegmentMustHaveSize
    baeSignednessUsedOnNonInt
    baeTypeDoesNotAllowSize
    baeTypeDoesNotAllowUnit
    baeUnitMustHaveSize
    baeVariableUtfSegmentInPattern
    baeConstantSizeNotPositive
    baeOptionNotSupportedForTarget

  ErrorTypeConflictingEndiannessOptions* = object of StructVariant
    existingEndianness*: string

  ErrorTypeConflictingSignednessOptions* = object of StructVariant
    existingSigned*: string

  ErrorTypeConflictingTypeOptions* = object of StructVariant
    existingType*: string

  ErrorTypeSignednessUsedOnNonInt* = object of StructVariant
    typ*: string

  ErrorTypeTypeDoesNotAllowSize* = object of StructVariant
    typ*: string

  ErrorTypeTypeDoesNotAllowUnit* = object of StructVariant
    typ*: string

  ErrorTypeOptionNotSupportedForTarget* = object of StructVariant
    target*: Target
    option*: UnsupportedOption

  ErrorType* = object
    case kind*: ErrorTypeKind
    of baeConflictingEndiannessOptions:
      vConflictingEndiannessOptions*: ErrorTypeConflictingEndiannessOptions
    of baeConflictingSignednessOptions:
      vConflictingSignednessOptions*: ErrorTypeConflictingSignednessOptions
    of baeConflictingSizeOptions:
      discard
    of baeConflictingTypeOptions:
      vConflictingTypeOptions*: ErrorTypeConflictingTypeOptions
    of baeConflictingUnitOptions:
      discard
    of baeFloatWithSize:
      discard
    of baeInvalidEndianness:
      discard
    of baeOptionNotAllowedInValue:
      discard
    of baeSegmentMustHaveSize:
      discard
    of baeSignednessUsedOnNonInt:
      vSignednessUsedOnNonInt*: ErrorTypeSignednessUsedOnNonInt
    of baeTypeDoesNotAllowSize:
      vTypeDoesNotAllowSize*: ErrorTypeTypeDoesNotAllowSize
    of baeTypeDoesNotAllowUnit:
      vTypeDoesNotAllowUnit*: ErrorTypeTypeDoesNotAllowUnit
    of baeUnitMustHaveSize:
      discard
    of baeVariableUtfSegmentInPattern:
      discard
    of baeConstantSizeNotPositive:
      discard
    of baeOptionNotSupportedForTarget:
      vOptionNotSupportedForTarget*: ErrorTypeOptionNotSupportedForTarget

  UnsupportedOption* = enum
    usoUtfCodepointPattern
    usoNativeEndianness

  BitArrayFailure* = object of CatchableError
    ## Upstream's `bit_array::Error`.
    location*: SrcSpan
    error*: ErrorType

  TypeOptionsMode = enum
    ## Whether we're typing options for a bit array segment that's part of a pattern
    ## or an expression.
    tomExpression
    tomPattern

  SegmentOptionCategories[T] = object
    typ: Option[BitArrayOption[T]]
    signed: Option[BitArrayOption[T]]
    endian: Option[BitArrayOption[T]]
    unit: Option[BitArrayOption[T]]
    size: Option[BitArrayOption[T]]

proc err(error: ErrorType, location: SrcSpan) {.noreturn.} =
  var failure = newException(BitArrayFailure, "bit array segment error")
  failure.location = location
  failure.error = error
  raise failure

func segmentType[T](self: SegmentOptionCategories[T]): Type =
  let kind = if self.typ.isSome: self.typ.get.kind else: baInt
  case kind
  of baInt: intType()
  of baFloat: floatType()
  of baUtf8, baUtf16, baUtf32: stringType()
  of baBytes, baBits: bitArrayType()
  of baUtf8Codepoint, baUtf16Codepoint, baUtf32Codepoint: utfCodepointType()
  of baSigned, baUnsigned, baBig, baLittle, baNative, baSize, baUnit:
    raiseAssert "Tried to type a non type kind BitArray option."

func isUnicode[T](opt: BitArrayOption[T]): bool =
  opt.kind in {baUtf8, baUtf16, baUtf32, baUtf8Codepoint, baUtf16Codepoint, baUtf32Codepoint}

proc typeOptions[T](
    inputOptions: openArray[BitArrayOption[T]],
    mode: TypeOptionsMode,
    mustHaveSize: bool,
    target: Target,
): Type =
  var categories = SegmentOptionCategories[T]()
  # Basic category checking
  for option in inputOptions:
    case option.kind
    of baUtf8Codepoint, baUtf16Codepoint, baUtf32Codepoint, baBytes, baInt, baFloat, baBits,
        baUtf8, baUtf16, baUtf32:
      if option.kind in {baUtf8Codepoint, baUtf16Codepoint, baUtf32Codepoint} and
          mode == tomPattern and target == tgJavaScript:
        err(variant(ErrorType, bae, OptionNotSupportedForTarget,
          target = target, option = usoUtfCodepointPattern), option.location)
      if categories.typ.isSome:
        err(variant(ErrorType, bae, ConflictingTypeOptions,
          existingType = categories.typ.get.label), option.location)
      categories.typ = some(option)

    of baSigned, baUnsigned:
      if categories.signed.isSome:
        err(variant(ErrorType, bae, ConflictingSignednessOptions,
          existingSigned = categories.signed.get.label), option.location)
      categories.signed = some(option)

    of baBig, baLittle, baNative:
      if option.kind == baNative and target == tgJavaScript:
        err(variant(ErrorType, bae, OptionNotSupportedForTarget,
          target = target, option = usoNativeEndianness), option.location)
      if categories.endian.isSome:
        err(variant(ErrorType, bae, ConflictingEndiannessOptions,
          existingEndianness = categories.endian.get.label), option.location)
      categories.endian = some(option)

    of baSize:
      if categories.size.isSome:
        err(ErrorType(kind: baeConflictingSizeOptions), option.location)
      categories.size = some(option)

    of baUnit:
      if categories.unit.isSome:
        err(ErrorType(kind: baeConflictingUnitOptions), option.location)
      categories.unit = some(option)

  # Some options are not allowed in value mode
  if mode == tomExpression:
    if categories.signed.isSome:
      err(ErrorType(kind: baeOptionNotAllowedInValue), categories.signed.get.location)
    if categories.typ.isSome and categories.typ.get.kind == baBytes:
      err(ErrorType(kind: baeOptionNotAllowedInValue), categories.typ.get.location)

  # All but the last segment in a pattern must have an exact size
  if mustHaveSize and categories.typ.isSome and categories.typ.get.kind in {baBytes, baBits} and
      categories.size.isNone:
    err(ErrorType(kind: baeSegmentMustHaveSize), categories.typ.get.location)

  # Endianness is only valid for int, utf16, utf16_codepoint, utf32,
  # utf32_codepoint and float
  if categories.typ.isNone or categories.typ.get.kind in
      {baInt, baUtf16, baUtf32, baUtf16Codepoint, baUtf32Codepoint, baFloat}:
    discard
  elif categories.endian.isSome:
    err(ErrorType(kind: baeInvalidEndianness), categories.endian.get.location)

  # signed and unsigned can only be used with int types
  if categories.typ.isNone or categories.typ.get.kind == baInt:
    discard
  elif categories.signed.isSome:
    err(variant(ErrorType, bae, SignednessUsedOnNonInt, typ = categories.typ.get.label),
      categories.signed.get.location)

  # utf8, utf16, utf32 exclude unit and size
  if categories.typ.isSome and categories.unit.isSome and categories.typ.get.isUnicode:
    err(variant(ErrorType, bae, TypeDoesNotAllowUnit, typ = categories.typ.get.label),
      categories.unit.get.location)
  if categories.typ.isSome and categories.size.isSome and categories.typ.get.isUnicode:
    err(variant(ErrorType, bae, TypeDoesNotAllowSize, typ = categories.typ.get.label),
      categories.size.get.location)

  # if unit specified, size must be specified
  if categories.unit.isSome and categories.size.isNone:
    err(ErrorType(kind: baeUnitMustHaveSize), categories.unit.get.location)

  # float only 16/32/64
  if categories.typ.isSome and categories.typ.get.kind == baFloat and categories.size.isSome:
    let size = categories.size.get
    let value = size.value
    if value.isSome:
      let literal = value.get[].asIntLiteral
      if literal.isSome and literal.get notin [16.initBigInt, 32.initBigInt, 64.initBigInt]:
        err(ErrorType(kind: baeFloatWithSize), size.location)

  # Segment patterns with a zero or negative constant size must be rejected,
  # we know they will never match!
  # A negative size is still allowed in expressions as it will just result
  # in an empty segment.
  if categories.size.isSome and mode == tomPattern:
    let size = categories.size.get
    let literal = size.vSize.value[].asIntLiteral
    if literal.isSome and literal.get <= 0.initBigInt:
      err(ErrorType(kind: baeConstantSizeNotPositive), size.location)

  categories.segmentType

proc typeOptionsForValue*[T](inputOptions: openArray[BitArrayOption[T]], target: Target): Type =
  ## Raises `BitArrayFailure`.
  typeOptions(inputOptions, tomExpression, false, target)

proc typeOptionsForPattern*[T](
    inputOptions: openArray[BitArrayOption[T]], mustHaveSize: bool, target: Target
): Type =
  ## Raises `BitArrayFailure`.
  typeOptions(inputOptions, tomPattern, mustHaveSize, target)

func withTypedSize*[U, T](option: BitArrayOption[U], value: Option[T]): BitArrayOption[T] =
  ## The option with its typed value: the part of upstream's
  ## `infer_bit_array_option` (in `analyse.rs`) that only rebuilds the option.
  ## The caller types the value of a `size` option against `Int` first, and
  ## passes it here; every other option carries no value.
  case option.kind
  of baSize:
    var typed = new T
    typed[] = value.get
    BitArrayOption[T](kind: baSize, vSize: BitArrayOptionSize[T](
      location: option.vSize.location, shortForm: option.vSize.shortForm, value: typed))
  of baUnit: BitArrayOption[T](kind: baUnit, vUnit: option.vUnit)
  of baBytes: BitArrayOption[T](kind: baBytes, vBytes: option.vBytes)
  of baInt: BitArrayOption[T](kind: baInt, vInt: option.vInt)
  of baFloat: BitArrayOption[T](kind: baFloat, vFloat: option.vFloat)
  of baBits: BitArrayOption[T](kind: baBits, vBits: option.vBits)
  of baUtf8: BitArrayOption[T](kind: baUtf8, vUtf8: option.vUtf8)
  of baUtf16: BitArrayOption[T](kind: baUtf16, vUtf16: option.vUtf16)
  of baUtf32: BitArrayOption[T](kind: baUtf32, vUtf32: option.vUtf32)
  of baUtf8Codepoint: BitArrayOption[T](kind: baUtf8Codepoint, vUtf8Codepoint: option.vUtf8Codepoint)
  of baUtf16Codepoint: BitArrayOption[T](kind: baUtf16Codepoint, vUtf16Codepoint: option.vUtf16Codepoint)
  of baUtf32Codepoint: BitArrayOption[T](kind: baUtf32Codepoint, vUtf32Codepoint: option.vUtf32Codepoint)
  of baSigned: BitArrayOption[T](kind: baSigned, vSigned: option.vSigned)
  of baUnsigned: BitArrayOption[T](kind: baUnsigned, vUnsigned: option.vUnsigned)
  of baBig: BitArrayOption[T](kind: baBig, vBig: option.vBig)
  of baLittle: BitArrayOption[T](kind: baLittle, vLittle: option.vLittle)
  of baNative: BitArrayOption[T](kind: baNative, vNative: option.vNative)
