## devlog: 2 Dec 2026 U | Every warning, word for word | The messages of Gleam's warnings in Nim: the parser's, the type checker's and the build's, printed byte for byte as gleam prints them, on every warning of upstream's tests.
## kind: port
import std/[algorithm, json, os, sequtils, strformat, strutils, tables]
import nimib
import tabelline, tabelline/nimib
import ../blocks
import gleam_in_nim/warning
import gleam_in_nim/typ/error as typerror
import ../../tools/errorcheck

nbInit
nb.usePost()

const repo = currentSourcePath.parentDir.parentDir.parentDir
let golden = repo / "tests" / "golden" / "errors" / "oracle.jsonl"
let checks = parseFile(currentSourcePath.parentDir / "data" / "warning_messages" / "checks.json")

# Every recorded warning, and how many of each kind.
var cases = initOrderedTable[string, JsonNode]()
var kinds = initCountTable[string]()
var total, identical, byHand = 0
for line in lines(golden):
  if line.strip.len == 0: continue
  let c = parseJson(line)
  if c["warnings"].len == 0: continue
  cases[c["name"].getStr] = c
  if c["name"].getStr.startsWith("extra: "): byHand += c["warnings"].len
  for w in c["warnings"]:
    inc total
    let value = readWarning(w[0].getStr)
    let kind = case value.kind
      of wkType: ($value.vType.warning.kind)[2 .. ^1]
      of wkDeprecatedSyntax: ($value.vDeprecatedSyntax.warning.kind)[2 .. ^1]
      else: ($value.kind)[2 .. ^1]
    kinds.inc kind
    if value.toPrettyString == w[1].getStr: inc identical

let typeKinds = toSeq(typerror.WarningKind).mapIt(($it)[2 .. ^1])
let syntaxKinds = toSeq(DeprecatedSyntaxWarningKind).mapIt(($it)[2 .. ^1])
let otherKinds = @["InvalidSource", "EmptyModule", "DetachedDocComment"]
let allKinds = typeKinds & syntaxKinds & otherKinds
let unchecked = allKinds.filterIt(it notin kinds)

let uncheckedText =
  if unchecked.len == 0: "none is left out" else: unchecked.join(", ") & " are not"

proc warningOf(name: string): string =
  ## The first warning of a recorded case, as the port prints it.
  printWarning(cases[name]["warnings"][0][0].getStr)

nbText: fmt"""
## What landed

A warning is a message about code that compiles but is probably not what you meant: a
variable you never use, a pattern that can never match, a feature newer than the Gleam
version your package says it supports. Like an error, it starts as a value, and one function
in `warning.rs` turns it into words. The previous step did the errors
([Every type error, word for word](../type-error-messages/)); this one does the warnings,
with the same oracle.

- **Every kind of warning has its message**: {allKinds.len} kinds, {typeKinds.len} from the
  type checker, {syntaxKinds.len} from the parser (syntax that still parses but is
  deprecated) and {otherKinds.len} about files and comments. {allKinds.len - unchecked.len} of them are
  checked; {uncheckedText}.
- **{identical} of {total} warnings identical**, byte for byte, to what the reference prints
  for the same values; {byHand} of them come from cases written by hand.
- **Upstream's snapshots reproduce**: all {checks["warnings"]["snapshots"].getInt} snapshots of
  upstream's warning tests hold the messages the oracle printed, so the port prints them too.
  That was the roadmap's bar for this step.

## One warning

A test of upstream's: a package says, in its `gleam.toml`, that it works with any Gleam from
1.0.0 on, and uses `@internal` on a constant, which Gleam only understands since 1.1.0.
"""

let versionTest = "warnings:2469 internal_annotation_on_constant_requires_v1_1"
nbText: fmt"""
```gleam
{cases[versionTest]["src"].getStr.strip}
```
"""

nbCode:
  echo warningOf(versionTest)

