## devlog: 2 Dec 2026 N | Every case, covered | Gleam's case compiler in Nim: the decision trees, the missing patterns and the patterns that can never match, identical to the Rust on every case of upstream's tests and on forty thousand random ones. The only differences left are the Rust disagreeing with itself.
## kind: port
import std/[json, options, os, sequtils, strformat, strutils, tables]
import nimib
import tabelline, tabelline/nimib
import ../blocks
import gleam_in_nim/exhaustiveness
import gleam_in_nim/exhaustiveness/missing_patterns
import ../../tests/exhaustiveness_oracle

nbInit
nb.usePost()

const repo = currentSourcePath.parentDir.parentDir.parentDir
let golden = repo / "tests" / "golden" / "exhaustiveness" / "oracle.jsonl"
let checks = parseFile(currentSourcePath.parentDir / "data" / "exhaustiveness" / "checks.json")

# The recorded cases, by the name of the test they come from.
var modules = initOrderedTable[string, JsonNode]()
var recorded = 0
for line in lines(golden):
  if line.strip.len == 0: continue
  let module = parseJson(line)
  modules[module["name"].getStr] = module
  recorded += module["records"].len

proc testsFrom(file: string): int =
  for name in modules.keys:
    if name.startsWith(file & ":"): inc result

var fuzzCases, fuzzDifferent, fuzzOnZero = 0
for run in checks["fuzz"]:
  fuzzCases += run["cases"].getInt
  fuzzDifferent += run["different"].getInt
  fuzzOnZero += run["different_on_zero"].getInt

proc nimLines(path: string): int = readFile(repo / path).strip.countLines

let rustLines = 4450 + 219 + 513 # exhaustiveness.rs, missing_patterns.rs, printer.rs at the pin
let portLines = nimLines("src/gleam_in_nim/exhaustiveness.nim") +
  nimLines("src/gleam_in_nim/exhaustiveness/in_tree.nim") +
  nimLines("src/gleam_in_nim/exhaustiveness/missing_patterns.nim") +
  nimLines("src/gleam_in_nim/exhaustiveness/printer.nim")

# -- A short way to print a decision tree -------------------------------------------

proc bits(offset: Offset): string =
  let constant = offset.constantBits
  if constant.isSome: $constant.get else: "a size known at run time"

proc valueText(value: BitArrayMatchedValue): string =
  case value.kind
  of bmLiteralInt: $value.vLiteralInt.value
  of bmLiteralFloat: value.vLiteralFloat
  of bmLiteralString: "\"" & value.vLiteralString.value & "\""
  of bmVariable: "anything, bound to " & value.vVariable
  of bmDiscard: "anything"
  of bmAssign: valueText(value.vAssign.value[]) & " as " & value.vAssign.name

proc bitText(test: BitArrayTest): string =
  ## One test of a bit array pattern, in words.
  case test.kind
  of btSize:
    let size = test.vSize
    "is " & (if size.operator == soEqual: "exactly " else: "at least ") & bits(size.size) &
      " bits long"
  of btMatch:
    let read = test.vMatch.readAction
    let size = read.size.constantBits
    "has " & valueText(test.vMatch.value) & " in the " &
      (if size.isSome: $size.get else: "variable number of") & " bits from bit " & bits(read.`from`)
  of btCatchAllIsBytes: "has whole bytes in the rest"
  of btReadSizeIsNotNegative: "has a size to read that is not negative"
  of btSegmentIsFiniteFloat: "has a finite float to read"

proc reach(reachability: Reachability): string =
  case reachability.kind
  of reaReachable: "reachable"
  of reaUnreachable:
    case reachability.vUnreachable.kind
    of uprDuplicatePattern: "unreachable: an earlier clause matches the same values"
    of uprImpossibleVariant: "unreachable: the value cannot be this variant"
    of uprImpossibleSegments: "unreachable: a segment can never match"

