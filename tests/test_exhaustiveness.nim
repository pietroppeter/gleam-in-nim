# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The gleam-in-nim contributors

## The unit tests of upstream's exhaustiveness checker that need no type
## checker: `representable_with_bits` and `int_to_bits` (exhaustiveness.rs)
## and the printer of missing patterns (exhaustiveness/printer.rs), replayed.
## The checker itself is compared with the reference one by the oracle
## (tests/differential/exhaustiveness).
import std/[options, tables, unittest]
import pkg/bigints
import ../src/gleam_in_nim/[exhaustiveness, src_span, reinterpret, strings]
import ../src/gleam_in_nim/exhaustiveness/missing_patterns

func big(x: int): BigInt = initBigInt(x)

suite "representable_with_bits":
  test "positive_number_representable_with_bits_test":
    # 9 can be represented as a >=4 bits unsigned number.
    check representableWithBits(big 9, 4, false)
    check representableWithBits(big 9, 5, false)
    # But not in <=3 bits as an unsigned number.
    check not representableWithBits(big 9, 3, false)
    check not representableWithBits(big 9, 2, false)
    # It can be represented as a >=5 bit signed number.
    check representableWithBits(big 9, 5, true)
    check representableWithBits(big 9, 6, true)
    # But not in <= 4 bits as a signed number.
    check not representableWithBits(big 9, 4, true)
    check not representableWithBits(big 9, 3, true)

  test "negative_number_representable_with_bits_test":
    check not representableWithBits(big -9, 1, false)
    check not representableWithBits(big -9, 500, false)
    check representableWithBits(big -9, 5, true)
    check representableWithBits(big -9, 6, true)
    check not representableWithBits(big -9, 4, true)
    check not representableWithBits(big -9, 3, true)

  test "zero_representable_with_bits_test":
    check not representableWithBits(big 0, 0, false)
    check not representableWithBits(big 0, 0, true)
    check representableWithBits(big 0, 1, false)
    check representableWithBits(big 0, 1, true)

  test "number_representable_with_sign_test":
    check representableWithBits(big 8, 4, false)
    check not representableWithBits(big 8, 4, true)
    check representableWithBits(big 8, 5, true)
    check not representableWithBits(big -8, 100, false)
    check not representableWithBits(big -8, 3, true)
    check representableWithBits(big -8, 4, true)
    check not representableWithBits(big -9, 4, true)
    check representableWithBits(big -9, 5, true)

func readSize(size: int): ReadSize =
  ReadSize(kind: rsConstantBits, vConstantBits: big size)

func bits(values: varargs[int]): IntBits =
  ## `bitvec![u8, Msb0; ...]`.
  result = IntBits(ok: true)
  for value in values: result.bits.add value == 1

func repeated(value, count: int): IntBits =
  ## `bitvec![u8, Msb0; value; count]`.
  result = IntBits(ok: true)
  for _ in 1 .. count: result.bits.add value == 1

func fromBytes(bytes: varargs[int]): IntBits =
  ## `BitVec::<u8, Msb0>::from_vec(...)`.
  result = IntBits(ok: true)
  for b in bytes:
    for i in countdown(7, 0): result.bits.add ((b shr i) and 1) == 1

