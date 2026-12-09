## devlog: 9 Dec 2026 K | How close it got | The performance phase, told for someone who has never written a compiler: the port went from eight times slower than gleam to within a few tenths of it, and almost every change was the same idea. Where Rust lends a value, the port had made a copy; now it lends, shares or moves it too, as upstream does.
## kind: research
import std/[json, math, os, strutils, tables, algorithm]
import nimib
import tabelline, tabelline/nimib
import ../blocks

nbInit
nb.usePost()

const here = currentSourcePath().parentDir / "data"
const data = here / "how_close_it_got"

# regenerate.sh wrote bench.json (tools/bench.sh: the reference, the port when phase 7 started,
# the port now, in one session) and instructions.json (callgrind on compile-package of
# gleam_stdlib). The first side quest on speed kept its own timings, from 8 Dec.
let bench = parseJson(readFile(data / "bench.json"))
let instructions = parseJson(readFile(data / "instructions.json"))
let perf = parseJson(readFile(currentSourcePath().parentDir.parentDir / "data" / "perf.json"))
let firstStdlib = parseJson(readFile(here / "where_the_time_goes" / "stdlib.json"))
let firstCorpus = parseJson(readFile(here / "where_the_time_goes" / "corpus.json"))

proc total(n: JsonNode): float =
  for _, v in n: result += v.getFloat
proc secs(x: float): string = formatFloat(x, ffDecimal, 2)
proc times(a, b: float): string = formatFloat(a / b, ffDecimal, 1) & "×"
proc billions(x: JsonNode): string = formatFloat(x.getFloat / 1e9, ffDecimal, 2)
proc share(part, whole: JsonNode): string = $int(round(100 * part.getFloat / whole.getFloat)) & "%"

let lspProjects = block:
  var names: seq[string]
  for k, _ in bench["reference"]["lsp"]: names.add k
  names.sorted
proc lsp(who, project: string): float = bench[who]["lsp"][project].getFloat
proc b(who, what: string): float = bench[who][what].getFloat

let m3Port = firstStdlib["before"].total
let m3Ref = firstStdlib["reference"].total
let m3CorpusPort = firstCorpus["before"].total
let m3CorpusRef = firstCorpus["reference"].total

nbText: """
Pietro asked for a performance phase once the port was complete, and then for this: what were
the key changes, with code, explained so that someone who has never written a compiler can
follow. This post is the last step of the phase, *perf-report*, and it answers both: the
benchmark once more, the port before and after side by side, and then each change that
mattered, from the ground up, with the lines that changed.

## The findings
"""

nbNote("""
- On 8 December, when the port first compiled the standard library, it took """ &
  secs(m3Port) & """ s where gleam took """ & secs(m3Ref) & """ s (""" & times(m3Port, m3Ref) &
  """), and """ & $int(m3CorpusPort) & """ s for the corpus where gleam took """ &
  formatFloat(m3CorpusRef, ffDecimal, 1) & """ s (""" & times(m3CorpusPort, m3CorpusRef) & """).
- Today, measured in one session against the port as it was when this phase started: the
  standard library takes """ & secs(b("after", "stdlib")) & """ s (gleam """ &
  secs(b("reference", "stdlib")) & """ s), the corpus """ & formatFloat(b("after", "corpus"), ffDecimal, 1) &
  """ s (gleam """ & formatFloat(b("reference", "corpus"), ffDecimal, 1) & """ s), and the
  language server sessions are as fast as gleam's or close.
- Almost every change was one idea. Rust *lends* a value with a pointer, for free; the same
  line in Nim *copies* it, with everything inside. Finding those copies and making them
  borrows, shared tables or moves did nearly all of it. The rest was work done too early
  (an error message nobody reads), work done too often (a check that belongs to a type, done for
  every value), and one gcc bug.
- Every output stayed the same at every step: the corpus difftest, the types of every public
  value, every answer of the language server.
""", nkDone, "In short")

nbText: """
## The benchmark, before and after

`tools/bench.sh` times three things: compiling the standard library (`gleam_stdlib`), compiling
every package of the corpus, and three language server sessions, where an editor opens a project
and asks for hover and go-to-definition at 2,000 names. "Before" is the port at the start of
the phase (main at the merge of the roadmap's phase 7), "after" is main today; both ran on the
same machine in the same hour as the reference, so they can be compared directly.
"""