proc checkText(check: RuntimeCheck): string =
  case check.kind
  of rcInt: $check.vInt.intValue
  of rcFloat: $check.vFloat.floatValue.value
  of rcString: "\"" & check.vString.value & "\""
  of rcStringPrefix:
    "\"" & check.vStringPrefix.prefix & "\" <> v" & $check.vStringPrefix.rest.id
  of rcTuple: "#(" & check.vTuple.elements.mapIt("v" & $it.id).join(", ") & ")"
  of rcBitArray: bitText(check.vBitArray.test)
  of rcVariant:
    let name = check.vVariant.match.variantName
    if check.vVariant.fields.len == 0: name
    else: name & "(" & check.vVariant.fields.mapIt("v" & $it.id).join(", ") & ")"
  of rcNonEmptyList:
    "[v" & $check.vNonEmptyList.first.id & ", ..v" & $check.vNonEmptyList.rest.id & "]"
  of rcEmptyList: "[]"

proc sketch(tree: Decision, indent = ""): string =
  ## The tree as questions: `v0 is ...` and what happens next.
  case tree.kind
  of deRun: indent & "run clause " & $tree.vRun.body.clauseIndex & "\n"
  of deFail: indent & "no clause matches\n"
  of deGuard:
    indent & "if the guard of clause " & $tree.vGuard.guard & " is true: run it\n" &
      indent & "otherwise:\n" & sketch(tree.vGuard.ifFalse[], indent & "  ")
  of deSwitch:
    let switch = tree.vSwitch
    var text = ""
    for (check, next) in switch.choices:
      let verb = if check.kind == rcBitArray: " " else: " is "
      text.add indent & "v" & $switch.`var`.id & verb & checkText(check) & ":\n"
      text.add sketch(next, indent & "  ")
    case switch.fallbackCheck.kind
    of fcRuntimeCheck:
      text.add indent & "v" & $switch.`var`.id & " is " &
        checkText(switch.fallbackCheck.vRuntimeCheck.check[]) & " (the only one left):\n"
    of fcInfiniteCatchAll, fcCatchAll:
      text.add indent & "anything else:\n"
    text.add sketch(switch.fallback[], indent & "  ")
    text

proc source(test: string): string = modules[test]["src"].getStr.strip
proc record(test: string, index = 0): JsonNode = modules[test]["records"][index]

proc compileRecorded(test: string, index = 0): (CompileCaseResult, seq[string]) =
  ## Runs the port's case compiler on a recorded case: the result, and the
  ## missing patterns as the error would list them.
  let compiled = compileRecord(record(test, index))
  (compiled.result, compiled.result.missingPatterns(compiled.environment))

nbText: fmt"""
## The short version

- **What**: when Gleam type checks a `case`, it hands the patterns to a *case compiler*. That
  compiler turns them into a decision tree, the order of questions to ask of a value to find
  the first clause that matches. From the tree it learns the two things a programmer gets
  told about: the values no clause matches ("this case is not exhaustive") and the clauses no
  value can reach ("this pattern is unreachable"). The code generators then use the same tree
  to write the Erlang and the JavaScript. All of that is now in Nim: {rustLines} lines of Rust
  in three files, {portLines} lines of Nim in four.
- **Checked how**: the case compiler needs a type checker to feed it, and the type checker is
  still being ported. So the reference compiler feeds both. A patched copy of the Rust compiler
  records every case it compiles while it checks upstream's own tests: what went into its case
  compiler and what came out. The port reads the same input, and its output must be the same,
  byte for byte. On the {recorded} distinct cases of {modules.len} test modules (all
  {testsFrom("exhaustiveness")} of upstream's exhaustiveness tests among them), it is.
- **And then at random**: a small generator of random `case` expressions made
  {fuzzCases} more. The port and the Rust agree on all of them but {fuzzDifferent}, and those
  {fuzzDifferent} turned out to be the Rust disagreeing with itself: run it again on the same
  code and it may answer differently. The culprit is the number zero, which has two signs.

This post is the port's side of an earlier one. If decision trees are new to you, read
[Checking a case](../checking-a-case/) first: it builds a small case compiler from scratch.
This one is about what the real one does on top of that.
"""

nbText: """
## A tree you can read

Here is one of upstream's tests. The `case` forgets two kinds of list:
"""

