## devlog: 8 Dec 2026 ZX | Where the time goes, part two | A side quest after the last: the profile said the check of exhaustiveness took three quarters of a large project's first compile. It did not. The profile was right about the copies and wrong about where they were, and following the copies instead of the biggest number took a third off the work, with every answer the same.
## kind: side
import std/[json, math, strutils]
import nimib
import tabelline, tabelline/nimib
import ../blocks

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "where_the_time_goes_part_two"

# profile.json: callgrind's instruction counts on the port opening alii__arc, before and after
# this pull request. open.json and corpus.json: the sessions of drive.py (from the side quest
# Hover over the corpus) with the port before and after, and the reference, in seconds.
let profile = parseJson(readFile(data / "profile.json"))
let opening = parseJson(readFile(data / "open.json"))
let corpus = parseJson(readFile(data / "corpus.json"))

proc ir(build, part: string): float = profile[build][part].getFloat
proc billions(x: float): string = formatFloat(x / 1e9, ffDecimal, 1)
proc pct(x, total: float): string = $int(round(100 * x / total)) & "%"
proc secs(x: float): string = formatFloat(x, ffDecimal, 1)
proc times1(x: float): string = formatFloat(x, ffDecimal, 1)

proc total(j: JsonNode, build: string): float =
  for _, v in j[build]: result += v.getFloat

let arcBefore = opening["before"]["alii__arc"].getFloat
let arcAfter = opening["after"]["alii__arc"].getFloat
let arcRef = opening["reference"]["alii__arc"].getFloat

nbText: """
## The short version

- [Hover over the corpus](../hover-over-the-corpus/) left one number standing: opening
  `alii__arc`, the largest project of the corpus, the port's language server took about four
  times as long as the reference's, and callgrind said that **""" &
  pct(ir("before", "caseCheckerRecursive"), ir("before", "total")) & """** of the work was
  in `compile`, the heart of the check of exhaustiveness. This side quest set out to find the
  copies it makes of the branches it splits.
- It found them and removed them, and the time did not move. The check of exhaustiveness was
  never three quarters of the work: it was **""" & pct(ir("before", "caseChecker"),
  ir("before", "total")) & """**. A recursive function fools callgrind's inclusive count,
  and the copies it was blamed for were somebody else's.
- Followed by their callers instead, the copies were in four places, each one a Rust borrow
  written in Nim as a value: a whole module interface copied for **every import**, the call
  graph's table of names copied for every scope, the accessors of a type copied for every
  record access, and every function of a module copied for its TypeScript declarations.
- Without them, opening `alii__arc` does **""" & billions(ir("after", "total")) &
  """ billion** instructions instead of """ & billions(ir("before", "total")) &
  """ billion, and takes """ & secs(arcAfter) & "s instead of " & secs(arcBefore) &
  """s (the reference: """ & secs(arcRef) & """s). Every answer, every test and every
  exhaustiveness check is the same.
- The lesson is now a [decision record](../../decisions/#0021-a-reference-kept-in-a-struct-is-a-key-or-a-pointer-not-a-copy)
  and three lines of the [porting guide](../../porting/).

## The number that pointed the wrong way

The profile of [Hover over the corpus](../hover-over-the-corpus/) ran the port's server on
`alii__arc` under valgrind's callgrind, which counts every instruction and gives each function
two numbers: its own (*self*) and its own plus everything it calls (*inclusive*). Sorted by
the inclusive number, after the program's own entry points, came
`exhaustiveness::compile`, at """ & pct(ir("before", "caseCheckerRecursive"),
ir("before", "total")) & """.

The check of exhaustiveness (explained in [Exhaustiveness](../exhaustiveness/)) builds a
decision tree for each `case`: it picks a variable, splits the branches by what they check on
it, and calls `compile` again on each group. Its Nim had the copies the Rust avoids by moving:
`var branches = branches` at the top of `compile`, a `let firstBranch = branches[0]`, the
groups of the splitter copied into the next call. So the first fix was the obvious one:
`sink` parameters, `move` at the last use, a template for the first branch. Every
exhaustiveness test passed, and opening `alii__arc` took exactly as long as before.
"""

