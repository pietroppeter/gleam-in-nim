## port-part-of: compiler-core/src/type_/fields.rs
## (the type of `type_/fields.rs` that the syntax tree holds)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/type_/fields.rs.

## `FieldMap`, which the syntax tree holds. Included by `ast.nim` (decision
## 0013), so `ast` exports it; its functions, which raise the type checker's
## errors, are in `typ/fields.nim`.

type FieldMap* = object
  arity*: int ## Number of accepted arguments, including unlabelled fields.
  fields*: Table[string, int] ## Map of labels to argument indices