block:
  type Row = object
    what, reference, before, after, gap: string
  var rows: seq[Row]
  proc add(what: string, r, x, y: float) =
    rows.add Row(what: what, reference: secs(r), before: secs(x), after: secs(y), gap: times(y, r))
  add("gleam_stdlib", b("reference", "stdlib"), b("before", "stdlib"), b("after", "stdlib"))
  add("the corpus", b("reference", "corpus"), b("before", "corpus"), b("after", "corpus"))
  for p in lspProjects:
    add("session " & p, lsp("reference", p), lsp("before", p), lsp("after", p))
  let t = tabella(rows, rownameCol = "what"):
    tabHeader "tools/bench.sh", "seconds"
    colsLabel {"reference": "gleam", "before": "port, start of phase", "after": "port now", "gap": "now ÷ gleam"}
    tabSourceNote "compile-package of gleam_stdlib (median of 9) and of every corpus package with goldens (median of 3, summed); sessions: open, then hover and definition at 2,000 names (median of 3). Before: -d:release at the merge of PR 150; now: -d:release -d:lto. One session, one machine."
    optCssTheme()
  nbTable t

nbText: """
Seconds move with whatever else the machine is doing; instructions do not. Counted by
callgrind (a tool that runs a program on a simulated processor and counts every machine
instruction), the standard library takes """ & billions(instructions["reference"]) &
""" billion instructions with gleam, """ & billions(instructions["before"]) & """ billion with
the port at the start of the phase, and """ & billions(instructions["after"]) & """ billion
now.

The rest of this post is how it got there. First the one idea, then each change.

## The one idea: lending, copying, moving

A compiler holds a lot of data at once: the syntax tree of each module (the program, as a
tree of nodes), the *interface* of every module it can import (each public function and type,
with its type), and the *scope*, the table of names visible at a point of the program. Most of
its work is reading those, over and over.

In Rust, reading a value that lives somewhere else usually goes through a **borrow**: `&x` is a
pointer to `x`, and the compiler (the borrow checker) proves that `x` outlives the pointer. It
costs one machine word, whatever the size of `x`. Rust also **moves** by default: passing a
tree to a function hands it over, and the caller cannot use it again, so nothing is copied.

In Nim, values have *value semantics*: `let y = x` gives `y` its own `x`. For a number that
is nothing. For a tree of a thousand nodes, each with strings and lists, it is a thousand
allocations, a thousand copies, and later a thousand frees. Nim does move instead of copying
when it can prove the source is not used again, and passes large arguments by reference; but
a line that looks the same as the Rust one often copies.

The port was written line by line from the Rust, so it had many such copies, each invisible
in the code. This page can show one: a type that counts its own copies, read in three ways.
"""

nbCode:
  type Tree = object
    name: string
    children: seq[int]

  var copies = 0
  proc `=copy`(a: var Tree, b: Tree) =
    inc copies
    a.name = b.name
    a.children = b.children

  proc lookups(): (int, int) =
    var modules: Table[string, Tree]
    modules["list"] = Tree(name: "gleam/list", children: @[1, 2, 3])
    copies = 0
    let module = modules["list"]                # like the Rust line, but a copy
    discard module.name.len
    result[0] = copies
    copies = 0
    template sameModule: untyped = modules["list"]   # a name for the place: reads in place
    discard sameModule.name.len
    result[1] = copies

  let (withLet, withTemplate) = lookups()
  echo "let:      ", withLet, " copy"
  echo "template: ", withTemplate, " copies"