suite "int_to_bits":
  test "int_to_bits_size_too_big":
    check intToBits(big 0, readSize(65535 + 1), enBig, true) ==
      IntBits(ok: false, error: IntToBitsError(kind: ibExceedsMaximumSize))

  test "int_to_bits_zero":
    check intToBits(big 0, readSize(3), enBig, false) == repeated(0, 3)
    check intToBits(big 0, readSize(3), enLittle, false) == repeated(0, 3)
    check intToBits(big 0, readSize(10), enBig, false) == repeated(0, 10)
    check intToBits(big 0, readSize(10), enLittle, false) == repeated(0, 10)

  test "int_to_bits_positive":
    # Exact match
    check intToBits(big 0xff00, readSize(16), enBig, false) == fromBytes(0xff, 0x00)
    check intToBits(big 0xff00, readSize(16), enLittle, false) == fromBytes(0x00, 0xff)
    check intToBits(big 0b11_1111_0000, readSize(10), enBig, false) ==
      bits(1, 1, 1, 1, 1, 1, 0, 0, 0, 0)
    check intToBits(big 0b11_1111_0000, readSize(10), enLittle, false) ==
      bits(1, 1, 1, 1, 0, 0, 0, 0, 1, 1)
    # Too few bits in int
    check intToBits(big 0xff, readSize(12), enBig, false) ==
      bits(0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1)
    check intToBits(big 0xff, readSize(12), enLittle, false) ==
      bits(1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0)

  test "int_to_bits_signed":
    check intToBits(big -128, readSize(12), enBig, true) ==
      bits(1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0)
    check intToBits(big -128, readSize(12), enLittle, true) ==
      bits(1, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1)

