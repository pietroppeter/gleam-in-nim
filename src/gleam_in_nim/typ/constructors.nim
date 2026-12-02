## port-part-of: compiler-core/src/type_.rs
## (the constructors of a custom type, data only)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2018 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/type_.rs.

## What the environment knows about the variants of a custom type. The case
## compiler asks for them (`get_constructors_for_type`) to know which variants
## a `case` must cover. Data only: `TypeVariantConstructors::new` needs the
## hydrator, and comes with the `types` step, which owns this file.

import std/options
import ../ast

type
  Opaque* = enum
    opOpaque
    opNotOpaque

  TypeValueConstructorField* = object
    typ*: Type ## This type of this parameter
    label*: Option[string]
    documentation*: Option[string]

  TypeValueConstructor* = object
    name*: string
    parameters*: seq[TypeValueConstructorField]
    documentation*: Option[string]
    deprecation*: Deprecation

  TypeVariantConstructors* = object
    ## Information on the constructors of a custom type.
    typeParametersIds*: seq[uint64]
      ## The id of the generic type variables of the generic version of the type that these
      ## constructors belong to.
      ## For example, if we have this type:
      ##
      ## ```gleam
      ## pub type Option(a) {
      ##   Some(a)
      ##   None
      ## }
      ## ```
      ##
      ## and `a` is a Generic type variable with id 1, then this field will be `[1]`.
    opaque*: Opaque
    variants*: seq[TypeValueConstructor]
