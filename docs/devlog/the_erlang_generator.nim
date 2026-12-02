## devlog: 2 Dec 2026 Q | Gleam, written in Erlang | The port's Erlang code generator: the whole of upstream's, ported in one step and checked on every typed module upstream's tests make, before the port can type a module of its own.
## kind: port
import std/[os, strutils, tables]
import nimib
import ../blocks
import ../../tools/erlgencheck

nbInit
nb.usePost()

const root = currentSourcePath().parentDir.parentDir.parentDir
const golden = root / "tests" / "golden" / "erlang"
let erlgen = readFile(currentSourcePath().parentDir / "data" / "the_erlang_generator" /
  "erlgen.out.txt").strip

proc numbers(line: string): seq[int] =
  for word in line.replace(",", " ").splitWhitespace:
    if word.allCharsInSet(Digits): result.add parseInt(word)

proc thousands(n: int): string = insertSep($n, ',')

proc linesOf(path: string): int = readFile(root / path).countLines

let
  outLines = erlgen.splitLines
  readCases = numbers(outLines[0])[0]
  assertErlCases = numbers(outLines[1])[0]
  otherCases = numbers(outLines[2])[0]
  snapshotsReproduced = numbers(outLines[3])[0]
  rustLines = linesOf("reference/gleam/compiler-core/src/erlang.rs") +
    linesOf("reference/gleam/compiler-core/src/erlang/pattern.rs") +
    linesOf("reference/gleam/compiler-core/src/erlang/echo.rs")
  nimLines = linesOf("src/gleam_in_nim/erlang.nim") +
    linesOf("src/gleam_in_nim/erlang/pattern.nim") +
    linesOf("src/gleam_in_nim/erlang/echo.nim")

# The recorded cases of tests/test_erlang.nim: a Gleam source, the typed tree
# upstream made of it, and what upstream generated.
let sources = readSources(golden / "assert_erl.txt")
var cases: Table[string, OracleCase]
for c in readOracle(golden / "assert_erl.expected"): cases[c.name] = c

proc gleamSource(name: string): string = sources[name].strip

proc portErlang(name: string): string =
  ## The port's Erlang for a case, without the module header.
  let lines = generate(cases[name], sources[name]).erlang.splitLines
  var start = 0
  while start < lines.len and (lines[start].startsWith("-module") or
      lines[start].startsWith("-compile") or lines[start].startsWith("-export") or
      lines[start].len == 0):
    inc start
  lines[start .. ^1].join("\n")

nbText: """
## The short version

- The **code generator** is the stage that writes the output: it takes a Gleam module that the
  type checker has understood (the *typed tree*) and writes the Erlang the BEAM will run.
  Upstream's is `erlang.rs` and two small files beside it, """ & thousands(rustLines) & """ lines
  of Rust; the port is """ & thousands(nimLines) & """ lines of Nim, and it is **all of it**:
  functions, expressions, patterns, guards, bit arrays, type specs, records, documentation,
  `assert`, `echo`.
- The port cannot type a module yet (inference is being written by another thread). So a small
  Rust program types each module with upstream's checker and **prints the typed tree**; the
  port reads it back and generates. On the """ & thousands(assertErlCases) & """ modules of
  upstream's Erlang tests and """ & thousands(otherCases) & """ modules of its other tests, the
  Erlang text, the binary output and the record headers are **identical, byte for byte**.
  Every one of the """ & $(snapshotsReproduced + 6) & """ Erlang snapshots upstream keeps reproduces.
- Three roadmap steps (*modules, functions, expressions*, *patterns, case, guards, bit arrays*,
  *records, type specs, docs, assert, echo*) are **done** in this one.

## What the generator does

Most of Gleam maps onto Erlang one to one: a function is a function, a tuple a tuple, a `case`
a `case`. The generator's work is in the places where the two languages disagree. Here is one.
In Gleam, dividing by zero gives zero; in Erlang it crashes. So when the generator cannot see
that the divisor is not zero, it checks:
"""

nbCode:
  echo gleamSource("binops:int_divide_with_no_side_effect")
  echo portErlang("binops:int_divide_with_no_side_effect")

nbText: """
That is the Nim generator writing, on the typed tree upstream made of that one line. When the
divisor is a literal zero, there is nothing to check, but the left side must still run, in
case it does something:
"""

nbCode:
  echo gleamSource("binops:int_divide_side_effecting_function_by_zero")
  echo portErlang("binops:int_divide_side_effecting_function_by_zero")

nbText: """
Strings are another place. A Gleam string is UTF-8 bytes, and Gleam lets you write any string
into a bit array as UTF-16 or UTF-32. Erlang allows that only for a string literal, so for a
variable the generator calls Erlang's `unicode` module to convert:
"""

nbCode:
  let utf16Gleam = gleamSource("bit_arrays:variable_utf16_little_string")
  let utf16Erlang = portErlang("bit_arrays:variable_utf16_little_string")

nbText: """
```gleam
""" & utf16Gleam & """

```

```erlang
""" & utf16Erlang & """

```

(Shown as text rather than as the output of the block above: nimib does not escape a block's
output, and a page would lose the `<<` of a bit array.)

There are many such decisions in `erlang.rs`: names that would clash with Erlang's
reserved words (`receive`, `div`), variables renamed when Gleam shadows them (`X`, `X@1`),
type variables used once printed as `_`, constants inlined where they are used, private
functions referenced only from a constant kept alive, the error map that `panic`, `todo`,
`let assert` and `assert` throw, with the file, the module, the function and the line.

## One generator, two outputs

[The Erlang builder](../the-erlang-builder/) and [the same calls in bytes](../the-same-calls-in-bytes/)
ported the two *builders*: one writes Erlang text, the other the same program as Erlang's
abstract format, the bytes `gleam build` hands to the Erlang compiler. The generator calls one
builder or the other through the same calls, so the port's generator is generic over the
builder, as upstream's is over its `ErlangBuilder` trait. The same case, through both:
"""

