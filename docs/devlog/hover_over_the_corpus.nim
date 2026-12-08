## devlog: 8 Dec 2026 ZP | Hover over the corpus | A side quest after the language server: the reference `gleam lsp` and the port's server open real projects of the corpus, and an editor that never tires asks both what every name is and where it was defined. They give the same answers, every time. The port was fifty times slower at it, though, for a reason the port had met before, and the hunt for it went down to the parser.
## kind: side
import std/[algorithm, json, math, strutils]
import nimib
import tabelline, tabelline/nimib
import ../blocks

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "hover_over_the_corpus"

# What drive.py recorded: corpus.json is the whole corpus with the port of this pull request;
# speed.py ran the same sessions with the port's server at each step of the speed-up below:
# speed.json three projects with two thousand names each, open.json three large projects with
# one name each (so: opening the project, mostly its first compile).
let corpus = parseJson(readFile(data / "corpus.json"))
let speed = parseJson(readFile(data / "speed.json"))
let opening = parseJson(readFile(data / "open.json"))

proc n(x: JsonNode): int = x.getInt
proc thousands(x: int): string = insertSep($x, ',')
proc secs(x: float): string = formatFloat(x, ffDecimal, 1)
proc times1(x: float): string = formatFloat(x, ffDecimal, 1)

var requests, identical, answered, refWarnings, portWarnings, refErrors, portErrors, crashed = 0
var refSeconds, portSeconds = 0.0
for p in corpus:
  requests += p["requests"].n
  identical += p["identical"].n
  answered += p["answered"].n
  refWarnings += p["reference"]["warnings"].n
  portWarnings += p["port"]["warnings"].n
  refErrors += p["reference"]["errors"].n
  portErrors += p["port"]["errors"].n
  refSeconds += p["seconds"]["reference"].getFloat
  portSeconds += p["seconds"]["port"].getFloat
  if p["exit"]["port"].n != 0 or p["exit"]["reference"].n != 0: inc crashed

proc projectsOf(j: JsonNode): seq[string] =
  for k, _ in j["reference"]: result.add k
proc totalOf(j: JsonNode, build: string): float =
  for p in projectsOf(j): result += j[build][p].getFloat
proc ratio(j: JsonNode, build: string): float = totalOf(j, build) / totalOf(j, "reference")

nbText: """
## The short version

- The language server is whole since [The server, whole](../the-server-whole/), so this side
  quest asks it something no test does: **what is every name, in every project of the corpus?**
  A script plays an editor that opens """ & $corpus.len & """ real projects and asks for the
  hover and the definition of every name it finds (two thousand names at most per project,
  sampled).
- Both servers answer """ & thousands(requests) & """ requests. **""" & thousands(identical) &
  """ answers are identical**, byte for byte; """ & thousands(answered) &
  """ of them say something (the rest are a name the server has nothing to say about, like a
  keyword or a label). Both servers publish the same """ & $refWarnings &
  """ warnings on opening.
- The first run took the port about """ & $int(round(ratio(speed, "before"))) & """ times as long as the reference. A profile showed
  the old trap of [Where the time goes](../where-the-time-goes/): every request copied the
  module it asked about, typed tree and all. Two small changes, and the port answers the same
  editor about """ & times1(ratio(speed, "module")) & """ times as slowly as the reference.
- One large project took half a minute just to open. That was the same trap twice more, in
  the type checker and in the parser; with those gone, what is left is the check that every
  `case` is exhaustive, filed as the next side quest.

## An editor that never tires

`drive.py`, in this post's data folder, writes the session an editor would send, if its user
put the cursor on every name of a project and asked two things each time: *what is this?*
(`textDocument/hover`, the tooltip) and *where is it defined?* (`textDocument/definition`,
the jump). A name is anything that looks like one outside comments and strings: variables,
functions, types, modules, labels, keywords too, since a careless cursor lands on those as
well.

The session starts the server in the project's own directory, opens the first module (which
makes the server compile the whole project, dependencies included), sends the questions, and
shuts down. The same bytes go to the reference `gleam lsp` and to the port's `gleamc lsp`,
each starting from a project without its `build/lsp` folder, and the answers are compared by
request: equal JSON, or a difference recorded.

The projects are the corpus packages ([How tidy is real Gleam?](../how-tidy-is-gleam/)) whose
dependencies are already downloaded, since the port's server does not download them yet.
Some projects are a single small module; some are compilers or web frameworks with dozens.

## The answers
"""

