## devlog: 8 Dec 2026 ZD | Where the time goes | A side quest after milestone M3: the port wrote the same files as gleam but took eight times as long on the standard library. A profiler shows where the time went, mostly into copying what Rust only lends, and three small fixes make it two to four times as fast, with the same output.
## kind: side
import std/[algorithm, json, math, monotimes, os, strutils, tables, times]
import nimib
import tabelline, tabelline/nimib
import ../blocks

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "where_the_time_goes"

# What docs/devlog/data/where_the_time_goes/regenerate.sh measured: the median wall time of
# each compiler on each package (tools/speed.nim), the instructions of each port build on
# gleam_stdlib, and the instructions inside each hot spot (valgrind's callgrind).
let stdlib = parseJson(readFile(data / "stdlib.json"))
let corpus = parseJson(readFile(data / "corpus.json"))

proc total(j: JsonNode, compiler: string): float =
  for _, v in j[compiler]: result += v.getFloat

let builds = ["before", "lookups", "scope", "names"]
var instructions = initTable[string, float]()
for line in lines(data / "instructions.txt"):
  let parts = line.splitWhitespace
  instructions[parts[0]] = parseFloat(parts[1])
var hot = initTable[(string, string), float]()
for line in lines(data / "hotspots.txt"):
  let parts = line.split(' ', 2)
  hot[(parts[0], parts[2])] = parseFloat(parts[1])

const
  spotInterface = "module_interface::eqcopy_(var<module_interface::ModuleInterface>"
  spotOpen = "environment::openNewScope(ref"
  spotClose = "environment::closeScope(ref"
  spotNames = "metadata::checkName("
  spotImportable = "eqdup_(seq<KeyValuePair<string, module_interface::ModuleInterface>"

proc share(build, spot: string): float = hot[(build, spot)] / instructions[build]
proc pct(x: float): string = $int(round(100 * x)) & "%"
proc secs(x: float): string = formatFloat(x, ffDecimal, 2)
proc times1(x: float): string = formatFloat(x, ffDecimal, 1)

let refStdlib = total(stdlib, "reference")
let beforeStdlib = total(stdlib, "before")
let afterStdlib = total(stdlib, "names")
let refCorpus = total(corpus, "reference")
let beforeCorpus = total(corpus, "before")
let afterCorpus = total(corpus, "names")
let corpusPackages = corpus["reference"].len
let diff = readFile(data / "difftest.out.txt").strip.splitLines

nbText: """
Milestone M3 ended with a sentence and a promise: the port writes the same files as the
reference `gleam`, byte for byte, but [about seven times slower](../compiling-the-corpus/#speed),
and the final audit would look at speed properly. This side quest did not wait for the audit.
It asks one question: **where does the time go?**

The short answer: mostly into copies. Rust lends a value with `&` and the borrow costs
nothing; the same line in Nim, `let module = table[name]`, makes a copy of the value, and a
module's interface is a big value. Three small fixes and the port
compiles gleam_stdlib in """ & secs(afterStdlib) & """ seconds instead of """ &
  secs(beforeStdlib) & """, with not one byte of output changed.
"""

nbText: """
## The findings
"""

block:
  type Row = object
    compiler: string
    stdlib: float
    corpus: float
    slower: float
  var rows = @[Row(compiler: "gleam 1.19.2 (Rust)", stdlib: refStdlib, corpus: refCorpus, slower: 1.0)]
  let names = {"before": "the port, before", "lookups": "+ lookups without copies",
               "scope": "+ the scope as an undo log", "names": "+ name checks without allocations"}.toTable
  for b in builds:
    rows.add Row(compiler: names[b], stdlib: total(stdlib, b), corpus: total(corpus, b),
                 slower: total(stdlib, b) / refStdlib)
  let t = tabella(rows, rownameCol = "compiler"):
    tabHeader "Time to compile, in seconds", "compile-package --target erlang --no-beam; median of several runs each"
    colsLabel {"stdlib": "gleam_stdlib", "corpus": "the corpus (" & $corpusPackages & " packages)", "slower": "times gleam, on stdlib"}
    fmtNumber(columns = ["stdlib", "corpus"], decimals = 2)
    fmtNumber(columns = ["slower"], decimals = 1)
    tabSourceNote "One run at a time on a four-core sandbox, every compiler in turn so a busy moment slows them alike. Timing and numbers: tools/speed.nim and the files of docs/devlog/data/where_the_time_goes/."
    optCssTheme()
  nbTable t