nbNote("""
`compile` calls itself, through `splitAndCompileWithPivotVar` and back. callgrind's inclusive
count of a function that recurses counts the same work at every level of the recursion it is
on, so the number grows with the depth of the decision trees, not with their cost. The
function that is called once per `case` from the type checker, `compile(CaseToCompile)`, has
no recursion above it, and its inclusive count is the real one: """ &
billions(ir("before", "caseChecker")) & """ billion of """ &
billions(ir("before", "total")) & """.
""", nkWarning, "Inclusive is not additive under recursion")

nbText: """
## Following the copies

The self numbers were honest all along. At the top were Nim's own copying procedures
(`eqdup`, `eqcopy`: the copy of a string, a table, a sequence), and the allocator they call.
`callgrind_annotate --tree=caller` says who calls each of them, and the callers of the
biggest four were all outside the check of exhaustiveness:

| Copy | Called from | Upstream holds |
|---|---|---|
| a whole `ModuleInterface`, for each import | `registerModule` (imports) | `&'a ModuleInterface` in `imported_modules` |
| the call graph's table of names, for each block, function and clause | `call_graph.nim` | an `imbl::HashMap`, whose clone is free |
| the `AccessorsMap` of a record type, for each `record.field` | `inferKnownRecordAccess` | `Option<&AccessorsMap>` |
| the whole typed module, for each TypeScript declaration file | `typescript.nim` | `&'a TypedModule` |

Each is the same trap: where Rust keeps a *reference* (in a struct field, an `Option`, a
persistent map), the obvious Nim keeps a *value*, and assigning a value copies it, deeply.
The fixes:

- **Imports**: `importedModules` keeps the module's name, and `importedModule(alias)` reads
  the interface in place from the table that owns them all (`importableModules`, shared since
  [decision 0019](../../decisions/#0019-the-interfaces-of-importable-modules-are-shared-by-reference)).
- **Call graph**: instead of copying the table to undo a scope's names, each definition
  remembers what it replaced, and leaving the scope undoes them in reverse. Only `define`
  changes the table inside a body, so the undo is exact.
- **Record access**: the second half of the function takes the `AccessorsMap` as a parameter,
  which Nim passes by reference, and `accessorsForVariant` returns its table as `lent`.
- **TypeScript**: the generator lives only inside `tsDeclaration(module)`, so it holds a
  `ptr` to the module.

The check of exhaustiveness also kept its moves, and two more found on the way: the runtime
checks a splitter starts with are moved in, not copied, and `newChecks` reads its check in
place. The same profile afterwards puts the check at """ &
billions(ir("after", "caseChecker")) & """ billion instructions, half of what it was.
"""

nbCode:
  # Instructions (callgrind's Ir) of opening alii__arc and asking one hover, from profile.json.
  for part in ["total", "typeChecking", "caseChecker", "callGraph", "parser"]:
    echo part.alignLeft(14), billions(ir("before", part)).align(7), " ->",
      billions(ir("after", part)).align(6), " billion"

nbText: """
The type checker's share went from """ & billions(ir("before", "typeChecking")) &
""" to """ & billions(ir("after", "typeChecking")) & """ billion. The parser, untouched here,
is now the largest single part after it.

## The clock

The same sessions as the last side quest (`drive.py`): both servers open a project and answer
hover and definition on some of its names; the time is the whole session, opening included.
The answers were identical in every run.
"""

