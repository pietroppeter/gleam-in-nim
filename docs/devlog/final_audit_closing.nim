## devlog: 9 Dec 2026 O | The audit, closing: the port is complete | The last nine variants of Gleam's error enum, the last nine single tests, and one more run of every comparison the port has. Every upstream test that can run here runs and passes, every row of the coverage map is done, and milestone M7 is reached.
## kind: research
import std/[json, os, sequtils, strutils, tables]
import nimib
import tabelline, tabelline/nimib
import ../blocks

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "final_audit"
const repo = currentSourcePath().parentDir.parentDir.parentDir

proc thousands(n: int): string = insertSep($n, ',')
proc pct(a, b: int): string = formatFloat(a / b * 100, ffDecimal, 1) & "%"

let before = parseFile(data / "ledger_part_five.json")
let after = parseFile(data / "ledger_closing.json")
let missing = after["tests"].getInt - after["replayed"].getInt - after["windows"].getInt -
  after["repository"].getInt

let coverage = parseFile(repo / "docs/data/coverage.json")["modules"]
let doneRows = coverage.getElems.countIt(it["status"].getStr == "done")

var errorCases: seq[JsonNode]
for line in readFile(repo / "tests/golden/crate_errors/cases.jsonl").splitLines:
  if line.len > 0: errorCases.add parseJson(line)

var runs: seq[seq[string]]
for line in readFile(data / "closing.tsv").strip.splitLines[1 .. ^1]:
  runs.add line.split('\t')

let perf = parseFile(repo / "docs/data/perf.json")["entries"]
let last = perf[perf.len - 1]
let first = perf[0]
proc times(e: JsonNode, side: string): float = e[side]["stdlib"].getFloat
proc ratio(e: JsonNode, what: string): string =
  formatFloat(e["port"][what].getFloat / e["reference"][what].getFloat, ffDecimal, 2) & "×"

var sizes: seq[(string, int)]
for line in readFile(data / "sizes_closing.tsv").strip.splitLines[1 .. ^1]:
  let p = line.split('\t')
  sizes.add (p[0], parseInt(p[1]))

var divergences: seq[string]
for line in readFile(repo / "docs/divergences.md").splitLines:
  if line.startsWith("- **"):
    divergences.add line[4 ..< line.find("**", 4)]

nbText: """
## The short version

- **Milestone M7 is reached.** The port does what Gleam 1.19.2 does: every command of the
  command line, both code generators, the documentation, Hex, the language server. Every one
  of the """ & $coverage.len & """ rows of the [coverage map](../../coverage/) is done
  (""" & $doneRows & """ of """ & $coverage.len & """).
- **The ledger counts """ & thousands(after["replayed"].getInt) & """ of """ &
  thousands(after["tests"].getInt) & """ upstream tests as replayed** (""" &
  pct(after["replayed"].getInt, after["tests"].getInt) & """), and every one passes. Of the
  rest, """ & $after["windows"].getInt & """ run on Windows only and """ &
  $after["repository"].getInt & """ check Gleam's own repository, not its compiler. """ &
  (if missing == 0: "None is left to port." else: $missing & " are left.") & """
- **The last """ & $(errorCases.mapIt(it["name"].getStr.replace("NoSuggestion", "")).deduplicate.len) &
  """ variants of the error enum are in**, and their messages are checked against upstream's
  own code, rendering the same values (""" & $errorCases.len & """ of """ & $errorCases.len & """ identical).
- **Every comparison ran once more** on the final code: """ & $runs.len & """ tools, from the
  lexer to the language server. """ &
  (if runs.allIt(it[3] == "same"): "All of them agree with the reference, "
   else: "All but those marked in the table agree with the reference, ") &
  """byte for byte, apart from the """ & $divergences.len & """ differences
  [listed on purpose](../../decisions/#divergences).
- **Speed**: after the performance phase, the port compiles the standard library in """ &
  ratio(last, "stdlib") & """ the reference's time and the corpus in """ &
  ratio(last, "corpus") & """ (it started at """ & ratio(first, "stdlib") & """ and """ &
  ratio(first, "corpus") & """, the post [How close it got](../how-close-it-got/)).

## The last variants of the error enum

Gleam's `Error` (`compiler-core/src/error.rs`) is the error of the whole build tool: one
variant per thing that can go wrong, each with its message. The port had every variant that a
ported command raises. The plan thread's coverage pass found thirteen names missing; four were
already there under another shape:

- `IncompatibleLockedVersion`, `DependencyResolutionError` and
  `DependencyResolutionNoSolution` are one kind in the port, `ekDependencyResolution`, holding
  the resolver's own error. That is how `dependency.rs` builds them, and the messages were
  compared in [Why no version fits](../why-no-version-fits/).
- `FailedToOpenDocs` came with `gleam docs build --open`, in
  [Odds and ends](../odds-and-ends/).

The other nine are new: `UnknownImport`, `NonUtf8Path`, `ZipFinish`,
`ProjectRootAlreadyExist`, `VersionDoesNotMatch`, `DependencyCanonicalizationFailed`,
`JavaScriptPreludeRequired`, `CannotPublishLeakedInternalType` and `CorruptManifest`. Most are
raised by code paths that upstream itself no longer reaches, or reaches only from Windows or
from a broken disk, so no build of a project can show them side by side. The check is direct
instead: a small Rust program (`tests/differential/crate_errors`) links `gleam-core` of the
pinned snapshot, builds """ & $errorCases.len & """ values of these variants, and prints
each message; `tests/test_crate_errors.nim` builds the same values in the port and compares
the text, colours off.
"""

