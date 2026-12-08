## devlog: 8 Dec 2026 ZL | How much of a build is Erlang's? | A side quest after milestones M4 and M5: a clean `gleam build --target erlang` spends most of its time waiting for the Erlang compiler, about 85% for the reference and 64% for the port, so the port, three times slower at its own work, is only a third slower end to end.
## kind: side
import std/[algorithm, json, os, sequtils, strutils, tables]
import nimib
import tabelline, tabelline/nimib
import ../blocks

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "how_much_is_erlang"

type Build = object
  package, compiler: string
  ok: bool
  reps, requests, modules: int
  total, erlang, startup: float

proc readBuilds(): seq[Build] =
  for line in readFile(data / "measure.jsonl").strip.splitLines:
    let j = parseJson(line)
    result.add Build(package: j["package"].getStr, compiler: j["compiler"].getStr,
      ok: j["ok"].getBool, reps: j["reps"].getInt, requests: j{"requests"}.getInt,
      modules: j{"modules"}.getInt, total: j["total"].getFloat,
      erlang: j{"erlang"}.getFloat, startup: j{"startup"}.getFloat)

let builds = readBuilds()
var byPackage: OrderedTable[string, Table[string, Build]]
for b in builds:
  byPackage.mgetOrPut(b.package, initTable[string, Build]())[b.compiler] = b

let boot = byPackage["(boot)"]["escript"].total
let suites = ["stdlib", "language"]
var corpus: seq[string]       # corpus packages both compilers built
var failedBoth = 0
for name, b in byPackage:
  if name in ["(boot)", "stdlib", "language"]: continue
  doAssert b["reference"].ok == b["port"].ok, name & ": one compiler failed, the other did not"
  if b["reference"].ok: corpus.add name else: inc failedBoth

proc sum(compiler: string, field: proc (b: Build): float): float =
  for name in corpus: result += field(byPackage[name][compiler])
proc share(b: Build): float = b.erlang / b.total
proc median(xs: seq[float]): float =
  let s = xs.sorted
  if s.len mod 2 == 1: s[s.len div 2] else: (s[s.len div 2 - 1] + s[s.len div 2]) / 2

let refTotal = sum("reference", proc (b: Build): float = b.total)
let refErlang = sum("reference", proc (b: Build): float = b.erlang)
let portTotal = sum("port", proc (b: Build): float = b.total)
let portErlang = sum("port", proc (b: Build): float = b.erlang)
let modules = corpus.mapIt(byPackage[it]["reference"].modules).foldl(a + b)
let refShares = corpus.mapIt(byPackage[it]["reference"].share)
let portShares = corpus.mapIt(byPackage[it]["port"].share)
let refGleam = refTotal - refErlang
let portGleam = portTotal - portErlang

proc pct(x: float): string = $int(x * 100 + 0.5) & "%"
proc secs(x: float): string = formatFloat(x, ffDecimal, 1)
proc times1(x: float): string = formatFloat(x, ffDecimal, 1)

nbText: """
## The short version

- A clean `gleam build --target erlang` does two kinds of work: Gleam's (read, parse, type,
  write Erlang's abstract format) and Erlang's (turn each module into a `.beam` file, in a
  BEAM the build tool starts). Over the """ & $corpus.len & """ corpus packages that build
  here, """ & $modules & """ modules, the reference spends **""" & pct(refErlang / refTotal) &
  """** of its time waiting for the Erlang side, and no package less than """ &
  pct(min(refShares)) & """.
- The port hands the Erlang compiler the very same files, so the Erlang side takes the same
  time: """ & secs(refErlang) & """ seconds for the reference, """ & secs(portErlang) &
  """ for the port. The port's own work is about """ & times1(portGleam / refGleam) &
  """ times the reference's, but end to end that makes it only """ &
  times1(portTotal / refTotal) & """ times as slow: """ & secs(portTotal) & """ seconds against
  """ & secs(refTotal) & """.
- So for a clean build, the Erlang compiler, not Gleam, sets the pace. The port's speed matters
  where the BEAM is not involved: `gleam check`, the language server, the JavaScript target,
  and builds where only a few modules changed. That last one is not measured here.

The [previous side quest](../where-the-time-goes/) made the port faster at its own work and
asked, as its third proposal, this question about the other end of the pipeline. This is the
answer.
"""

nbText: """
## What a build waits for

After the port reached [milestone M4](../gleam-tests-on-the-beam/), both compilers run the
whole of `gleam build` the same way: Gleam writes, for each module, its Erlang syntax tree as a
binary term (`.abstr`), then one long-lived Erlang program, the escript `gleam@@compile.erl`,
compiles a whole package at a time. The build tool writes one request line per package and
waits for one answer line:

```erlang
{"build/dev/erlang", "build/dev/erlang/gleam_stdlib/ebin", [".../gleam@list.abstr", ...]}.
```

That pipe is the place to measure. The build tool finds `escript` on the `PATH`, so a small
stand-in placed first on the `PATH` runs the real one and writes down when the escript started,
when each request went in and when its answer came out. Neither compiler is changed or even
knows. The time between a request and its answer is the build's **Erlang time**; the rest of
the wall time is Gleam's (and the file system's). Each build starts from a deleted
`build/dev`, the reference and the port take turns, and every number is a median of several
runs.
"""

