## devlog: 8 Dec 2026 ZZC | The audit, part three | More than half of the type checker's tests that looked as if they needed several modules needed one: their source sat in a variable. The harvest of upstream's tests now reads it, and three small test files check what no oracle printed. Every answer matches the reference.
## kind: research
import std/[algorithm, json, os, re, sequtils, strutils, tables]
import nimib
import tabelline, tabelline/nimib
import ../blocks

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "final_audit"
const repo = currentSourcePath().parentDir.parentDir.parentDir

let before = parseFile(data / "ledger_part_two.json")
let after = parseFile(data / "ledger_part_three.json")
let checks = parseFile(data / "part_three_checks.json")
proc thousands(n: int): string = insertSep($n, ',')
proc pct(a, b: int): string = $int(a / b * 100 + 0.5) & "%"

var old: Table[string, JsonNode]
for f in before["files"]: old[f["file"].getStr] = f

type Change = object
  file: string
  tests: int
  was: int
  now: int
var changes: seq[Change]
for f in after["files"]:
  let file = f["file"].getStr
  let was = if file in old: old[file]["replayed"].getInt else: 0
  if f["replayed"].getInt != was:
    changes.add Change(file: file, tests: f["tests"].getInt, was: was, now: f["replayed"].getInt)
let gained = after["replayed"].getInt - before["replayed"].getInt
let missing = after["tests"].getInt - after["replayed"].getInt - after["windows"].getInt

# The version inference tests: how many the Rust file has, and how many the
# ledger already counted in part two (from a golden that holds their source).
let versionRust = readFile(repo / "tests/golden/units/compiler-core/src/type_/tests/version_inference.rs")
var versionTests = 0
for m in versionRust.findAll(re"#\[test\]\s*fn [a-z0-9_]+"):
  let name = m.split(' ')[^1]
  let start = versionRust.find("fn " & name)
  let stop = versionRust.find("#[test]", start)
  if "infer_version(" in versionRust[start ..< (if stop < 0: versionRust.len else: stop)]:
    inc versionTests
let versionBefore = old["compiler-core/src/type_/tests/version_inference.rs"]["missing"].len

nbText: """
## The short version

- The ledger of upstream's tests now counts **""" & thousands(after["replayed"].getInt) & """ of
  """ & thousands(after["tests"].getInt) & """ (""" & pct(after["replayed"].getInt, after["tests"].getInt) &
  """)**, """ & $gained & """ more than [part two](../final-audit-part-two/).
- Part two said the biggest group left were type checker tests that need several modules. More
  than half of them need one. Their source is not written inside the `assert_*!` call but bound first,
  `let module = r#"..."#;`, and the tool that harvests upstream's tests only read literals.
  It now reads the binding too. The new cases went through the oracles: **""" &
  $checks["errors_identical"].getInt & """ errors and """ & $checks["warnings_identical"].getInt &
  """ warnings, every one identical** to the reference.
- Three small test files check what no oracle prints: which targets a function can run on
  (`assert_targets!`), the oldest Gleam a module needs (`infer_version`), and whether a value can
  be a program's `main`.
- The ledger was too kind in one place. It counted """ & $(versionTests - versionBefore) & """
  of the """ & $versionTests & """ version tests as replayed because their Gleam source was in a
  golden file, while nothing compared the version they expect. Now all """ & $versionTests &
  """ are compared. They pass.
- """ & $missing & """ tests remain. Part four ports the ones of `find_node` and of the
  commands by hand.

## A source in a variable

Here is a test of upstream's type checker that the ledger listed as missing:

```rust
#[test]
fn javascript_only_function_used_by_erlang_module() {
    let module = r#"@external(javascript, "one", "two")
fn js_only() -> Int

pub fn main() {
  js_only()
}
"#;
    assert_module_error!(module);
    assert_js_module_infer!(module, vec![("main", "fn() -> Int")]);
}
```

The test types one module twice, once for each target. `tools/harvest.nim`, which reads every
`assert_*!` call of the Rust tests so that the port can replay them, saw `module` as an argument
it could not read, Rust code rather than a string, and the tools that feed the oracles skip such
calls. Part two guessed that these tests waited for a harness that compiles several modules. A
look at the skipped calls showed the simpler reason.

The harvest now remembers, inside each test function, every `let name = "...";` whose value is a
plain or raw string literal, and gives an argument that is just that name the literal's value.
Nothing else changes: an argument that is any other Rust expression stays code. The upstream
cases that the two oracles of the type checker take grew from """ & $checks["errorcases_before"].getInt &
""" to """ & $checks["errorcases_after"].getInt & """ (errors and warnings) and from """ &
$checks["infer_modules_before"].getInt & """ to """ & $checks["infer_modules_after"].getInt &
""" (whole modules, their types and values). The reference ran on them, its answers went into
the golden files that CI checks, and the port gives the same answers on all of them.
"""

