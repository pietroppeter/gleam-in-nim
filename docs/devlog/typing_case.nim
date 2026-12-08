## devlog: 8 Dec 2026 C | Typing a case | The type checker learns patterns: case and its clauses, guards, alternatives, constructors, and the bit array patterns that read binary data. Identical to the Rust on upstream's tests and on thirty thousand random sources, save one question the Rust answers at random.
## kind: port
import std/[os, strutils, tables]
import nimib
import tabelline, tabelline/nimib
import ../blocks
import gleam_in_nim/[ast, parse]
import gleam_in_nim/typ
import gleam_in_nim/typ/[error, pretty]
import ../../tools/inferdump

nbInit
nb.usePost()

const here = currentSourcePath().parentDir
const data = here / "data" / "typing_case"

type Run = object
  sources: string
  total, identical, different, unported: int

proc readRun(file, name: string): (Run, CountTable[string]) =
  ## A summary of tools/infercompare.nim: `unported N: step` lines, then
  ## `identical I, different D, unported U of T sources`.
  var steps = initCountTable[string]()
  var run = Run(sources: name)
  for line in readFile(data / file).splitLines:
    if line.startsWith("unported "):
      let colon = line.find(':')
      steps.inc line[colon + 2 .. ^1], parseInt(line[9 ..< colon])
    elif line.startsWith("identical "):
      let words = line.replace(",", "").splitWhitespace
      run.identical = parseInt(words[1])
      run.different = parseInt(words[3])
      run.unported = parseInt(words[5])
      run.total = parseInt(words[7])
  (run, steps)

let (golden, goldenSteps) = readRun("golden.out.txt", "upstream's tests")
let (generated, _) = readRun("gen.out.txt", "random statements")
let (mutated, _) = readRun("mutate.out.txt", "real files, a little broken")
let differences = golden.different + generated.different + mutated.different

proc thousands(n: int): string = insertSep($n, ',')

nbText: """
## The short version

- [Inferring expressions](../inferring-expressions/) gave the port a type checker for the
  core of Gleam. This step adds **patterns**: `case` with its clauses and guards, patterns
  joined with `|`, constructor patterns like `Ok(x)`, and the patterns that pull numbers
  and strings out of raw bytes, `<<size:8, payload:bytes-size(size)>>`.
- It also brings **constants** (`constant.rs`), because a guard (`if x == 1`) is typed as
  one, and the checks on the options of a **bit array** segment (`bit_array.rs`).
- Of upstream's """ & $golden.total & """ type checker tests that type statements, the port
  now gives the same answer as the Rust on **""" & $golden.identical & """**; the other
  """ & $golden.unported & """ use `use` and pipes, which another thread is porting right
  now. On """ & thousands(generated.total + mutated.total) & """ random and broken sources,
  """ & $differences & """ differences. The only one seen on the way, in another run, was the
  Rust disagreeing with itself.

## Where we are

A type checker walks the tree and gives every expression a type
([what a type checker is](../what-a-type-checker-is/)). A **pattern** goes the other way: it
is the shape a value must have, and it gives names to the parts. Checking a pattern means
unifying its shape with the type of the value it is matched against, and putting the names
it binds in scope, with their types, for the code that follows.

Then the [case checker](../exhaustiveness/), ported a week ago, gets the typed patterns and
says whether some value fits no clause, and which clauses can never run. This step is the
bridge between the two. Here it is at work, with the same helper as last time:
"""

nbCode:
  proc check(source: string) =
    let (typed, errors) = compileStatementSequence(parseStatementSequence(source).value)
    var printer = initPrinter()
    # nimib puts the output in the page as it is, so `<<` must be written as HTML.
    echo source.replace("\n", "; ").multiReplace(("&", "&amp;"), ("<", "&lt;"), (">", "&gt;"))
    for statement in typed:
      echo "  ", printer.prettyPrint(statement.typ, 0)
    for error in errors:
      echo "  error: ", ($error.kind)[2 .. ^1]

  check "fn(r) { case r { Ok(x) -> x Error(_) -> 0 } }"
  check "fn(r) { case r { Ok(x) -> x } }"
  check "case 1, 2.0 { 0, _ -> \"zero\" _, f if f >. 1.0 -> \"big\" _, _ -> \"other\" }"
  check "case [1] { [] -> 0 [_] -> 1 [_, _] -> 2 }"

