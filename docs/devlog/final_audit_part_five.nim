## devlog: 9 Dec 2026 A | The audit, part five | The type checker's tests that load other modules first, and the ones that type a module for JavaScript, now run on the port. All pass. What is left of upstream's tests is mostly the Hex API, which is being ported.
## kind: research
import std/[algorithm, json, os, sequtils, strutils, tables]
import nimib
import tabelline, tabelline/nimib
import ../blocks

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "final_audit"
const repo = currentSourcePath().parentDir.parentDir.parentDir

let before = parseFile(data / "ledger_part_four.json")
let after = parseFile(data / "ledger_part_five.json")
proc thousands(n: int): string = insertSep($n, ',')
proc pct(a, b: int): string = formatFloat(a / b * 100, ffDecimal, 1) & "%"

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

var cases, withDeps, forJs = 0
for line in readFile(repo / "tests/golden/types/module_infer_deps.jsonl").splitLines:
  if line.len == 0: continue
  let c = parseJson(line)
  inc cases
  if c["deps"].len > 0: inc withDeps
  if c["target"].getStr == "javascript": inc forJs

var hexLeft = 0
for f in after["files"]:
  if f["file"].getStr in ["hexpm/src/tests.rs", "compiler-cli/src/hex/auth.rs",
                          "compiler-cli/src/fs/tests.rs", "compiler-core/src/error/tests.rs",
                          "hexpm/src/version/tests.rs"]:
    hexLeft += f["missing"].len

nbText: """
## The short version

- The ledger counts **""" & thousands(after["replayed"].getInt) & """ of """ &
  thousands(after["tests"].getInt) & """ (""" & pct(after["replayed"].getInt, after["tests"].getInt) &
  """)** of upstream's tests as replayed, """ & $gained & """ more than [part
  four](../final-audit-part-four/). Every one passes.
- **""" & $cases & """ tests that compare a module's types**: """ & $withDeps & """ load other
  modules first, and """ & $forJs & """ type the module for JavaScript. The ledger already
  counted some of them, because their source sat in a golden file; now their answers are
  compared too. The language server
  thread's post [Eighteen tests left](../eighteen-tests-left/) added """ & $(changes.filterIt(it.file.startsWith("compiler-core/src/parse") or
  it.file.startsWith("format/") or it.file.startsWith("compiler-core/src/docs") or
  it.file.startsWith("language-server/")).mapIt(it.now - it.was).foldl(a + b, 0)) & """ more
  on its side, for the parser, the formatter, the docs and the language server.
- Three small tests check that the types of an internal module (`thepackage/internal`) are
  internal, or not exposed at all when private.
- """ & $missing & """ tests remain, and """ & $hexLeft & """ of them wait for the Hex API and
  `gleam publish`, which the Hex thread is porting now.

## Several modules, as upstream types them

Upstream's helper `compile_module_with_opts` types each module a test gives it, in order, and
makes it importable by the next; the last one is `test_module` of the package `thepackage`.
`tests/module_typing.nim` now does the same in the port, with the details that matter: the
modules loaded first use the test's choice of target support but the module under test always
enforces targets, every package but one named `non-dependency-package` counts as a direct
dependency, and `dev_dependency` is a dev dependency.

`tools/moduleinfercases.nim` collects the cases into
`tests/golden/types/module_infer_deps.jsonl`: the modules, the source, and the list of public
values with their types that the test expects, as Rust writes it. Some tests keep that list
in a variable (`let expected = vec![...]`), and the tool reads the variable. The test then
types each module with the port and prints the types with the port's printer.

They all passed on the first run. The types these tests compare had been checked before in
another way (each module's interface against the reference's `interface.json`, on the whole
corpus, in [What the type checker finds in real Gleam](../types-in-the-wild/)). What is new is that the tests themselves now run.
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
    tabHeader "Where the count changed", "Rust test files, part four against part five"
    colsLabel {"tests": "tests", "before": "replayed, part four", "after": "replayed, now"}
    tabSourceNote "Data: docs/devlog/data/final_audit/ledger_part_four.json and ledger_part_five.json."
    optCssTheme()
  nbTable t

nbText: """
## What is left
"""

nbFold "The " & $missing & " tests, by file":
  var text = ""
  for f in after["files"]:
    if f["missing"].len > 0:
      text.add "- `" & f["file"].getStr & "` (" & $f["missing"].len & " of " & $f["tests"].getInt &
        "): " & f["missing"].mapIt("`" & it.getStr & "`").join(", ") & "\n"
  nbText: text

nbText: """
- **The Hex API and publishing**: the requests and answers of `hexpm`, the API key, the docs
  tarball, the conversion of Hex errors. The Hex thread is porting them in *remaining-commands*.
- **Upstream's own repository**: three tests that check its licence files and its security
  advisories. Nothing to port.
- **A handful of single tests**: the reordering of labelled arguments (`field_map_reorder_test`),
  a module interface compared field by field, two packages that define the same module, a
  dependency used without being declared, and a few more. Each needs a small piece of its own.
  They go in the closing part, with a last run of every tool.

## What this changes for the port

- **`tests/module_typing.nim` is the port's `compile_module_with_opts`.** A test that types
  modules the way upstream's tests do starts there.
- **The audit closes after *remaining-commands*.** The closing part ports the last single
  tests, runs every comparison tool again, and writes the summary for milestone M7.

## Sources

- The reference: Gleam 1.19.2 at the pinned commit (`reference/`), its tests in
  `compiler-core/src/type_/tests.rs` and `compiler-core/src/type_/tests/`.
- [The audit, part four](../final-audit-part-four/), [What the type checker finds in
  real Gleam](../types-in-the-wild/), and `docs/data/roadmap.json` (step *final-audit*).
"""

nbSave
