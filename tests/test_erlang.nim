# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The gleam-in-nim contributors

## The Erlang code generator (`erlang.nim`) against upstream's, on recorded
## cases: typed modules from upstream's tests, and what upstream's generator
## makes of them (Erlang source, binary output, record headers). Recorded by
## `tools/erlgen.sh golden` from the Erlang oracle (tests/differential/erlang),
## so CI needs no cargo. `tools/erlgen.sh` compares every case, not only these.
import std/[os, strutils, tables, unittest]
import ../src/gleam_in_nim/[ast, erlang, src_span, typ]
import ../tools/[erlgencheck, snapshots]

const golden = currentSourcePath().parentDir / "golden" / "erlang"

proc snapshot(name: string): string =
  ## A snapshot of upstream's Erlang tests, copied by `tools/erlgen.sh golden`.
  ## Insta compares without the trailing newlines.
  parseSnap(readFile(golden / "snapshots" / name & ".snap")).section("").strip(leading = false)

func trimmed(s: string): string = s.strip(leading = false)

proc record(name: string, fields: openArray[(SrcSpan, string, Type)]): string =
  recordDefinition(name, fields).trimmed

suite "erlang/tests/records.rs":
  # Upstream's unit tests of `record_definition`, replayed on its snapshots.
  let at = SrcSpan()

  test "basic":
    check record("PetCat", [(at, "name", tupleType(@[])),
      (at, "is_cute", tupleType(@[]))]) == snapshot("records__basic")

  test "reserve_words":
    # Reserved words are escaped in record names and fields
    check record("div", [(at, "receive", intType()),
      (at, "catch", tupleType(@[])), (at, "unreserved", tupleType(@[]))]) ==
      snapshot("records__reserve_words")

  test "type_vars":
    # Type vars are printed as `any()` because records don't support generics
    check record("PetCat", [(at, "name", genericVar(1)),
      (at, "is_cute", unboundVar(1)), (at, "linked", linkType(intType()))]) ==
      snapshot("records__type_vars")

  test "module_types":
    # Types are printed with module qualifiers
    check record("PetCat", [(at, "name", namedType("package", "name",
      "my_type", Publicity(kind: pbPublic), @[]))]) == snapshot("records__module_types")

  test "long_definition_formatting":
    let nils = listType(tupleType(@[nilType(), nilType(), nilType()]))
    check record("PetCat", [(at, "name", genericVar(1)),
      (at, "is_cute", unboundVar(1)), (at, "linked", linkType(intType())),
      (at, "whatever", listType(tupleType(@[nilType(), nils, nilType(), nils, nilType(),
        nils])))]) == snapshot("records__long_definition_formatting")

suite "erlang/tests/echo.rs":
  test "echo generated code":
    var builder = ErlangSourceBuilder()
    echoWithHelpers(builder)
    check builder.intoOutput().trimmed == snapshot("echo__echo generated code")

for prefix in ["assert_erl", "other_tests"]:
  suite "erlang generator: " & prefix:
    let sources = readSources(golden / prefix & ".txt")
    let cases = readOracle(golden / prefix & ".expected")
    test $cases.len & " recorded cases":
      check cases.len > 50
      var bad: seq[string]
      for c in cases:
        let problems = differences(c, generate(c, sources[c.name]))
        if problems.len > 0:
          bad.add c.name & ": different " & problems.join(", ")
      if bad.len > 0:
        echo bad.join("\n")
      check bad.len == 0
