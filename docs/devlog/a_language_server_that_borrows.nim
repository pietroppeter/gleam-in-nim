## devlog: 9 Dec 2026 F | A language server that borrows | The port's language server took three to four times as long as gleam's on the benchmark's sessions, almost all of it in one function that copied the tree it was searching. It now points into the tree, as upstream does: a request costs about a ninth of what it did, and every answer is the same.
## kind: port
import std/[json, options, os, strutils]
import nimib
import tabelline, tabelline/nimib
import gleam_in_nim/located
import ../blocks

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "a_language_server_that_borrows"
const perfData = currentSourcePath().parentDir.parentDir / "data" / "perf.json"

# steps.json: callgrind's instructions on one session of the benchmark, one row per change.
# perf.json: the benchmark of the phase (tools/bench.sh), the entry of the plan and this one.
let steps = parseJson(readFile(data / "steps.json"))
let rows = steps["steps"]
let perf = parseJson(readFile(perfData))["entries"]
proc entry(step: string): JsonNode =
  for e in perf:
    if e["step"].getStr == step: return e
let before = entry("perf-plan")
let after = entry("perf-lsp")

proc billions(x: float): string = formatFloat(x / 1e9, ffDecimal, 1)
proc times(a, b: float): string = formatFloat(a / b, ffDecimal, 1)
proc secs(x: float): string = formatFloat(x, ffDecimal, 2)
proc row(i: int, part: string): float = rows[i][part].getFloat
proc arcOpen(who: string): float = min(steps["arcOpenOnly"][who][0].getFloat,
  steps["arcOpenOnly"][who][1].getFloat)
let first = 0
let last = rows.len - 1
proc lsp(e: JsonNode, who, project: string): float = e[who]["lsp"][project].getFloat
let projects = block:
  var names: seq[string]
  for k, _ in after["port"]["lsp"]: names.add k
  names

nbText: """
## The short version

- The [benchmark of the phase](../the-benchmark/) has three language server sessions: open a
  project of the corpus, then ask hover and go to definition at two thousand names. The port
  took up to """ & times(lsp(before, "port", "gleam-lang__website"),
    lsp(before, "reference", "gleam-lang__website")) & """ times as long as gleam, and the
  profile put almost all of the difference in `findNode`, which finds the node of the typed tree
  under the cursor.
- `findNode` copied the tree it searched, in two ways. A loop over a sequence of the tree copied
  the whole sequence before its first step. And its answer, a `Located`, held the node it found
  by value, where upstream's borrows it: """ & $steps["locatedBytesBefore"].getInt & """ bytes,
  zeroed and handed back through every level of the walk, for every node before the cursor.
- The loops now read the tree in place, and `Located` points into it. On the session of
  `gleam-lang__website` the requests take """ & billions(row(last, "requests")) & """ billion
  instructions instead of """ & billions(row(first, "requests")) & """ billion, """ &
  times(row(first, "requests"), row(last, "requests")) & """ times fewer.
- On the clock, `gleam-lang__website` and `zwubs__betamine` now take about as long as with
  gleam (""" & secs(lsp(after, "port", "gleam-lang__website")) & """ s and """ &
  secs(lsp(after, "port", "zwubs__betamine")) & """ s, against """ &
  secs(lsp(after, "reference", "gleam-lang__website")) & """ s and """ &
  secs(lsp(after, "reference", "zwubs__betamine")) & """ s). `alii__arc`, the largest project,
  still takes """ & times(lsp(after, "port", "alii__arc"), lsp(after, "reference", "alii__arc")) &
  """ times as long, and that is opening it: the compiler's time. Every answer is the same as
  before, request by request.

## Where the time went

`findNode` is the first thing a hover, a definition, a rename or a completion does: from the
module's top it walks down to the smallest node that holds the cursor. Upstream walks the same
way, through every definition and every expression that starts before the cursor; what differs
is what each step costs. In the session of `gleam-lang__website`, before this step:
"""

block:
  type Part = object
    part: string
    billions: string
  let r = rows[first]
  let parts = @[
    Part(part: "the whole session", billions: billions(r["total"].getFloat)),
    Part(part: "opening the project (its dependencies too)", billions: billions(r["compile"].getFloat)),
    Part(part: "the 4,000 requests", billions: billions(r["requests"].getFloat)),
    Part(part: "of which findNode", billions: billions(r["findNode"].getFloat))]
  let t = tabella(parts, rownameCol = "part"):
    tabHeader "Before: one session of the benchmark", "billions of instructions, inclusive"
    tabSourceNote "callgrind on a -d:release build with debug information: open gleam-lang__website, then hover and definition at 2,000 names."
    optCssTheme()
  nbTable t

