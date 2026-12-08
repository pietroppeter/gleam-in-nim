## devlog: 8 Dec 2026 ZY | The audit, part one | Upstream has 6,198 Rust tests. A new ledger finds 5,885 of them replayed by the port, every comparison tool says identical, thirteen differences are written down, and the port is two to two and a half times slower and two thirds the size. What is left is a list, file by file.
## kind: research
import std/[algorithm, json, os, sequtils, strutils, tables]
import nimib
import tabelline, tabelline/nimib
import ../blocks

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "final_audit"
const repo = currentSourcePath().parentDir.parentDir.parentDir

let ledger = parseFile(data / "ledger.json")
let total = ledger["tests"].getInt
let replayed = ledger["replayed"].getInt
let missing = total - replayed
proc pct(a, b: int): string = $int(a / b * 100 + 0.5) & "%"
proc thousands(n: int): string = insertSep($n, ',')

var missingFiles: seq[(string, int, int, seq[string])]
for f in ledger["files"]:
  if f["missing"].len > 0:
    missingFiles.add (f["file"].getStr, f["tests"].getInt, f["missing"].len,
                      f["missing"].mapIt(it.getStr))

# the groups of what is not replayed, by what they wait for
proc group(file: string): string =
  if file == "hexpm/src/tests.rs" or file in ["compiler-cli/src/publish.rs",
      "compiler-cli/src/hex/auth.rs"]:
    "waits for remaining-commands (publishing and the Hex API)"
  elif file in ["compiler-core/src/tests.rs"]: "about upstream's repository, not the compiler"
  else: "ported code, test not replayed yet"
var byGroup: OrderedTable[string, (int, int)]
for (file, _, n, _) in missingFiles:
  let g = group(file)
  let c = byGroup.getOrDefault(g)
  byGroup[g] = (c[0] + 1, c[1] + n)
let notYet = byGroup.getOrDefault("ported code, test not replayed yet")

# divergences: every top-level bullet of docs/divergences.md
var divergences: seq[string]
for line in readFile(repo / "docs" / "divergences.md").splitLines:
  if line.startsWith("- **"):
    divergences.add line[4 .. line.find("**", 4) - 1].strip(chars = {'.', ' '})
proc divKind(title: string): string =
  for word in ["0.0", "order of", "Which variable", "Which alias"]:
    if word in title: return "the reference answers differently from run to run; the port always gives one of its answers"
  if "escript" in title: return "temporary: a roadmap step removes it"
  "a rare input the port handles more simply, on purpose"
var divCounts: OrderedTable[string, int]
for d in divergences: divCounts.mgetOrPut(divKind(d), 0).inc

# speed and size
let stdlib = parseFile(data / "stdlib.json")
let stdRef = stdlib["reference"].getFields.values.toSeq[0].getFloat
let stdPort = stdlib["port"].getFields.values.toSeq[0].getFloat
let corpus = parseFile(data / "corpus.json")
var corpusRef, corpusPort: float
var corpusCount = 0
for name, t in corpus["reference"]:
  if corpus["port"].hasKey(name):
    corpusRef += t.getFloat
    corpusPort += corpus["port"][name].getFloat
    inc corpusCount
proc ratio(a, b: float): string = formatFloat(a / b, ffDecimal, 1)
var sizes: seq[(string, int)]
for line in readFile(data / "sizes.tsv").strip.splitLines[1 .. ^1]:
  let p = line.split('\t')
  sizes.add (p[0], parseInt(p[1]))
let mb = proc (n: int): string = formatFloat(n / 1_000_000, ffDecimal, 1) & " MB"