nbCode:
  type Total = object
    what: string
    number: int
  let rows = @[
    Total(what: "projects", number: corpus.len),
    Total(what: "requests", number: requests),
    Total(what: "identical answers", number: identical),
    Total(what: "answers that say something", number: answered),
    Total(what: "different answers", number: requests - identical),
    Total(what: "warnings published (reference)", number: refWarnings),
    Total(what: "warnings published (port)", number: portWarnings),
    Total(what: "errors published (reference)", number: refErrors),
    Total(what: "errors published (port)", number: portErrors),
    Total(what: "projects where a server did not exit cleanly", number: crashed),
  ]
  let t = tabella(rows, rownameCol = "what"):
    tabHeader "Hover and definition on the corpus", "the reference gleam lsp and the port's gleamc lsp, the same session"
    fmtInteger()
    tabSourceNote "Each name asked twice: hover and definition. Two thousand names at most per project, sampled with a fixed seed."
    optCssTheme()
  nbTable t

nbNote("""
Every answer the port gives is the one the reference gives: the tooltip's Markdown, with the
type printed the way Gleam prints it and the documentation of the definition, the range it
covers, and the place a jump lands on, in the project or in a dependency under
`build/packages`. That checks three things ported in different steps at once: the locations
the parser and the type checker put on every node of the typed tree, the search for the node
under the cursor, and the printing of types.
""", nkDone, "No differences")

nbText: """
Upstream's tests of hover and definition are a few hundred small modules written to test one
thing each ([Hover, definitions, references](../hover-definitions-references/) replayed them).
The corpus is the other end: code nobody wrote for a test, with records, `use`, pipelines,
opaque types, externals and generics all mixed, so the two kinds of test fail on different
bugs. This time neither found one.
"""

nbFold("Every project, with the seconds each server took"):
  nbCode:
    type Row = object
      project: string
      requests: int
      identical: int
      answered: int
      reference: string
      port: string
    var all: seq[Row]
    for p in corpus:
      all.add Row(project: p["project"].getStr, requests: p["requests"].n,
                  identical: p["identical"].n, answered: p["answered"].n,
                  reference: secs(p["seconds"]["reference"].getFloat),
                  port: secs(p["seconds"]["port"].getFloat))
    let e = tabella(all, rownameCol = "project"):
      tabHeader "Per project", "seconds from starting the server to its exit, for the whole session"
      fmtInteger()
      optCssTheme()
    nbTable e

nbText: """
## Fifty times slower

The answers were right from the first run. The time was not: the port took tens of seconds on
a project where the reference took one. The language server is the place where that matters
most, since the editor waits for every answer.

The profiler (valgrind's callgrind, as in [Where the time goes](../where-the-time-goes/)) had
two answers, one after the other.

**A view per request.** The engine answers from a view of the project: its modules, where every
module's file is, the interfaces of the importable modules. The port built that view from the
compiler's state *for every request*, copying every typed module of the project each time.
Upstream reads the same data in place, from the engine's fields, through a borrow. Now the view
is made once after each compile and kept until the next one.

**A module per request.** Then every hover and every jump began with the search for the node
under the cursor, and the search began with `let m = self.modules[module]`: a copy of the
whole module, typed tree included, to read a few fields of it. Upstream's `get` returns a
reference. The port's `LspModule` is now a `ref object`, so the same line copies a pointer.
It also stopped recounting the lines of the module for every request, since the module
carries its line numbers already.
"""

nbCode:
  type Step = object
    build: string
    seconds: string
    times: string
  let builds = [("reference", "the reference gleam lsp"),
                ("before", "the port, as merged with the server"),
                ("view", "a view per compile"),
                ("module", "and no copy of the module"),
                ("interfaces", "and no copy of interfaces, nor of nested functions")]
  proc steps(j: JsonNode): seq[Step] =
    for (key, what) in builds:
      result.add Step(build: what, seconds: secs(totalOf(j, key)), times: times1(ratio(j, key)) & "×")
  let s = tabella(steps(speed), rownameCol = "build"):
    tabHeader "Two thousand names", "seconds for the sessions of " & projectsOf(speed).join(", ")
    tabSourceNote "Wall time of each whole session, start to exit, including the first compile of the project. One run each, on the same machine."
    optCssTheme()
  nbTable s

