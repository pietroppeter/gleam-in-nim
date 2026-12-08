## devlog: 2 Dec 2026 V | pubgrub, in Nim | Gleam resolves dependencies with pubgrub, a Rust library. We translated it to Nim, file by file, and on invented package worlds it finds the same versions and explains a failure with the same reasoning, step for step.
## kind: port
import std/[json, os, strformat, strutils, options, tables]
import nimib
import ../blocks, ../site
import ../../src/gleam_in_nim/version_ranges
import ../../src/gleam_in_nim/pubgrub/solver
import ../../src/gleam_in_nim/pubgrub/provider

nbInit
nb.usePost()

let
  root = docsDir.parentDir
  data = parseFile(docsDir / "devlog" / "data" / "pubgrub_in_nim" / "differential.json")

proc thousands(n: int): string = insertSep($n, ',')

proc codeLines(path: string): int =
  ## Lines that are not blank and not only a comment.
  for line in readFile(path).splitLines:
    let t = line.strip
    if t.len > 0 and not t.startsWith("#"): inc result

var universes, solved, unsolved = 0
var identical = true
for run in data["runs"]:
  universes += run["universes"].getInt
  solved += run["solved"].getInt
  unsolved += run["unsolved"].getInt
  identical = identical and run["identical"].getBool
let
  shapes = data["shapes"]
  mutants = data["mutants"]
  pubgrubFiles = @["term.nim", "report.nim", "solver.nim", "provider.nim",
                   "internal/arena.nim", "internal/small_map.nim", "internal/incompatibility.nim",
                   "internal/partial_solution.nim", "internal/core.nim"]
var mplFiles = 0
for path in walkDirRec(root / "src"):
  if path.endsWith(".nim") and readFile(path).startsWith("# SPDX-License-Identifier: MPL-2.0"): inc mplFiles
for path in walkFiles(root / "tests" / "*.nim"):
  if readFile(path).startsWith("# SPDX-License-Identifier: MPL-2.0"): inc mplFiles
var nimLines = 0
for f in pubgrubFiles:
  nimLines += codeLines(root / "src" / "gleam_in_nim" / "pubgrub" / f)

nbText: fmt"""
## The short version

- **What**: [pubgrub](https://github.com/pubgrub-rs/pubgrub) 0.3.0, the Rust library that picks
  the versions of a Gleam project's dependencies, is now Nim: {nimLines} lines of code in
  `src/gleam_in_nim/pubgrub/`, plus the set of versions under it, `version_ranges.nim`.
- **Why translate a library**: when no versions fit, Gleam's error message is written from
  pubgrub's record of *why*. To print the same message, the port has to reason the same way, in
  the same order. Pietro agreed to the translation keeping pubgrub's licence, the MPL-2.0, on
  those files ([decision 0017](../../decisions/#0017-a-translation-of-an-mpl-2-0-crate-keeps-the-mpl-2-0-file-by-file)).
- **Checked**: {thousands(universes)} invented package worlds, solved by the crate and by the
  translation: {thousands(solved)} with a solution, {thousands(unsolved)} without. The outputs are
  **{(if identical: "identical" else: "different")}**: the same versions, and for every
  failure the same tree of reasons, before and after the crate's own tidying of it.
- **Is the test sharp?** We planted {mutants["total"].getInt} small bugs in the translation, one at a
  time. The test caught {mutants["caught"].getInt}.
- **Next**: the part that is Gleam's: what a Hex package looks like to the solver, and the
  error message written from the tree. Then the whole resolver meets
  [the judge built in the previous step](../the-resolver-changes-its-mind/).

## How PubGrub thinks

The previous post said what a resolver is for: pick one version of every package so that every
requirement holds. Here is how PubGrub does it, with a world small enough to follow by hand.
It is one of pubgrub's own tests, translated with the rest:
"""