nbText: """
## The short version

- Upstream's Gleam has **""" & thousands(total) & """ Rust tests** (`#[test]` functions) at the
  pin. A new tool, `tools/audit.nim`, finds **""" & thousands(replayed) & """ of them (""" &
  pct(replayed, total) & """) replayed** by the port: their snapshot or their Gleam source is read
  by a test of the port, or their name is in what the port recorded from the reference.
- Every comparison tool run for this post says *identical*: the test suite, upstream's
  command and output tests, the Erlang and JavaScript generators on every module of upstream's
  tests, the type errors and warnings, exhaustiveness, the command line.
- Of the """ & $missing & """ tests not replayed, """ & $notYet[1] & """ (in """ & $notYet[0] &
  """ files) test code that is already ported: the next part of the audit replays them. The
  rest wait for the commands still being ported (publishing and the Hex API) or test upstream's
  own repository.
- **""" & $divergences.len & """ differences** from the reference are written down, and most of
  them are places where the reference itself changes its answer from run to run.
- The port compiles the standard library **""" & ratio(stdPort, stdRef) & """ times slower**
  than the reference (""" & ratio(corpusPort, corpusRef) & """ times on """ & $corpusCount & """ corpus packages), and its binary is **""" & mb(sizes[1][1]) & """ against """ &
  mb(sizes[0][1]) & """**.
- No Gleam release newer than 1.19.2 exists today, so following one is a question for later
  (the last section).

## What the audit is

The roadmap's last step says: run every upstream test, list every divergence, compare speed
and binary size, and decide whether to follow a newer Gleam. Other threads are still porting
(the publishing commands, the last of the language server, the project compiler's edges), so the
audit goes in parts: this one takes stock of what is ported today and makes the tools to repeat
it; the last part runs them again when everything is in.

## The ledger of upstream's tests

The port never retypes a test. Each stage replays upstream's tests in one of three ways: it
reads upstream's snapshot files (`tools/snapshots.nim`), it reads the `assert_*!` calls of the
Rust test files (`tools/harvest.nim`), or a patched copy of upstream's code runs the tests on the
reference and records what it answers into `tests/golden/`, which the port's tests read back.
Until now, each post said how many tests of its stage pass. Nothing said which of upstream's
tests no stage touches.

`tools/audit.nim` answers that. It lists every `#[test]` function of the reference checkout,
then looks for evidence that the port replays it:

- the two readers note each snapshot and each `assert_*!` call they read, when the variable
  `GLEAM_AUDIT_LOG` names a file, while the test suite runs;
- a Gleam source of the test (an argument of its macro calls, or the source in its snapshot) is
  an input recorded in the goldens, or in the case lists of a comparison tool that passed;
- its name is in the goldens, or is the name of a test of the port (`test "compile please":`
  counts for `compile_please`).

Reading is not passing, so the tests that do the reading must pass too: they all do. A test the
ledger finds no evidence for is certainly not replayed; that list is what the ledger is for.
"""

block:
  type Row = object
    crate: string
    tests: int
    replayed: int
    share: float
  var rows: seq[Row]
  for crate, c in ledger["crates"]:
    rows.add Row(crate: crate, tests: c["tests"].getInt, replayed: c["replayed"].getInt,
                 share: c["replayed"].getInt / c["tests"].getInt * 100)
  rows.sort(proc (a, b: Row): int = cmp(b.tests, a.tests))
  let t = tabella(rows, rownameCol = "crate"):
    tabHeader "Upstream's tests, by crate", "replayed by the port, at Gleam " & ledger["pin"].getStr
    colsLabel {"tests": "#[test] functions", "replayed": "replayed", "share": "%"}
    fmtNumber(columns = ["share"], decimals = 0)
    tabSourceNote "Data: docs/devlog/data/final_audit/ledger.json, made by tools/audit.nim."
    optCssTheme()
  nbTable t

var whole = 0
for crate, c in ledger["crates"]:
  if c["tests"].getInt == c["replayed"].getInt: inc whole

nbText: """
The crate `format` is the formatter's; `compiler-cli` holds the commands; `hexpm` the Hex
client. """ & $whole & """ crates are replayed whole.

## What is not replayed yet
"""

