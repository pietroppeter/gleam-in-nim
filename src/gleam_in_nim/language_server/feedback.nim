## port-of: language-server/src/feedback.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), language-server/src/feedback.rs.

## What the language server tells the editor after a compile: the diagnostics
## of each file and the messages that belong to no file. Compiles are
## incremental, so a file that was not compiled again keeps the diagnostics it
## had; the book keeper remembers which files have some, and clears them only
## when they are out of date.
##
## How this differs from the Rust:
## - `Compilation` is upstream in `engine.rs`; it is here so that the engine
##   can import this module.
## - Paths are strings, and the maps are `Table`s: upstream's `HashMap` and
##   `HashSet` have no order to keep either.

import std/[options, sets, tables]
import ../[diagnostic, error, warning]

type
  CompilationKind* = enum cpYes, cpNo
  Compilation* = object
    ## Upstream `engine::Compilation`.
    case kind*: CompilationKind
    of cpYes: vYes*: seq[string] ## Compilation was attempted and succeeded for these modules.
    of cpNo: discard ## Compilation was not attempted for this operation.

  Feedback* = object
    diagnostics*: Table[string, seq[Diagnostic]]
    messages*: seq[Diagnostic]

  FeedbackBookKeeper* = object
    filesWithWarnings: HashSet[string]
    filesWithErrors: HashSet[string]
    skippedFilesDiagnostics: Table[string, Diagnostic]
      ## A module skipped because a module it imports has errors gets one
      ## diagnostic saying so, shown only while the file is open: the error
      ## that matters is in the other module.
    openFiles: HashSet[string]

func compiled*(paths: seq[string]): Compilation = Compilation(kind: cpYes, vYes: paths)
func notCompiled*(): Compilation = Compilation(kind: cpNo)

proc unsetExistingDiagnostics*(self: var Feedback, path: string) =
  ## Empty diagnostics for a file overwrite the ones the client shows.
  self.diagnostics[path] = @[]

proc appendDiagnostic*(self: var Feedback, path: string, diagnostic: Diagnostic) =
  self.diagnostics.mgetOrPut(path, @[]).add diagnostic

func none*(_: typedesc[Feedback]): Feedback = Feedback()

proc appendMessage(self: var Feedback, diagnostic: Diagnostic) = self.messages.add diagnostic

proc appendFeedback*(self: var Feedback, feedback: Feedback) =
  ## New diagnostics for a file replace the ones it had.
  for path, diagnostics in feedback.diagnostics: self.diagnostics[path] = diagnostics
  for diagnostic in feedback.messages: self.appendMessage(diagnostic)

proc unsetErrors(self: var FeedbackBookKeeper, feedback: var Feedback) =
  for path in self.filesWithErrors: feedback.unsetExistingDiagnostics(path)
  self.filesWithErrors.clear()

proc unsetSkippedFiles(self: var FeedbackBookKeeper, feedback: var Feedback) =
  for path in self.skippedFilesDiagnostics.keys: feedback.unsetExistingDiagnostics(path)
  self.skippedFilesDiagnostics.clear()

proc insertWarning(self: var FeedbackBookKeeper, feedback: var Feedback, warning: Warning) =
  let diagnostic = warning.toDiagnostic
  if diagnostic.location.isSome:
    let path = diagnostic.location.get.path
    self.filesWithWarnings.incl path
    feedback.appendDiagnostic(path, diagnostic)

proc response*(self: var FeedbackBookKeeper, compilation: Compilation,
               warnings: seq[Warning]): Feedback =
  ## Diagnostics for the warnings, and empty ones for the files that compiled
  ## without.
  if compilation.kind == cpYes:
    # The diagnostics of a file compiled again are out of date.
    for path in compilation.vYes:
      if path in self.filesWithWarnings:
        self.filesWithWarnings.excl path
        result.unsetExistingDiagnostics(path)
    # A compile that succeeded has no errors, also in files it took from the
    # cache.
    self.unsetErrors(result)
    self.unsetSkippedFiles(result)
  for warning in warnings: self.insertWarning(result, warning)

proc buildWithError*(self: var FeedbackBookKeeper, error: Error, compilation: Compilation,
                     warnings: seq[Warning]): Feedback =
  ## As `response`, and the diagnostics of the error that stopped the compile.
  let diagnostics = error.toDiagnostics
  result = self.response(compilation, warnings)
  # A new error makes the old ones out of date.
  self.unsetSkippedFiles(result)
  self.unsetErrors(result)
  for diagnostic in diagnostics:
    if diagnostic.location.isSome:
      let path = diagnostic.location.get.path
      self.filesWithErrors.incl path
      result.appendDiagnostic(path, diagnostic)
    else:
      result.appendMessage(diagnostic)
  self.skippedFilesDiagnostics = error.skippedFilesDiagnostics
  for openFile in self.openFiles:
    if openFile in self.skippedFilesDiagnostics:
      result.appendDiagnostic(openFile, self.skippedFilesDiagnostics[openFile])

proc error*(self: var FeedbackBookKeeper, error: Error): Feedback =
  self.buildWithError(error, notCompiled(), @[])

proc openFile*(self: var FeedbackBookKeeper, file: string): Feedback =
  self.openFiles.incl file
  if file in self.skippedFilesDiagnostics:
    result.appendDiagnostic(file, self.skippedFilesDiagnostics[file])

proc closeFile*(self: var FeedbackBookKeeper, file: string): Feedback =
  self.openFiles.excl file
  if file in self.skippedFilesDiagnostics:
    result.unsetExistingDiagnostics(file)