nbNote("""The oracle of errors also checks itself against upstream's snapshots: each snapshot of
an error or a warning whose test is one of the cases must hold what the oracle printed. """ &
  $checks["error_snapshots_held"].getInt & """ error snapshots and """ &
  $checks["warning_snapshots_held"].getInt & """ warning snapshots do.""", nkDone,
  "Checked against the snapshots too")

nbText: """
## What no oracle prints

Three kinds of test compare a value that the oracles never print, so they are ported as Nim
tests. Each reads its cases from a copy of the Rust file (`tests/golden/units/`, as CI has no
checkout of the reference), so the cases are upstream's, not retyped.

- `tests/test_target_implementations.nim`: `assert_targets!` types a module and lists, for each
  value, whether it is pure Gleam, uses Erlang or JavaScript externals, and can run on each
  target. The test reads the expected lists out of the Rust struct literals. It also replays the
  six tests that type a module for one target, with targets enforced, and expect it to fail.
- `tests/test_version_inference.nim`: each `infer_version("...")` test, against its
  `Version::new(A, B, C)`.
- `tests/test_main_function.nim`: the five tests of `assert_suitable_main_function`, which build
  a value by hand (a constant, a function of one argument, a function with only externals) and
  ask whether it can be `main`. These are written out, as in Rust.

Shared by the first two, `tests/module_typing.nim` types a module the way upstream's
`compile_module_with_opts` does: module `test_module`, package `thepackage`, only the prelude
to import.
"""

block:
  type Row = object
    file: string
    tests: int
    before: int
    after: int
  var rows: seq[Row]
  for c in changes.sortedByIt(it.file):
    rows.add Row(file: c.file, tests: c.tests, before: c.was, after: c.now)
  let t = tabella(rows, rownameCol = "file"):
    tabHeader "Where the count changed", "Rust test files, part two against part three"
    colsLabel {"tests": "tests", "before": "replayed, part two", "after": "replayed, now"}
    tabSourceNote "Data: docs/devlog/data/final_audit/ledger_part_two.json and ledger_part_three.json."
    optCssTheme()
  nbTable t

nbText: """
## What is left
"""

block:
  var groups: OrderedTable[string, int]
  for f in after["files"]:
    let n = f["missing"].len
    if n == 0: continue
    let file = f["file"].getStr
    let g =
      if file in ["hexpm/src/tests.rs", "compiler-cli/src/publish.rs", "compiler-cli/src/hex/auth.rs"]:
        "the Hex API and publishing (remaining-commands)"
      elif file == "compiler-core/src/tests.rs": "upstream's repository, not the compiler"
      elif file.startsWith("compiler-core/src/type_/"): "the type checker, tests with several modules"
      elif file == "compiler-core/src/ast/tests.rs": "find_node on small expressions"
      elif file.startsWith("compiler-cli/"): "the commands: new, fs, dependencies"
      else: "the rest: code generators, parser, formatter, docs, language server"
    groups.mgetOrPut(g, 0) += n
  type Row = object
    group: string
    tests: int
  var rows: seq[Row]
  for g, n in groups: rows.add Row(group: g, tests: n)
  let t = tabella(rows, rownameCol = "group"):
    tabHeader "The " & $missing & " tests without evidence", "by kind"
    optCssTheme()
  nbTable t

nbFold "The " & $missing & " tests, by file":
  var text = ""
  for f in after["files"]:
    if f["missing"].len > 0:
      text.add "- `" & f["file"].getStr & "` (" & $f["missing"].len & " of " & $f["tests"].getInt &
        "): " & f["missing"].mapIt("`" & it.getStr & "`").join(", ") & "\n"
  nbText: text

nbText: """
The type checker's tests left now really do need more than one module (an import of a module
that is internal to its package, a constant record from another module) or a test helper of
their own. `find_node` on small expressions is twenty-two tests that build an expression and
ask what is at each byte. The language server's own check already compares the port's
`findNode` with the reference's at every byte of every module of upstream's tests, so the
behaviour is covered; the tests themselves are not ported yet, and part four ports them, with
the unit tests of `gleam new`, of the file helpers and of dependencies.

## What this changes for the port

- **The harvest reads a source bound to a variable.** A tool that builds on
  `tools/harvest.nim` gets these cases with no change; the errors and type checker goldens are
  regenerated.
- **The ledger's evidence is not all equal.** A Gleam source found in a golden file shows that a
  test's input was run, not that its expected answer was checked. Where the answer is a value no
  oracle prints, the test is now ported. Part four looks for other files where the ledger counts
  on a source alone.
- **Tests read copies, not the reference.** The CI job that runs `tests/all.nim` has no checkout
  of Gleam, so a test that reads a Rust file or a snapshot reads its copy in
  `tests/golden/units/`, at the same path as in the reference.

## Sources

- The reference: Gleam 1.19.2 at the pinned commit (`reference/`), its tests and snapshots:
  `compiler-core/src/type_/tests/externals.rs`, `target_implementations.rs`,
  `version_inference.rs` and `compiler-core/src/type_/tests.rs`.
- [The audit, part one](../final-audit-part-one/) and [part two](../final-audit-part-two/), and
  `docs/data/roadmap.json` (step *final-audit*).
"""

nbSave