let listTest = "exhaustiveness:337 list_one_two"
nbText: fmt"""
```gleam
{source(listTest)}
```

The tree the port builds for it, printed as questions (`v0` is the value matched on, and every
`v` after it is a part of a value the tree has already taken apart):
"""

nbCode:
  let (listCase, listMissing) = compileRecorded(listTest)
  echo sketch(listCase.compiledCase.tree)
  echo "missing: ", listMissing

nbText: """
Every path that ends in "no clause matches" is a missing pattern. The printer walks back up
the path to say which values lead there, in Gleam: `[]` and a list of three or more. The
error the type checker prints lists exactly those, in that order.

A clause that the tree never reaches is the other diagnosis. In this test the second clause
is a string that starts with a prefix the first clause has already taken:
"""

let prefixTest = "exhaustiveness:1589 unreachable_prefix_pattern_after_prefix"
nbText: fmt"""
```gleam
{source(prefixTest)}
```
"""

nbCode:
  let (prefixCase, _) = compileRecorded(prefixTest)
  echo sketch(prefixCase.compiledCase.tree)
  for clause in 0 ..< 3:
    echo "clause ", clause, ": ", reach(prefixCase.isReachable(clause, 0))

nbText: """
## What the real one adds

The from-scratch post's compiler knows constructors, numbers and strings. Gleam's has five
more things to think about, and they are most of its 4,450 lines.

**Which variable to ask about first.** A clause tests several variables. The order of the
questions changes the size of the tree, never its meaning, so Gleam picks with a heuristic
taken from Maranget's paper: among the tests of the first clause, the one on the variable
that splits into the fewest branches (a list, two, before an `Int`, infinitely many), and on a
tie the variable that the clauses test most often. The tree has to be the same as the Rust's,
not just as good, because the code generators turn it into code: the port picks exactly the
same way, ties included.

**Strings that start with something.** `"ab" <> rest` and `"abc" <> rest` overlap: a string
that matches the second also matches the first. The compiler keeps the prefixes it has met in
a trie (a tree of strings by their characters) to find, for each new prefix or literal, the
ones it overlaps with. That is how it knows `"wibble"` cannot run after `"wib" <> _`. Upstream
uses the Rust crate `radix_trie`; the port has a small trie of its own that answers the same
three questions in the same order.

**Variants the checker already knows.** If the type checker has worked out that a value is
`Ok`, matching it against `Error` is reported as impossible. The case compiler gets that
knowledge with the type, and checks for it on every variant test.

**Bit arrays.** The hardest part by far. A bit array pattern is a series of reads (8 bits
here, a float there, then as many bits as the variable `size` says) and each read is a test
that can fail. The compiler does not turn them into a many-way switch. It takes one test at a
time and splits in two: the clauses that can still match if the test passes, and the ones that
can if it fails. To do that it must know when one test implies another. `<<1, _:bits>>` after
`<<1, 2>>` is still reachable; `<<1, 2>>` after `<<1, _:bits>>` is not. It works this out by
comparing the bits two literal segments would read where they overlap, at offsets that may
include variables. It also catches segments that can never match at all: `<<300:8>>` does not
fit in 8 bits, so the clause is unreachable, and the warning says why.

**Specialising constructors.** To look inside `Ok(x)` the compiler needs the type of `x`. It
takes the constructors of the custom type and replaces the type's parameters with the
arguments of this particular use, so `Result(Int, String)` gives `Ok(Int)` and `Error(String)`.
"""

let bitTest = "exhaustiveness:1687 bit_array_overlapping_patterns_are_redundant"
nbText: fmt"""
A bit array case from upstream's tests. The second clause can never run: it reads the same
16 bits after the `1` as the first clause, only written as 8 units of 2 bits.

```gleam
{source(bitTest)}
```
"""

nbCode:
  let (bitCase, _) = compileRecorded(bitTest)
  echo sketch(bitCase.compiledCase.tree)
  for clause in 0 ..< record(bitTest)["clauses"].len:
    echo "clause ", clause, ": ", reach(bitCase.isReachable(clause, 0))

