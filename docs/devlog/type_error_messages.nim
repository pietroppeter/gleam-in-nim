## devlog: 2 Dec 2026 R | Every type error, word for word | The messages of Gleam's type errors in Nim: all 77 kinds of error the type checker can raise, printed byte for byte as gleam prints them, checked on every error of upstream's tests before the port has a type checker to raise them.
## kind: port
import std/[algorithm, json, os, sequtils, strformat, strutils, tables]
import nimib
import tabelline, tabelline/nimib
import ../blocks
import gleam_in_nim/typ/error as typerror
import ../../tests/exhaustiveness_oracle
import ../../tools/[debugread, errorcheck]

nbInit
nb.usePost()

const repo = currentSourcePath.parentDir.parentDir.parentDir
let golden = repo / "tests" / "golden" / "errors" / "oracle.jsonl"
let checks = parseFile(currentSourcePath.parentDir / "data" / "type_error_messages" / "checks.json")

# Every recorded case, and how many errors of each kind they hold.
var cases = initOrderedTable[string, JsonNode]()
var kinds = initCountTable[string]()
var identical = 0
for line in lines(golden):
  if line.strip.len == 0: continue
  let c = parseJson(line)
  if not c.hasKey("errors"): continue # a case with warnings only (the next step)
  cases[c["name"].getStr] = c
  for error in readDebug[seq[typerror.Error]](normalise(c["errors"].getStr)):
    kinds.inc(($error.kind)[2 .. ^1])
  if printErrors(c) == c["pretty"].getStr: inc identical

let allKinds = toSeq(ErrorKind).mapIt(($it)[2 .. ^1])
let neverRaised = allKinds.filterIt(it notin kinds)
let reachable = allKinds.len - neverRaised.len
let byHand = toSeq(cases.keys).countIt(it.startsWith("extra: "))

proc nimLines(path: string): int = readFile(repo / path).strip.countLines
let portLines = nimLines("src/gleam_in_nim/error/type_errors.nim")
let rustLines = 5329 - 2703 # `failed_module_diagnostics` in error.rs at the pin

proc source(name: string): string = cases[name]["src"].getStr.strip

nbText: fmt"""
## What landed

When the type checker finds a mistake it does not print anything. It records a value: *this
went wrong, here, and these are the facts* (the two types that did not match, the name that is
not in scope, the labels the function does accept). Turning that value into the paragraph a
person reads is a separate job, done at the very end, by one function in `error.rs`. That
function is one of upstream's longest: {rustLines} lines of Rust, one arm per kind of error. This step
ports it.

- **Every kind of type error has its message.** The type checker can raise {allKinds.len} kinds
  of error; {reachable} of them can actually happen, and each prints exactly as `gleam` prints it.
  The one left, `{neverRaised.join(", ")}`, has a message upstream but nothing in the compiler
  ever creates it.
- **Checked before the type checker exists.** The values come from the Rust type checker,
  read back into Nim: {cases.len} cases, every error of upstream's type checker tests plus
  {byHand} written by hand for the kinds no test reaches. The port prints {identical} of them
  identically, byte for byte.
- **Upstream's snapshots reproduce.** Upstream keeps the expected message of each error test in
  a snapshot file. For all {checks["snapshots"].getInt} snapshots of a module error, the message
  is the one the port prints. That was the roadmap's bar for this step.
- **{portLines} lines of Nim** for those {rustLines} of Rust, in
  `src/gleam_in_nim/error/type_errors.nim`.

## What an error message is made of

Here is one of upstream's tests: a function wants a `Result`, and gets an `Int`.
"""

let okTest = "errors:2753 suggest_wrapping_a_value_into_ok_if_types_match_2"
nbText: fmt"""
```gleam
{source(okTest)}
```

The type checker records a `CouldNotUnify` error (it could not make the two types the same):
where, the type it expected, the type it found, and the situation, if it knows one (inside a
pipe, in a case clause, next to an operator). The port reads that value, as the Rust compiler
made it, and prints it:
"""

nbCode:
  echo printErrors(cases[okTest])

nbFold("The error value, as the Rust compiler prints it with {:#?}"):
  nbText: fmt"""
```rust
{cases[okTest]["errors"].getStr}
```
"""

nbText: """
Every message has the same parts, which `diagnostic.rs` (ported earlier, in [The error
renderer](../the-error-renderer/)) lays out:

| part | here | |
|---|---|---|
| title | `Type mismatch` | after `error:` |
| location | the file, line 3, column 10 | with the source line and a caret |
| label | *Did you mean to wrap this in an Ok?* | beside the caret; can be empty |
| extra labels | none here | more carets, for example *first defined here* |
| text | the two types | wrapped at 80 columns |
| hint | none here | a last line starting `Hint:` |

The function that writes them takes the error and the module it happened in, and fills in
those parts. Most arms are a sentence with a name in it. A few think: the hint above appears
only if the found type is the `Ok` or `Error` type of the expected `Result`; an unknown name
gets a *did you mean* from an edit distance over the names in scope; a missing label lists the
labels not yet given, sorted.
"""

nbNote("""
Upstream writes each arm out in full: a `Diagnostic { title, text, hint, level, location:
Some(Location { label: Label { .. }, path: path.clone(), src: src.clone(), extra_labels }) }`,
84 times. The path and the source are always the failing module's, and the level is always
`Error`, so the port has two helpers: `at` builds the location from a label and a span, and
`diagnostic` the rest. An arm is its words and its labels, which is what a reviewer wants to
compare with the Rust.
""", nkNim, "How the port is shaped")