nbText: """
The `template` is Nim's macro-like way to give a name to an expression: every use of
`sameModule` is replaced by `modules["list"]`, so it reads the table where the value lives,
like Rust's borrow. That one trick fixed more copies than any other.

## The changes, one by one

In the order they were made. Each shows the Nim before and after, from the real diff, and the
post that tells it in full.

### 1. Looking up a module without copying it

When the type checker meets `list.map`, it looks up the module imported as `list` and, in it,
the value `map`. A module's interface holds every public value and type of that module, so the
copy made by `let` copied all of `gleam/list`, strings included, for each `list.something` in
the program:

```nim
# before
let module = self.environment.importedModules[moduleAlias][1]
# after
template module: untyped = self.environment.importedModules[moduleAlias][1]  # no copy
```

From [Where the time goes](../where-the-time-goes/), the first side quest on speed.

### 2. Scopes with an undo log

Every function, block and `case` branch opens a new *scope*: the names it defines are visible
inside and must be forgotten when it ends. Upstream does it simply: copy the table of names
when the scope opens, put the copy back when it closes. In Rust that copy is free, because the
table is a *persistent map* (`imbl::HashMap`): a tree whose parts are shared, so a "copy" is
one pointer. The port's table was a plain Nim `Table`, and the copy copied every name of the
module, for every scope.

The port now keeps one table and an *undo log*: every write notes the name and its old value,
and closing a scope undoes the writes made since it opened, newest first. Scopes close in the
reverse order they open, so undoing to the mark gives back exactly what the copy would have.
Prolog systems call this the *trail*; databases call it a rollback journal.
"""

nbCode:
  type UndoScope = object
    names: Table[string, int]
    trail: seq[(string, bool, int)]   # name, whether it existed, its old value

  proc set(s: var UndoScope, name: string, value: int) =
    s.trail.add (name, name in s.names, s.names.getOrDefault(name))
    s.names[name] = value

  proc mark(s: UndoScope): int = s.trail.len

  proc rollback(s: var UndoScope, mark: int) =
    while s.trail.len > mark:
      let (name, existed, old) = s.trail.pop()
      if existed: s.names[name] = old else: s.names.del(name)

  var s: UndoScope
  for i in 1 .. 500: s.set("top" & $i, i)    # a module with 500 names
  let opened = s.mark                          # open a scope: no copy, just a number
  s.set("x", 1)
  s.set("top7", 0)                             # shadow a name
  echo "inside: ", s.names.len, " names, top7 = ", s.names["top7"]
  s.rollback(opened)                           # close it: two writes undone
  echo "after:  ", s.names.len, " names, top7 = ", s.names["top7"]