nbText: """
Most of `findNode`'s time was spent in `=copy`, of sequences of call arguments and of
expressions. The profile of [the plan](../the-benchmark/) found that much and named a suspect:
`Located` holds values where upstream holds borrows. That was half of it.

## Copy one: a loop

The first fix tried was the obvious one, and it changed nothing. The copies were not of the
answer: they happened on the way down, at every call, every list, every block. The generated C
said why. A loop like this one, upstream's
"""

nbText: """
```rust
for argument in arguments {
    if let Some(found) = argument.find_node(byte_index, fun, arguments) {
        return Some(found);
    }
}
```

was written in Nim as `for argument in self.vCall.arguments:`, and the C had an `eqcopy` of the
whole sequence just before the loop. Nim inlines an iterator and binds its argument to a
temporary; for this argument, a field of a case object read through a parameter, the temporary
was a copy, and a copy of a sequence of expressions is a copy of every subtree in it. Each level
of the walk copied everything below it, and then the level below did the same.
"""

nbNote("""
A plain `for x in aSeq` does not copy: the porting guide said so, and small programs of the same
shape did not reproduce the copy either. Only the C of `located.nim` showed it, so the rule is
now a test of that file (`tests/test_no_copies.nim`), not of the whole port.
""", nkWarning, "Not every loop")

nbText: """
The fix is an iterator over a view, which has nothing to copy:

```nim
iterator inPlace[T](items: openArray[T]): lent T =
  for i in 0 ..< items.len:
    yield items[i]
```

and every loop of `findNode` (""" & $steps["loopsInPlace"].getInt & """ of them) reads `for argument in
inPlace(self.vCall.arguments)`. A few `let` that named a part of the tree became templates, as
the porting guide asks. That alone took the session from """ & billions(row(0, "total")) &
""" to """ & billions(row(1, "total")) & """ billion instructions.

## Copy two: the answer

What was left in `findNode` was mostly `memset`: zeroing. The answer, an `Option[Located]`,
was """ & $steps["optionBytesBefore"].getInt & """ bytes, because `Located` held its largest
variant inline: a statement, an expression with the function call around it, a function.
Every call of `findNode` has one for its result and a temporary or two for what its children
found, and every one is zeroed, whether anything is found or not.

Upstream's `Located<'a>` borrows those nodes (`&'a TypedExpr`). The port's comment said why it
copied instead: Nim passes a small object to a function by copy, so a pointer to a parameter
could dangle, and only the node that is found gets copied, once. The first half turned out to
be true in a way the next section tells; the second missed the size. Every node `Located` names is larger than three machine words, which
Nim passes by reference, so its address is the tree's own. `Located` now holds `Borrowed[T]`,
the pointer of [decision 0021](../../decisions/#0021-a-reference-kept-in-a-struct-is-a-key-or-a-pointer-not-a-copy),
and the module, a `ref` that each answer keeps, outlives it. The sizes, now:
"""

nbCode:
  echo "Located         ", sizeof(Located), " bytes"
  echo "Option[Located] ", sizeof(Option[Located]), " bytes"

nbText: """
The call arguments that a label completion needs (`functionArguments`) were a parameter of type
`seq`, and a `seq` is passed as a copy of its header, whose address is not the tree's: the
caller now borrows them and passes the pointer down.

Another change is small: each request copied the module's line numbers, to turn the
cursor's line and column into a byte offset. It reads them in place now.

## A crash, and a check

The session of `gleam-lang__website` answered every request as before, and the benchmark was
run. Its other two sessions crashed. A hover on `is_async` in `FnTraits(..plain, is_async:)`
read an expression that was no longer there: valgrind put it on the stack, below the stack
pointer, where a function that had returned once kept its locals.

Every node `Located` borrows is passed by reference, but a reference to what? Nim keeps the
order in which a call's arguments are evaluated, so when an argument is itself a call, the
arguments before it are read first, into temporaries. In

```nim
found = argument.findNode(byteIndex, self.vCall.fun[], borrow(self.vCall.arguments))
```

the function being called, `fun[]`, was copied to the stack (a shallow copy, bytes only) before
`borrow(...)` ran, and `findNode` borrowed the copy. The record update went through a template
that indexed the arguments, and the argument itself was copied the same way. Upstream cannot
have this bug: the borrow checker would refuse it. The port now takes each borrow in a `let`
before the call, so a call's arguments are only names and the node passed is the tree's own.
"""

nbNote("""
`-d:checkBorrows` makes every borrow of `located.nim` check that what it points at is not on
the stack above the current frame, and fail if it is. The test suite and the corpus driver of
[Every request, everywhere](../every-request-everywhere/) ran on such a build: the first run
of the driver found one more borrow of a copy, on label completions, which the hover sessions
never ask for. Both are fixed, and the checked build answers every request as the reference.
""", nkNim, "A check for borrows")