nbText: """
In the first, `Ok(x)` tells the checker that `r` is a `Result`, and `x` its first type
argument; `Error(_) -> 0` then says the whole `case` gives an `Int`, so `x` is an `Int` too.
Nothing says what the error type is, so it stays a variable. The second forgets the `Error`
clause, and the case checker says so. The third has two subjects and a **guard**: `f` is
bound by the pattern, and the guard `f >. 1.0` is typed like a small expression that must give
a `Bool`. The last matches lists of length 0, 1 and 2 and forgets the longer ones.

## A guard is not an expression

Why does a guard need a typer of its own? Because on the BEAM, where Gleam runs first, a guard
runs inside the pattern match, and the Erlang virtual machine allows only a few things there:
comparisons, arithmetic, the fields of a tuple, and **constants**. No function calls. So the
guard typer (`guard.rs`) accepts only those, and for a constant, a literal in the guard or a
`const` of the module, it calls the **constant typer** (`constant.rs`), the one that also types
`pub const` at the top of a module:
"""

nbCode:
  check "fn(x) { case x { 1 if x == \"a\" -> 1 _ -> 0 } }"
  check "fn(x) { case x { #(a, b) if a > b -> a _ -> 0 } }"

nbText: """
The first guard compares `x`, an `Int` since it matched `1`, with a `String`. The second
compares two fields of a tuple with `>`, an `Int` comparison, so the tuple must hold two `Int`s.

## Alternatives must agree

A clause can try several patterns, joined with `|`. Whichever one matches, the code after the
arrow runs with the same names, so every alternative must bind **the same variables, with the
same types**:
"""

nbCode:
  check "fn(pair) { case pair { #(a, 1) | #(1, a) -> a _ -> 0 } }"
  check "fn(pair) { case pair { #(a, 1) | #(1, b) -> a _ -> 0 } }"

nbText: """
The pattern typer keeps the names of the first alternative, then checks each of the others
against them: a name the first did not bind is an *extra* variable, a name it bound and the
alternative did not is a *missing* one.

The missing one gave the only difference of this step. When two names are missing, upstream
names one of them, the first of a Rust `HashSet`; and a Rust `HashSet` is seeded at random each
time the program runs, so `case 1 { a as b | _ -> 0 }` reports `a` in half the runs and `b` in
the other half. The port, with a Nim `HashSet`, always says the same one. It is recorded in the
[divergences](../../decisions/#divergences), next to a similar one the case checker found.

## Constructor patterns, and what they teach

A constructor pattern like `Ok(x)` does three things. It looks up `Ok` (in this module, an
imported one, or the prelude), it reorders labelled fields as a call does (`Wibble(b: y, a:
x)`), and it fills the `..` of `Wibble(a, ..)` with discards for the fields left out. Then it
does something subtler: when the value matched is a variable, it records **which variant** the
variable is in that clause. Inside `Ok(_) -> ...`, the checker knows that `r` is an `Ok`, and
later steps use that to allow `r.field` on a field that only one variant has, or a record update
of that variant.

## Bit arrays

Gleam can build and take apart binary data, a feature it inherits from Erlang:
`<<1:8, 2.0:float, "three":utf8>>` is a bit array of an 8 bit integer, a 64 bit float and the
bytes of a string. In a pattern, the same syntax reads data:
"""

nbCode:
  check "<<1:8, 2.0:float, \"three\":utf8>>"
  check "fn(bits) { case bits { <<size:8, payload:bytes-size(size), rest:bits>> -> #(payload, rest) _ -> #(<<>>, <<>>) } }"
  check "fn(x) { case x { <<a:utf8>> -> a _ -> \"\" } }"