block:
  type Row = object
    project: string
    before, after, reference: string
  var rows: seq[Row]
  for project, _ in opening["reference"]:
    rows.add Row(project: project, before: secs(opening["before"][project].getFloat),
      after: secs(opening["after"][project].getFloat),
      reference: secs(opening["reference"][project].getFloat))
  let t = tabella(rows, rownameCol = "project"):
    tabHeader "Opening three large projects", "seconds, one name asked"
    tabSourceNote "The port before and after this pull request, and the reference gleam lsp, on the same session."
    optCssTheme()
  nbTable t

let corpusBefore = total(corpus, "before")
let corpusAfter = total(corpus, "after")
let corpusRef = total(corpus, "reference")

nbText: """
On every project of the corpus whose dependencies are downloaded (""" & $corpus["reference"].len &
""" projects, twenty names each), the port's sessions took """ & secs(corpusAfter) &
"""s in all instead of """ & secs(corpusBefore) & """s; the reference's took """ &
secs(corpusRef) & """s. The port is now """ & times1(corpusAfter / corpusRef) &
""" times the reference there, and """ & times1(arcAfter / arcRef) & """ times on
`alii__arc`.
"""

nbNote("""
`importedModules` holds names instead of interfaces, so a reader of it calls
`importedModule(alias)`; the TypeScript generator holds a `ptr`, which is safe only because it
never outlives `tsDeclaration`. Both are written down in
[decision 0021](../../decisions/#0021-a-reference-kept-in-a-struct-is-a-key-or-a-pointer-not-a-copy),
with the order to choose in: a key into the owner, a parameter, and only then a pointer.
`ptr` works on Nim's JavaScript backend too: `tests/test_wasm.nim` passes.
""", nkNim, "Borrows, written in Nim")

nbText: """
## What this taught the port

- **Read callgrind by the copies' callers, not by the biggest inclusive number.** A recursive
  function's inclusive count is not its cost. The porting guide's *Copies that cost* now says
  so, with the command that finds the callers.
- **A borrow kept in a struct is a decision.** Three of the four copies were the same Rust
  shape, a reference kept beyond one expression; the next session will meet it again.
  [Decision 0021](../../decisions/#0021-a-reference-kept-in-a-struct-is-a-key-or-a-pointer-not-a-copy)
  says how to write it, and the guide points to it.
- **Two small traps, in the guide.** `for i, x in aSeq` copies each element (`pairs` yields a
  tuple); a Rust function that takes a value and passes it on takes a `sink` parameter, and
  the caller `move`s.
- **What is left, filed as the next speed quest.** The profile now shows the package
  compiler copying its `BuildModule`s, the parser copying clauses and statements while it
  builds them, and the typed tree's statements copied after inference. None is in the check
  of exhaustiveness. They are a planned step of the [roadmap](../../roadmap/), *Where the
  time goes, part three*.

### Next side quests

- **Where the time goes, part three.** The parser and the package compiler's copies above,
  measured on the same `alii__arc` session, with `profile.json` as the before.
- **Every request, everywhere.** From the last side quest, still open: references, rename,
  completion and every code action on every line of the corpus, against the reference.
- **The editor that types.** Also still open: replay a repository's history as `didChange`
  messages and compare the diagnostics of both servers on code that does not compile.

## Sources

- The data: [`profile.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/where_the_time_goes_part_two/profile.json),
  [`open.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/where_the_time_goes_part_two/open.json) and
  [`corpus.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/where_the_time_goes_part_two/corpus.json),
  made with `drive.py` and `speed.py` of [Hover over the corpus](../hover-over-the-corpus/).
- Upstream's check of exhaustiveness, `compiler-core/src/exhaustiveness.rs`, its imports,
  `compiler-core/src/analyse/imports.rs`, and its call graph,
  `compiler-core/src/call_graph.rs`, in the
  [Gleam repository](https://github.com/gleam-lang/gleam/tree/v1.19.2/compiler-core/src), v1.19.2.
- [Callgrind's manual](https://valgrind.org/docs/manual/cl-manual.html), on inclusive cost and
  cycles.
- The first part: [Where the time goes](../where-the-time-goes/).
"""

nbSave
