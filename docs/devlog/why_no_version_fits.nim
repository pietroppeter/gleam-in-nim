## devlog: 8 Dec 2026 A | Why no version fits | Gleam's side of the resolver is ported: how Hex packages become questions for pubgrub, how an optional dependency becomes a version called absent, and how a failure becomes the message `gleam` prints. Same answers as the reference, error messages included, on 100,000 invented worlds.
## kind: port
import std/[json, os, strformat, strutils, tables, options]
import nimib
import ../blocks, ../site
import ../../src/gleam_in_nim/[dependency, error, version_ranges]

nbInit
nb.usePost()

let
  root = docsDir.parentDir
  data = parseFile(docsDir / "devlog" / "data" / "why_no_version_fits" / "differential.json")

proc thousands(n: int): string = insertSep($n, ',')

proc codeLines(path: string): int =
  ## Lines that are not blank and not only a comment.
  for line in readFile(path).splitLines:
    let t = line.strip
    if t.len > 0 and not t.startsWith("#"): inc result

var universes = 0
var identical = true
for run in data["runs"]:
  universes += run["universes"].getInt
  identical = identical and run["identical"].getBool
let
  answers = data["answers"]
  mutants = data["mutants"]
  nimLines = codeLines(root / "src" / "gleam_in_nim" / "dependency.nim") +
    codeLines(root / "src" / "gleam_in_nim" / "derivation_tree.nim") +
    codeLines(root / "src" / "gleam_in_nim" / "hexpm.nim")
var upstreamTests = 0
for line in readFile(root / "tests" / "test_dependency.nim").splitLines:
  if line.strip.startsWith("test \""): inc upstreamTests
var failed = 0
for key, value in answers:
  if key != "solved": failed += value.getInt

nbText: fmt"""
## The short version

- **What**: `dependency.rs` and `derivation_tree.rs`, the part of Gleam that sits between Hex
  and [pubgrub](../pubgrub-in-nim/), are now Nim ({nimLines} lines of code, with the few Hex
  types they read). They decide what the solver is asked, and turn its "no" into a message.
- **Checked**: {thousands(universes)} invented package worlds, each resolved by the reference
  (upstream's own `resolve_versions`, compiled from the pinned source) and by the port. The
  answers are **{(if identical: "identical" else: "different")}**, byte for byte: the same
  versions for {thousands(answers["solved"].getInt)} worlds, and the same error message, as
  `gleam` prints it, for the other {thousands(failed)}.
- **Upstream's tests**: all {upstreamTests} of `dependency.rs` pass, translated, six of them
  against upstream's snapshots of the error message.
- **Is the test sharp?** {mutants["caught"].getInt} of {mutants["total"].getInt} planted bugs caught.
- With this, the roadmap step *Hex versions and dependency resolution* is done.

## A version called absent

A Hex package can say that it depends on another one *optionally*: "I do not need `json`, but if
you have it, it must be `~> 1.0`". pubgrub has no word for "if you have it". Every package it
meets gets exactly one version.

Gleam's answer is a small trick. It adds one more version to every package, `Absent`, which
sorts below all the real ones. A normal requirement never allows `Absent`; an optional one
allows it, too. If every requirement on a package was optional, the solver is free to pick
`Absent`, and the package stays out of the project.
"""

nbCode:
  var shown = ""
  for spec in ["~> 1.0", "< 2.0.0"]:
    let required = toPresenceRange(Range.new(spec).value.toPubgrub)
    let optional = required.union(singleton(absent()))
    shown.add spec & "\n  required: " & $required & "   absent allowed? " & $required.contains(absent()) &
      "\n  optional: " & $optional & "   absent allowed? " & $optional.contains(absent()) & "\n"

nbText: "```text\n" & shown & "```"

nbText: """
A requirement with no lower end, like `< 2.0.0`, would let `Absent` in, since it sorts below
everything. So Gleam gives it a lower end *just above `Absent`*: every real version, and not
absence. An optional requirement then adds `Absent` back. Upstream's comment explains why this
is better than walking the packages in some order: absence is decided by the same intersection
of requirements as any other version, so the answer does not depend on who was asked first.

## What Gleam tells the solver

The solver asks three questions, and these are Gleam's answers (the *provider*):
"""