nbText: """
## Half a minute to open

The run over the whole corpus had one more outlier: `alii__arc`, a project of more than a
hundred thousand lines of Gleam, kept the port busy for half a minute before it could answer
anything. This time the requests were not the problem; the first compile was. The profiler
found the same trap in two more places:

- **The type checker**, on every access to a field of a record from another module (`x.name`
  where the type of `x` comes from an import), took the whole interface of that module out of
  the table with a `let`, every type, value and accessor of it, to look up one accessor. Eleven
  lines in the type checker, the server's helpers and the completer did the same; they now read
  the table in place.
- **The parser** copied every anonymous function (`fn(x) { ... }`) once to take it apart and
  once more to build the expression, so a function inside a function inside a function was
  copied once per level. It is now moved.

The sessions below ask one name only, so they time opening the project:
"""

nbCode:
  let o = tabella(steps(opening), rownameCol = "build"):
    tabHeader "Opening a large project", "seconds for the sessions of " & projectsOf(opening).join(", ")
    tabSourceNote "Each session opens one module, which compiles the whole project, asks one hover and one definition, and exits."
    optCssTheme()
  nbTable o

nbText: """
What is left on that project is mostly the check that every `case` covers every value
([exhaustiveness](../exhaustiveness/)): almost three quarters of its instructions, spent in
copies of the branches being split, smaller and spread over many lines. That is a job of its
own, and the first of the next side quests below. Over the whole corpus, with these fixes, the
port's sessions took """ & secs(portSeconds) & """ seconds and the reference's """ &
  secs(refSeconds) & """.

## What this taught the port

- **A rule is not enough: now it is a test.** The porting guide's *Copies that cost* already
  said that `let m = table[key]` copies the entry, and twelve such lines on module interfaces
  were still there. `tests/test_no_copies.nim` now fails on any `let` or `var` taken out of a
  table of module interfaces; it found all twelve before they were fixed, and runs with every
  test.
- **The trap's other fix, written down.** Reading in place does not help where the value is
  handed on, as the module an answer of the language server is about. There the fix is a
  `ref object`, which is what the Rust borrow means; and a value taken out of an `Option` to
  be taken apart is moved, not copied. The guide's entry now says both, and points here.
- **A tool, carried out here.** `drive.py` is the differential test of the language server on
  real code, beside `tests/differential/lsp/sessions.py` (upstream's tests as whole sessions).
  AGENTS.md lists it, to run after a change to the language server or the typed tree's
  locations.
- **One filed: exhaustiveness on large projects.** It is the first of the next side quests,
  with `alii__arc` as its measure.
- **No bug to file.** The answers needed nothing.

### Next side quests

- **Where the time goes, part two.** The check of exhaustiveness takes most of the first
  compile of a large project: profile it on `alii__arc`, find the copies of branches that the
  Rust shares, and bring the port's first compile closer to the reference's.
- **Every request, everywhere.** The same editor, asking the rest: references, rename,
  completion at every dot, signature help inside every call, and every code action the
  server offers on every line, applied and compiled again. A code action that produces code
  that does not compile is a bug in both servers.
- **The editor that types.** Replay the history of a corpus repository as `didChange`
  messages, one commit at a time, and compare the diagnostics of both servers on each: the
  first test of the port on code that does not compile.

## Sources

- The driver: [`drive.py`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/hover_over_the_corpus/drive.py), and its
  results, [`corpus.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/hover_over_the_corpus/corpus.json); the
  timings of each step, [`speed.py`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/hover_over_the_corpus/speed.py),
  [`speed.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/hover_over_the_corpus/speed.json) and
  [`open.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/hover_over_the_corpus/open.json).
- Upstream's hover and definition: `compiler-core/src/language_server/engine.rs` in the
  [Gleam repository](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/language_server/engine.rs),
  v1.19.2.
- The port's engine: [`engine.nim`](https://github.com/pietroppeter/gleam-in-nim/blob/main/src/gleam_in_nim/language_server/engine.nim).
- The [Language Server Protocol](https://microsoft.github.io/language-server-protocol/) for
  `textDocument/hover` and `textDocument/definition`.
"""

nbSave
