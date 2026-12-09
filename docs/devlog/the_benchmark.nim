## devlog: 9 Dec 2026 E | The benchmark and the plan | The performance phase starts with one benchmark for everyone: the standard library, the corpus build and three language server sessions, the port against gleam. Compiler options do not close the gap, and the profiles say where it is: one function of the language server, the cache files, then the type checker.
## kind: plan
import std/[json, math, os, strutils, tables]
import nimib
import tabelline, tabelline/nimib
import ../blocks

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "the_benchmark"

# tools/bench.sh wrote options1.json and options2.json: per compiler, the seconds of
# gleam_stdlib, of the corpus and of each language server session, and the failed compiles.
# profile.sh wrote profile.json: callgrind's inclusive instructions of the parts named there.
let first = parseJson(readFile(data / "options1.json"))
let second = parseJson(readFile(data / "options2.json"))
let profile = parseJson(readFile(data / "profile.json"))

proc lspTotal(v: JsonNode): float =
  for _, s in v["lsp"]: result += s.getFloat
proc ratio(a, b: float): string = formatFloat(a / b, ffDecimal, 1)
proc secs(x: float): string = formatFloat(x, ffDecimal, 2)
proc pct(part, whole: JsonNode): string = $int(round(100 * part.getFloat / whole.getFloat)) & "%"

let reference = second["reference"]
let release = second["release"]
let lspProjects = block:
  var names: seq[string]
  for k, _ in reference["lsp"]: names.add k
  names

nbText: """
Pietro asked for one more thing once the port is complete: an effort to make it fast. The
[roadmap](../../roadmap/) now has a seventh phase, *Performance*, and milestone M8, *Close to
the reference*. This post is its first step: a benchmark that every later step measures
itself with, a look at the cheapest possible win, and the order of the rest.

## The findings

- **The gap.** With the options the port has always been built with, it takes """ &
  ratio(release["stdlib"].getFloat, reference["stdlib"].getFloat) & """ times the reference's
  time on gleam_stdlib, """ & ratio(release["corpus"].getFloat, reference["corpus"].getFloat) &
  """ times on the corpus build, and """ & ratio(lspTotal(release), lspTotal(reference)) &
  """ times on the language server sessions.
- **Compiler options are not the answer.** Turning off the runtime checks, changing the memory
  manager or the allocator moves the times by a tenth at most, about as much as two runs of the
  same build differ. Link time optimisation would have been the big one, and it crashes.
- **The language server spends """ & pct(profile["website"]["finding the node under the cursor"],
  profile["website"]["total"]) & """ of a session finding the node under the cursor**, almost
  all of it copying parts of the typed tree that upstream only points at. That is the first
  target, already with the language server thread.
- **A build spends a third of its time on the cache files**, reading the dependencies' and
  writing its own, more than on typing. The type checker comes after that.
"""

nbText: """
## One benchmark

Speed so far was measured by whoever was looking, on whatever they were looking at. The phase
needs one yardstick, so that the last step can say how far the first one got.
`tools/bench.sh` is it. It builds the port with the options it is given, then times it and the
reference on three things:

1. **gleam_stdlib**, compiled to Erlang with `compile-package` (`tools/speed.nim`, the median of
   nine runs): one package, no dependencies, the shortest loop.
2. **The corpus build**: every Erlang package of the corpus, the median of three runs each,
   summed. Real code with real dependencies.
3. **Language server sessions** on """ & lspProjects.join(", ") & """: open the project,
   then ask for the hover and the definition of up to two thousand names, as an editor would
   (the driver of the side quest *Hover over the corpus*, which also checks that every answer is
   the reference's), the median of three.

The two compilers run in turn, one at a time, so a busy moment of the machine slows both. A
compile that fails is counted, because a failure is fast and would otherwise look like a win:
that rule comes from this very post, as the next section shows.
"""

block:
  type Row = object
    build: string
    stdlib, corpus, sessions: float
    failed: int
  let labels = {"release": "-d:release (as always)", "danger": "-d:danger (no runtime checks)",
                "rustlike": "overflow and range checks off", "arc": "--mm:arc (no cycle collector)",
                "arcdanger": "--mm:arc and -d:danger", "malloc": "libc's malloc",
                "lto": "link time optimisation"}.toTable
  var rows = @[Row(build: "gleam 1.19.2 (Rust)", stdlib: reference["stdlib"].getFloat,
                   corpus: reference["corpus"].getFloat, sessions: lspTotal(reference))]
  for name in ["release", "rustlike", "danger", "arcdanger"]:
    let v = second[name]
    rows.add Row(build: labels[name], stdlib: v["stdlib"].getFloat, corpus: v["corpus"].getFloat,
                 sessions: lspTotal(v), failed: v["failures"].getInt)
  for name in ["arc", "malloc", "lto"]:
    let v = first[name]
    rows.add Row(build: labels[name] & " *", stdlib: v["stdlib"].getFloat, corpus: v["corpus"].getFloat,
                 sessions: lspTotal(v), failed: v["failures"].getInt)
  let t = tabella(rows, rownameCol = "build"):
    tabHeader "The benchmark, in seconds", "the port built in seven ways, and the reference"
    colsLabel {"stdlib": "gleam_stdlib", "corpus": "corpus build", "sessions": "language server sessions", "failed": "failed compiles"}
    fmtNumber(columns = ["stdlib"], decimals = 2)
    fmtNumber(columns = ["corpus", "sessions"], decimals = 1)
    tabSourceNote "Two runs of tools/bench.sh on a four-core sandbox, at the same commit; the rows with * come from the first run, whose -d:release row agrees with the second's within the noise. Language server: the sum of the three sessions."
    optCssTheme()
  nbTable t