nbFold "The messages, as both print them":
  var text = ""
  for c in errorCases:
    text.add "`" & c["name"].getStr & "`\n\n```\n" & c["pretty"].getStr.strip & "\n```\n\n"
  nbText: text

nbText: """
One variant is reachable from the command line: `gleam compile-package --target javascript`
without `--javascript-prelude`. The port stopped there with an assertion; it now prints the
reference's error, and the two outputs are identical.

## The last single tests

Part five left a handful of tests that no harvester could take, each needing a small piece of
its own. They are in `tests/test_last_units.nim`:

- `module_dependencies_test` (`ast.rs`): the imports of a module, with their spans, for one
  target.
- `into_doc` (`javascript/import.rs`): the import lines of a JavaScript module, built by hand.
- `field_map_reorder_test` (`type_/tests.rs`): labelled arguments put back in the order of the
  definition, on a syntax tree written by hand in the test.
- `infer_module_type_retention_test` (`type_/tests.rs`): a whole module interface, field by
  field.
- `functions_called_outside_module` and `importing_non_direct_dep_package`: a syntax error and
  a warning whose macros the error oracle did not read, compared with their snapshots.
- `javascript_unsafe_int_with_external_implementation`: no warning for a big integer when the
  function has an external JavaScript body.
- `different_packages_defining_duplicate_module` and `same_package_defining_duplicate_module`
  (`build/package_compiler/tests.rs`): two modules with one name, through the package
  compiler, against their snapshots.

All nine passed. None found a bug, which is what a ledger this close to the end should show.

## Three tests that are not about the compiler

`compiler-core/src/tests.rs` holds three tests that read Gleam's repository: that the licence
files exist, that every ignored security advisory has a deadline, that every source file has a
copyright notice. They check how upstream keeps its repository, so there is nothing of them to
port. The audit tool now lists them in a column of their own, `repository`, beside the Windows
tests, so the count of what is missing means what it says.
"""

block:
  type Row = object
    crate: string
    tests: int
    replayed: int
  var rows: seq[Row]
  for name, c in after["crates"]:
    rows.add Row(crate: name, tests: c["tests"].getInt, replayed: c["replayed"].getInt)
  let t = tabella(rows, rownameCol = "crate"):
    tabHeader "Upstream's tests, by crate", "the ledger at the close of the audit"
    colsLabel {"tests": "tests", "replayed": "replayed by the port"}
    tabSourceNote "Data: docs/devlog/data/final_audit/ledger_closing.json (tools/audit.nim). " &
      "compiler-core holds the Windows tests and the three repository checks."
    optCssTheme()
  nbTable t

nbText: """
Since part five, the ledger went from """ & thousands(before["replayed"].getInt) & """ to """ &
  thousands(after["replayed"].getInt) & """: the Hex API and `gleam publish` from the Hex
thread ([Talking to Hex](../talking-to-hex/), [Odds and ends](../odds-and-ends/)), then
the nine tests above.

## Every comparison, one last time

The tests above are upstream's. The port has also been compared with the reference in ways
upstream never tests: whole corpus builds, random programs, every request of an editor
session. `docs/devlog/data/final_audit/closing.sh` runs all of these comparisons again, on the
code of this pull request and with a build of the port made from it.
"""