nbText: """
In the port:

```nim
# before: opening a scope copied it, closing put the copy back
result = ScopeResetData(localValues: self.scope, discardedNames: self.discardedNames)
self.scope = data.localValues
# after: opening takes a mark, closing rolls back to it
result = ScopeResetData(localValues: self.scope.mark, discardedNames: self.discardedNames)
self.scope.rollback(data.localValues)
```

With the first change, this took the standard library from """ & secs(m3Port) & """ s to """ &
secs(firstStdlib["scope"].total) & """ s. Also from [Where the time goes](../where-the-time-goes/).

### 3. One table of interfaces, shared

Before typing a module, the compiler hands it the interfaces of every module it may import.
Upstream passes that table as a persistent map, so each module gets it for the price of a
pointer. The port's was a table of values, copied twice per module: in a project with many
dependencies, the copies were most of the work. Now it is a `TableRef`, a reference to the
one table, and every module reads the same one:

```nim
# before
importableModules*: Table[string, ModuleInterface]
# after (ImportableModules = TableRef[string, ModuleInterface])
importableModules*: ImportableModules
```

This is safe only because no module writes to it while another reads it: the compiler adds a
module's interface between two modules. [Decision 0019](../../decisions/#0019-the-interfaces-of-importable-modules-are-shared-by-reference)
records that condition. From [One table, shared](../sharing-interfaces/), which made whole
projects build about twice as fast. Parts [two](../where-the-time-goes-part-two/),
[three](../where-the-time-goes-part-three/) and [four](../where-the-time-goes-part-four/) of
the side quest then went down the profiler's list of copies of the same kind: the call graph,
record fields, the language server's view of the modules.

### 4. A lexer that does not shift its queue

The *lexer* cuts the source text into tokens (`let`, `x`, `=`, `1`), and the parser builds
the tree from them. The lexer keeps tokens in a queue and the parser takes them from the front.
The port took the first with `delete(0)`, which shifts every other token down one place. Now
the front is an index that moves forward, and the queue is emptied when everything in it is
taken:

```nim
# before
result = LexResult(isOk: true, spanned: move lexer.pending[0])
lexer.pending.delete(0)
# after
result = LexResult(isOk: true, spanned: move lexer.pending[lexer.pendingHead])
inc lexer.pendingHead
```

Small integers are also parsed as plain numbers instead of big integers, and keywords are
recognised without a table lookup for most names. The lexer and parser do a fifth less work:
[A faster lexer and parser](../a-faster-lexer-and-parser/).

### 5. A language server that points instead of copying

This was the largest single change. In an editor, a hover asks the language server "what is
at line 12, column 8?", and it walks the typed tree to find the node there (`findNode`). Each
level of that walk copied the subtree below it, through loops like this one:

```nim
# before: in this position, Nim copied the whole sequence of arguments before the loop
for argument in self.arguments:
# after: an iterator over a view, which has nothing to copy
for argument in inPlace(self.arguments):
```

`inPlace` is four lines: it yields each element as `lent`, a borrow. And what the walk found
(`Located`) held a copy of the node; it now holds a pointer, `Borrowed[T]`, as upstream's
`Located<'a>` holds a `&'a` borrow:

```nim
# before
of loStatement: vStatement*: TypedStatement
# after
of loStatement: vStatement*: Borrowed[TypedStatement]
```

A pointer can dangle, so this needed care, and found a trap: when a call's argument is itself
a call, Nim may evaluate an earlier argument into a temporary on the stack, and a borrow of
that temporary dies with it. Rust's borrow checker would have refused it; the port now has a
`-d:checkBorrows` build that fails if a borrow points into the stack. On the website session
the requests went from 31.5 to 3.4 billion instructions: [A language server that
borrows](../a-language-server-that-borrows/).

### 6. An error message nobody reads

In Gleam, `wibble.wobble` is either a field of a record (`person.name`) or a value of an
imported module (`list.map`). The type checker cannot tell from the syntax, so upstream tries
the module first, and builds the error "no module called `person`" in case the record does
not work either. That error carries suggestions ("did you mean `process`?"), computed by
looking through every importable module. For `person.name` the record works, and the error is
thrown away. Rust pays for it too; in the port it was a fifth of typing a function.

The port now asks first whether `wibble` is an imported module at all, and builds the error,
suggestions and all, only in the branch that reports it:

```nim
# before: always tried, always built the error when wibble is not a module
try:
  moduleAccess = self.inferModuleAccess(name, label, containerLocation, labelLocation)
except TypeFailure as failure:
  moduleAccessError = some(failure.error)
# after
if name notin self.environment.importedModules:
  # Not a module: the `UnknownModule` error (and its suggestions, a walk of
  # every importable module) is built below only if it is used.
  moduleUnknown = true
else:
  try: ...
```

The same step found a new copy: `xs[^1]`, the last element of a sequence, returns a *copy*
from Nim's standard library when the sequence is not `var`. The type checker asks for the
last statement of every block. Two overloads now return a borrow instead:

```nim
proc `[]`*[T](s: seq[T]; i: BackwardsIndex): lent T {.inline.} =
  s[s.len - int(i)]
```

And `instantiate`, which makes fresh copies of a generic type's variables each time a function
is used, now returns the type it was given when nothing in it changes, instead of rebuilding
`Int` as `Int`. Typing a function costs about two thirds of what it did: [A faster type
checker](../a-faster-type-checker/).

### 7. A check that belongs to the type, done once

After typing a module, the compiler writes its interface to a `.cache` file, and reads the
caches of the modules it depends on; the port writes the same bytes as Rust's `bitcode` crate.
To be sure of that, the port's writer checked, for every field of every value, that the Nim
field and the Rust field have the same name. But the shape of a type does not change from one
value to the next: checking it once per type is enough. Now that check runs once, before the
first value, and the walk itself only counts fields:

```nim
# before, in the walk over every field of every value
checkName(fname, shape.fields[i].name, where)
# after: gone from the walk, and once at the start
proc checkShapesOnce() =
  if not shapesChecked:
    checkShapes()
    shapesChecked = true
```

The Erlang generator had copies of the first kind at 58 places (`let c = expression.vCall`,
now a template), and small strings built and thrown away. Reading and writing caches now
costs a third of what it did: [Faster caches and Erlang](../faster-caches-and-erlang/).

### 8. Moving instead of copying, and types without cycles

Rust moves a value by default; Nim moves only when it can prove the source is not used again.
For a field of a parameter, an element of a table or a value behind `let`, it cannot, and
copies. A module's tree went through several such steps between the parser and the type
checker. A `sink` parameter tells Nim that a procedure takes ownership, and `move` says
explicitly that a value is handed over:
"""