nbText: """
## How it was checked

Messages are the end of the pipeline, and the port's type checker is still being written. So
the errors have to come from the Rust one, the same trick as for the case compiler.

Upstream's tests of the type checker are Rust macros (`assert_module_error!`, `assert_error!`,
`assert_warning!` and a few more) around helper functions that exist only when Rust compiles
its tests. The oracle in `tests/differential/errors` copies the pinned checkout and adds one
file to it: those helpers, made public, returning the error values instead of comparing them.
Its driver takes a test (a module, the modules it imports, and which macro ran it) and prints:

- the error values, with Rust's `{:#?}`;
- the names the module uses for types and modules (so a type imported as `wibble.Wobble` is
  printed that way): a short list, from a function the build script appends to `printer.rs`;
- the message, as the test prints it.

The port reads the values back with `tools/debugread.nim` (written for the Erlang code
generator, which needs typed trees the same way), prints them with its own code, and compares.
`tools/errorcheck.sh` does the whole loop; its numbers are below.
"""

block:
  type Row = object
    check: string
    cases, identical: int
  let rows = @[
    Row(check: "error values of upstream's tests", cases: cases.len - byHand,
      identical: identical - byHand),
    Row(check: "written by hand", cases: byHand, identical: byHand),
    Row(check: "upstream's error snapshots", cases: checks["snapshots"].getInt,
      identical: checks["identical"].getInt),
  ]
  let t = tabella(rows, rownameCol = "check"):
    tabHeader "The port against the Rust", "messages compared, and identical"
    fmtInteger()
    tabSourceNote "The first two rows compare the port's message with the one the oracle printed for the same error values. The last compares the oracle with upstream's snapshot files: the oracle runs the tests as the tests run."
    optCssTheme()
  nbTable t

nbText: fmt"""
The {cases.len} cases are kept in the repository (`tests/golden/errors/oracle.jsonl`), so CI
checks them on every run without cargo.

Six kinds of error are never raised by upstream's type checker tests, because they need
something the test helpers fix: a module name (`gleam` is reserved; `wibble/type` has a keyword
in it), a module imported from the test or dev directory, a JavaScript external, a function
missing an annotation. The {byHand} cases in `tests/differential/errors/extra.jsonl` reach them,
with two small options the driver adds to the helpers (a module's name and its directory).
"""

block:
  type Row = object
    kind: string
    errors: int
  var rows: seq[Row]
  for kind in allKinds:
    rows.add Row(kind: kind, errors: kinds.getOrDefault(kind))
  rows.sort(proc (a, b: Row): int = cmp(b.errors, a.errors))
  nbFold(fmt"The {allKinds.len} kinds of type error, and how many of each were checked"):
    let t = tabella(rows, rownameCol = "kind"):
      tabHeader "Errors checked, by kind"
      fmtInteger()
      tabSourceNote "A case can hold several errors: the type checker goes on after the first one."
      optCssTheme()
    nbTable t

nbText: fmt"""
`CouldNotUnify`, the classic *expected this type, found that one*, is the most common by far:
{kinds["CouldNotUnify"]} of them, in the three shapes its message takes (next to an operator, in
a pipe, anywhere else).

## Notes from the port

- **Strings that continue on the next line.** Upstream writes long sentences as Rust string
  literals ending a line with a backslash, which joins the next line and drops its leading
  spaces. A line break *without* a backslash stays in the text. The port spells each sentence
  as a concatenation of Nim strings with explicit `\n`, which makes the difference visible: a
  few messages break lines by hand where most let `wrap` do it, and the port has to keep those
  breaks exactly.
- **One error, three arms.** Rust matches on the error and its contents at once, so
  `CouldNotUnify` has three arms chosen by its situation, and `UseFnIncorrectArity` shares an
  arm with one shape of `UseFnDoesntTakeCallback`. Nim's `case` picks on the kind only; the
  port picks the kind, then tests the contents in the same order as the Rust arms.
- **A message nothing can raise.** `NotExhaustivePatternMatch` (*This case expression does not
  match all possibilities*) has an arm upstream, but no code in the compiler creates the error
  any more: the case compiler reports `InexhaustiveCaseExpression` and
  `InexhaustiveLetAssignment` instead. The arm is ported all the
  same, so the port stays a copy of the Rust.
- **Who owns which file.** The error values (`typ/error.nim`) belong to the type checker's
  port, which another thread is writing; this step only reads them, and keeps its own code in
  `error/type_errors.nim`.

## What this changes for the port

- The type checker's port can print every error it raises, in gleam's words, as soon as it
  raises it; its tests can compare messages instead of values.
- The oracle already records warnings too ({checks["warning_tests"].getInt} of the tests give
  some): the next step, `warnings`, ports `warning.rs` and checks it the same way.
- The rest of `error.rs` (files, packages, Hex, the command line) waits for the stages that
  raise those errors.

## Sources

- The port: `src/gleam_in_nim/error/type_errors.nim`, and the `Error::Type` arm in
  `src/gleam_in_nim/error.nim`.
- Upstream at the pin: [error.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/error.rs)
  (`failed_module_diagnostics` and the helpers after it),
  [type_/error.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/error.rs)
  (the error values), and the test helpers in
  [type_/tests.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/tests.rs).
- The checks: `tests/differential/errors` (the oracle: its build script, the added helpers, the
  driver and the cases written by hand), `tools/errorcases.nim`, `tools/errorcheck.nim`,
  `tools/errorcheck.sh`; the snapshot numbers are in
  `docs/devlog/data/type_error_messages/checks.json`.
"""

nbSave