nbCode:
  var world: OfflineDependencyProvider[string, (int, int, int)]
  type Deps = seq[(string, Ranges[(int, int, int)])]
  world.addDependencies("root", (1, 0, 0), @[
    ("foo", between((1, 0, 0), (2, 0, 0))),        # foo ^1.0.0
    ("target", between((2, 0, 0), (3, 0, 0)))])    # target ^2.0.0
  world.addDependencies("foo", (1, 1, 0), @[
    ("left", between((1, 0, 0), (2, 0, 0))),
    ("right", between((1, 0, 0), (2, 0, 0)))])
  world.addDependencies("foo", (1, 0, 0), Deps(@[]))
  world.addDependencies("left", (1, 0, 0), @[("shared", higherThan((1, 0, 0)))])
  world.addDependencies("right", (1, 0, 0), @[("shared", strictlyLowerThan((2, 0, 0)))])
  world.addDependencies("shared", (2, 0, 0), Deps(@[]))
  world.addDependencies("shared", (1, 0, 0), @[("target", between((1, 0, 0), (2, 0, 0)))])
  world.addDependencies("target", (2, 0, 0), Deps(@[]))
  world.addDependencies("target", (1, 0, 0), Deps(@[]))

  let answer = world.resolve("root", (1, 0, 0))
  for (package, version) in answer.solution:
    echo package, " ", version

nbText: """
The newest `foo`, 1.1.0, looks fine and is a trap: it needs `left` and `right`, `left` needs
`shared` 2 or newer, `right` needs `shared` older than 2, so `shared` must be... and there is
no such version. PubGrub finds that out, and concludes **`foo` 1.1.0 is impossible**, a rule it
keeps for the rest of the search. It goes back, takes `foo` 1.0.0, and is done.

The vocabulary, in the words of the code:

- A **term** is a statement about one package: "`foo` is in 1.0.0 to 2.0.0" (positive) or "`foo`
  is *not* in that range" (negative).
- An **incompatibility** is a set of terms that must never all be true together. "root 1.0.0
  depends on foo ^1.0.0" becomes {root is 1.0.0, foo is not in ^1.0.0}: you cannot have both.
  Every fact the solver knows is an incompatibility: dependencies, "there is no version of
  `shared` in that range", "this release is retired".
- The **partial solution** is what the solver currently believes, as a history: **decisions**
  ("let `foo` be 1.1.0") and **derivations** ("then `left` must be in ^1.0.0, because of that
  incompatibility").
- **Unit propagation**: whenever all the terms of an incompatibility but one are true, the last
  one must be false, so the solver writes that down as a derivation. Repeat until nothing changes.
- **Conflict resolution**: when *all* the terms of an incompatibility are true, the history is
  wrong somewhere. The solver combines the broken incompatibility with the one that caused its
  most recent term, and gets a new one that is a little more general: this is the **learning**.
  It goes on until the new incompatibility points at a decision it can undo; then it jumps back
  to before that decision (backjumping) and propagates again, now knowing better.

When the learning reaches an incompatibility that says "the root itself is impossible", there is
no solution, and the chain of combinations that led there is the **derivation tree**: each node
is a learned incompatibility with the two it was made from. Here is one, from another of the
crate's tests:
"""