nbText: """
The value behind it is a `FeatureRequiresHigherGleamVersion`: where, which feature, the version
that brought it and the oldest version the package allows. The type checker works out the
versions (the inference of the minimum Gleam version is its job); the sentences, one per
feature, are this step's.

## What was new compared with the errors

Most of the port was the same work as for the errors: one arm per kind, a sentence and a
label or two. Four things were not.

- **A warning knows its own module.** An error is printed with the module that failed; a
  warning carries the module's path and source inside its value (`Warning::Type { path, src,
  warning }`), so it can be printed alone, as soon as it is emitted. The port adds that
  wrapper, `Warning` in `warning.nim`, around the type checker's warnings of `typ/error.nim`.
- **A map printed with `<>`.** The *todo* warning carries the names of its module, to print the
  type the hole should have. Upstream keeps two of those tables in a `BiMap` (a map that can be
  read both ways), and its `{:#?}` writes `key <> value` where a map writes `key: value`. The
  checker turns one into the other before reading.
- **Tests with a Gleam version.** The *incompatible gleam version range* warnings appear only
  when the package says which Gleam versions it supports. Upstream's tests pass a range as Rust
  code (`Range::higher_than(Version::new(1, 0, 0))`); `tools/errorcases.nim` reads the version
  from it and the oracle builds the same range.
- **Warnings no test reaches.** The build warns about an empty module and a file whose name is
  not a module name; the type checker's tests cannot make those, so the oracle builds the two
  values directly. Two more (an unused imported value, a module imported from a package that is
  not a direct dependency) are reached with modules written by hand.
"""

block:
  type Row = object
    kind: string
    warnings: int
  var rows: seq[Row]
  for kind in allKinds:
    rows.add Row(kind: kind, warnings: kinds.getOrDefault(kind))
  rows.sort(proc (a, b: Row): int = cmp(b.warnings, a.warnings))
  nbFold(fmt"The {allKinds.len} kinds of warning, and how many of each were checked"):
    let t = tabella(rows, rownameCol = "kind"):
      tabHeader "Warnings checked, by kind"
      fmtInteger()
      tabSourceNote "The parser's deprecated syntax warnings are listed by their own kind, the type checker's by theirs; InvalidSource, EmptyModule and DetachedDocComment come from the build and the parser."
      optCssTheme()
    nbTable t

nbText: fmt"""
The most checked is `{kinds.largest[0]}`, with {kinds.largest[1]} warnings.

## What is not here

The step on the roadmap is called *warnings and reference tracking*: finding the unused code is
part of it. That finding happens inside the type checker (its environment counts the uses of
every name; `reference.rs` tracks which definitions are reachable from the public ones), and is
being ported with it by the inference steps. What this step makes sure of is that each warning
they emit prints right. The two meet in the same tests: when the port's type checker emits the
warnings of upstream's tests, `tools/errorcheck.nim` can compare the values it emits as well as
the messages.

## What this changes for the port

- Every diagnostic the compiler gives while checking a module, error or warning, now prints as
  `gleam` prints it. The type checker's port can test its warnings by their text.
- `tools/errorcheck.sh` checks both: {checks["cases"].getInt} cases, every error and every
  warning, against the Rust and against upstream's snapshots. The golden file
  (`tests/golden/errors/oracle.jsonl`) now holds the warnings too, so CI checks them.

## Sources

- The port: `src/gleam_in_nim/warning.nim`.
- Upstream at the pin: [warning.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/warning.rs)
  (`Warning::to_diagnostic`), [type_/error.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/error.rs)
  (the warning values) and the tests in
  [type_/tests/warnings.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/tests/warnings.rs).
- The checks: `tests/differential/errors` (the oracle and the cases written by hand),
  `tools/errorcases.nim`, `tools/errorcheck.nim`, `tools/errorcheck.sh`; the snapshot numbers
  are in `docs/devlog/data/warning_messages/checks.json`.
"""

nbSave