block:
  type Row = object
    check: string
    compares: string
    result: string
  var rows: seq[Row]
  for r in runs:
    rows.add Row(check: r[0], compares: r[1], result: r[2])
  let t = tabella(rows, rownameCol = "check"):
    tabHeader "The last run", "the port against Gleam 1.19.2, on 9 December 2026"
    colsLabel {"compares": "what it compares", "result": "result"}
    tabSourceNote "Data: docs/devlog/data/final_audit/closing.tsv, written from the " &
      "outputs of closing.sh."
    optCssTheme()
  nbTable t

nbText: """
Two things went wrong on the way, neither in the port.

- **The disk filled up.** The parser check writes the tree of every corpus file twice, once
  per parser, and compares the two files: on the whole corpus that is more than the sandbox's
  disk, so every check after it failed for lack of space. `closing.sh` now runs the parser
  check one checkout at a time and deletes each tool's dumps once it has its answer.
- **One `.abstr` file of the corpus came out different.** `tools/abstrcheck.sh` checks the
  port's Erlang builder by taking each `.abstr` file the reference writes, turning it back into
  builder calls (an escript), and replaying them. A bit array holding a single UTF-8 string,
  used as a segment of another bit array (`<<<<"abc"/utf8>>/bits>>`, in the package `arc`),
  was turned back into the wrong call. The port's own compile of that module writes the
  reference's file byte for byte; the escript was fixed, and all the files now rebuild
  identical.

## Size

The binaries, side by side: the reference as released, the port as a release would build it
(`-d:release -d:lto`, [decision 0023](../../decisions/#0023-gcc-builds-without-identical-code-folding-timing-builds-use-link-time-optimisation)).
"""

block:
  type Row = object
    binary: string
    megabytes: string
  var rows: seq[Row]
  for (name, bytes) in sizes:
    rows.add Row(binary: name, megabytes: formatFloat(bytes / 1_000_000, ffDecimal, 1))
  let t = tabella(rows, rownameCol = "binary"):
    tabHeader "Binary size", "Linux x86-64"
    colsLabel {"megabytes": "MB"}
    tabSourceNote "Data: docs/devlog/data/final_audit/sizes_closing.tsv."
    optCssTheme()
  nbTable t

nbText: """
## What differs, on purpose

The port differs from the reference in """ & $divergences.len & """ places, each written down
with its reason in `docs/divergences.md`. Most are about order: where upstream reads a Rust
`HashMap` or `HashSet`, its answer can change from run to run, and the port picks one answer,
the one the reference gives most often. The others are small choices about the world outside
the compiler (opening a browser, the work factor of a stored token).
"""

nbFold "The " & $divergences.len & " divergences":
  nbText: divergences.mapIt("- " & it).join("\n")

nbNote("""
What this audit did not cover: the six tests that run only on Windows (the port was never
built there), and the JavaScript runtimes Deno and Bun, which cannot be installed in this
sandbox; the Smoke workflow runs upstream's test-output on them in CI.
""", nkWarning, "Not checked here")

nbText: """
## What this changes for the port

- **The port is complete for Gleam 1.19.2.** Milestone M7 is reached, the step *final-audit*
  is done, and every row of the coverage map is done. The roadmap has nothing left to port.
- **The audit is a tool, not a post.** `tools/audit.nim` keeps the ledger: a step that ports
  something new, or a later Gleam release, runs it and checks that the count of missing tests
  stays at zero.
- **`closing.sh` is the regression check of the whole port.** Before a change that touches
  many stages, run it (or the checks the change touches, by name).
"""

nbNote("""
What comes next is Pietro's call: following a newer Gleam release (none newer than 1.19.2 was
tagged at the time of writing; the plan was to port each release once the port was finished),
and whether to report the bugs this port found in Gleam, Nim and gcc, each listed in its post.
""", nkQuestion, "Open")

nbText: """
## Sources

- The reference: Gleam 1.19.2 at the pinned commit (`reference/`): `compiler-core/src/error.rs`,
  the tests named above, and `compiler-core/src/tests.rs`.
- The earlier parts: [one](../final-audit-part-one/), [two](../final-audit-part-two/),
  [three](../final-audit-part-three/), [four](../final-audit-part-four/),
  [five](../final-audit-part-five/); the performance phase in
  [How close it got](../how-close-it-got/) and `docs/data/perf.json`.
- `docs/data/roadmap.json` (milestone M7, step *final-audit*), `docs/data/coverage.json`,
  `docs/divergences.md`.
"""

nbSave