nbNote("""
The port went from """ & times1(beforeStdlib / refStdlib) & """ times the reference's time on
gleam_stdlib to """ & times1(afterStdlib / refStdlib) & """ times, and on the whole corpus from
""" & times1(beforeCorpus / refCorpus) & """ to """ & times1(afterCorpus / refCorpus) & """.
After the fixes the differential test still finds every file identical: """ &
  diff[0].replace("difftest ", "") & """; """ & diff[1].replace("difftest ", "") & """ (the
private cache files aside, as for M3). Every test of the repository passes, and the type
checker still agrees with the reference on every public type of the corpus.
""", nkDone, "Faster, and still the same output")

nbText: """
The corpus gained more than the standard library, and almost all of it from the first fix:
from """ & secs(beforeCorpus) & """ to """ & secs(total(corpus, "lookups")) & """ seconds. A
likely reason, not profiled: corpus packages call into the biggest modules there are, the
standard library's `list`, `dict` and `string`, all over their code, and each call copied the
whole module.
"""

nbText: """
Three findings, in the order the profiler showed them:

1. **Looking up `list.map` copied the whole of `gleam/list`.** """ &
  pct(share("before", spotInterface)) & """ of all the work, before any fix.
2. **Every new scope copied the whole scope.** A function body, a `case` clause, a block:
   each copied the table of every name in sight. """ &
  pct(share("lookups", spotOpen) + share("lookups", spotClose)) & """ of what was left.
3. **The cache reader checked every field name by building two new strings.** """ &
  pct(share("scope", spotNames)) & """ of what was left after that, and a lesson in itself:
   removing it saved instructions, not much time.

What remains is mostly a fourth copy, already on the roadmap, and Nim's strings.

## How to look inside a running program

A *profiler* tells where a program spends its time. There are two kinds. A sampling profiler
stops the program a thousand times a second and notes which function it was in: cheap, a bit
blurry. An instrumenting one watches every instruction: slow, exact. This post uses the second,
[callgrind](https://valgrind.org/docs/manual/cl-manual.html), part of valgrind. It runs the
program on a simulated processor, counts every machine instruction, and remembers which
function executed it and who called that function. The program runs dozens of times slower,
which for a compiler that takes a second is fine.

Two numbers matter for each function. Its *self* cost is the instructions in its own body. Its
*inclusive* cost adds everything it calls. A function with a big inclusive cost and a tiny self
cost is a conductor; one with a big self cost is where the work is. Copying a big value shows
up as a big inclusive cost in a function with a strange name: Nim writes one `=copy` hook per
type, and the profile calls it `eqcopy_`.

The run is `compile-package` on gleam_stdlib, built with `-d:release --debugger:native`, the
same optimised code with the names of the functions kept:

```sh
valgrind --tool=callgrind ./gleamc compile-package --target erlang \
  --package gleam_stdlib --out out --lib build/dev/erlang --no-beam
callgrind_annotate --inclusive=yes callgrind.out.*
```

Before any fix the port executed """ & formatFloat(instructions["before"] / 1e9, ffDecimal, 1) &
  """ billion instructions for gleam_stdlib. Near the top of the list,
right under the type checker, was a hook copying a whole `ModuleInterface`.

## Finding 1: a borrow that became a copy

When the type checker meets `list.map`, it looks up the module imported as `list` and, in its
table of values, the name `map`. Upstream writes:
"""