suite "strings":
  test "escapes":
    check convertStringEscapeChars("a\\nb\\t\\\"\\\\\\u{1F600}\\u{zz}\\q") ==
      "a\nb\t\"\\\u{1F600}u{zz}q"
    check convertStringEscapeChars("\\u{110000}") == "u{110000}"
    check convertStringEscapeChars("\\u{0000000041}") == "A"
  test "utf16 and utf32":
    check lengthUtf16("a\u{1F600}") == 3
    check lengthUtf32("a\u{1F600}") == 2
    check stringToUtf16Bytes("\u{1F600}", enBig) == @[0xD8'u8, 0x3D, 0xDE, 0x00]
    check stringToUtf16Bytes("a", enLittle) == @[0x61'u8, 0x00]
    check stringToUtf32Bytes("a", enBig) == @[0'u8, 0, 0, 0x61]

# -- printer.rs -------------------------------------------------------------------

func makeVariable(id: int): Variable =
  ## Create a variable with a dummy type, for ease of writing tests
  Variable(id: id, typ: Type(kind: tpTuple, vTuple: TypeTuple(elements: @[])))

func field(variable: Variable, label: Option[string]): VariantField =
  VariantField(variable: variable, label: label)

func getMapping(terms: seq[Term]): Table[int, int] =
  for index, term in terms:
    result[term.variable.id] = index

func variant(variable: Variable, name, module: string, fields: seq[VariantField] = @[]): Term =
  Term(kind: tmVariant, vVariant: TermVariant(
    variable: variable, name: name, module: module, fields: fields))

func infinite(variable: Variable): Term =
  Term(kind: tmInfinite, vInfinite: TermInfinite(variable: variable))

func emptyList(variable: Variable): Term =
  Term(kind: tmEmptyList, vEmptyList: TermEmptyList(variable: variable))

func list(variable, first, rest: Variable): Term =
  Term(kind: tmList, vList: TermList(variable: variable, first: first, rest: rest))

suite "printer":
  test "test_value_in_current_module":
    var names = initNames()
    names.namedConstructorInScope("module", "Wibble", "Wibble")
    let printer = newPrinter("module", names.borrow)
    let subjects = @[makeVariable(0)]
    let terms = @[variant(subjects[0], "Wibble", "module")]
    check printer.printTerms(subjects, terms, getMapping(terms)) == "Wibble"

  test "test_value_in_current_module_with_arguments":
    var names = initNames()
    names.namedConstructorInScope("module", "Wibble", "Wibble")
    let printer = newPrinter("module", names.borrow)
    let var1 = makeVariable(1)
    let var2 = makeVariable(2)
    let subjects = @[makeVariable(0)]
    let terms = @[
      variant(subjects[0], "Wibble", "module",
        @[field(var1, none(string)), field(var2, none(string))]),
      emptyList(var1),
      infinite(var2)]
    check printer.printTerms(subjects, terms, getMapping(terms)) == "Wibble([], _)"

  test "test_value_in_current_module_with_labelled_arguments":
    var names = initNames()
    names.namedConstructorInScope("module", "Wibble", "Wibble")
    let printer = newPrinter("module", names.borrow)
    let var1 = makeVariable(1)
    let var2 = makeVariable(2)
    let subjects = @[makeVariable(0)]
    let terms = @[
      variant(subjects[0], "Wibble", "module",
        @[field(var1, some("list")), field(var2, some("other"))]),
      emptyList(var1),
      infinite(var2)]
    check printer.printTerms(subjects, terms, getMapping(terms)) == "Wibble(list: [], other:)"

  test "test_module_alias":
    var names = initNames()
    check names.importedModule("mod", "shapes", SrcSpan(start: 50, stop: 60)).isNone
    let printer = newPrinter("module", names.borrow)
    let subjects = @[makeVariable(0)]
    let terms = @[variant(subjects[0], "Rectangle", "mod")]
    check printer.printTerms(subjects, terms, getMapping(terms)) == "shapes.Rectangle"

  test "test_unqualified_value":
    var names = initNames()
    names.namedConstructorInScope("regex", "Regex", "Regex")
    let printer = newPrinter("module", names.borrow)
    let arg = makeVariable(1)
    let subjects = @[makeVariable(0)]
    let terms = @[
      variant(subjects[0], "Regex", "regex", @[field(arg, none(string))]),
      infinite(arg)]
    check printer.printTerms(subjects, terms, getMapping(terms)) == "Regex(_)"

  test "test_unqualified_value_with_alias":
    var names = initNames()
    names.namedConstructorInScope("regex", "Regex", "Reg")
    names.namedConstructorInScope("gleam", "None", "None")
    let printer = newPrinter("current_module", names.borrow)
    let arg = makeVariable(1)
    let subjects = @[makeVariable(0)]
    let terms = @[
      variant(subjects[0], "Regex", "regex", @[field(arg, none(string))]),
      variant(arg, "None", "gleam")]
    check printer.printTerms(subjects, terms, getMapping(terms)) == "Reg(None)"

  test "test_list_pattern":
    var names = initNames()
    names.namedConstructorInScope("module", "Type", "Type")
    let printer = newPrinter("module", names.borrow)
    let var1 = makeVariable(1)
    let var2 = makeVariable(2)
    let var3 = makeVariable(3)
    let subjects = @[makeVariable(0)]
    let terms = @[
      list(subjects[0], var1, var2),
      variant(var1, "Type", "module"),
      list(var2, var3, makeVariable(4)),
      infinite(var3)]
    check printer.printTerms(subjects, terms, getMapping(terms)) == "[Type, _, ..]"

  test "test_multi_pattern":
    var names = initNames()
    names.namedConstructorInScope("gleam", "Ok", "Ok")
    names.namedConstructorInScope("gleam", "False", "False")
    let printer = newPrinter("module", names.borrow)
    let subjects = @[makeVariable(0), makeVariable(1), makeVariable(2)]
    let terms = @[
      variant(subjects[0], "Ok", "gleam", @[field(makeVariable(3), none(string))]),
      variant(subjects[2], "False", "gleam")]
    check printer.printTerms(subjects, terms, getMapping(terms)) == "Ok(_), _, False"

# -- The oracle ---------------------------------------------------------------------

import std/[json, os, strutils]
import ./exhaustiveness_oracle

suite "the reference case compiler":
  test "every case recorded from upstream's type checker tests":
    # tests/golden/exhaustiveness/oracle.jsonl, written by
    # `bash tools/exhaustoracle.sh --golden`.
    let golden = currentSourcePath().parentDir / "golden" / "exhaustiveness" / "oracle.jsonl"
    var cases, failed = 0
    for line in lines(golden):
      if line.strip.len == 0: continue
      let module = parseJson(line)
      for index, record in module["records"].elems:
        inc cases
        let mismatches = checkRecord(record)
        if mismatches.len > 0:
          inc failed
          checkpoint module["name"].getStr & " #" & $index & ": " & mismatches[0].what
    check failed == 0
    check cases > 400
