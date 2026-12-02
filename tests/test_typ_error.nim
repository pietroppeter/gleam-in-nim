## port-part-of: compiler-core/src/type_/error.rs
## (its two tests, and checks that the errors print as the reference prints them)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/type_/error.rs.

import std/[unittest, options, os, strutils]
import ../tools/lexdump
import gleam_in_nim/[ast, rust_debug]
import gleam_in_nim/typ/error

func caseClauseMismatch(): Option[UnifyErrorSituation] =
  some(UnifyErrorSituation(
    kind: uesCaseClauseMismatch,
    vCaseClauseMismatch: UnifyErrorSituationCaseClauseMismatch(clauseLocation: SrcSpan()),
  ))

func couldNotUnify(expected, given: Type): UnifyError =
  UnifyError(kind: uniCouldNotUnify, vCouldNotUnify: UnifyErrorCouldNotUnify(
    expected: expected, given: given, situation: caseClauseMismatch()))

proc expectedErrors(source: string): string =
  ## The `-- errors` section the reference printed for `source`, one of the
  ## sources of tests/golden/infer/statements.txt.
  let golden = currentSourcePath().parentDir / "golden" / "infer"
  let sources = readFile(golden / "statements.txt").splitLines
  let index = sources.find(escapeBytes(source))
  doAssert index >= 0, source
  let expected = readFile(golden / "statements.expected")
  let first = expected.find("== " & $(index + 1) & "\n")
  let last = expected.find("\n== " & $(index + 2) & "\n", first)
  let section = expected[first ..< (if last < 0: expected.len else: last + 1)]
  section[section.find("-- errors\n") + "-- errors\n".len .. ^1]

suite "type errors: upstream's tests":
  test "flip_unify_error_test":
    # Upstream compares with `==`; a tree of refs is compared by its Debug text.
    check debugRepr(couldNotUnify(intType(), floatType())) ==
      debugRepr(flipUnifyError(couldNotUnify(floatType(), intType())))

  test "unify_enclosed_type_test":
    let got = unifyEnclosedType(intType(), floatType(), some(couldNotUnify(stringType(), bitArrayType())))
    check debugRepr(got) == debugRepr(some(couldNotUnify(intType(), floatType())))

suite "type errors: as the reference prints them":
  test "a mismatch of an operator: CouldNotUnify":
    let error = UnifyError(kind: uniCouldNotUnify, vCouldNotUnify: UnifyErrorCouldNotUnify(
      expected: stringType(), given: intType(), situation: none(UnifyErrorSituation)))
      .operatorSituation(boConcatenate)
      .intoError(initSrcSpan(1, 2))
    check debugRepr(error) & "\n" == expectedErrors(""" 1 <> "2" """)

  test "an unknown variable, from a failed lookup":
    let lookup = UnknownValueConstructorError(kind: uvcVariable, vVariable: UnknownValueConstructorErrorVariable(
      name: "x", variables: @["Error", "False", "Nil", "Ok", "True"],
      typeWithNameInScope: false, possibleModules: @[]))
    let error = convertGetValueConstructorError(lookup, initSrcSpan(0, 1), none(SrcSpan))
    check debugRepr(error) & "\n" == expectedErrors("x")

  test "the order of problems":
    var problems = initProblems()
    problems.error convertUnifyError(couldNotUnify(intType(), floatType()), initSrcSpan(9, 10))
    problems.error Error(kind: erReservedModuleName, vReservedModuleName: ErrorReservedModuleName(name: "gleam"))
    problems.sort()
    let errors = problems.takeErrors()
    check errors.len == 2
    check errors[0].kind == erReservedModuleName
    check problems.takeErrors().len == 0

  test "use: a callback with the wrong arity":
    let mismatch = unifyWrongArity(intType(), 1, intType(), 2)
    let error = convertUnifyCallError(mismatch, initSrcSpan(0, 1), ArgumentKind(
      kind: agkUseCallback, vUseCallback: ArgumentKindUseCallback(
        functionLocation: initSrcSpan(2, 3), assignmentsLocation: initSrcSpan(4, 5),
        lastStatementLocation: initSrcSpan(6, 7))))
    # `Int` is not a function, so upstream reports that the right of `use`
    # does not take a callback, before looking at the arity.
    check error.kind == erUseFnDoesntTakeCallback
    check error.vUseFnDoesntTakeCallback.location == initSrcSpan(2, 3)