nbText: """
| The solver asks | Gleam answers |
| --- | --- |
| Which package next? | The one with the fewest versions still possible. |
| Which version of it? | The newest that fits, not a pre-release if a normal one fits; `Absent` if allowed. A requirement that names one exact version allows only that version, pre-release builds included. |
| What does that version need? | Its requirements from Hex, optional ones with `Absent` added. A retired release says "unavailable", unless `manifest.toml` already locks it. |
"""

nbText: """
Before asking, Gleam turns the project itself into a package, with version 0.0.0, whose
requirements are those of `gleam.toml` plus every version locked in `manifest.toml`. A locked
version that `gleam.toml` no longer allows stops the resolution before it starts, with its own
message.

## Writing the error

When pubgrub finds no solution, it returns a tree of reasons (the previous post shows one). The
tree is exact and hard to read. `derivation_tree.rs` writes something a person can act on, in
three tries:

1. If the tree is a single fact, *you asked for a version of `x` that does not exist*, say that.
2. Otherwise draw a graph: one arrow from package to package for every "`a` requires `b`" in
   the tree. A package that two arrows point at is where two demands met and could not agree.
   For each such package, print every path from your project to it.
3. If there is none, list the packages involved.

Here is upstream's own example, run with the port:
"""

proc world(packages: seq[(string, seq[(string, seq[(string, string)])])]): PackageFetcher =
  ## A Hex repository in a table: package, then releases, then requirements.
  var table: Table[string, Package]
  for (name, releases) in packages:
    var package = Package(name: name, repository: "hexpm")
    for (version, requirements) in releases:
      var release = Release(version: Version.parse(version).value)
      for (dependency, range) in requirements:
        release.requirements[dependency] = Dependency(requirement: Range.new(range).value)
      package.releases.add release
    table[name] = package
  result = proc (package: string): Package {.closure, raises: [PackageFetchError].} =
    if package notin table: raise notFoundError(package)
    table.getOrDefault(package)

proc ask(fetcher: PackageFetcher, requirements: seq[(string, string)]): string =
  var ranges: seq[(string, Range)]
  for (name, range) in requirements: ranges.add (name, Range.new(range).value)
  let resolved = resolveVersions(fetcher, initTable[string, Package](), "app", ranges,
                                 initTable[string, Version]())
  if resolved.ok: $resolved.versions
  else: prettyDependencyErrorString(resolved.error).strip(leading = false)

let example = world(@[
  ("wibble", @[("1.2.0", @[("wobble", ">= 1.0.0 and < 2.0.0")]),
               ("1.3.0", @[("wobble", ">= 2.0.0 and < 3.0.0")])]),
  ("wobble", @[("1.1.0", @[("woo", ">= 1.0.0 and < 2.0.0")]),
               ("2.0.0", @[("waa", ">= 1.0.0 and < 2.0.0")])]),
  ("woo", @[("1.0.0", @[]), ("2.0.0", @[])]),
  ("waa", @[("1.0.0", @[]), ("2.0.0", @[])])])
let message = example.ask(@[("wibble", ">= 1.0.0 and < 2.0.0"),
                            ("woo", ">= 2.0.0 and < 3.0.0"),
                            ("waa", ">= 2.0.0 and < 3.0.0")])

nbText: """
```toml
# gleam.toml of "app"
[dependencies]
wibble = ">= 1.0.0 and < 2.0.0"
woo = ">= 2.0.0 and < 3.0.0"
waa = ">= 2.0.0 and < 3.0.0"
```
"""
nbText: "```text\n" & message & "\n```"

nbText: """
Every `wibble` 1.x needs a `wobble`, and every `wobble` needs either an old `woo` or an old
`waa`, while the project wants new ones of both. The two packages with two arrows pointing at
them are `woo` and `waa`, and the message shows both roads to each.

Before drawing, the printer tidies the tree: pubgrub's `collapse_no_versions`, then Gleam's own
step that merges two facts about the same pair of packages into one, joining their ranges
(`wibble 1.2.0 requires wobble 1.x` and `wibble 1.3.0 requires wobble 2.x` become `wibble >= 1.0.0
and < 2.0.0 requires wobble >= 1.0.0 and < 3.0.0`). And `Absent` never shows: a range that
was only absence is dropped, and a lower end at absence prints as no lower end.
"""