nbFold("The stand-in for escript, and how to run the measurement"):
  nbCode:
    echo readFile(data / "escript")
  nbText: """
`measure.py`, next to it, builds each package with both compilers and writes one line of
`measure.jsonl` per package and compiler:

```sh
nim c -d:release -o:build/gleamc tools/gleamc.nim
nim r -d:release tools/porttests.nim all --target erlang   # prepares stdlib and language
python3 docs/devlog/data/how_much_is_erlang/measure.py --reps 3 --corpus
```

It needs the reference `gleam` (`GLEAM_BIN`), Erlang/OTP 27 or later on the `PATH` (the
escript uses `maybe`), and for `--corpus` the corpus and its goldens.
"""

nbText: """
## Two test suites and the standard library

The suites of the last two milestones first: the standard library alone, and upstream's
`test/language`, which builds three packages (the standard library, gleeunit and the tests).
"""

block:
  type Row = object
    build: string
    modules: int
    total: float
    erlang: float
    share: float
    startup: float
  var rows: seq[Row]
  for s in suites:
    for c in ["reference", "port"]:
      let b = byPackage[s][c]
      rows.add Row(build: s & ", " & c, modules: b.modules, total: b.total,
                   erlang: b.erlang, share: b.share * 100, startup: b.startup)
  let t = tabella(rows, rownameCol = "build"):
    tabHeader "A clean gleam build --target erlang, in seconds", "median of " & $byPackage["stdlib"]["port"].reps & " runs each"
    colsLabel {"total": "whole build", "erlang": "waiting for Erlang", "share": "Erlang's share, %", "startup": "escript start to first request"}
    fmtNumber(columns = ["total", "erlang", "startup"], decimals = 2)
    fmtNumber(columns = ["share"], decimals = 0)
    tabSourceNote "One build at a time on a four-core sandbox. Data: docs/devlog/data/how_much_is_erlang/measure.jsonl."
    optCssTheme()
  nbTable t

nbText: """
Two things show here that the corpus will confirm.

The Erlang column is about the same for both compilers, and sometimes the *port* waits less.
That is the escript's start. Before it can compile anything, the escript compiles itself
(`-mode(compile)`) and starts the BEAM: """ & formatFloat(boot, ffDecimal, 2) & """ seconds, measured with no work
to do. The build tool
starts it first thing, on purpose, and the first request often comes before it is ready, so the request waits
for the rest of that start. The reference sends its first request within a few hundredths of a
second; the port, slower to get there, finds the escript readier. Part of its slowness is
hidden behind the BEAM's own start.

The Gleam side is where the port loses: the whole build minus the waiting, on the standard
library """ & formatFloat(byPackage["stdlib"]["reference"].total - byPackage["stdlib"]["reference"].erlang, ffDecimal, 2) &
""" seconds for the reference and """ &
formatFloat(byPackage["stdlib"]["port"].total - byPackage["stdlib"]["port"].erlang, ffDecimal, 2) &
""" for the port.
"""

nbText: """
## The corpus

Then every package of the corpus that builds for Erlang with the reference and whose
dependencies all come from Hex: """ & $(corpus.len + failedBoth) & """ packages. """ &
$failedBoth & """ of them do not build here, with either compiler, because a dependency is
built with rebar3 or mix, which this sandbox does not have. Both compilers failed on exactly
the same ones, and no package failed with one compiler only.
"""

block:
  type Row = object
    compiler: string
    total: float
    erlang: float
    gleam: float
    share: float
    medianShare: float
  let rows = @[
    Row(compiler: "gleam 1.19.2 (Rust)", total: refTotal, erlang: refErlang, gleam: refGleam,
        share: refErlang / refTotal * 100, medianShare: median(refShares) * 100),
    Row(compiler: "the port", total: portTotal, erlang: portErlang, gleam: portGleam,
        share: portErlang / portTotal * 100, medianShare: median(portShares) * 100)]
  let t = tabella(rows, rownameCol = "compiler"):
    tabHeader "Clean builds of " & $corpus.len & " corpus packages, " & $modules & " modules, in seconds", "sums of each package's median of 3 runs"
    colsLabel {"total": "whole builds", "erlang": "waiting for Erlang", "gleam": "the rest", "share": "Erlang's share, %", "medianShare": "median package's share, %"}
    fmtNumber(columns = ["total", "erlang", "gleam"], decimals = 1)
    fmtNumber(columns = ["share", "medianShare"], decimals = 0)
    tabSourceNote "Data: docs/devlog/data/how_much_is_erlang/measure.jsonl."
    optCssTheme()
  nbTable t