nbText: """
```rust
let (_, module) = self
    .environment
    .imported_modules
    .get(module_alias)
    .ok_or_else(|| Error::UnknownModule { /* ... */ })?;
```

`get` returns a reference: `module` points into the table. The port wrote the same line in
Nim, `let module = self.environment.importedModules[moduleAlias][1]`, and a Nim `let` of a value
that lives elsewhere is a copy. A `ModuleInterface` holds every public value, type, accessor and
reference of a module, so each `list.map` copied the whole of `gleam/list`, strings included,
and freed it again at the end of the function.

How much does that cost? This page measures it while it is built, on a toy interface of a
thousand values:
"""

nbCode:
  type
    Value = object
      name, module, documentation: string
    Interface = object
      values: Table[string, Value]

  var modules: Table[string, Interface]
  var gleamList: Interface
  for i in 1 .. 1000:
    let name = "function" & $i
    gleamList.values[name] = Value(name: name, module: "gleam/list",
                                   documentation: "Does something useful with a list.")
  modules["list"] = gleamList

  proc withCopy(): int =
    let module = modules["list"]          # a copy of the whole interface
    module.values["function500"].name.len

  proc inPlace(): int =
    template module: untyped = modules["list"]   # reads the table in place
    module.values["function500"].name.len

  proc timeIt(f: proc (): int): float =
    let start = getMonoTime()
    var sum = 0
    for _ in 1 .. 2000: sum += f()
    doAssert sum > 0
    (getMonoTime() - start).inNanoseconds.float / 2000

  let copying = timeIt(withCopy)
  let reading = timeIt(inPlace)
  echo "a lookup with a copy: ", int(copying), " ns; in place: ", int(reading), " ns"

nbText: """
The lookup itself is a hash and a comparison; the copy allocates and fills a thousand entries
and then frees them. The fix is the second form: a `template` names the place in the table
without taking it out. Such lookups were at a handful of places in the type checker (values
and types of a module, module access, the constructors of a type, and the suggestions for a
misspelt module, which walked the importable modules with `for name, module in table`, a copy
per module).
"""

nbNote("""
Why the suggestions? To type `wibble.wobble`, upstream first tries to read it as a module
access and only then as a record field, and keeps the error of the first attempt in case the
second fails too. For `person.name` that error names the modules that `person` could have
been, so every record access walked all the importable modules. In Rust that walk only reads;
in Nim `for k, v in table` copied every interface.
""", nkGleam, "A detour through error messages")

nbText: """
## Finding 2: a persistent map without the map

After the first fix the profile had a new leader: `openNewScope` and `closeScope`, with
""" & pct(share("lookups", spotOpen) + share("lookups", spotClose)) & """ of the instructions.
A scope is the table of names visible at a point of the program. Entering a function, a block,
a `case` clause or an anonymous function opens a new one, and leaving it must forget the names
defined inside. Upstream does it in the simplest possible way:
"""

nbText: """
```rust
pub fn open_new_scope(&mut self) -> ScopeResetData {
    let local_values = self.scope.clone();
    // ...
}

pub fn close_scope(&mut self, data: ScopeResetData, /* ... */) {
    // ...
    self.scope = data.local_values;
}
```

Clone it on the way in, put the clone back on the way out. In Rust that clone is free, because
`scope` is not a `HashMap` but an [`imbl::HashMap`](https://docs.rs/imbl/7.0.2/imbl/), a
*persistent* map. A persistent map is a tree (a hash array mapped trie) whose nodes are shared:
cloning it copies one pointer, and adding a name copies only the few nodes on the path to it.
The old version stays valid, untouched, for as long as someone holds it. Functional languages
are built on such structures, and Gleam's own `dict` on the BEAM is one too.

The port's scope was a Nim `Table`, so the clone copied the whole table: the prelude, every
function and constant of the module, every import, every local variable. For each scope.
"""

nbNote("""
Upstream: `scope: imbl::HashMap<EcoString, ValueConstructor>` in
`compiler-core/src/type_/environment.rs`, and the crate `imbl` 7.0.2 in `Cargo.lock`, a fork of
`im` (persistent maps and vectors for Rust). The importable modules are an `imbl::HashMap` too,
lent to each module with a `&`.
""", nkGleam, "What upstream uses")