nbNote("""
The tree is a binary one for bit arrays: each question is one test of one segment, and
"anything else" holds every clause that the failed test does not rule out. The full printout
of the tree (`{:#?}`, as the comparison sees it) has the offsets and sizes of every read.
""", nkGleam, "How Gleam does it")

nbText: """
## How it was checked

The port of the parser was compared with the Rust on source code: same text in, same tree
out. The case compiler is in the middle of the pipeline, and what comes before it, the type
checker, is not ported yet. So the comparison has to start from typed patterns, and the only
thing that can make those today is the Rust compiler.

The test is in `tests/differential/exhaustiveness`. Its build script copies the pinned Rust
checkout and changes three lines of it: right after the type checker compiles a `case` or a
`let`, it calls a recorder. The recorder writes, as JSON:

- what went in: the types of the subjects, the typed patterns of each clause, which clauses
  have a guard, the constructors of every custom type the compiler might look up, and how the
  module names them (to print `option.Some` or `Some`);
- what came out: the decision tree as Rust's `{:#?}` prints it, whether a pattern is missing,
  the missing patterns as the error lists them, and for every pattern of every clause whether
  it is reachable, and if not why.

The port reads the first half, builds the same Nim values, runs its own case compiler and
prints the result with the same `{:#?}`. Two things are put in order before comparing, on
both sides: the entries of a map (Rust's `HashMap` prints in an order of its own) and the
`BitVec` of a literal segment (Rust prints its address in memory).
"""

block:
  type Row = object
    source: string
    modules, cases, identical: int
  var rows = @[Row(source: "upstream's type checker tests", modules: modules.len,
    cases: recorded, identical: recorded)]
  for run in checks["fuzz"]:
    let cases = run["cases"].getInt
    rows.add Row(source: "random cases, seed " & $run["seed"].getInt,
      modules: run["modules"].getInt - run["modules_not_parsed"].getInt,
      cases: cases, identical: cases - run["different"].getInt)
  let t = tabella(rows, rownameCol = "source"):
    tabHeader "The port against the Rust", "cases compiled by both, and identical results"
    fmtInteger()
    tabSourceNote "A case is identical when the tree, the missing patterns and the reachability of every pattern are the same. Upstream's cases are counted once even when several tests compile the same one. Random modules that do not parse are left out."
    optCssTheme()
  nbTable t

nbText: fmt"""
The {recorded} cases from upstream's tests are kept in the repository
(`tests/golden/exhaustiveness/oracle.jsonl`), so CI checks them on every run without cargo.
The random ones come from `tools/exhaustfuzz.nim`: modules of ten functions each, with one or
two subjects of made-up types (ints, floats, strings, bit arrays, lists, tuples, `Result`, two
custom types) and patterns drawn at random, segment options and string prefixes included.
`bash tools/exhaustoracle.sh` builds the recorder and runs all of it again.

## Zero, twice

All {fuzzDifferent} random cases that differed have a `-0.0` pattern, and in {fuzzOnZero} of
them the difference is exactly where a `0.0` and a `-0.0` meet. Here is the smallest version:
"""

nbText: fmt"""
```gleam
{checks["zero"]["source"].getStr.strip}
```

Is the second clause reachable? The compiler treats the two as different patterns almost
always, and the target agrees: on the BEAM since OTP 27, `0.0` and `-0.0` no longer match each
other (we know this from the OTP 27 release notes, which we could not open from here to
link). So it should be. The Rust compiler,
run {checks["zero"]["runs"].getInt} times on this module, said reachable
{checks["zero"]["reachable"].getInt} times and unreachable {checks["zero"]["unreachable"].getInt}
times. Same input, different answers.
"""

nbNote(fmt"""
The compiler keeps the choices it has made so far in a `HashMap`, keyed by the check. For a
float the check holds the value, and the value's `Hash` hashes its bits, while its equality is
the float's: `0.0 == -0.0` is true, but the two have different bits. A Rust `HashMap` looks a
key up by hash first and equality second, so `-0.0` finds `0.0` only when their hashes happen
to collide in the table, and the hash is seeded at random each time the compiler runs. Most
runs keep them apart; about one in {checks["zero"]["runs"].getInt div checks["zero"]["unreachable"].getInt}
merges them, and the clause is reported as unreachable.

We checked that this is the whole story: the {checks["rerun"]["modules"].getInt} random modules
that differed were compiled {checks["rerun"]["runs"].getInt} more times, and the cases that
differed moved around from run to run ({checks["rerun"]["differences_over_all_runs"].getInt}
differences over all those runs, each in a module with a `-0.0`).
""", nkWarning, "Why the Rust changes its mind")

