## devlog: 2 Dec 2026 R | Gleam, written in JavaScript | The port's JavaScript code generator and its TypeScript declarations: all of upstream's, checked on every typed module upstream's tests make, and every JavaScript snapshot upstream keeps reproduces.
## kind: port
import std/[os, strutils, tables]
import nimib
import ../blocks
import ../../tools/[erlgencheck, jsgencheck]

nbInit
nb.usePost()

const root = currentSourcePath().parentDir.parentDir.parentDir
const golden = root / "tests" / "golden" / "javascript"
const data = currentSourcePath().parentDir / "data" / "the_javascript_generator"
let jsgen = readFile(data / "jsgen.out.txt").strip

proc numbers(line: string): seq[int] =
  for word in line.replace(",", " ").splitWhitespace:
    if word.allCharsInSet(Digits): result.add parseInt(word)

proc thousands(n: int): string = insertSep($n, ',')

proc linesOf(path: string): int = readFile(root / path).countLines

let
  outLines = jsgen.splitLines
  readCases = numbers(outLines[0])[0]
  assertJsCases = numbers(outLines[1])[0]
  otherCases = numbers(outLines[3])[0]
  snapshotsReproduced = numbers(outLines[5])[0]
  rustLines = numbers(readFile(data / "rust.out.txt"))[0]
  nimLines = linesOf("src/gleam_in_nim/javascript.nim") +
    linesOf("src/gleam_in_nim/javascript/expression.nim") +
    linesOf("src/gleam_in_nim/javascript/decision.nim") +
    linesOf("src/gleam_in_nim/javascript/typescript.nim") +
    linesOf("src/gleam_in_nim/javascript/imports.nim")

# The recorded cases of tests/test_javascript.nim: a Gleam source, the typed
# tree upstream made of it, and what upstream generated.
let sources = readSources(golden / "assert_js.txt")
var cases: Table[string, JsCase]
for c in readJsOracle(golden / "assert_js.expected"): cases[c.name] = c

proc gleamSource(name: string): string = sources[name].strip

proc portJs(name: string): string =
  ## The port's JavaScript for a case.
  generateJs(cases[name], sources[name]).strip

proc portTs(name: string): string =
  ## The port's TypeScript declarations for a case.
  generateTs(cases[name]).strip

nbText: """
## The short version

- Gleam compiles to two languages: Erlang, for the BEAM, and **JavaScript**, for browsers and
  for Node, Deno and Bun. The JavaScript side is upstream's `javascript.rs` and four files
  beside it, """ & thousands(rustLines) & """ lines of Rust. The port is """ &
  thousands(nimLines) & """ lines of Nim, and it is all of it: modules, imports, functions,
  expressions, custom types, `case` and `let assert` from decision trees, bit arrays, `echo`,
  and the **TypeScript declaration files** that describe a module's types to TypeScript users.
- It was checked as [the Erlang generator](../the-erlang-generator/) was: upstream types each
  module and prints the typed tree, the port reads it back and generates. On the """ &
  thousands(assertJsCases) & """ modules of upstream's JavaScript tests and """ &
  thousands(otherCases) & """ modules of its other tests, both the JavaScript and the
  declarations are **identical, byte for byte**. All """ & $snapshotsReproduced & """ of
  upstream's JavaScript and TypeScript snapshots reproduce.
- Five roadmap steps are **done** in this one: *modules, functions, expressions*, *custom types*,
  *decision trees*, *bit arrays, echo, runtime errors* and *TypeScript declarations*.

## What the generator does

JavaScript is further from Gleam than Erlang is. It has no integers, only floating point
numbers; no pattern matching; no tail calls; and a block is a statement, not a value. Each gap
is a decision in the generator. Integer division is one. Gleam's `/` on integers rounds toward
zero, and dividing by zero gives zero:
"""

nbCode:
  echo gleamSource("numbers:complex_division_by_non_zero_int"), "\n"
  echo portJs("numbers:complex_division_by_non_zero_int")
  echo gleamSource("numbers:division_by_zero_int"), "\n"
  echo portJs("numbers:division_by_zero_int")

nbText: """
That is the Nim generator writing, from the typed tree upstream made of each source. When the
divisor is a literal zero, the answer is known and the division is gone.

A block in Gleam is an expression: its value is its last line. In JavaScript a block has no
value, so the generator declares a variable before it, `_block`, and assigns the last line to
it:
"""

nbCode:
  echo gleamSource("blocks:block"), "\n"
  echo portJs("blocks:block")

nbText: """
A function that calls itself as its last step would, in JavaScript, grow the stack until it
overflows; the BEAM does not have that problem, so Gleam programs recurse freely. The generator
turns such a function into a loop: the arguments become `loop$` variables, reassigned before
the next turn.
"""

nbCode:
  echo gleamSource("functions:recursion_with_discards"), "\n"
  echo portJs("functions:recursion_with_discards")

nbText: """
And `case` becomes a chain of `if` and `else`. The type checker has already compiled every
`case` into a decision tree (the [exhaustiveness post](../exhaustiveness/) explains how),
and the generator walks that tree. An alternative pattern, `1 | 2`, is two branches with the
same body:
"""

nbCode:
  echo gleamSource("case_clause_guards:alternative_patterns"), "\n"
  echo portJs("case_clause_guards:alternative_patterns")

nbText: """
## The declarations

A TypeScript user who imports a Gleam module wants to know its types. So, when a project asks
for it, Gleam writes beside each `.mjs` file a declaration file, `.d.mts`: only the types of what
the module exports, no code. A custom type becomes a class for each variant, a function to build
each, a function to check each, a getter for each field, and a union type:
"""

