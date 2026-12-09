# SPDX-License-Identifier: Apache-2.0

## How a Rust enum with data, and a `Box`, are written in this port.
## Not a port of an upstream file: it is the support for a rule of the porting
## guide (decision 0010).
##
## A Rust enum whose variants carry data is a Nim object with a `kind` and one
## field per variant:
##
## ```rust
## pub enum AssignName { Variable(EcoString), Discard(EcoString) }
## pub enum TodoKind { Keyword, EmptyFunction { function_location: SrcSpan } }
## ```
##
## ```nim
## AssignName* = object
##   case kind*: AssignNameKind
##   of anVariable: vVariable*: string
##   of anDiscard: vDiscard*: string
##
## TodoKindEmptyFunction* = object of StructVariant
##   functionLocation*: SrcSpan
## TodoKind* = object
##   case kind*: TodoKindKind
##   of tkKeyword: discard
##   of tkEmptyFunction: vEmptyFunction*: TodoKindEmptyFunction
## ```
##
## - The values of the `kind` enum are a short prefix and the Rust variant's
##   name. The field of a variant is `v` and the variant's name: never a
##   keyword, never the same name in two branches (which Nim forbids).
## - A tuple variant (`Variable(EcoString)`) holds its value directly.
## - A struct variant (`EmptyFunction { .. }`) holds an object with the fields,
##   in upstream order, named after the enum and the variant. That object
##   inherits from `StructVariant`, so generic code (the printer that writes a
##   tree the way Rust's `{:#?}` does) can tell `Int { .. }` from
##   `Function(Function { .. })`.

import std/hashes
export hashes

# `xs[^1]` on a `seq` that is not `var` is system's `[](openArray, BackwardsIndex)`,
# which returns `T`: a copy of the whole element (a statement, a clause, a
# constructor), for each read of `xs[^1].location`. These two, more specific
# than system's (a `seq` beats an `openArray`), return a borrow instead, as
# `xs[xs.high]` does. Every module that imports this one (through `ast`) gets them.
proc `[]`*[T](s: seq[T]; i: BackwardsIndex): lent T {.inline.} =
  s[s.len - int(i)]

proc `[]`*[T](s: var seq[T]; i: BackwardsIndex): var T {.inline.} =
  s[s.len - int(i)]

type
  StructVariant* {.inheritable, pure.} = object
    ## The marker of the object that holds the fields of a struct variant.

  Unit* = object
    ## Rust's `()`: the type of the `type_` fields of a tree that has no types
    ## yet.

func box*[T](value: sink T): ref T =
  ## Rust's `Box::new`. A `Box<T>` is a `ref T` here.
  new result
  result[] = value

func derivedEq*[T: object](a, b: T): bool =
  ## Rust's `#[derive(PartialEq)]` for an object of this shape: the same
  ## `kind`, then every field of the active variant equal. Nim's own `==`
  ## does not compare objects with a `case`, so a type that upstream derives
  ## `PartialEq` for says `proc `==`(a, b: T): bool = derivedEq(a, b)`.
  when compiles(a.kind):
    if a.kind != b.kind: return false
  for name, valueA in fieldPairs(a):
    for otherName, valueB in fieldPairs(b):
      when name == otherName:
        if valueA != valueB: return false
  true
func derivedHash*[T: object](self: T): Hash =
  ## Rust's `#[derive(Hash)]`, the same way: every field of the active variant.
  var h: Hash = 0
  for name, value in fieldPairs(self):
    h = h !& hash(value)
  !$h

import std/macros

macro variant*(T, prefix, name: untyped, fields: varargs[untyped]): untyped =
  ## Builds a value of a struct variant, the way Rust writes `T::Name { .. }`:
  ##
  ## ```nim
  ## variant(Error, er, EchoWithNoFollowingExpression, location = location)
  ## # Error(kind: erEchoWithNoFollowingExpression,
  ## #   vEchoWithNoFollowingExpression: ErrorEchoWithNoFollowingExpression(location: location))
  ## ```
  ##
  ## A tuple variant takes its value as the only, unnamed, argument:
  ## `variant(AssignName, an, Variable, name)`. A variant without data takes
  ## none: `variant(AssignmentKind[TypedExpr], ak, Let)`.
  let enumName = name.strVal
  let kindIdent = ident(prefix.strVal & enumName)
  let fieldIdent = ident("v" & enumName)
  result = nnkObjConstr.newTree(T, nnkExprColonExpr.newTree(ident"kind", kindIdent))
  if fields.len == 0:
    return
  if fields.len == 1 and fields[0].kind != nnkExprEqExpr:
    result.add nnkExprColonExpr.newTree(fieldIdent, fields[0])
    return
  # The payload's type: the enum's name (without generic arguments) and the
  # variant's, with the enum's generic arguments.
  var payloadType: NimNode
  if T.kind == nnkBracketExpr:
    payloadType = nnkBracketExpr.newTree(ident(T[0].strVal & enumName))
    for i in 1 ..< T.len:
      payloadType.add T[i]
  else:
    payloadType = ident(T.strVal & enumName)
  let payload = nnkObjConstr.newTree(payloadType)
  for f in fields:
    f.expectKind nnkExprEqExpr
    payload.add nnkExprColonExpr.newTree(f[0], f[1])
  result.add nnkExprColonExpr.newTree(fieldIdent, payload)