nbText: """
There were three ways to get the same behaviour in Nim:

- **Port a persistent map.** The faithful choice, and a fine side quest of its own; also the
  most code, and every lookup would walk a tree instead of one array.
- **Copy on write.** Share the table through a `ref` and copy it only when a scope writes to it.
  Most scopes do write (that is what a `let` is), so most would still copy.
- **Keep an undo log.** Leave the one table in place; every write notes the name and the value
  it replaced; closing a scope undoes the writes made since it opened, newest first.

The undo log is the trick a Prolog system calls the *trail* and a database calls a rollback
journal. It fits here because scopes nest: they close in the reverse order they opened, so
undoing to a mark gives back exactly the table that the clone would have kept. It costs one
entry per write, and nothing for the names that are only read. A toy version shows the idea:
"""

nbCode:
  type
    UndoScope = object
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
  s.set("x", 1)
  let outer = s.mark            # open a scope
  s.set("x", 2)                 # shadow x
  s.set("y", 3)                 # a new name
  echo "inside: ", s.names
  s.rollback(outer)             # close it
  echo "after:  ", s.names

nbText: """
The port's version is `Scope` in `src/gleam_in_nim/typ/environment.nim`. Its table can only be
read from outside; every write goes through `[]=` or `setType`, so the compiler itself points at
any place that would change the scope without logging it (it found two, in the pattern typer,
where upstream changes a variable's type in place). The pipe typer, which saved and restored
the whole scope around a pipeline, now takes a mark and rolls back to it.

One question had to be answered before trusting it: does the order of the names change? A
Nim table that grew and then lost entries can list its keys in a different order than one that
never grew. The only reader of the scope's order is the "did you mean" of an unknown variable,
and it sorts the names before choosing, upstream and port alike. One shortcut before the sort
takes the first name equal but for case (`none` for `nonE`); with a variable `none` and the
constructor `None` both in scope the answer depends on the order, which in Rust is the
persistent map's own and in the port the table's, before and after this change alike.

## Finding 3: fewer instructions, not much less time

Next on the list was `checkName` in `metadata.nim`, with """ &
  pct(share("scope", spotNames)) & """ of the instructions. The `.cache` files keep each
module's interface in a binary format whose shape Rust derives from its types, and the
port's reader checks, for every field of every value it reads, that the Nim field is the Rust
field (`moduleName` against `module_name`). It did so by building a normalised copy of both
names: two allocations, for a check that always passes. A loop that compares the two names
character by character, skipping underscores, does the same without allocating.

The instructions went from """ & formatFloat(instructions["scope"] / 1e9, ffDecimal, 2) &
  """ to """ & formatFloat(instructions["names"] / 1e9, ffDecimal, 2) & """ billion; the time
on gleam_stdlib from """ & secs(total(stdlib, "scope")) & """ to """ & secs(total(stdlib, "names")) &
  """ seconds, that is, no change beyond the noise; on the corpus from """ &
  secs(total(corpus, "scope")) & """ to """ & secs(total(corpus, "names")) & """. Counting instructions says what a program does, not how long the processor
takes to do it: small allocations of short strings come from a cache-warm free list, and a
modern processor runs several simple instructions at once. The fix stays, because it is
simpler as well as cheaper, but the lesson is to time with a clock before celebrating a profile.

## What is left

After the three fixes, the profile of gleam_stdlib still has the copy that the
[types in the wild](../types-in-the-wild/) side quest found first: each module's analysis gets
its own copy of the table of importable modules, where upstream lends one table to all.
"""

