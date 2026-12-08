## port-part-of: compiler-core/src/error.rs
## (only a part of that file is ported so far: when the rest is, this becomes `port-of` with a `port-status`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/error.rs.

## The compiler's error module. Ported so far: the text wrapping helpers (in
## error/wrap.nim, see there why), syntax errors (the `Error::Parse` arm of
## `Error::to_diagnostics`, with `Error::pretty`) and type errors (the
## `Error::Type` arm, whose messages are in error/type_errors.nim) and the
## errors of dependency resolution (`IncompatibleLockedVersion`,
## `DependencyResolutionError`, `DependencyResolutionNoSolution`). The
## `Error` enum itself, with its hundred other variants, comes with the
## stages that raise them.

import std/options
import ./[diagnostic, src_span, termcolor]
import std/algorithm
import ./error/[type_errors, wrap]
import ./parse/error as parse_error
import ./[dependency, derivation_tree]

export type_errors, wrap

func parseErrorToDiagnostic*(path: string, src: string, error: ParseError): Diagnostic =
  ## Upstream: the arm `Error::Parse { path, src, error }` of `Error::to_diagnostics`.
  let location =
    if error.error.kind == peUnexpectedEof: SrcSpan(start: src.len - 1, stop: src.len - 1)
    else: error.location

  let title = "Syntax error"
  let details = error.error.details()
  Diagnostic(
    title: title,
    text: details.text,
    level: Level.Error,
    location: some(Location(
      src: src,
      path: path,
      label: Label(text: some(details.labelText), span: location),
      extraLabels: details.extraLabels,
    )),
    hint: details.hint,
  )

proc prettyParseError*(path: string, src: string, error: ParseError, buffer: Buffer) =
  ## Upstream: `Error::pretty`, for an `Error::Parse`. One diagnostic, then an
  ## empty line.
  parseErrorToDiagnostic(path, src, error).write(buffer)
  buffer.write "\n"

proc prettyParseErrorString*(path: string, src: string, error: ParseError): string =
  ## Upstream: `Error::pretty_string`, for an `Error::Parse`.
  let buffer = Buffer.noColor
  prettyParseError(path, src, error, buffer)
  buffer.asString

proc typeErrorDiagnostics*(failedModules: seq[FailedModule]): seq[Diagnostic] =
  ## Upstream: the arm `Error::Type { failed_modules, .. }` of
  ## `Error::to_diagnostics`, the modules sorted by path.
  for failedModule in failedModules.sortedByIt(it.path):
    result.add failedModuleDiagnostics(failedModule)

proc prettyTypeErrorString*(failedModules: seq[FailedModule]): string =
  ## Upstream: `Error::pretty_string`, for an `Error::Type`. Each diagnostic,
  ## then an empty line.
  let buffer = Buffer.noColor
  for diagnostic in typeErrorDiagnostics(failedModules):
    diagnostic.write(buffer)
    buffer.write "\n"
  buffer.asString

proc dependencyErrorDiagnostics*(error: DependencyError): seq[Diagnostic] =
  ## Upstream: the arms `Error::IncompatibleLockedVersion`,
  ## `Error::DependencyResolutionError` and
  ## `Error::DependencyResolutionNoSolution` of `Error::to_diagnostics`.
  case error.kind
  of deIncompatibleLockedVersion:
    let text = "There is an incompatiblity between a version specified in\n" &
      "manifest.toml and a version range specified in gleam.toml:\n\n    " &
      error.vIncompatibleLockedVersion.error
    @[Diagnostic(title: "Incompatible locked version", text: text, level: Level.Error)]
  of deDependencyResolutionError:
    @[Diagnostic(title: "Dependency resolution failed",
      text: wrap(error.vDependencyResolutionError), level: Level.Error)]
  of deDependencyResolutionNoSolution:
    let failure = error.vDependencyResolutionNoSolution
    let text = wrap(newDerivationTreePrinter(failure.rootPackageName, failure.derivationTree).print())
    @[Diagnostic(title: "Dependency resolution failed", text: text, level: Level.Error)]

proc prettyDependencyErrorString*(error: DependencyError): string =
  ## Upstream: `Error::pretty_string`, for the errors of dependency
  ## resolution. Each diagnostic, then an empty line.
  let buffer = Buffer.noColor
  for diagnostic in dependencyErrorDiagnostics(error):
    diagnostic.write(buffer)
    buffer.write "\n"
  buffer.asString
