## port-of: language-server/src/feedback.rs
## port-status: draft
## (its `mod tests`: the 11 tests of the book keeper, one for one)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), language-server/src/feedback.rs.

import std/[options, tables, unittest]
import gleam_in_nim/[diagnostic, error, src_span, warning]
from gleam_in_nim/parse/error as parse_error import ParseError, ParseErrorType, peConcatPatternVariableLeftHandSide
from gleam_in_nim/typ/error as typerror import nil
import gleam_in_nim/language_server/feedback

proc noFieldsWarning(path: string): warning.Warning =
  let boxed = new typerror.Warning
  boxed[] = typerror.Warning(kind: typerror.waNoFieldsRecordUpdate,
    vNoFieldsRecordUpdate: typerror.WarningNoFieldsRecordUpdate(location: initSrcSpan(1, 2)))
  warning.Warning(kind: wkType, vType: WarningType(path: path, src: "src", warning: boxed))

proc parseError(path: string): Error =
  Error(kind: ekParse, vParse: ErrorParse(path: path, src: "blah", error: ParseError(
    error: ParseErrorType(kind: peConcatPatternVariableLeftHandSide),
    location: initSrcSpan(1, 4))))

proc plain(text: string): Diagnostic =
  Diagnostic(title: text, text: text, level: Level.Error)

proc feedbackOf(diagnostics: openArray[(string, seq[Diagnostic])],
                messages: seq[Diagnostic] = @[]): Feedback =
  Feedback(diagnostics: diagnostics.toTable, messages: messages)

const file1 = "src/file1.gleam"
const file2 = "src/file2.gleam"
const file3 = "src/file3.gleam"

suite "feedback":
  test "feedback":
    var bookKeeper: FeedbackBookKeeper
    let warning1 = noFieldsWarning(file1)
    let warning2 = noFieldsWarning(file2)
    var feedback = bookKeeper.response(compiled(@[file1]), @[warning1, warning1, warning2])
    check feedback == feedbackOf({file1: @[warning1.toDiagnostic, warning1.toDiagnostic],
                                  file2: @[warning2.toDiagnostic]})
    feedback = bookKeeper.response(compiled(@[file1, file2, file3]), @[])
    # Files 1 and 2 had diagnostics, so they are unset; file 3 had none.
    check feedback == feedbackOf({file1: newSeq[Diagnostic](), file2: newSeq[Diagnostic]()})

  test "locationless error":
    var bookKeeper: FeedbackBookKeeper
    let warning1 = noFieldsWarning(file1)
    let locationless = Error(kind: ekGzip, vGzip: "Hello!")
    let feedback = bookKeeper.buildWithError(locationless, compiled(@[]), @[warning1])
    check feedback == feedbackOf({file1: @[warning1.toDiagnostic]}, locationless.toDiagnostics)

  test "error":
    var bookKeeper: FeedbackBookKeeper
    let file3 = "src/file2.gleam"
    let warning1 = noFieldsWarning(file1)
    let error = parseError(file3)
    var feedback = bookKeeper.buildWithError(error, compiled(@[]), @[warning1])
    check feedback == feedbackOf({file1: @[warning1.toDiagnostic], file3: error.toDiagnostics})
    # The error goes when the file compiles later.
    feedback = bookKeeper.response(compiled(@[file3]), @[])
    check feedback == feedbackOf({file3: newSeq[Diagnostic]()})

  test "successful compilation removes error diagnostic":
    # A file fixed back to the state of the cache is not compiled again, so
    # a successful compile clears every error.
    var bookKeeper: FeedbackBookKeeper
    let error = parseError(file1)
    var feedback = bookKeeper.buildWithError(error, compiled(@[]), @[])
    check feedback == feedbackOf({file1: error.toDiagnostics})
    feedback = bookKeeper.response(compiled(@[file2]), @[])
    check feedback == feedbackOf({file1: newSeq[Diagnostic]()})

  test "second failure unsets previous error":
    var bookKeeper: FeedbackBookKeeper
    var feedback = bookKeeper.buildWithError(parseError(file1), compiled(@[]), @[])
    check feedback == feedbackOf({file1: parseError(file1).toDiagnostics})
    feedback = bookKeeper.buildWithError(parseError(file2), compiled(@[]), @[])
    check feedback == feedbackOf({file1: newSeq[Diagnostic](),
                                  file2: parseError(file2).toDiagnostics})

  test "successful non compilation does not remove error diagnostic":
    var bookKeeper: FeedbackBookKeeper
    let error = parseError(file1)
    var feedback = bookKeeper.buildWithError(error, compiled(@[]), @[])
    check feedback == feedbackOf({file1: error.toDiagnostics})
    # Nothing was compiled: the error stays.
    feedback = bookKeeper.response(notCompiled(), @[])
    check feedback == Feedback()

  test "append feedback new file":
    var feedback = feedbackOf({file1: @[plain("Error 1")]}, @[plain("Error 2")])
    feedback.appendFeedback(feedbackOf({file2: @[plain("Error 3")]}))
    check feedback == feedbackOf({file1: @[plain("Error 1")], file2: @[plain("Error 3")]},
                                 @[plain("Error 2")])

  test "append feedback same file":
    var feedback = feedbackOf({file1: @[plain("Error 1")]}, @[plain("Error 2")])
    feedback.appendFeedback(feedbackOf({file1: @[plain("Error 3")]}))
    check feedback == feedbackOf({file1: @[plain("Error 3")]}, @[plain("Error 2")])

  test "append feedback new message":
    var feedback = feedbackOf({file1: @[plain("Error 1")]}, @[plain("Error 2")])
    feedback.appendFeedback(Feedback(messages: @[plain("Error 3")]))
    check feedback == feedbackOf({file1: @[plain("Error 1")]},
                                 @[plain("Error 2"), plain("Error 3")])

  test "append feedback new file blank":
    var feedback = feedbackOf({file1: @[plain("Error 1")]}, @[plain("Error 2")])
    feedback.appendFeedback(feedbackOf({file2: newSeq[Diagnostic]()}))
    check feedback == feedbackOf({file1: @[plain("Error 1")], file2: newSeq[Diagnostic]()},
                                 @[plain("Error 2")])

  test "append feedback existing file blank":
    var feedback = feedbackOf({file1: @[plain("Error 1")]}, @[plain("Error 2")])
    feedback.appendFeedback(feedbackOf({file1: newSeq[Diagnostic]()}))
    check feedback == feedbackOf({file1: newSeq[Diagnostic]()}, @[plain("Error 2")])
