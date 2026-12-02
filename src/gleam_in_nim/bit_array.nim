## port-part-of: compiler-core/src/bit_array.rs
## (only `ErrorType` and `UnsupportedOption`, which the type checker's errors hold; the checks
## of segment options come with the inference of bit arrays)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/bit_array.rs.

import ./[build, rust_enum]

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

