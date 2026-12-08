## devlog: 8 Dec 2026 ZZB | Where the time goes, part three | The last side quest left a list of copies outside the check of exhaustiveness. This one went down it: modules copied three times on the way to the language server, a pipeline copied once for each of its steps, a scan of every name in scope at each import. Every output on the corpus is the same, and the port is a fifth faster again.
## kind: side
import std/[json, math, strutils]
import nimib
import tabelline, tabelline/nimib
import ../blocks

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "where_the_time_goes_part_three"
const partTwo = currentSourcePath().parentDir / "data" / "where_the_time_goes_part_two"

# profile.json: callgrind's instructions on the same session as part two (opening alii__arc and
# one hover), before (main after part two) and after this pull request. open.json, corpus.json:
# drive.py's sessions in seconds; stdlib.json: tools/speed.nim compiling gleam_stdlib.
let profile = parseJson(readFile(data / "profile.json"))
let previous = parseJson(readFile(partTwo / "profile.json"))
let opening = parseJson(readFile(data / "open.json"))
let corpus = parseJson(readFile(data / "corpus.json"))
let stdlib = parseJson(readFile(data / "stdlib.json"))

proc ir(build, part: string): float = profile[build][part].getFloat
proc billions(x: float): string = formatFloat(x / 1e9, ffDecimal, 1)
proc secs(x: float): string = formatFloat(x, ffDecimal, 1)
proc secs2(x: float): string = formatFloat(x, ffDecimal, 2)
proc times1(x: float): string = formatFloat(x, ffDecimal, 1)
proc total(j: JsonNode, build: string): float =
  for _, v in j[build]: result += v.getFloat

let arc = opening["after"]["alii__arc"].getFloat
let arcBefore = opening["before"]["alii__arc"].getFloat
let arcRef = opening["reference"]["alii__arc"].getFloat
proc lib(build: string): float = stdlib[build]["gleam-lang__stdlib__gleam_stdlib"].getFloat

nbText: """
## The short version

- [Where the time goes, part two](../where-the-time-goes-part-two/) ended with a list: what
  the profile of opening `alii__arc` still showed after its fixes, none of it in the check of
  exhaustiveness. This side quest went down the list, with the same session and the same
  tools.
- Opening `alii__arc` now takes **""" & billions(ir("after", "total")) & """ billion**
  instructions, down from """ & billions(ir("before", "total")) & """ billion (and from """ &
  billions(previous["before"]["total"].getFloat) & """ billion before part two). On the clock: """ &
  secs(arc) & "s instead of " & secs(arcBefore) & "s; the reference takes " & secs(arcRef) & """s.
- Compiling the standard library with `compile-package` takes """ & secs2(lib("after")) &
  "s instead of " & secs2(lib("before")) & "s (the reference: " & secs2(lib("reference")) & """s).
- Six copies, each a Rust move or borrow written in Nim as a copy. Two of them were worse
  than a copy: they made a linear cost quadratic.
- Nothing changed in what the port says: the corpus compiles to the same Erlang and
  JavaScript, byte for byte, its types are the same in every module, and the language
  server's answers are the same.

## What the profile listed

`callgrind_annotate --tree=caller`, as the last post learnt, says who calls each of Nim's
copying procedures. Grouped by the first caller that is not itself a copy, the list was:

| Copy | Where | Upstream |
|---|---|---|
| every compiled module, three times | the package compiler's result, the project compiler's, the language server's | moves them, each time |
| the body of each typed function, and each function | `inferFunction`, `generaliseFunction` | moves them |
| a whole pipeline, at each of its steps | `expressionOperatorReduction` in the parser | moves both sides |
| every name in scope, at each name imported | `namedConstructorInScope` (the printer's names) | a `BiMap`: a lookup each way |
| the constructors of a type, for each pattern on it | `branchMode` in the check of exhaustiveness | a reference into the environment |
| a named type, to compare it or to instantiate it | `equals`, `instantiate` | borrows it |
"""

nbNote("""
Two lines of that table are not copies of the usual kind. The parser builds `a |> b |> c |> d`
one step at a time, and its Nim took the pipeline so far, copied it, and added a step: a
pipeline of *n* steps cost about *n²/2* copies of a step. And the printer's table of the names
a module imports had only one direction: to keep each alias unique it looked at every entry
on each insert, so importing *n* names cost *n²/2* comparisons. Upstream's `BiMap` keeps an
index of the right side; so does the port's now (`bimap.nim`).
""", nkWarning, "Two quadratic ones")