block:
  type Row = object
    group: string
    files: int
    tests: int
  var rows: seq[Row]
  for g, c in byGroup: rows.add Row(group: g, files: c[0], tests: c[1])
  let t = tabella(rows, rownameCol = "group"):
    tabHeader "The " & $missing & " tests without evidence", "by what they wait for"
    colsLabel {"files": "Rust files", "tests": "tests"}
    optCssTheme()
  nbTable t

nbText: """
Of the tests that wait, most are the Hex API (the `hexpm` crate's requests and answers for publishing,
retiring, owners and keys) and `gleam publish`: the thread porting the remaining commands is on
them now. `compiler-core/src/tests.rs` checks upstream's licence files and copyright headers,
not the compiler.

The others test ported code, and were left behind by the step that ported it, mostly because
they are Rust unit tests of a helper rather than tests of a stage's output: `find_node` on small
expressions (the port checks `findNode` at every byte of hundreds of modules instead, against
the reference), the error messages of the input and output errors, the build lock's file names,
the target rules of externals. Each one is a small test to port. The full list, file by file:
"""

nbFold "The " & $missing & " tests without evidence, by file":
  var text = ""
  for (file, tests, n, names) in missingFiles:
    text.add "- `" & file & "` (" & $n & " of " & $tests & "): " &
      names.mapIt("`" & it & "`").join(", ") & "\n"
  nbText: text

nbText: """
## Every comparison, run again

The test suite replays what fits in CI. Bigger comparisons run upstream's code itself, through
patched copies under `tests/differential/`, on every case of upstream's tests. These ran for
this post, on the commit of this post:
"""

block:
  type Row = object
    command: string
    compares: string
    result: string
  var rows: seq[Row]
  for line in readFile(data / "runs.tsv").strip.splitLines[1 .. ^1]:
    let p = line.split('\t')
    rows.add Row(command: p[0], compares: p[1], result: p[2])
  let t = tabella(rows, rownameCol = "command"):
    tabHeader "Comparison runs", "all with the reference Gleam 1.19.2"
    colsLabel {"compares": "what it compares", "result": "result"}
    tabSourceNote "Data: docs/devlog/data/final_audit/runs.tsv."
    optCssTheme()
  nbTable t

nbNote("""
Not run for this part, because they take an hour or more each: the corpus builds
(`tools/projectcheck.nim`, `tools/pkginterface.nim --build`, `tools/wildtypes.nim`), the
language server over the corpus (`hover_over_the_corpus/drive.py`), the browser build
(`tools/browsercheck.nim`) and Gleam's own test suites on Node and the BEAM
(`tools/porttests.nim`). Their posts give their last results; the last part of the audit runs
them all again.""", nkInfo, "Not in this part")

nbText: """
## Every difference, listed

`docs/divergences.md` lists each place where the port knowingly answers differently from the
reference, with its reason. There are """ & $divergences.len & """:
"""

block:
  type Row = object
    kind: string
    count: int
  var rows: seq[Row]
  for k, n in divCounts: rows.add Row(kind: k, count: n)
  let t = tabella(rows, rownameCol = "kind"):
    tabHeader "The differences from the reference", "docs/divergences.md"
    colsLabel {"count": "entries"}
    optCssTheme()
  nbTable t

nbFold "The " & $divergences.len & " entries":
  nbText: divergences.mapIt("- " & it & " (" & divKind(it).split(';')[0].split(':')[0] & ")").join("\n")

nbText: """
The first kind is the interesting one. When the reference keeps a choice in a Rust `HashMap`
or `HashSet`, whose order is random for each run, its answer can change between two runs on the
same input: which variable an error names, the order of a list, once even whether a pattern is
reachable. A port cannot match a coin toss byte for byte, so it takes one of the reference's
answers every time, and the comparison tools sort or ask twice. Those are bugs only in a loose
sense, and reporting them is Pietro's call.

## Speed and size
"""

