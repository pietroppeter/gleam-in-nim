## Tests of the functions on types (`src/gleam_in_nim/typ.nim`), of unification
## (`typ/environment.nim`), of unique ids (`uid.nim`) and of the
## printer of types (`src/gleam_in_nim/typ/pretty.nim`).
##
## Upstream tests the functions on types only through the type checker, which
## the port cannot run yet. So they are tested here against upstream's own
## code: 300 random cases of types (variables, links, shared variables, the
## prelude's names in other modules...) with the answers of `type_.rs` at the
## pinned commit, recorded by `tools/typecheck.sh golden`
## (`tools/typecheck.sh fuzz COUNT SEED` runs the same comparison live).
##
## The printer's tests are upstream's: the three of `type_/pretty.rs` and the
## three snapshots of `type_/tests/pretty.rs`.
import std/[os, sequtils, strutils, unittest]
import ../tools/typedump
import gleam_in_nim/typ
import gleam_in_nim/typ/pretty {.all.}

const golden = currentSourcePath().parentDir / "golden" / "types"

suite "typ: the functions on types, against upstream's":
  test "random cases":
    let cases = readFile(golden / "cases.txt").strip.splitLines
    let expected = readFile(golden / "cases.expected").strip.splitLines
    check cases.len == expected.len
    var different = 0
    for i, line in cases:
      let got = answer(line)
      if got != expected[i]:
        inc different
        if different <= 3:
          checkpoint "case " & $(i + 1) & ": " & line
          checkpoint "expected: " & expected[i]
          checkpoint "got:      " & got
    check different == 0

  test "setCustomTypeVariant copies a type and changes a variable":
    var t = intType()
    let before = t
    t.setCustomTypeVariant(1)
    check before.customTypeInferredVariant.isNone
    check t.customTypeInferredVariant == some(1)
    let shared = linkType(boolType())
    var other = shared
    other.setCustomTypeVariant(0)
    # Both hold the same variable: both see the change.
    check shared.customTypeInferredVariant == some(0)

  test "isFun follows links":
    check linkType(fnType(@[], intType())).isFun
    check not linkType(intType()).isFun

proc prettyPrint(typ: Type): string =
  var printer = initPrinter()
  printer.prettyPrint(typ, 0)

proc named(module, name: string, arguments: seq[Type] = @[]): Type =
  namedType("whatever", module, name, Publicity(kind: pbPublic), arguments)

suite "typ/pretty: upstream's tests":
  test "next_letter_test":
    var printer = initPrinter()
    var letters: seq[string]
    for _ in 1 .. 78:
      letters.add printer.nextLetter()
    var expected: seq[string]
    for first in ["", "a", "b"]:
      for c in 'a' .. 'z':
        expected.add first & c
    check letters == expected

  test "pretty_print_test":
    check prettyPrint(named("whatever", "Int")) == "Int"
    check prettyPrint(
      named("themodule", "Pair", @[named("whatever", "Int"), named("whatever", "Bool")])
    ) == "Pair(Int, Bool)"
    check prettyPrint(
      fnType(@[named("whatever", "Int"), named("whatever", "Bool")], named("whatever", "Bool"))
    ) == "fn(Int, Bool) -> Bool"
    check prettyPrint(linkType(named("whatever", "Int"))) == "Int"
    check prettyPrint(unboundVar(2231)) == "a"
    check prettyPrint(fnType(@[unboundVar(78)], unboundVar(2))) == "fn(a) -> b"
    check prettyPrint(fnType(@[genericVar(78)], genericVar(2))) == "fn(a) -> b"

  test "function_test":
    check prettyPrint(fnType(@[], intType())) == "fn() -> Int"
    check prettyPrint(fnType(@[intType(), intType(), intType()], intType())) ==
      "fn(Int, Int, Int) -> Int"
    check prettyPrint(fnType(newSeqWith(13, floatType()), floatType())) ==
      "fn(\n" & "  Float,\n".repeat(13) & ") -> Float"
    let six = tupleType(newSeqWith(6, floatType()))
    check prettyPrint(fnType(@[six] & newSeqWith(7, floatType()), floatType())) ==
      "fn(\n  #(Float, Float, Float, Float, Float, Float),\n" & "  Float,\n".repeat(7) &
      ") -> Float"
    check prettyPrint(fnType(@[six], tupleType(@[six, six]))) ==
      "fn(#(Float, Float, Float, Float, Float, Float)) ->\n  #(\n" &
      "    #(Float, Float, Float, Float, Float, Float),\n".repeat(2) & "  )"

  let customBool = namedType("wibble", "one/two", "Bool", Publicity(kind: pbPublic), @[])

  test "repeated_prelude_type":
    check prettyPrint(tupleType(@[intType(), intType(), intType()])) == "#(Int, Int, Int)"

  test "prelude_type_clash_prelude_first":
    check prettyPrint(tupleType(@[boolType(), customBool])) == "#(Bool, one/two.Bool)"

  test "prelude_type_clash_custom_first":
    check prettyPrint(tupleType(@[customBool, boolType()])) == "#(Bool, gleam.Bool)"

import gleam_in_nim/uid

suite "uid: upstream's test":
  test "id_geneation":
    let ids = newUniqueIdGenerator()
    let ids2 = ids
    check ids.next() == 0
    check ids.next() == 1
    check ids.next() == 2
    # Cloned ones use the same counter
    check ids2.next() == 3
    check ids2.next() == 4
    check ids2.next() == 5
    # The original is updated
    check ids.next() == 6
    check ids.next() == 7

import gleam_in_nim/typ/environment

suite "typ/environment: upstream's unify test":
  # Repeated unification used to add a link to t1 for each branch
  # See https://github.com/gleam-lang/gleam/issues/4805
  proc assertDirectLinkToUnbound(t1: Type, expectId: uint64) =
    check t1.kind == tpVar and t1.vVar.typ.kind == tvLink
    let link = t1.vVar.typ.vLink.typ
    check link.kind == tpVar and link.vVar.typ.kind == tvUnbound
    check link.vVar.typ.vUnbound.id == expectId

  test "repeated_unify_does_not_add_extra_links":
    # The case's return type starts unbound
    let t1 = unboundVar(0)
    # After unifying with the first clause, we have a direct link to the clause's return type
    check unify(t1, unboundVar(1)).isNone
    assertDirectLinkToUnbound(t1, 1)
    # Before the fix, this used to _add a new link_ into the nested Var
    check unify(t1, unboundVar(2)).isNone
    assertDirectLinkToUnbound(t1, 2)
    # And this would add a link to the var of the new link
    check unify(t1, unboundVar(3)).isNone
    assertDirectLinkToUnbound(t1, 3)