nbCode:
  proc moves(): (int, int) =
    var kept: seq[Tree]
    proc keepCopy(t: Tree) = kept.add t        # t is lent: add must copy it
    proc keepMove(t: sink Tree) = kept.add t   # t is owned: add moves it
    var a = Tree(name: "a")
    copies = 0
    keepCopy(a)
    result[0] = copies
    var c = Tree(name: "c")
    copies = 0
    keepMove(c)                                # c's last use: handed over
    result[1] = copies

  let (plain, sunk) = moves()
  echo "plain parameter: ", plain, " copy"
  echo "sink parameter:  ", sunk, " copies"

nbText: """
The type checker sorted a module's definitions into groups by copying each; it now moves them
out of the module, as upstream's `into_iter_definitions` does:

```nim
# before
var definitionList: seq[UntypedDefinition]
for definition in module.iterDefinitions(self.target):
  definitionList.add definition
var definitions = initGroupedDefinitions(definitionList)
# after
var definitions = module.takeGroupedDefinitions(self.target)
# ... which does, for each definition:
of dfFunction: result.functions.add move d.vFunction
```

The second half of that step is about memory management. Nim's ORC counts references, like
Rust's `Arc`, and adds a *cycle collector*: when an object that might be part of a cycle (A
points to B, B points back to A) loses a reference, ORC remembers it and later looks for
cycles. Types look like such objects to Nim: a type variable points to a type, and a type can
contain type variables. But they never form a cycle; the type checker's *occurs check* refuses
to link a variable to a type that contains it, and upstream relies on that too. One pragma
tells Nim so, and the cycle collector stops tracking them:

```nim
# before
TypeObj* = object
# after
TypeObj* {.acyclic.} = object
```

A tenth to an eighth less work per compile: [Fewer allocations](../fewer-allocations/). It
also tried a *region* (one big block of memory per compile, freed at once): fewer
instructions, but slower and five times the memory, so no region.

### 9. Optimising the whole program, and a gcc bug

Nim compiles to C, one C file per module, and gcc compiles each file alone. With *link time
optimisation* (`-d:lto`) gcc sees the whole program at the end and can optimise across files.
The port crashed with it. The cause was gcc's: it merged two functions that copy structs of
the same size (*identical code folding*), then copied the merged struct field by field,
skipping bytes that were padding in one struct but most of a pointer in the other. One option
turns that folding off, for every build:

```nim
# nim.cfg
gcc.options.always %= "${gcc.options.always} -fno-ipa-icf"
gcc.options.linker %= "${gcc.options.linker} -fno-ipa-icf"
```

With it, link time optimisation is safe and saves about a ninth of the instructions; the
benchmark now builds the port with it. [Link time optimisation, and a gcc
bug](../link-time-optimisation/); decision 0023.

## Each step's share

Each step measured itself with the benchmark, on main before and after, and kept the result in
`docs/data/perf.json`. Sessions on different hours ran at different speeds (the reference's own
times moved by up to a third over the day), so the table shows each step's port time divided by the
reference's time in the same session: the gap, as each step left it.
"""

block:
  type Row = object
    step, stdlib, corpus, sessions: string
  var rows: seq[Row]
  for e in perf["entries"]:
    let port = e["port"]
    let reference = e["reference"]
    var sessions: seq[string]
    for p in lspProjects:
      sessions.add times(port["lsp"][p].getFloat, reference["lsp"][p].getFloat)
    rows.add Row(step: "[" & e["step"].getStr & "](../" & e["post"].getStr & "/)",
      stdlib: times(port["stdlib"].getFloat, reference["stdlib"].getFloat),
      corpus: times(port["corpus"].getFloat, reference["corpus"].getFloat),
      sessions: sessions.join(", "))
  let t = tabella(rows, rownameCol = "step"):
    tabHeader "The gap after each step", "port ÷ gleam, same session"
    colsLabel {"sessions": "sessions (" & lspProjects.join(", ") & ")"}
    fmtMarkdown "step"
    tabSourceNote "docs/data/perf.json. perf-plan is the baseline. perf-back-end's run was on a busy machine (the reference itself was slower), and its sessions moved both ways; its post times the compiles again with the compilers taking turns. perf-lto and later: -d:lto builds."
    optCssTheme()
  nbTable t