nbText: """
The usual suspects first, because they cost nothing: no line of the port changes.

- `-d:danger` removes every runtime check (array bounds, overflow, `nil`). Rust's release builds
  keep the bounds checks and drop the overflow ones, so a *Rust-like* build was timed too.
- `--mm:arc` is Nim's memory management without the cycle collector that `--mm:orc` (the
  default) adds. Without it, a cycle of references is never freed: fine for a compile that ends,
  not for a language server that runs all day.
- `-d:useMalloc` hands allocation to the C library instead of Nim's own allocator.

None of them is worth it. The best saves about a tenth, which is about the spread between two
runs of the same build here, and costs either safety or memory. libc's allocator is slower than
Nim's, by a lot on the sessions. The build stays as it was: `-d:release`, ORC, Nim's allocator.
"""

nbNote("""
`-d:lto` (or `-flto` passed to gcc by hand) builds a compiler that crashes on its first bit
array pattern with a size, in `expectBitArraySize` of the parser, copying a value it has just
built. Its fast row above is the crash: """ & $first["lto"]["failures"].getInt & """ failed
compiles, and the sessions ended at once. It crashes at `-O2` and `-O3`, with ARC and ORC, with
Nim's allocator and libc's. Without link time optimisation valgrind's memcheck finds no
invalid read or write in the same compile, and with AddressSanitizer added the crash goes away,
which points to code that depends on how the C compiler lays out the stack, either in the port or
in what Nim generates. It is a roadmap step of its own, *perf-lto*: worth finding whatever it
is, because a bug that hides is still a bug, and the gain is unknown until it runs.
""", nkWarning, "Link time optimisation crashes")

nbText: """
## Where the time is

If the options do not close the gap, the code must. A fresh profile of each kind of work, with
callgrind, says where to start.
"""

block:
  type Part = object
    part: string
    share: float
  var build: seq[Part]
  var session: seq[Part]
  let b = profile["stdlib"]
  for k, v in b:
    if k != "total": build.add Part(part: k, share: v.getFloat / b["total"].getFloat)
  let w = profile["website"]
  for k, v in w:
    if k != "total": session.add Part(part: k, share: v.getFloat / w["total"].getFloat)
  let t = tabella(build, rownameCol = "part"):
    tabHeader "Compiling gleam_stdlib", "share of all instructions, inclusive"
    colsLabel {"share": "share"}
    fmtPercent(columns = ["share"], decimals = 0)
    tabSourceNote "callgrind on a -d:release --debugger:native build; the parts overlap a little (allocation happens inside the others)."
    optCssTheme()
  nbTable t
  let u = tabella(session, rownameCol = "part"):
    tabHeader "A language server session on gleam-lang__website", "share of all instructions, inclusive"
    colsLabel {"share": "share"}
    fmtPercent(columns = ["share"], decimals = 0)
    tabSourceNote "The session of the benchmark: open, then up to two thousand hovers and definitions."
    optCssTheme()
  nbTable u

nbText: """
**The session.** Every hover and every jump to a definition starts by finding the node of the
typed tree under the cursor (`findNode`, the first piece of the language server the port ever
had). Upstream's answer is a `Located` value that *borrows* the expression it found, and the
function call around it, from the module. The port's `Located` holds them by value, so each
answer copies the subtree it names, and a call's arguments, at every level it is handed back
through. That is the same trap the first *Where the time goes* found in the type checker, in
the one place no one had profiled yet, because only long sessions show it. Opening a project is
only a fifth of the session; the rest is that copy, request after request.

**The build.** Typing is a third. Reading the dependencies' `.cache` files and writing the
package's own take about as long together, which upstream does with `bincode` in a fraction of
the time; generating Erlang and parsing come after. Allocation runs through all of them.

## The plan

The steps of the phase, in the order the profiles give:

1. **perf-lsp**: `Located` points into the module instead of copying. The language server thread
   has the profile and the reproduction.
2. **perf-back-end**: the cache files first (both directions), then the Erlang generator.
3. **perf-typer**: the type checker, now that the copies are gone: what upstream's algorithms
   cost in Nim.
4. **perf-allocator**: what is left of allocation after the others, and whether a region per
   compile pays.
5. **perf-lto**: why link time optimisation crashes.
6. **perf-report**: the benchmark again, and how close the port got.

The parser and lexer step, *perf-front-end*, is already done: the language server thread took
it while this post was being written ([A faster lexer and parser](../a-faster-lexer-and-parser/)).

## What this changes for the port

- `tools/bench.sh` is the benchmark of the phase. Every step of it runs the benchmark before and
  after, and keeps the outputs identical (difftest, wildtypes, lspcheck, the driver's answers).
- `docs/data/perf.json` keeps the baseline of this post, for the report at the end.
- The build of the port does not change.
- The roadmap gets *perf-lto*.

## Sources

- In this repository: `tools/bench.sh`, `tools/speed.nim`,
  `docs/devlog/data/hover_over_the_corpus/drive.py`, and the data and scripts in
  `docs/devlog/data/the_benchmark/` (`profile.sh` makes the profiles).
- Nim's [memory management](https://nim-lang.org/docs/mm.html) (ORC, ARC) and the
  [compiler user guide](https://nim-lang.org/docs/nimc.html) (`-d:danger`, `-d:useMalloc`,
  `-d:lto`).
- Upstream's language server, `compiler-core/src/ast/typed.rs` (`find_node`) and
  `compiler-core/src/build.rs` (`Located`), at the pin.
"""

nbSave
