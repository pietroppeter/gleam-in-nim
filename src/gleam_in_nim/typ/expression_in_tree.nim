## port-part-of: compiler-core/src/type_/expression.rs
## (the types of `type_/expression.rs` that the syntax tree and the type errors hold, and their functions)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/type_/expression.rs.

## `Implementations` and `Purity` (the syntax tree holds them), and the kinds
## of call and argument and `ComparisonOutcome` (the type errors hold them).
## Included by `ast.nim` (decision 0013), so `ast` exports them; the typing
## of expressions, which needs the tree, is in `typ/expression.nim`.
## `FunctionDefinition` and the functions of `Implementations` are here too,
## at the end: both typers need them, and the expression typer imports the
## pattern typer.

type
  Implementations* = object
    gleam*: bool
      ## Whether the function has a pure-gleam implementation.
      ##
      ## It's important to notice that, even if all individual targets are
      ## supported, it would not be the same as being pure Gleam.
      ## Imagine this scenario:
      ##
      ## ```gleam
      ## @external(javascript, "wibble", "wobble")
      ## @external(erlang, "wibble", "wobble")
      ## pub fn func() -> Int
      ## ```
      ##
      ## `func` supports all _current_ Gleam targets; however, if a new target
      ## is added - say a WASM target - `func` wouldn't support it! On the other
      ## hand, a pure Gleam function will support all future targets.
    canRunOnErlang*: bool
    canRunOnJavascript*: bool
    usesErlangExternals*: bool
      ## Whether the function has an implementation that uses external Erlang
      ## code.
    usesJavascriptExternals*: bool
      ## Whether the function has an implementation that uses external javascript
      ## code.

  Purity* = enum
    ## The purity of a function.
    ##
    ## This is not actually proper purity tracking, rather an approximation, which
    ## is good enough for the purpose it is currently used for: warning for unused
    ## pure functions. See the upstream file for the whole discussion.
    puPure
      ## The function is in pure Gleam, and does not reference any language
      ## feature that can cause side effects, such as `panic`, `assert` or `echo`.
      ## It also does not call any impure functions.
    puTrustedPure
      ## This function is part of the standard library, or an otherwise trusted
      ## source, and though it might use FFI, we can trust that the FFI function
      ## will not cause any side effects.
    puImpure
      ## This function is impure because it either uses FFI, panics, uses `echo`,
      ## or calls another impure function.
    puUnknown
      ## We don't know the purity of this function.

func supportingAll*(_: typedesc[Implementations]): Implementations =
  Implementations(
    gleam: true,
    canRunOnErlang: true,
    canRunOnJavascript: true,
    usesJavascriptExternals: false,
    usesErlangExternals: false,
  )

func isPure*(self: Purity): bool =
  case self
  of puPure, puTrustedPure: true
  of puImpure, puUnknown: false

func merge*(self, other: Purity): Purity =
  case self
  of puPure:
    # If we call a trusted pure function, the current function remains pure
    if other == puTrustedPure: puPure else: other
  of puTrustedPure:
    # If we call a pure function, the current function remains trusted pure
    if other == puPure: puTrustedPure else: other
  of puImpure:
    # Nothing can make an already impure function pure again
    puImpure
  of puUnknown:
    # If we call an impure function from a function we don't know the
    # purity of, we are now certain that it is impure.
    puImpure

# `CallKind`, `ArgumentKind` and `ComparisonOutcome` come before the rest of
# the file because the type checker's errors hold them.
type
  CallKindKind* = enum
    ckFunction
    ckUse

  CallKindUse* = object of StructVariant
    callLocation*: SrcSpan
    assignmentsLocation*: SrcSpan
    lastStatementLocation*: SrcSpan

  CallKind* = object
    case kind*: CallKindKind
    of ckFunction:
      discard
    of ckUse:
      vUse*: CallKindUse

  ArgumentKindKind* = enum
    agkRegular
    agkUseCallback

  ArgumentKindUseCallback* = object of StructVariant
    functionLocation*: SrcSpan
    assignmentsLocation*: SrcSpan
    lastStatementLocation*: SrcSpan

  ArgumentKind* = object
    case kind*: ArgumentKindKind
    of agkRegular:
      discard
    of agkUseCallback:
      vUseCallback*: ArgumentKindUseCallback

  ComparisonOutcome* = enum
    cmoAlwaysFails
    cmoAlwaysSucceeds

# Not held by the tree: see the top of the file.

type
  FunctionDefinition* = object
    ## Information about the definition of the function being typed: whether
    ## it has a body and which externals it has. This is used to determine
    ## whether an error should be raised in the case when a value is used
    ## that does not have an implementation for the current target.
    hasBody*: bool ## The function has { ... } after the function head
    hasErlangExternal*: bool ## The function has @external(erlang, "...", "...")
    hasJavascriptExternal*: bool ## The function has @external(JavaScript, "...", "...")

func hasExternalForTarget*(self: FunctionDefinition, target: Target): bool =
  case target
  of tgErlang: self.hasErlangExternal
  of tgJavaScript: self.hasJavascriptExternal

proc updateFromUse*(
    self: var Implementations,
    implementations: Implementations,
    currentFunctionDefinition: FunctionDefinition,
) =
  ## Given the implementations of a function update those with taking into
  ## account the `implementations` of another function (or constant) used
  ## inside its body.
  let gleam = implementations.gleam
  let otherUsesErlangExternals = implementations.usesErlangExternals
  let otherUsesJavascriptExternals = implementations.usesJavascriptExternals
  let otherCanRunOnErlang = implementations.canRunOnErlang
  let otherCanRunOnJavascript = implementations.canRunOnJavascript
  let hasErlangExternal = currentFunctionDefinition.hasErlangExternal
  let hasJavascriptExternal = currentFunctionDefinition.hasJavascriptExternal

  # If a pure-Gleam function uses a function that doesn't have a pure
  # Gleam implementation, then it's no longer pure-Gleam.
  self.gleam = self.gleam and gleam

  # A function can run on a target if the code that it uses can run on on
  # the same target,
  self.canRunOnErlang =
    hasErlangExternal or (self.canRunOnErlang and (gleam or otherCanRunOnErlang))
  self.canRunOnJavascript =
    hasJavascriptExternal or (self.canRunOnJavascript and (gleam or otherCanRunOnJavascript))

  # If a function uses a function that relies on external code (be it
  # JavaScript or Erlang) then it's considered as using external code as
  # well.
  self.usesErlangExternals = self.usesErlangExternals or otherUsesErlangExternals
  self.usesJavascriptExternals = self.usesJavascriptExternals or otherUsesJavascriptExternals

func supports*(self: Implementations, target: Target): bool =
  ## Returns true if the current target is supported by the given
  ## implementations.
  ## If something has a pure gleam implementation then it supports all
  ## targets automatically.
  self.gleam or (
    case target
    of tgErlang: self.canRunOnErlang
    of tgJavaScript: self.canRunOnJavascript)