nbNote("""
`petgraph`, the Rust graph library, is replaced by a small graph of a few lines: nodes numbered
in the order they appear, at most one arrow from one node to another, and a depth-first search
for the paths. The printer sorts the paths, so the order the search finds them in does not show.

One thing upstream does not fix is the order of the packages in the last try's list: they come
out of a hash set, in an order that changes from run to run. The port sorts them by name, and
the reference driver sorts its list the same way before comparing. It is in
[the divergences](../../decisions/#divergences).
""", nkNim, "How the port does it")

proc answersTable(): string =
  let labels = [("solved", "versions found"),
                ("no_versions_in_range", "no versions in the range you asked for"),
                ("missing_version", "the exact version you asked for does not exist"),
                ("paths", "paths to packages with two demands"),
                ("fallback", "the list of conflicting packages"),
                ("fetch", "a package missing from the repository"),
                ("locked", "a locked version that gleam.toml no longer allows"),
                ("other", "anything else")]
  result = "| The reference answered | Worlds |\n| --- | ---: |\n"
  for (key, label) in labels:
    if answers.hasKey(key):
      result.add "| " & label & " | " & thousands(answers[key].getInt) & " |\n"

nbText: fmt"""
## The judge

The worlds come from the generator built for [the resolver's judge](../the-resolver-changes-its-mind/):
two to seven packages with a handful of releases each, with pre-releases, build numbers,
optional requirements, retired releases, locked versions, and now and then a package missing
from the repository. They are small on purpose, so that requirements collide. Over
{data["runs"].len} seeds, this is what the reference answered:
"""

nbText: answersTable()

nbText: fmt"""
The port gave the same answer every time. The reference driver is upstream's `resolve_versions`
over pubgrub with ordered maps ([decision 0012](../../decisions/#0012-where-upstream-s-answer-depends-on-the-order-of-a-hash-map-the-port-picks-an-order)),
so that one world has one answer.

**Planted bugs.** As for pubgrub, the test was turned on itself: {mutants["total"].getInt} small
bugs, one at a time, in the provider and in the printer (a pre-release picked first, retired
releases allowed, absence sorted above the versions, paths left unsorted, the tidying step
skipped, ...). Each run on 3,000 worlds. Caught: **{mutants["caught"].getInt}**.
"""

nbFold "The planted bugs":
  var table = "| File | Find | Replace with |\n| --- | --- | --- |\n"
  for line in readFile(root / "tests" / "differential" / "dependency" / "mutants.txt").splitLines:
    if line.len == 0 or line.startsWith("#"): continue
    let parts = line.split('\t')
    table.add "| `" & parts[0] & "` | `" & parts[1].replace("\\n", " ⏎ ").replace("|", "\\|") &
      "` | `" & parts[2].replace("\\n", " ⏎ ").replace("|", "\\|") & "` |\n"
  nbText: table

nbNote(fmt"""
- {thousands(universes)} worlds, reference and port, outputs identical byte for byte, error
  messages included.
- {mutants["caught"].getInt} of {mutants["total"].getInt} planted bugs caught.
- The {upstreamTests} tests of `dependency.rs` pass, translated; six compare the message with
  upstream's snapshots.

Not checked: provided packages (path and git dependencies) in the random worlds, only in
upstream's tests; real Hex data (the Hex client is a later step); speed.
""", nkDone, "What was verified")

nbText: fmt"""
## What this changes for the port

- The roadmap step *Hex versions and dependency resolution* is done. The next step of that
  road is the Hex client and the dependency commands (`gleam deps`, `add`, `remove`), which
  feed this resolver real packages.
- `hexpm.nim` holds the Hex types the resolver reads (a package, a release, a requirement); the
  API client will add to it.
- `error.nim` renders the three errors of resolution. The `Error` enum keeps growing one stage
  at a time.
- A new divergence: the order of the last-resort list of packages.

## Sources

- `compiler-core/src/dependency.rs` and `compiler-core/src/derivation_tree.rs` in
  [gleam-lang/gleam v1.19.2](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/dependency.rs),
  with their tests and snapshots; `hexpm/src/lib.rs` for the package types.
- [petgraph](https://github.com/petgraph/petgraph) 0.8.3, `all_simple_paths`, read from the crate
  as cargo downloads it, to match what the search returns.
- In this repository: `src/gleam_in_nim/dependency.nim`, `src/gleam_in_nim/derivation_tree.nim`,
  `src/gleam_in_nim/hexpm.nim`, `tests/test_dependency.nim`, `tests/differential/dependency/`.
"""

nbSave
