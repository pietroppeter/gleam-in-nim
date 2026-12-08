## devlog: 8 Dec 2026 ZZC | Where the time goes, part four | Part three filed two things: the language server's view, which copied every typed module after each compile, and the parser, the largest part left after the type checker. The view now shares the compiler's modules, and the parser hands its tokens and trees on instead of copying them. Every output on the corpus is the same.
## kind: side
import std/[json, strutils]
import nimib
import tabelline, tabelline/nimib
import ../blocks

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "where_the_time_goes_part_four"

# profile.json: callgrind's instructions on the session of parts two and three (opening
# alii__arc and one hover): before (main after part three), after the view alone, and after
# this pull request. open.json, corpus.json: drive.py's sessions in seconds; stdlib.json:
# tools/speed.nim compiling gleam_stdlib.
let profile = parseJson(readFile(data / "profile.json"))
let opening = parseJson(readFile(data / "open.json"))
let corpus = parseJson(readFile(data / "corpus.json"))
let stdlib = parseJson(readFile(data / "stdlib.json"))

proc ir(build, part: string): float = profile[build][part].getFloat
proc billions(x: float): string = formatFloat(x / 1e9, ffDecimal, 2)
proc percent(x: float): string = formatFloat(100 * x, ffDecimal, 0) & "%"
proc secs(x: float): string = formatFloat(x, ffDecimal, 1)
proc secs2(x: float): string = formatFloat(x, ffDecimal, 2)
proc times1(x: float): string = formatFloat(x, ffDecimal, 1)
proc total(j: JsonNode, build: string): float =
  for _, v in j[build]: result += v.getFloat

let arc = opening["after"]["alii__arc"].getFloat
let arcBefore = opening["before"]["alii__arc"].getFloat
let arcRef = opening["reference"]["alii__arc"].getFloat
proc lib(build: string): float = stdlib[build]["gleam-lang__stdlib__gleam_stdlib"].getFloat
let parserCut = 1 - ir("after", "parser") / ir("before", "parser")

nbText: """
## The short version

- [Part three](../where-the-time-goes-part-three/) ended with two items: the language
  server's *view* of the compiled modules, which copied every typed module after each
  compile, and the parser, now the largest part of a compile after the type checker.
- The view now shares the compiler's modules instead of copying them, and the parser moves
  its tokens, statements and definitions on instead of copying them. The parser does
  """ & percent(parserCut) & """ less work.
- Opening `alii__arc` takes **""" & billions(ir("after", "total")) & """ billion**
  instructions, down from """ & billions(ir("before", "total")) & """ billion. On the clock: """ &
  secs(arc) & "s instead of " & secs(arcBefore) & "s; the reference takes " & secs(arcRef) & """s.
- Nothing changed in what the port says: the corpus compiles to the same Erlang and
  JavaScript, byte for byte, its types are the same in every module, and the language
  server's answers are the same.
- One trap found on the way, by CI: a `move` of `opt.get` does not compile to JavaScript that
  runs. The porting guide has it now.

## The view

Upstream's engine reads the compiled modules where the compiler keeps them. The port's engine
reads a *view* (`LspProject`), built again after each compile, and its `buildView` copied
each module's typed tree, its source and its comments into it, and the whole table of module
interfaces too. A view made of copies was the easy way to write the engine's answers as
functions of one value; it cost a copy of the project after every keystroke that compiles.
"""

nbNote("""
`LspModule` was already a `ref object`. Now the compiler keeps each module behind a `ref`
too, and the view's module points at it: `ast`, `code` and `extra` are templates that read
through the pointer, so none of the engine's answers changed. The table of interfaces is the
compiler's `ImportableModules`, the shared table of
[decision 0019](../../decisions/#0019-the-interfaces-of-importable-modules-are-shared-by-reference),
read as `importableModules` through a template as well. The line numbers come from the
compiler's sources, which it already computes, instead of being counted again.
""", nkNim, "Shared, not copied")