nbText: """
The fixes follow [decision 0021](../../decisions/#0021-a-reference-kept-in-a-struct-is-a-key-or-a-pointer-not-a-copy)
and the guide's *Copies that cost*: `sink` parameters and `move` where Rust moves; for the
constructors of a type, the checker's `getConstructorsForType` returns a `ptr` into the
environment's tables, nil when there are none, because the tables outlive the check of one
`case`; a template where a value is only read.
"""

nbCode:
  # Instructions (callgrind's Ir) of opening alii__arc and asking one hover, from profile.json.
  for part in ["total", "typeChecking", "parser", "caseChecker", "buildView"]:
    echo part.alignLeft(15), billions(ir("before", part)).align(6), " ->",
      billions(ir("after", part)).align(6), " billion"

nbText: """
`buildView` is the language server making its view of the compiled modules, and the one
item of the list left as it was: it copies each typed module into the view once per compile.
It is filed below.

## The clock

The same sessions as the last two side quests (`drive.py`; the time is the whole session,
opening included), and `tools/speed.nim`, which times `compile-package` on the standard
library (the median of five runs).
"""

block:
  type Row = object
    what, before, after, reference: string
  var rows: seq[Row]
  for project, _ in opening["reference"]:
    rows.add Row(what: "opening " & project, before: secs(opening["before"][project].getFloat),
      after: secs(opening["after"][project].getFloat),
      reference: secs(opening["reference"][project].getFloat))
  rows.add Row(what: "the corpus, " & $corpus["reference"].len & " projects, 20 names each",
    before: secs(total(corpus, "before")), after: secs(total(corpus, "after")),
    reference: secs(total(corpus, "reference")))
  rows.add Row(what: "compile-package gleam_stdlib", before: secs2(lib("before")),
    after: secs2(lib("after")), reference: secs2(lib("reference")))
  let t = tabella(rows, rownameCol = "what"):
    tabHeader "Before and after", "seconds"
    tabSourceNote "The port before this pull request (main after part two) and after it, and the reference. Every answer and every output identical."
    optCssTheme()
  nbTable t

nbText: """
The port is now """ & times1(total(corpus, "after") / total(corpus, "reference")) &
""" times the reference on the corpus sessions, """ & times1(arc / arcRef) &
""" times on `alii__arc` and """ & times1(lib("after") / lib("reference")) &
""" times on the standard library.
"""

nbNote("""
The corpus compiled by the port (`tools/difftest.nim` on the recorded goldens) is identical to
the reference's: 225 of 225 packages to Erlang, 94 of 94 to JavaScript. `tools/wildtypes.nim`
types every module of the corpus and finds every public type the same as the reference's
(956 modules). `tests/all.nim` passes (788), and so does the build on Nim's JavaScript
backend, where the new `ptr` also has to work.
""", nkDone, "Same output")

nbText: """
## What this taught the port

- **A copy can hide a square.** Most copies cost a constant factor; a copy of a growing value
  inside a loop that grows it costs a power. The porting guide's *Copies that cost* now says
  so, with the pipeline as its example.
- **A stand-in should keep the costs too.** `bimap.nim` was a stand-in for a crate that kept
  its behaviour and dropped its index. It now has both directions; the rule is in the guide.
- **Filed: the language server's view.** `buildView` still copies every typed module once per
  compile; the fix is to share them (a `ref`, as `LspModule` already is). It is a roadmap
  step, *Where the time goes, part four*, with this post's `profile.json` as its before.

### Next side quests

- **Where the time goes, part four.** The view above, and the parser's own work, now the
  largest part after the type checker.
- **Every request, everywhere.** Still open: references, rename, completion and every code
  action on every line of the corpus, against the reference.
- **The editor that types.** Still open: a repository's history replayed as `didChange`
  messages.

## Sources

- The data: [`profile.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/where_the_time_goes_part_three/profile.json),
  [`open.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/where_the_time_goes_part_three/open.json),
  [`corpus.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/where_the_time_goes_part_three/corpus.json) and
  [`stdlib.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/where_the_time_goes_part_three/stdlib.json).
- Upstream's parser, `compiler-core/src/parse.rs`, and its printer's names,
  `compiler-core/src/type_/printer.rs`, in the
  [Gleam repository](https://github.com/gleam-lang/gleam/tree/v1.19.2/compiler-core/src), v1.19.2;
  the [`bimap` crate](https://docs.rs/bimap/latest/bimap/).
- The previous parts: [Where the time goes](../where-the-time-goes/) and
  [part two](../where-the-time-goes-part-two/).
"""

nbSave