block:
  type Row = object
    measure: string
    reference: float
    port: float
    times: float
  let rows = @[
    Row(measure: "gleam_stdlib", reference: stdRef, port: stdPort, times: stdPort / stdRef),
    Row(measure: $corpusCount & " corpus packages", reference: corpusRef, port: corpusPort,
        times: corpusPort / corpusRef)]
  let t = tabella(rows, rownameCol = "measure"):
    tabHeader "compile-package --target erlang --no-beam, in seconds", "median of 9 runs for the standard library, 3 for each corpus package"
    colsLabel {"times": "port / reference"}
    fmtNumber(columns = ["reference", "port"], decimals = 2)
    fmtNumber(columns = ["times"], decimals = 1)
    tabSourceNote "tools/speed.nim, one run at a time, compilers interleaved. Data: docs/devlog/data/final_audit/stdlib.json and corpus.json."
    optCssTheme()
  nbTable t

nbText: """
This is the work only Gleam does: parse, type, generate Erlang, no BEAM compiler. A whole
`gleam build` spends most of its time waiting for Erlang's compiler, the same for both, so end to
end the gap is smaller (the side quest [How much of a build is Erlang's?](../how-much-is-erlang/)).
Another thread is on the speed now (the side quest [Where the time goes](../where-the-time-goes/),
part three).
"""

block:
  type Row = object
    binary: string
    size: float
  var rows: seq[Row]
  for (name, bytes) in sizes: rows.add Row(binary: name, size: bytes / 1_000_000)
  let t = tabella(rows, rownameCol = "binary"):
    tabHeader "The size of the compiler", "one executable each, Linux x86-64"
    colsLabel {"size": "MB"}
    fmtNumber(columns = ["size"], decimals = 1)
    tabSourceNote "Data: docs/devlog/data/final_audit/sizes.tsv."
    optCssTheme()
  nbTable t

nbText: """
The comparison favours the port a little: the reference is linked statically (its C library
inside), the port links the system's C library and loads OpenSSL when it first downloads a
package; and the reference holds commands the port does not have yet (publishing, the Hex
account commands, `gleam shell`). Still, a Nim compiler that does nearly everything Gleam's does
is about two thirds of its size.

## Following a newer Gleam
"""

nbNote("""
The port follows Gleam 1.19.2, the newest release when the project began and still the newest
today (the tags of gleam-lang/gleam). When a 1.20 comes out there are three ways to go:

1. **Stay on 1.19.2** until the port is finished, then decide. Nothing moves under the work in
   progress; the port falls behind the language for a while.
2. **Follow each release when the port is finished**: diff the Rust between the two tags, port
   the change file by file (the port keeps upstream's file layout, so a diff maps onto it), re-record
   the goldens with the new reference and run this audit. A minor release changes a few
   thousand lines of Rust; a guess is one to three days of a thread per release.
3. **Follow releases now**, while threads are still porting. Each step's goldens would have to
   be re-recorded mid-way: the most work, and the hardest to review.

The suggestion is the first, then the second. Which one is your call.""", nkQuestion, "For Pietro")

nbText: """
## What this changes for the port

- **A ledger, kept.** `tools/audit.nim` joins the tools in `AGENTS.md`: run the test suite with
  `GLEAM_AUDIT_LOG` set, then the tool, to see which of upstream's tests nothing replays. A step
  that ports a file can check that its tests are in.
- **A worklist for part two.** The """ & $notYet[1] & """ tests of ported code without
  evidence are the next part of this step: each gets replayed, or the ledger learns where it
  already is.
- **The rest waits.** The publishing tests come in with the remaining commands; the last part
  re-runs every tool above and the corpus-wide ones, and asks again about newer releases.

## Sources

- The reference: Gleam 1.19.2, `gleam-lang/gleam` at the pinned commit (`reference/`), and its
  tags for the newest release, read on 8 December 2026.
- `docs/divergences.md`, `docs/data/roadmap.json` (step *final-audit*).
- The posts named above, for each tool's earlier results:
  [How much of a build is Erlang's?](../how-much-is-erlang/),
  [Where the time goes](../where-the-time-goes/), [Shipping a program](../shipping-a-program/).
"""

nbSave