nbText: """
## The parser

The parser is a port of a Rust parser that moves everything: a token leaves the lexer, sits
in one of two slots (`token0`, `token1`), and is moved into the tree. Nim moves a local at its
last use, but not a value read through `Option.get`, and not a value read out of a sequence:
those are copies. The profile listed them by caller, and they were all of one kind:

| Copy | Where |
|---|---|
| each token, twice on the way from the lexer to the parser | `next`, `innerNext`, `nextToken` |
| the token in front, taken out and put back on each `maybeOne` that does not match | `maybeOne` |
| each statement of a block, and each block | `parseStatementSequence`, `parseBlock` |
| each top-level definition, so each function with its body | `parseDefinition` |
| each argument, pattern, value and annotation of a constructor | twenty sites, one shape |

The fix is the same each time: read in place (a template instead of a `let`), and `move`
what upstream moves. `maybeOne` now looks at the token where it is instead of taking it
out, which upstream does with `Option::take` because the borrow checker wants it, not
because the token moves.
"""

nbCode:
  # Instructions (callgrind's Ir) of opening alii__arc and asking one hover, from profile.json.
  for build in ["before", "view", "after"]:
    echo build.alignLeft(7), billions(ir(build, "total")).align(6), " billion in all,",
      billions(ir(build, "parser")).align(6), " in the parser"

nbNote("""
`move(opt.get)` compiles on C, and the first version of this work, in part three, used it.
On Nim's JavaScript backend a move resets its source by assigning to it, and the reset of
`opt.get` is `get(opt) = ...`: not JavaScript, a `ReferenceError` when it runs. CI caught it
in `tests/test_wasm.nim`. The port now writes `moveOut(opt.get)` (`reinterpret.nim`): a move
on C and a copy on JavaScript. The guide's list of JavaScript traps has it.
""", nkWarning, "A move that JavaScript cannot do")

nbText: """
## The clock

The same sessions as the last three side quests (`drive.py`; the time is the whole session,
opening included; for the three projects opened, the shortest of five sessions, as this
machine was busy), and `tools/speed.nim`, which times `compile-package` on the standard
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
    tabSourceNote "The port before this pull request (main after part three) and after it, and the reference. Every answer and every output identical."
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
finds every public type the same as the reference's (956 modules). `tests/all.nim` passes
(798), and so do upstream's tests on Nim's JavaScript backend.
""", nkDone, "Same output")

nbText: """
## What this taught the port

- **`get` is a read, not a take.** In Rust, `option.unwrap()` moves; in Nim, `option.get`
  reads, and what is built from it is a copy. The porting guide's *Copies that cost* now
  lists it, with `moveOut` for the last use.
- **A move must work on both backends.** The rule is in the guide's JavaScript traps, and the
  one place that needs it has a helper, `moveOut`.
- **Nothing filed.** What the profile lists now is spread thin: no copy left costs more than
  half a percent of the session. The rest of the distance to the reference is not copies but
  work done differently (Nim's allocator and hash tables, the checker's own algorithms), and a
  fifth part would need a different question.

### Next side quests

- **Every request, everywhere.** Still open: references, rename, completion and every code
  action on every line of the corpus, against the reference.
- **The editor that types.** Still open: a repository's history replayed as `didChange`
  messages.
- **Where the allocator goes.** An eighth of what is left is Nim's allocator, allocating and
  freeing: how much of it would a region per compile save?

## Sources

- The data: [`profile.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/where_the_time_goes_part_four/profile.json),
  [`open.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/where_the_time_goes_part_four/open.json),
  [`corpus.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/where_the_time_goes_part_four/corpus.json) and
  [`stdlib.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/where_the_time_goes_part_four/stdlib.json).
- Upstream's parser, `compiler-core/src/parse.rs`, and the language server's compiler,
  `language-server/src/compiler.rs`, in the
  [Gleam repository](https://github.com/gleam-lang/gleam/tree/v1.19.2/compiler-core/src), v1.19.2.
- The previous parts: [Where the time goes](../where-the-time-goes/),
  [part two](../where-the-time-goes-part-two/) and [part three](../where-the-time-goes-part-three/).
"""

nbSave