nbCode:
  let ipGleam = gleamSource("custom_types:unnamed_fields_typescript")
  let ipTs = portTs("custom_types:unnamed_fields_typescript")
  let identityGleam = gleamSource("generics:fn_generics_typescript")
  let identityTs = portTs("generics:fn_generics_typescript")

nbText: """
```gleam
""" & ipGleam & """

```

```ts
""" & ipTs & """

```

The type gets a `$` (`Ip$`), so that it cannot clash with its variant of the same name. A type
variable used more than once becomes a TypeScript generic, with a name made from its id
(`J` below); one used once becomes `any`.

```gleam
""" & identityGleam & """

```

```ts
""" & identityTs & """

```

(Shown as text rather than as the output of the blocks above: nimib does not escape a block's
output, and a page would lose the `<J>`.)

## Translating it

The five files followed the porting guide, and the [typed tree](../the-typed-tree/), the
[pretty printer](../the-pretty-printer/), the [source maps](../source-maps/) and the
[decision trees](../exhaustiveness/) were already in Nim. A few things were worth a note.
"""

nbNote("""
Upstream generates the elements of a list literal from last to first (it maps them and
reverses), except for a long list, which goes first to last. Nothing in the output looks
reversed, but generating an element can take a fresh variable name (`_block`, `_pipe`), and
names are numbered in the order they are taken. A port that walked the list forward would
print the same program with its variables numbered differently. The port walks it as upstream
does.
""", nkGleam, "Lists are generated backwards")

nbNote("""
The pretty printer decides whether a group fits on the line by measuring it until the next
forced line break. In upstream's TypeScript printer, the line before each field getter is inside
the getter's group, so the measuring stops at once and the group never breaks, even past 80
characters. Written with the line outside the group, as was natural, the port broke three long
getters that upstream leaves on one line. The comparison found them; the line is inside the
group now, as upstream has it.
""", nkGleam, "A line that ends the measure")

nbNote("""
`import.rs` cannot be `import.nim`: `import` is a Nim keyword, so the file is `imports.nim`.
Upstream's closures that run a block of code in a new scope (`inside_new_scope`) are templates
here, their body wrapped in a `block:` so that two uses in one proc do not clash. Upstream's
`TypeScriptGenerator` has a `UsageTracker` of its own, of one flag; here it is a field, as the
name is taken by the JavaScript one. `expression.rs`, `decision.rs` and `typescript.rs` are
submodules of `javascript.rs` upstream, and files included into `javascript.nim` here.
""", nkNim, "Names")

nbNote("""
The roadmap had planned the JavaScript decision trees to wait for the port of the
exhaustiveness checker. They did not have to: the compiled decision tree is part of the typed
tree upstream prints, and its types were already ported, so the generator reads it like
everything else.
""", nkInfo, "A dependency that was not one")

nbText: """
## The tests

`tools/jsgen.sh` runs it all: it harvests the cases from upstream's test files, runs the oracle
(`tests/differential/javascript`, a small Rust program that links upstream's compiler), reads
every typed tree back, generates the JavaScript and the declarations, and compares; then it
compares with upstream's snapshot files.

```
""" & jsgen & """
```

The first line is the reading: """ & thousands(readCases) & """ typed modules, printed back
identical. Then the JavaScript and the declarations of upstream's own JavaScript tests
(`assert_js!` and `assert_ts_def!`), and of the modules of the other tests of `compiler-core`.
The last line compares with the snapshot files themselves. Upstream keeps 843; the other 28 are
the source maps, which [their own post](../source-maps/) replays, and errors, which come from
the type checker and not from the generator.

The snapshots found one gap in the harvesting: a dependency written
`(CURRENT_PACKAGE, "name", "source")`, with a Rust constant for the package, was skipped, so
eight tests were missing until the harvester learned the constant.

To see the test fail, I had changed one space in the printing of binary operators by hand: 86
modules came out different, as they should. CI has no cargo, so it replays """ &
$(readJsOracle(golden / "assert_js.expected").len + readJsOracle(golden / "other_tests.expected").len) &
""" recorded cases, the small ones, with their typed trees (`tests/test_javascript.nim`).

## What this changes for the port

- New in `src/gleam_in_nim/`: `javascript.nim`, `javascript/expression.nim`,
  `javascript/decision.nim`, `javascript/typescript.nim` and `javascript/imports.nim`, all
  `conformant`. The coverage row of `compiler-core/javascript` is done.
- Both of Gleam's code generators are now in Nim. What stands between the port and compiling a
  package (milestones M3 and M4) is the type checker, which another thread is porting, and the
  build tool that runs the stages and writes the files.
- `tools/jsgencheck.nim` can compare any typed module the oracle prints, so when the port's
  type checker lands, the same cases will test the two stages together.

## Sources

- [`javascript.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/javascript.rs),
  [`javascript/expression.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/javascript/expression.rs),
  [`javascript/decision.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/javascript/decision.rs),
  [`javascript/typescript.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/javascript/typescript.rs),
  [`javascript/import.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/javascript/import.rs)
  and the tests in [`javascript/tests`](https://github.com/gleam-lang/gleam/tree/v1.19.2/compiler-core/src/javascript/tests),
  Gleam v1.19.2.
- TypeScript's handbook on
  [declaration files](https://www.typescriptlang.org/docs/handbook/declaration-files/introduction.html),
  the link upstream's `typescript.rs` gives. (Not read from where this was written.)
"""

nbSave