nbText: """
The second reads one byte as an `Int` called `size`, then that many bytes into `payload`, and
keeps the rest. The size of a segment can use a variable bound earlier **in the same bit
array**, and only there: the pattern typer keeps the variables it binds aside, marked as in
scope or not, until the whole pattern is done. The third is an error: a UTF-8 string has no
fixed length, so the matcher would not know where it ends.

Each segment has options (`int`, `float`, `bytes`, `utf8`, `size(n)`, `unit(n)`, `big`,
`little`, `signed`, ...), and `bit_array.rs` checks that they make sense together: one type,
one endianness, a size only where the type allows one, a float of 16, 32 or 64 bits, and so on.
It returns the type the segment's value must have.
"""

nbNote("""
Upstream types a segment with a function, `infer_bit_segment`, that takes a closure to type
the value: `infer_or_error` for an expression, `infer_const` for a constant. A Nim closure
cannot capture the `var` typer it would need to change, so the port splits the function in
two. Each caller types the value and the `size` option itself, then calls
`finishBitSegment`, generic over the kind of value, for the part they share: the options'
check, the warnings, the final unification. Same order of checks, same errors.

The constant and guard typers are separate files upstream that reach into the private parts
of the expression typer. In Nim they are `include`d by `typ/expression.nim`, so they can do the
same, and keep their own `port-of` header.
""", nkNim, "A closure becomes two calls")

nbText: """
## How it was checked

As in the last step, a small Rust program runs upstream's own type checker on each source and
prints the typed tree, or the errors, with `{:#?}`; the port prints its own the same way, and
the two are compared byte for byte.
"""

nbCode:
  let runs = @[golden, generated, mutated]
  let t = tabella(runs, rownameCol = "sources"):
    tabHeader "The Nim type checker against the Rust one", "sources by outcome"
    fmtInteger()
    tabSourceNote "Unported: the source uses `use` or a pipe, which the step infer-rest ports in another thread. A run of the random statements can show one difference: the HashSet above."
    optCssTheme()
  nbTable t

nbText: """
The unported sources of upstream's tests, by the step that will port them:
"""

nbCode:
  var steps = goldenSteps
  steps.sort()
  for step, count in steps:
    echo align($count, 3), "  ", step

nbText: """
One thing the random sources found: a `let assert` on a bit array puts the case checker's
whole decision tree in the typed tree, and with it, for each integer literal, its bits, kept
upstream as a Rust `BitVec`. Rust prints a `BitVec` with its pointer, the index of its first
bit (in binary), its length and its capacity. The port now prints the same (the pointer is
blanked on both sides), which meant working out from the Rust how each way of building the bits
leaves the first bit and the capacity. The answer was a one line formula, and 15,000 broken
sources agree with it.

## What this changes for the port

- New in `src/gleam_in_nim/typ/`: `guard.nim` and `constant.nim` (included by
  `expression.nim`), the `case` typer in `expression.nim`, constructor and bit array patterns
  in `pattern.nim`. `bit_array.nim` is now a whole port of `bit_array.rs`.
- `tests/test_infer.nim` allows """ & $golden.unported & """ unported sources, down from 162;
  the step *infer-rest* takes it to zero.
- The roadmap step *Inference: patterns and case* is **done**. Module constants are typed by
  `inferConst`, which the module analysis (another thread) will call.

## Sources

- [`type_/expression.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/expression.rs),
  [`type_/pattern.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/pattern.rs),
  [`type_/guard.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/guard.rs),
  [`type_/constant.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/constant.rs)
  and [`bit_array.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/bit_array.rs),
  Gleam v1.19.2.
- [Bit syntax](https://www.erlang.org/doc/system/bit_syntax.html) and
  [guard expressions](https://www.erlang.org/doc/system/expressions.html#guard-expressions)
  in the Erlang documentation, where both come from (erlang.org is blocked in the sandbox;
  linked, not read for this post).
- The numbers above are in `docs/devlog/data/typing_case/`, with the script that regenerates
  them.
"""

nbSave