nbText: """
## What is left

The corpus is the largest gap left, """ & times(b("after", "corpus"), b("reference", "corpus")) &
""" the reference on the clock, and """ & times(instructions["after"].getFloat, instructions["reference"].getFloat) &
""" in instructions on the standard library. (The clock is closer than the instructions: an
instruction count says nothing of how long each one waits for memory, nor of the time both
compilers spend starting up and writing files.) Where the port's instructions go now:
"""

block:
  let parts = instructions["parts"]
  type Row = object
    part, instructions, share: string
  var rows: seq[Row]
  for name in ["typing", "reading caches", "writing caches", "generating Erlang", "parsing", "allocating and freeing"]:
    rows.add Row(part: name, instructions: billions(parts[name]), share: share(parts[name], parts["total"]))
  rows.add Row(part: "the whole compile", instructions: billions(parts["total"]), share: "100%")
  let t = tabella(rows, rownameCol = "part"):
    tabHeader "Compiling gleam_stdlib, now", "billions of instructions, inclusive"
    tabSourceNote "callgrind on a -d:release --debugger:native build (without link time optimisation, so that every function keeps its name). The parts overlap: allocations happen inside the others."
    optCssTheme()
  nbTable t

nbText: """
Typing is the largest part, close to half, and inside it no single function stands out any more
([A faster type checker](../a-faster-type-checker/) lists them). Three reasons explain most of
the rest, and none of them is one more copy to find:

- **Persistent maps.** Upstream's scopes and tables are `imbl` maps, whose copies cost a
  pointer. The port replaced each copy with something cheaper (an undo log, a shared table, a
  borrow), but some places still copy a scope where upstream clones it for free: the
  exhaustiveness checker's and the call graph's, for instance. Porting a persistent map would
  close that, at the cost of a slower lookup everywhere.
- **Reference-counted strings.** Upstream's names are `EcoString`s: copying one bumps a
  counter. A Nim `string` copy allocates and copies the bytes. The port shares where it can,
  but every type, value and constructor still carries its own module and name.
- **Exceptions.** The type checker raises a Nim exception where upstream returns a `Result`.
  The profile shows little time raising, so this one is not worth changing.

The language server is now as fast as gleam's on two sessions and a little behind on
`alii__arc`, where opening the project (a compile) is most of the time.

## What this changes for the port

- Phase 7 is done, and with it milestone M8, *Close to the reference*: one benchmark compares
  the port with gleam 1.19.2, every step narrowed the gap (the table above), and what is left
  is explained here.
- `tools/bench.sh` takes a compiler built elsewhere (`NAME=@BINARY`), so a later report can
  compare against this one; `regenerate.sh` of this post rebuilds the port of the phase's start
  from its commit.
- The lessons are in the porting guide's *Copies that cost*: a `let` of a value that lives
  elsewhere, a loop over a field read through a parameter, `xs[^1]`, an argument evaluated
  into a temporary before a call, a value that should move. A later port of a Rust program to
  Nim can start from that list.
- Open for Pietro: whether to report the gcc folding bug (the reproduction is in the post on
  link time optimisation).

## Sources

- The posts of the phase: [The benchmark and the plan](../the-benchmark/), [A faster lexer
  and parser](../a-faster-lexer-and-parser/), [A language server that
  borrows](../a-language-server-that-borrows/), [A faster type
  checker](../a-faster-type-checker/), [Faster caches and Erlang](../faster-caches-and-erlang/),
  [Fewer allocations](../fewer-allocations/), [Link time optimisation, and a gcc
  bug](../link-time-optimisation/); and before it, the side quests [Where the time
  goes](../where-the-time-goes/) (and parts [two](../where-the-time-goes-part-two/),
  [three](../where-the-time-goes-part-three/), [four](../where-the-time-goes-part-four/)) and
  [One table, shared](../sharing-interfaces/).
- The snippets are from the diffs of pull requests 106, 112, 152, 156, 158, 160, 162 and 163
  of this repository.
- Upstream: `compiler-core/src/type_/environment.rs` (scopes as `imbl::HashMap`),
  `compiler-core/src/type_/expression.rs` (`infer_field_access`),
  `compiler-core/src/language_server/` (`Located<'a>`), at the pinned commit.
- The data: [`regenerate.sh`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/how_close_it_got/regenerate.sh)
  writes `bench.json` and `instructions.json`.
"""

nbSave
