## port-part-of: compiler-core/src/build.rs
## (only a part of that file is ported so far: when the rest is, this becomes `port-of` with a `port-status`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/build.rs.

## Ported so far: `Target`, `Origin` and `Outcome` (the syntax tree, the
## type checker and the module analyser need them), `Mode` and
## `SourceFingerprint` (the package loader needs them).

import ./xxh3

type Target* = enum
  tgErlang
  tgJavaScript

func asPresentableStr*(self: Target): string =
  case self
  of tgErlang: "Erlang"
  of tgJavaScript: "JavaScript"

func isJavascript*(self: Target): bool =
  ## Returns `true` if the target is `JavaScript`.
  self == tgJavaScript

func isErlang*(self: Target): bool =
  ## Returns `true` if the target is `Erlang`.
  self == tgErlang

func moduleErlangName*(gleamName: string): string =
  result = newStringOfCap(gleamName.len)
  for c in gleamName:
    result.add (if c == '/': '@' else: c)

type Runtime* = enum
  ## Which JavaScript runtime runs the code. Upstream `#[default] NodeJs`.
  rtNodeJs
  rtDeno
  rtBun

func asPresentableStr*(self: Runtime): string =
  case self
  of rtNodeJs: "NodeJS"
  of rtDeno: "Deno"
  of rtBun: "Bun"

type Origin* = enum
  orSrc
  orTest
  orDev

func isSrc*(self: Origin): bool =
  ## Returns `true` if the origin is `Src`.
  self == orSrc

func isTest*(self: Origin): bool =
  ## Returns `true` if the origin is `Test`.
  self == orTest

func isDev*(self: Origin): bool =
  ## Returns `true` if the origin is `Dev`.
  self == orDev

func folderName*(self: Origin): string =
  ## Name of the folder containing the origin.
  case self
  of orSrc: "src"
  of orTest: "test"
  of orDev: "dev"

type Mode* = enum
  ## How a package is compiled: for development (with the code of `test/` and
  ## `dev/`), for production, or for the language server.
  mdDev
  mdProd
  mdLsp

func includesDevCode*(self: Mode): bool =
  ## Returns `true` if the mode includes development code.
  self in {mdDev, mdLsp}

func includesDevDependencies*(self: Mode): bool =
  self in {mdDev, mdLsp}

type SourceFingerprint* = object
  ## The XXH3 hash of a source file: the cache tells with it whether a module
  ## whose file is newer than its cache really changed.
  value*: uint64

func newSourceFingerprint*(source: string): SourceFingerprint =
  SourceFingerprint(value: xxh3x64(source))

func toNumericalString*(self: SourceFingerprint): string = $self.value

func `$`*(self: Mode): string =
  ## Upstream derives `Display` with strum, all lowercase.
  case self
  of mdDev: "dev"
  of mdProd: "prod"
  of mdLsp: "lsp"
type
  OutcomeKind* = enum
    ocOk ## The operation was totally succesful.
    ocPartialFailure ## The operation was partially successful but there were problems.
    ocTotalFailure ## The operation was entirely unsuccessful.

  Outcome*[T, E] = object
    ## Like a `Result`, but the operation can partially succeed or fail.
    case kind*: OutcomeKind
    of ocOk: vOk*: T
    of ocPartialFailure:
      partial*: T
      errors*: E
    of ocTotalFailure: vTotalFailure*: E

func expect*[T, E](self: Outcome[T, E], e: string): T =
  ## Panic if there's any errors
  case self.kind
  of ocOk: self.vOk
  of ocPartialFailure: raiseAssert e & ": partial failure"
  of ocTotalFailure: raiseAssert e & ": total failure"