nbNote("""
The port keeps the hash of the bits and compares hashes first, like the Rust, but its table is
not seeded at random, so `0.0` and `-0.0` are always two choices: the answer the Rust gives
in the large majority of runs. That is recorded in the divergences list. Whether to tell the
Gleam team is Pietro's call: the bug is theirs, and the project does not report upstream.
""", nkNim, "What the port does")

nbText: """
## Notes from the port

- **Two files that need each other.** `missing_patterns.rs` defines the `Term`s that
  `printer.rs` prints, and calls the printer. Nim modules cannot import each other, so the
  printer is an include file of `missing_patterns.nim`.
- **Names that clash.** The case compiler's own `Pattern` (a pattern simplified for the
  compiler, kept in an arena) has the same name as the syntax tree's `Pattern`, and so do its
  variants. Upstream they live in different modules; here only the compiler uses its own, so
  it is not exported.
- **Hash maps whose order shows.** Where upstream keeps a `HashMap` that ends up in the tree
  (the labels of a variant's fields, the variables of an offset), the port keeps an
  `OrderedTable`, and the comparison sorts both sides (decision 0012).
- **A Rust `{:#?}` for more shapes.** The port prints its values as Rust would, to compare
  them. This step taught that printer maps and sets, variants with several fields, and the
  `RefCell` inside a type variable.
- **A stand-in for the environment.** The case compiler asks the type checker's environment
  three things: the module being checked, its names, the constructors of a type. Until the
  environment is ported, a small `CaseEnvironment` object answers them; the types step will
  make the real environment inherit it.

## What this changes for the port

- The type checker can now check `case` and `let` for exhaustiveness, and give every typed
  `case` its compiled tree, as upstream does.
- The Erlang and JavaScript generators will read that tree to write pattern matching code;
  its shape is the Rust's, so their output can be compared byte for byte too.
- The recorder is a pattern for testing a stage whose input comes from a stage not yet
  ported: patch a copy of the reference to log what crosses the boundary.
- Open for Pietro: whether to report the `0.0` and `-0.0` behaviour to Gleam (the module above
  is the whole reproduction).

## Sources

- The port: `src/gleam_in_nim/exhaustiveness.nim`, `exhaustiveness/in_tree.nim`,
  `exhaustiveness/missing_patterns.nim`, `exhaustiveness/printer.nim`.
- Upstream at the pin: [exhaustiveness.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/exhaustiveness.rs),
  [missing_patterns.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/exhaustiveness/missing_patterns.rs),
  [printer.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/exhaustiveness/printer.rs),
  and the tests in [type_/tests/exhaustiveness.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/tests/exhaustiveness.rs).
- The papers upstream builds on, as its module comment credits them: Jules Jacobs,
  [How to compile pattern matching](https://julesjacobs.com/notes/patternmatching/patternmatching.pdf);
  Per Gustafsson and Konstantinos Sagonas, [Efficient manipulation of binary data using pattern
  matching](https://user.it.uu.se/~kostis/Papers/JFP_06.pdf); Luc Maranget,
  [Compiling Pattern Matching to good Decision Trees](https://www.cs.tufts.edu/~nr/cs257/archive/luc-maranget/jun08.pdf).
  Its first decision tree came from Yorick Peterse's
  [pattern-matching-in-rust](https://github.com/yorickpeterse/pattern-matching-in-rust).
- The checks: `tests/differential/exhaustiveness` (the recorder and its driver),
  `tools/exhaustcases.nim`, `tools/exhaustfuzz.nim`, `tools/exhaustcheck.nim`,
  `tools/exhaustoracle.sh`; the numbers of the random runs are in
  `docs/devlog/data/exhaustiveness/checks.json`.
"""

nbSave