nbText: """
## One change at a time
"""

block:
  type Row = object
    change, total, requests, findNode: string
  var t: seq[Row]
  for r in rows:
    t.add Row(change: r["change"].getStr, total: billions(r["total"].getFloat),
      requests: billions(r["requests"].getFloat), findNode: billions(r["findNode"].getFloat))
  let u = tabella(t, rownameCol = "change"):
    tabHeader "The session of gleam-lang__website", "billions of instructions"
    colsLabel {"total": "session", "requests": "requests", "findNode": "findNode"}
    tabSourceNote "callgrind, inclusive. Opening the project is the rest of the session and does not change: it is the compiler's time, for the steps after this one."
    optCssTheme()
  nbTable u

nbText: """
## On the clock

The benchmark, `tools/bench.sh`, before this step (the entry of
[The benchmark and the plan](../the-benchmark/)) and after it, median of three sessions each:
"""

block:
  type Row = object
    project, reference, port_before, port_after: string
  var t: seq[Row]
  for p in projects:
    t.add Row(project: p, reference: secs(lsp(after, "reference", p)),
      port_before: secs(lsp(before, "port", p)), port_after: secs(lsp(after, "port", p)))
  let u = tabella(t, rownameCol = "project"):
    tabHeader "Language server sessions", "seconds, median of 3"
    colsLabel {"reference": "gleam", "port_before": "port before", "port_after": "port after"}
    tabSourceNote "tools/bench.sh: open the project, then hover and definition at 2,000 names. The reference's column is this run's; the plan's run measured it within the noise of this one."
    optCssTheme()
  nbTable u

nbNote("""
The answers are the same. In the benchmark the driver compares every answer with the
reference's (""" & $after["port"]["lsp_differences"].getInt & """ differ), and the session
above printed the same bytes after each change. The tests pass (`tests/all.nim`, upstream's
language server tests and recorded sessions among them), on a build with `-d:checkBorrows` too,
and so do upstream's tests on Nim's JavaScript backend. On the same checked build the driver of
[Every request, everywhere](../every-request-everywhere/) answers every request of its corpus
sample (a hundred names per project) as the reference does.
""", nkDone, "Same answers")

nbText: """
## What is left

Opening `alii__arc` with a single hover takes the port """ & secs(arcOpen("port")) &
""" s and gleam """ & secs(arcOpen("reference")) & """ s (two runs each, the faster one), so
nearly all of that session's gap is the compiler, before the first request. Within the
requests, `findNode` is still most of the work: it
visits the same nodes upstream does, and each visit still builds and drops an `Option` a hundred
bytes wide where Rust's fits in a few words. What remains of the session is opening the
project, """ & billions(row(last, "compile")) & """ billion instructions of
""" & billions(row(last, "total")) & """: the type checker and the cache files, which are the
next steps of the phase, *perf-back-end* and *perf-typer*.

## What this changes for the port

- **`Located` borrows.** It holds `Borrowed[T]` for every node of the tree it names, as
  upstream's `Located<'a>` does; a reader that passes one on writes `node.vPattern[]`.
  `rust_debug` prints a `ptr` as what it points to, as Rust prints a `&T`.
- **A test and a check.** `tests/test_no_copies.nim` fails on a `for` loop in `located.nim`
  that does not go through `inPlace`. A build with `-d:checkBorrows` fails on a borrow of a
  copy; *For coding agents* says to run the language server drivers on one after a change to
  `located.nim`.
- **The porting guide** says when `for x in` copies, that a value returned through every
  level of a recursive walk should point, not hold, and that a borrow is taken in a `let`
  before the call, never beside an argument that is a call.
- **The benchmark** has an entry for this step in `docs/data/perf.json`.
- **For the next steps:** the same loop may copy in other walks of the tree. The language
  server's other files and the type checker are worth a look with the same eyes: read the C of
  a hot function for `eqcopy` before a loop.

## Sources

- The data: [`steps.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/a_language_server_that_borrows/steps.json)
  and [`perf.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/data/perf.json).
- Upstream's `find_node` and `Located`: `compiler-core/src/ast/typed.rs` and
  `compiler-core/src/build.rs` in the
  [Gleam repository](https://github.com/gleam-lang/gleam/tree/v1.19.2/compiler-core/src), v1.19.2.
- The plan and the profile that pointed here: [The benchmark and the plan](../the-benchmark/).
- Nim's [iterators](https://nim-lang.org/docs/manual.html#iterators-and-the-for-statement) and
  [`lent`](https://nim-lang.org/docs/destructors.html#lent-type), and how Nim passes parameters
  ([`byref`](https://nim-lang.org/docs/manual.html#foreign-function-interface-byref-pragma)).
"""

nbSave
