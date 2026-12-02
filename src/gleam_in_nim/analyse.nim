## port-part-of: compiler-core/src/analyse.rs
## (only a part of that file is ported so far: when the rest is, this becomes `port-of` with a `port-status`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2018 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/analyse.rs.

## Only `Inferred` and `TargetSupport` are ported so far: the syntax tree and
## the environment of the type checker need them. The analysis itself comes
## with the type checker.

type
  TargetSupport* = enum
    ## How the compiler should treat target support.
    tsEnforced
      ## Target support is enfored, meaning if a function is found to not have an implementation for
      ## the current target then an error is emitted and compilation halts.
      ##
      ## This is used when compiling the root package, with the exception of when using
      ## `gleam run --module $module` to run a module from a dependency package, in which case we do
      ## not want to error as the root package code isn't going to be run.
    tsNotEnforced
      ## Target support is enfored, meaning if a function is found to not have an implementation for
      ## the current target it will continue onwards and not generate any code for this function.
      ##
      ## This is used when compiling dependencies.

  InferredKind* = enum
    inKnown
    inUnknown

  Inferred*[T] = object
    ## Upstream `Inferred<T>`. `inUnknown` is the default, as upstream.
    case kind*: InferredKind
    of inKnown:
      vKnown*: T
    of inUnknown:
      discard

func isEnforced*(self: TargetSupport): bool =
  ## Returns `true` if the target support is `Enforced`.
  self == tsEnforced

func known*[T](value: T): Inferred[T] =
  Inferred[T](kind: inKnown, vKnown: value)

func unknown*[T](): Inferred[T] =
  Inferred[T](kind: inUnknown)

func expect*[T](self: Inferred[T], message: string): T =
  case self.kind
  of inKnown:
    self.vKnown
  of inUnknown:
    raiseAssert message