nbNote("""
The first full run copied each package without its folders named `dev` or `prod`, meant to
skip old build output, and so also dropped source folders with those names. Lustre, which has
`src/lustre/dev`, failed to build with both compilers, and 15 more packages had such a folder.
The script now leaves out only the package's own `build` folder, and those 16 packages were
measured again with `measure.py --only`.
""", nkWarning, "A bug in the measurement, fixed")

nbNote("""
Both compilers built the same """ & $corpus.len & """ packages and failed on the same """ &
$failedBoth & """. The files they write were already checked to be identical in the
[project compiler's post](../building-a-project/); this measurement only times them.
""", nkDone, "Same packages, same outcome")

nbText: """
The reference waits for Erlang """ & pct(refErlang / refTotal) & """ of the time; across
packages its share goes from """ & pct(min(refShares)) & """ to """ & pct(max(refShares)) &
""", and """ & $refShares.countIt(it >= 0.8) & """ of the """ & $corpus.len & """ are at 80% or
more. Gleam's own compiler is fast enough that a clean build is, to a first approximation, an
Erlang compile.

For the port the share drops to """ & pct(portErlang / portTotal) & """ because its own part
is larger, about """ & times1(portGleam / refGleam) & """ times the reference's. But
""" & secs(portGleam - refGleam) & """ extra seconds over """ & $corpus.len & """ packages
weigh little against """ & secs(refErlang) & """ seconds of Erlang that both pay.

The biggest builds, for a feel of the numbers:
"""

block:
  type Row = object
    package: string
    modules: int
    reference: float
    referenceErlang: float
    port: float
    portErlang: float
  var names = corpus
  names.sort(proc (a, b: string): int = cmp(byPackage[b]["reference"].total, byPackage[a]["reference"].total))
  var rows: seq[Row]
  for name in names[0 ..< 5]:
    let r = byPackage[name]["reference"]
    let p = byPackage[name]["port"]
    rows.add Row(package: name, modules: r.modules, reference: r.total, referenceErlang: r.erlang,
                 port: p.total, portErlang: p.erlang)
  let t = tabella(rows, rownameCol = "package"):
    tabHeader "The five slowest clean builds, in seconds", "dependencies included"
    colsLabel {"reference": "gleam", "referenceErlang": "of which Erlang", "port": "the port", "portErlang": "of which Erlang"}
    fmtNumber(columns = ["reference", "referenceErlang", "port", "portErlang"], decimals = 2)
    optCssTheme()
  nbTable t

nbText: """
## What was not measured

- **Builds that reuse the cache.** Change one module and build again, and both compilers load
  most modules from `build/` and send only a few to Erlang. Then Gleam's part, and so the
  port's speed, counts for much more. That is the next question.
- **Where Gleam's part goes.** "The rest" is everything outside the pipe: reading, parsing,
  typing, writing files, and the time before the escript is asked anything. The previous side
  quest split `compile-package` with a profiler; this one did not split `build`.
- **The Erlang compiler's own breakdown.** The escript compiles on one worker per scheduler,
  so on four cores four modules at a time; how its time divides between modules was not
  looked at.
- **Packages with rebar3 or mix dependencies,** as said above.

## What this taught the port

- **A tool, carried out here.** The stand-in escript and `measure.py` are committed next to
  this post, and AGENTS.md lists them under Setup, beside `tools/speed.nim`, for the next time
  someone asks how long a whole build takes.
- **Where speed work pays, written down.** For a clean Erlang build the port is already within
  """ & times1(portTotal / refTotal) & """ times of the reference, because the BEAM sets the
  pace. Speed work on the port pays in the language server, `gleam check`, the JavaScript
  target and cached builds. AGENTS.md says so next to `tools/speed.nim`, so a later speed-up
  is measured where it counts.
- **A gap, filed.** No build here ran a rebar3 or mix dependency, with either compiler, so the
  port's code for them has never run. The roadmap step *everyday-commands* now says so, with
  this post as the finder.

### Next side quests

- **One module changed.** Time a cached build after touching one module, for both compilers:
  the build where Gleam's own speed should show the most.
- **Gleam's part, split.** The same stand-in idea one level down: time parsing, typing and code
  generation inside `build` for the port, to see whether the cache loading or the typing
  dominates on a large project.
- **A program for both runtimes, built by the port.** Something small and playful, written in
  Gleam, compiled by the port alone to `.beam` and to JavaScript, and run on both.

## Sources

- Upstream, at the pin: `compiler-cli/src/build.rs` (the BEAM compiler started eagerly, "so
  we don't have to wait for it to boot"), `compiler-cli/src/beam_compiler.rs` (how the escript
  is started and spoken to), `compiler-cli/templates/gleam@@compile.erl` (the escript, `-mode(compile)` and
  one worker per scheduler).
- In this repository: `src/gleam_in_nim/cli/beam_compiler.nim`, `tools/gleamc.nim`, and the
  stand-in, script and data in `docs/devlog/data/how_much_is_erlang/`.
- The earlier posts: [Where the time goes](../where-the-time-goes/),
  [Gleam's own tests, on the BEAM](../gleam-tests-on-the-beam/), and
  [Building a project](../building-a-project/).
"""

nbSave