nbCode:
  let c = cases["binops:int_divide_with_no_side_effect"]
  let both = generate(c, sources[c.name])
  echo both.erlang.len, " characters of Erlang, ",
    both.abstr.replace("\n", "").len div 2, " bytes of abstract format"
  echo "the same as upstream: ", differences(c, both).len == 0

nbText: """
## Checking it before the port can type

A code generator is easy to check once you have the stages before it: compile a program and
compare. The port does not have a type checker yet, and building one first would have left
this stage waiting. Upstream's tests, though, all start from Gleam source.

So the test asks upstream to do the typing. `tests/differential/erlang` is a small Rust program
that links upstream's compiler, exactly as upstream's own `assert_erl!` tests do: it parses and
types a module, then prints three things. The typed tree, with Rust's `{:#?}`; the Erlang
upstream generates; and the same in bytes. On the Nim side, `tools/debugread.nim` reads the
printed tree back into the port's own types (the typed tree was ported in
[an earlier step](../the-typed-tree/)), and the port's generator runs on it.

The first check is that the reading loses nothing: the tree, printed again by the port, must be
the same text. Then the generated output must be the same bytes.
"""

nbNote("""
Upstream's generator takes a typed tree that its type checker made; the port's takes one that
upstream's type checker made, printed and read back. So this tests the generator alone. When
the port's checker lands, the same cases will test the two together, and the recorded typed
trees can show where a difference starts.
""", nkInfo, "What this tests, and what it does not")

nbText: """
## Translating it

`erlang.rs` is long but regular, and the translation followed the porting guide. Three things
were worth a note.
"""

nbNote("""
Rust lets a block declare `let clause = ...` again and again, each new `clause` hiding the
last, often of a different type: `start_case_clause` gives one kind of handle,
`end_clause_pattern` another. Nim refuses a second `let` of the same name in one scope. The
port gives them new names (`clause2`, `clause3`) or puts each in a `block:`. The types differ
only with the binary builder, so the text builder alone would not have caught it: the test
compiles and runs both.
""", nkNim, "Shadowing")

nbNote("""
Upstream's generator is mutually recursive: an expression contains a case, a case a pattern, a
pattern a constant, a constant an expression. Rust does not care in what order functions are
written. Nim reads top to bottom, and in a generic proc it wants every proc it calls declared
before. The port declares them first (about fifty forward declarations), and `pattern.rs`
becomes a file included into `erlang.nim`, as it is a submodule of it upstream.
""", nkNim, "Order")

nbNote("""
`echo.rs` is 1,830 lines of builder calls that write the Erlang functions `echo` needs to print
any value at runtime (`echo`, `echo@inspect` and fifteen helpers). It was translated by a throwaway
script, one Rust statement to one Nim statement, then fixed by hand where the script could not
follow. It is checked like the rest: upstream snapshots the helpers, and the output is the same.
""", nkNim, "1,830 lines of echo")

nbText: """
## The tests

`tools/erlgen.sh` runs it all: it harvests the cases from upstream's test files, runs the
oracle, reads every typed tree back, generates with both builders and compares; then it
compares with upstream's snapshots too.

```
""" & erlgen & """
```

The first line is the reading: """ & thousands(readCases) & """ typed modules, printed back
identical. The second is the generator on upstream's own Erlang tests (with the record headers
of each module); the third on the modules of the JavaScript, TypeScript declaration and warning
tests, which are good Gleam programs too. The last compares with the snapshot files themselves:
the six snapshots without a source (five tests of `record_definition`, and the echo helpers)
are replayed as unit tests in `tests/test_erlang.nim`.

To see the test fail, I changed one operator of the generator by hand (`*` became `**`): four
modules came out different, as they should. CI has no cargo, so it replays 396 recorded cases,
the small ones, with their typed trees.

## What this changes for the port

- New in `src/gleam_in_nim/`: `erlang.nim`, `erlang/pattern.nim` and `erlang/echo.nim`, all
  `conformant`. The coverage row of `compiler-core/erlang` is done.
- The roadmap steps *Erlang backend: modules, functions, expressions*, *patterns, case, guards,
  bit arrays* and *records, type specs, docs, assert, echo* are done together: the generator is
  one file upstream, and checking it whole was simpler than checking it in thirds.
- With the builders already ported, the whole Erlang back end is now in Nim. What stands between
  the port and compiling the standard library to Erlang (milestone M3) is the type checker and
  the build tool around it.
- The oracle is reusable: `tests/differential/erlang` prints any module's typed tree, so the
  inference thread can compare its trees with upstream's on the same cases.

## Sources

- [`erlang.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/erlang.rs),
  [`erlang/pattern.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/erlang/pattern.rs),
  [`erlang/echo.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/erlang/echo.rs)
  and the tests in [`erlang/tests`](https://github.com/gleam-lang/gleam/tree/v1.19.2/compiler-core/src/erlang/tests),
  Gleam v1.19.2.
- Erlang's [`unicode:characters_to_binary/3`](https://www.erlang.org/doc/apps/stdlib/unicode.html#characters_to_binary/3)
  and the [abstract format](https://www.erlang.org/doc/apps/erts/absform.html). (erlang.org cannot
  be reached from where this was written; the links are the ones the earlier posts cite.)
"""

nbSave