nbCode:
  var holes: OfflineDependencyProvider[string, uint32]
  holes.addDependencies("root", 1'u32, @[("foo", full[uint32]()), ("baz", full[uint32]())])
  for i in 1 ..< 6:
    holes.addDependencies("foo", uint32(i), @[("bar", full[uint32]())])
  holes.addDependencies("baz", 1'u32, newSeq[(string, Ranges[uint32])]())

  proc show(t: DerivationTree[string, uint32, string], depth = 0): string =
    let indent = "  ".repeat(depth)
    case t.kind
    of dtExternal:
      indent & $t.vExternal & "\n"
    of dtDerived:
      var terms: seq[string]
      for p, term in t.vDerived.terms: terms.add p & " " & $term
      indent & "so, never together: {" & terms.join(", ") & "}\n" &
        show(t.vDerived.cause1[], depth + 1) & show(t.vDerived.cause2[], depth + 1)

  let failure = holes.resolve("root", 1'u32)
  var tree = failure.error.vNoSolution
  let before = show(tree)

# The output goes in a fence: nimib does not escape the output of nbCode, and the
# ranges hold `<` and `>`.
nbText: "```text\n" & before & "```"

nbText: """
Read it bottom up: no version of `bar` exists and every `foo` needs `bar`, so no `foo` 1 to 5 can
be chosen; there is no other `foo`, and root needs one, so root is impossible. The crate can
then tidy the tree, folding "there is no version of" into the facts next to it:
"""

nbCode:
  tree.collapseNoVersions()
  let after = show(tree)

nbText: "```text\n" & after & "```"

nbText: """
Gleam writes its error message from a tree like this one. So a port of the resolver that finds
the right versions by another road would still print other messages: the road is part of the
output.

## The translation
"""

nbText: fmt"""
Nine Nim files for the ten Rust files Gleam's resolver uses (`error.rs` went into `solver`). The crate's reporter, which turns
a tree into English, is left out: Gleam writes its own (`derivation_tree.rs`, the next step).

Each Nim file keeps the name of the Rust file it translates, with `.nim` for `.rs`:

| File | What it holds |
| --- | --- |
| `term` | terms, and how they intersect |
| `internal/incompatibility` | incompatibilities, the rule of resolution |
| `internal/partial_solution` | the history of decisions and derivations |
| `internal/core` | unit propagation, conflict resolution, backjumping |
| `solver` (and `error.rs`) | the main loop, `resolve` |
| `report` (the tree only) | derivation trees, `collapse_no_versions` |
| `provider` | a provider over a fixed list of packages, for tests |
| `internal/arena`, `internal/small_map` | where incompatibilities live |

Each starts with the MPL-2.0 notice and says which file it translates; `NOTICE` lists them.
"""

nbNote("""
- The crate is generic over a "version set" trait; Gleam uses one kind of set, the ranges of
  `version-ranges`, so the translation uses only that one.
- The crate's provider is a trait with three methods; here it is any type with three procs,
  `prioritize`, `chooseVersion`, `getDependencies`, found when `resolve` is instantiated.
- Where the crate's provider returns an error, a Nim provider raises one, and `resolve` turns
  it into the same error value.
- The crate uses three helper crates: a map that keeps insertion order (`IndexMap`), a set that
  does (`IndexSet`) and a priority queue. Each is a few lines here, with only the operations
  used, keeping the order they visit things in, because that order reaches the output.
- Rust's `Reverse(n)`, a priority that sorts backwards, is written as `-n`.
""", nkNim, "Choices of the translation")

nbNote("""
pubgrub keeps up to two terms of an incompatibility inline and moves to a map from the third.
Inline, a new term goes last. But the third one goes **first**: the code builds the map with
the new key, then the two old ones. Terms are printed in that order in the tree, so the
translation keeps that quirk on purpose. One of the planted bugs below puts the third term last
instead; the test noticed.
""", nkGleam, "An order worth keeping")

nbNote("""
A `for` loop over a value of a type of ours, inside a generic proc, looked for `items` in the
module that *instantiated* the proc, not in the one that defined it: the loop compiled in a
small test and failed when called from another module. The translation names those iterators
(`ids`) or loops over a sequence instead. A rule for the porting guide, filed below.
""", nkWarning, "A Nim surprise")

nbText: fmt"""
## The judge for the translation

The judge of the previous step runs the whole of Gleam's resolver, and that needs Gleam's part
ported too. pubgrub alone gets its own judge first, in the same shape: a Rust program over the
crate, a Nim program over the translation, the same invented worlds, and the two outputs must be
the same file.

- A **world** has up to {data["generator"]["packages"].getInt} packages with versions 0 to 6;
  each version needs up to two others, with ranges made of random pieces (some empty, some
  overlapping), sometimes naming a package that does not exist, or the root. One version in ten is
  *unavailable*, as a retired release is for Gleam.
- For each world both programs print the versions, or, when there are none, the whole
  derivation tree, the list of packages in it, and the tree again after `collapse_no_versions`.
- The crate is the one the previous step's judge uses: with its maps in insertion order and the
  dependencies sorted by name ([decision 0012](../../decisions/#0012-where-upstream-s-answer-depends-on-the-order-of-a-hash-map-the-port-picks-an-order)).
  The translation does the same.
"""

var rows = "| Seed | Worlds | Solved | No solution | Outputs |\n| ---: | ---: | ---: | ---: | --- |\n"
for run in data["runs"]:
  rows.add "| " & $run["seed"].getInt & " | " & thousands(run["universes"].getInt) & " | " &
    thousands(run["solved"].getInt) & " | " & thousands(run["unsolved"].getInt) & " | " &
    (if run["identical"].getBool: "identical" else: "**different**") & " |\n"
nbText: rows

nbText: fmt"""
What the failures exercised, counted in the crate's output for seed {shapes["seed"].getInt}
({thousands(shapes["universes"].getInt)} worlds):

| Node of a derivation tree | Count |
| --- | ---: |
| learned (derived) incompatibilities | {thousands(shapes["derived"].getInt)} |
| ...of which reached twice in one tree (shared) | {thousands(shapes["shared"].getInt)} |
| "a depends on b" | {thousands(shapes["from_dependency_of"].getInt)} |
| "there is no version of" | {thousands(shapes["no_versions"].getInt)} |
| "dependencies are unavailable" (retired) | {thousands(shapes["custom"].getInt)} |
| "we are solving dependencies of" the root | {thousands(shapes["not_root"].getInt)} |

The last kind comes from worlds where the root depends on itself, at another version.

**Planted bugs.** `mutants.sh` changes one line of the translation at a time (put the third
term last, break a tie between priorities the other way, forget to sort the dependencies, never
merge dependencies, skip a step of unit propagation, ...) and runs the judge on
{thousands(mutants["universes"].getInt)} worlds. Caught: **{mutants["caught"].getInt} of
{mutants["total"].getInt}**. The list is in the fold.

**The crate's own tests.** `tests/test_pubgrub.nim` translates its example tests (nine of them).
Where they compare the English text of the crate's reporter, which is not translated, they
check the tree it is written from. Its property tests are what the judge above replaces.
"""

nbFold "The planted bugs":
  var table = "| File | Find | Replace with |\n| --- | --- | --- |\n"
  for line in readFile(root / "tests" / "differential" / "pubgrub" / "mutants.txt").splitLines:
    if line.len == 0 or line.startsWith("#"): continue
    let parts = line.split('\t')
    table.add "| `" & parts[0] & "` | `" & parts[1].replace("\\n", " ⏎ ").replace("|", "\\|") &
      "` | `" & parts[2].replace("\\n", " ⏎ ").replace("|", "\\|") & "` |\n"
  nbText: table

nbNote(fmt"""
- {thousands(universes)} worlds, crate and translation, outputs identical byte for byte.
- {mutants["caught"].getInt} of {mutants["total"].getInt} planted bugs caught.
- The crate's example tests pass, translated.
- The full ranges of `version-ranges` replace the ones written for Hex versions, and the Hex
  version tests still pass.

Not checked: priorities other than the test provider's (Gleam's comes next); a provider that
raises an error; versions other than numbers and triples. Speed was not measured.
""", nkDone, "What was verified")

nbText: fmt"""
## What this changes for the port

- The solver is in place, and the resolver step continues with Gleam's side of it: the provider
  over Hex packages (`Presence`, optional requirements, retired releases), the error message
  written from the tree, and then the whole of `dependency.rs` against the resolver's judge.
- The repository now holds MPL-2.0 files, {mplFiles} of them with the translated tests, each saying so in its first line
  ([decision 0017](../../decisions/#0017-a-translation-of-an-mpl-2-0-crate-keeps-the-mpl-2-0-file-by-file)).
  `version_ranges.nim` is now the translation of the crate, replacing the one written from its
  behaviour ([decision 0011](../../decisions/#0011-version-ranges-are-written-here-not-ported-from-version-ranges)
  is superseded).
- The order the port gives to requirements is listed in
  [the divergences](../../decisions/#divergences).
- A rule for the porting guide: in generic code, loop over custom types through named
  iterators, never through a bare `for x in value`.

## Sources

- [pubgrub](https://github.com/pubgrub-rs/pubgrub) 0.3.0 and version-ranges 0.1.3, read from the
  crates as cargo downloads them (the versions of Gleam's `Cargo.lock` at the pin), MPL-2.0.
- The description of the algorithm in
  [Dart's pub](https://github.com/dart-lang/pub/blob/master/doc/solver.md), which the crate's
  documentation points to. Not read for this step: the explanation above follows the code.
- `compiler-core/src/dependency.rs` in
  [gleam-lang/gleam v1.19.2](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/dependency.rs).
- In this repository: `src/gleam_in_nim/pubgrub/`, `src/gleam_in_nim/version_ranges.nim`,
  `tests/test_pubgrub.nim`, `tests/differential/pubgrub/`.
"""

nbSave