block:
  type Spot = object
    spot: string
    before: float
    after: float
  let spots = @[
    Spot(spot: "copying an interface at each lookup", before: share("before", spotInterface), after: share("names", spotInterface)),
    Spot(spot: "copying the scope (open and close)", before: share("before", spotOpen) + share("before", spotClose),
         after: share("names", spotOpen) + share("names", spotClose)),
    Spot(spot: "checking field names in the cache", before: share("before", spotNames), after: share("names", spotNames)),
    Spot(spot: "copying the importable modules, per module", before: share("before", spotImportable), after: share("names", spotImportable)),
  ]
  let h = tabella(spots, rownameCol = "spot"):
    tabHeader "Share of all instructions, on gleam_stdlib", "inclusive: the hot spot and everything it calls"
    colsLabel {"after": "after the three fixes"}
    fmtPercent(columns = ["before", "after"], decimals = 0)
    tabSourceNote "callgrind on builds with -d:release --debugger:native; each line is the largest inclusive count of the hot spot's function in callgrind_annotate."
    optCssTheme()
  nbTable h

nbText: """
That copy belongs to the project compiler, which is being ported now and already lists it on
the [roadmap](../../roadmap/). Below it there is no single culprit, just the general price of
Nim's value semantics in a port of Rust: `string` copies (Rust's `EcoString` is reference
counted, so its clones are free), and the allocations and frees around them. Those are a topic
for the final audit, which will also decide whether the port should try to be as fast as the
Rust or only fast enough.

## What this taught the port

- **A trap, written down.** The porting guide has a new entry under *Traps*, *Copies that
  cost*: a `let` from a table entry copies it, and `for k, v in table` copies every value;
  read big values in place. The idiom map's line for `im::HashMap` now points to the undo log
  for the case where upstream clones one often.
- **A tool, carried out here.** `tools/speed.nim` times compilers on gleam_stdlib or the
  corpus, interleaving their runs, and AGENTS.md lists it with how to profile with callgrind.
  This post's data comes from it, through `regenerate.sh`, which builds the port at each commit
  of this quest.
- **The fixes, carried out here.** Lookups without copies and the undo log in the type checker,
  the allocation-free check in the cache reader; the corpus, the type checker's comparison and
  every test give the same answers as before.
- **One for the project compiler, already filed.** Sharing the importable modules is in the
  roadmap step *project-compiler*; the table above is its measurement, and its owner has it.
- **Something unrelated, carried out here.** 8 December ran out of letters while this quest
  was running. The threads that got past Z first chose ZA, ZB, ZC, which the devlog sorts
  correctly as plain strings (AA would have sorted before B). AGENTS.md now says so, so that
  the next busy day does not invent another scheme.

### Next side quests

- **A persistent map in Nim.** Port `imbl`'s hash array mapped trie (or write one from the
  paper) and race it against the undo log and against Nim's `Table`: a fine excuse to explain
  how persistent data structures work, and what Gleam's own `dict` is made of.
- **Where the time goes, on Node.** The JavaScript the port writes runs as fast as the
  reference's, since it is the same text; but how fast is the port itself when Nim compiles it
  to JavaScript, for the browser step?
- **The other end of the pipeline.** Profile `gleam build` on the BEAM side: how much of a
  real build is the Erlang compiler rather than Gleam?

## Sources

- Upstream, at the pin: `compiler-core/src/type_/environment.rs` (`open_new_scope`,
  `close_scope`, the field `scope`), `compiler-core/src/type_/expression.rs`
  (`infer_field_access`, `infer_module_access`), `compiler-core/src/analyse.rs` (the field
  `importable_modules`), `Cargo.toml` and `Cargo.lock` (`imbl` 7.0.2, `ecow` 0.3.0).
- [imbl](https://docs.rs/imbl/7.0.2/imbl/) and the [Callgrind manual](https://valgrind.org/docs/manual/cl-manual.html).
- In this repository: `src/gleam_in_nim/typ/environment.nim` (`Scope`),
  `src/gleam_in_nim/typ/expression.nim`, `src/gleam_in_nim/typ/pattern.nim`,
  `src/gleam_in_nim/typ/pipe.nim`, `src/gleam_in_nim/metadata.nim` (`sameName`),
  `tools/speed.nim`, and the data and script in `docs/devlog/data/where_the_time_goes/`.
"""

nbSave
