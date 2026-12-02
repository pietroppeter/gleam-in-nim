## port-part-of: compiler-core/src/type_/environment.rs
## (only a part of that file is ported so far: when the rest is, this becomes `port-of` with a `port-status`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/type_/environment.rs.

## The environment of the type checker, and unification.
##
## Ported so far: `unify`, and `unify_unbound_type` of `type_.rs`, which only
## `unify` calls. Upstream's `Result<(), UnifyError>` is `Option[UnifyError]`:
## `none` is `Ok(())` (as in `typ/error.nim`).
##
## How `unify` differs from the Rust:
##
## - `t1 == t2` is `equals` (upstream's derived `PartialEq`), not Nim's `==`.
## - Upstream holds a `RefCell` borrow of the right hand side's link while it
##   unifies through it, and later tries `try_borrow_mut` on a link to shorten
##   it: that fails, and the link stays long, when the cell is one of those
##   still borrowed. Nim has no borrows, so `unify` keeps the list of the cells
##   that upstream would hold borrowed (`held`) and skips the shortening for
##   them, as upstream does.

import std/options
import ../typ
import ./error

proc unifyUnboundType*(typ: Type, ownId: uint64): Option[UnifyError] =
  ## This function makes sure that the type variable being unified
  ## doesn't occur within the type it is being unified with. This
  ## prevents the algorithm from inferring recursive types, which
  ## could cause naively-implemented type checking to diverge.
  ## While traversing the type tree.
  if typ.kind == tpVar:
    let variable = typ.vVar.typ
    return
      case variable.kind
      of tvLink:
        unifyUnboundType(variable.vLink.typ, ownId)
      of tvUnbound:
        if variable.vUnbound.id == ownId:
          some(UnifyError(kind: uniRecursiveType))
        else:
          none(UnifyError)
      of tvGeneric:
        none(UnifyError)

  case typ.kind
  of tpNamed:
    for argument in typ.vNamed.arguments:
      let error = unifyUnboundType(argument, ownId)
      if error.isSome: return error
    none(UnifyError)
  of tpFn:
    for argument in typ.vFn.arguments:
      let error = unifyUnboundType(argument, ownId)
      if error.isSome: return error
    unifyUnboundType(typ.vFn.returns, ownId)
  of tpTuple:
    for element in typ.vTuple.elements:
      let error = unifyUnboundType(element, ownId)
      if error.isSome: return error
    none(UnifyError)
  of tpVar:
    raiseAssert "unreachable"

func couldNotUnify(expected, given: Type): UnifyError =
  UnifyError(
    kind: uniCouldNotUnify,
    vCouldNotUnify: UnifyErrorCouldNotUnify(
      expected: expected, given: given, situation: none(UnifyErrorSituation)
    ),
  )

func isHeld(held: seq[TypeVar], cell: TypeVar): bool =
  for h in held:
    if h == cell: # the same cell: `==` on a `ref`
      return true
  false

proc unify(t1, t2: Type, held: var seq[TypeVar]): Option[UnifyError] =
  if t1.equals(t2):
    return none(UnifyError)

  # Collapse right hand side type links. Left hand side will be collapsed in the next block.
  if t2.kind == tpVar and t2.vVar.typ.kind == tvLink:
    # Upstream holds this cell borrowed until the call returns.
    held.add t2.vVar.typ
    result = unify(t1, t2.vVar.typ.vLink.typ, held)
    discard held.pop()
    return

  if t1.kind == tpVar:
    let cell = t1.vVar.typ
    case cell.kind
    of tvLink:
      let t = cell.vLink.typ
      let error = unify(t, t2, held)
      if error.isSome:
        return error
      # Note that the cell is always a Link in this branch.
      # unify may replace t's inner value with another link
      # (See the tvUnbound branch just below)
      # This can cause the compiler to build up an ever-growing chain of links.
      # Therefore, we try to collapse the links. However, the cell
      # may already be borrowed by collapsing the links in t2 at the start
      # of the function, in which case accept the extra link.
      if not held.isHeld(cell):
        cell[] = TypeVarObj(kind: tvLink, vLink: TypeVarLink(typ: collapseLinks(t)))
      return none(UnifyError)
    of tvUnbound:
      let error = unifyUnboundType(t2, cell.vUnbound.id)
      if error.isSome:
        return error
      var t2 = t2
      t2.generaliseCustomTypeVariant()
      cell[] = TypeVarObj(kind: tvLink, vLink: TypeVarLink(typ: t2))
      return none(UnifyError)
    of tvGeneric:
      if t2.kind == tpVar and t2.vVar.typ.isUnbound:
        t2.vVar.typ[] = TypeVarObj(kind: tvGeneric, vGeneric: TypeVarGeneric(id: cell.vGeneric.id))
        return none(UnifyError)
      return some(couldNotUnify(t1, t2))

  if t2.kind == tpVar:
    let error = unify(t2, t1, held)
    return (if error.isSome: some(flipUnifyError(error.get)) else: error)

  if t1.kind == tpNamed and t2.kind == tpNamed and t1.vNamed.module == t2.vNamed.module and
      t1.vNamed.name == t2.vNamed.name and
      t1.vNamed.arguments.len == t2.vNamed.arguments.len:
    for i in 0 ..< t1.vNamed.arguments.len:
      let error = unifyEnclosedType(
        t1, t2, unify(t1.vNamed.arguments[i], t2.vNamed.arguments[i], held)
      )
      if error.isSome: return error
    return none(UnifyError)

  if t1.kind == tpTuple and t2.kind == tpTuple and
      t1.vTuple.elements.len == t2.vTuple.elements.len:
    for i in 0 ..< t1.vTuple.elements.len:
      let error = unifyEnclosedType(
        t1, t2, unify(t1.vTuple.elements[i], t2.vTuple.elements[i], held)
      )
      if error.isSome: return error
    return none(UnifyError)

  if t1.kind == tpFn and t2.kind == tpFn:
    let (arguments1, arguments2) = (t1.vFn.arguments, t2.vFn.arguments)
    if arguments1.len != arguments2.len:
      return some(unifyWrongArity(t1, arguments1.len, t2, arguments2.len))
    for i in 0 ..< arguments1.len:
      if unify(arguments1[i], arguments2[i], held).isSome:
        return some(unifyWrongArguments(t1, arguments1[i], t2, arguments2[i], i))
    if unify(t1.vFn.returns, t2.vFn.returns, held).isSome:
      return some(unifyWrongReturns(t1, t1.vFn.returns, t2, t2.vFn.returns))
    return none(UnifyError)

  some(couldNotUnify(t1, t2))

proc unify*(t1, t2: Type): Option[UnifyError] =
  ## Unify two types that should be the same.
  ## Any unbound type variables will be linked to the other type as they are the same.
  ##
  ## It two types are found to not be the same an error is returned.
  var held: seq[TypeVar]
  unify(t1, t2, held)
