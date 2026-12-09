## devlog: 9 Dec 2026 I | Fewer allocations | A sixth of the port's allocations to compile the standard library were copies of things upstream moves or borrows: syntax trees, module interfaces, the names in scope. They are moved or borrowed now, the types tell Nim's cycle collector it has nothing to look for, and a compile does a tenth to an eighth less work. A region per compile, tried for real, saves instructions and loses time.
## kind: port
import std/[json, math, os, strutils, algorithm]
import nimib
import tabelline, tabelline/nimib
import ../blocks

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "fewer_allocations"
const perfData = currentSourcePath().parentDir.parentDir / "data" / "perf.json"

# allocations.json: DHAT and callgrind on compile-package of gleam_stdlib and alii__arc, before
# (main at c74416c) and after this step, and the region experiment ("about" in the file says
# how each number was taken). bench-main.json: tools/bench.sh on main just before this step,
# in the same session as the entry of this step in perf.json.
let a = parseJson(readFile(data / "allocations.json"))
let dhat = a["dhat"]
let cg = a["callgrind"]
let arena = a["arena"]
let before = parseJson(readFile(data / "bench-main.json"))
let after = block:
  var found: JsonNode
  for e in parseJson(readFile(perfData))["entries"]:
    if e["step"].getStr == "perf-allocator": found = e
  found

proc thousands(x: float): string = $int(round(x / 1000)) & "k"
proc thousands(x: JsonNode): string = thousands(x.getFloat)
proc count(x: JsonNode): string =
  let v = x.getFloat
  if v >= 1e6: formatFloat(v / 1e6, ffDecimal, 2) & " million" else: thousands(v)
proc millions(x: float): string = formatFloat(x / 1e6, ffDecimal, 1)
proc millions(x: JsonNode): string = millions(x.getFloat)
proc billions(x: float): string = formatFloat(x / 1e9, ffDecimal, 2)
proc billions(x: JsonNode): string = billions(x.getFloat)
proc mb(x: float): string = $int(round(x / 1e6))
proc percent(a, b: float): string = $int(round(100 * a / b))
proc fewer(a, b: float): string = $int(round(100 * (a - b) / a))
proc fewer(a, b: JsonNode): string = fewer(a.getFloat, b.getFloat)
proc secs(x: float): string = formatFloat(x, ffDecimal, 2)
proc median(xs: JsonNode): float =
  var v: seq[float]
  for x in xs: v.add x.getFloat
  v.sort
  v[v.len div 2]
proc peakMb(xs: JsonNode): string =
  var m = 0
  for x in xs: m = max(m, x.getInt)
  $int(round(m / 1024))

let stdB = cg["stdlib"]["before"]
let stdA = cg["stdlib"]["after"]
let arcB = cg["arc"]["before"]
let arcA = cg["arc"]["after"]
let runs = arena["runs"]
let projects = block:
  var names: seq[string]
  for k, _ in after["port"]["lsp"]: names.add k
  names

nbText: """
## The short version

- Compiling the standard library, the port asked Nim's allocator for """ &
  count(dhat["before"]["blocks"]) & """ blocks of memory. Counting them by the code that
  asked showed few big spenders and one theme: copies of things that upstream moves from
  one owner to the next, or borrows. A module's syntax tree was copied, whole or in parts, several
  times on its way from the parser to the type checker; every module interface was copied out of the cache
  it was read from and out of the environment that built it; the type checker copied the
  names in scope each time it could have printed a missing pattern.
- They are moved or borrowed now, as upstream does, and a few temporary allocations are gone
  too. The same compile allocates """ & count(dhat["after"]["blocks"]) & """ blocks,
  """ & fewer(dhat["before"]["blocks"], dhat["after"]["blocks"]) & """ per cent fewer.
- Nim's cycle collector was looking for cycles among the types, which upstream's `Arc`
  assumes there are none of. The types now say so (`{.acyclic.}`), and the collector's share
  went from """ & millions(stdB["cycles"]) & """ to """ & millions(stdA["cycles"]) & """
  million instructions.
- Together: the standard library compiles in """ & billions(stdA["total"]) & """ billion
  instructions instead of """ & billions(stdB["total"]) & """, and the corpus's largest
  package, `alii__arc`, in """ & billions(arcA["total"]) & """ instead of """ &
  billions(arcB["total"]) & """. Every output is the same.
- The question this step inherited, *what would a region per compile save?*, has a measured
  answer: a region that never frees saves """ & fewer(arena["instructions"]["nim"],
  arena["instructions"]["region"]) & """ per cent of the instructions, and makes the compile
  slower, with """ & $int(round(parseFloat(peakMb(runs["arc"]["region"]["rssKb"])) /
  parseFloat(peakMb(runs["arc"]["nim"]["rssKb"])))) & """ times the memory. The port keeps Nim's
  allocator.

## Counting allocations

[The benchmark and the plan](../the-benchmark/) found Nim's allocator at about an eighth of a
standard library compile, in callgrind's count of instructions. That says how much the
allocator costs, not who calls it. For that, valgrind has a second tool, DHAT, which records
every block a program allocates with the stack that asked for it. It needs the program to
allocate through `malloc` (a build with `-d:useMalloc`); the port is otherwise unchanged.

On `main` just before this step, `compile-package` of `gleam_stdlib` allocated """ &
count(dhat["before"]["blocks"]) & """ blocks, """ & mb(dhat["before"]["bytes"].getFloat) &
""" MB in all, of which at most """ & mb(dhat["before"]["peakBytes"].getFloat) & """ MB were
alive at once. (Just before [Faster caches and Erlang](../faster-caches-and-erlang/), which
another thread finished an hour earlier, it was """ & count(dhat["beforeBackEnd"]) & """:
most of the difference was the cache files.)

Grouped by the first function of the port in each stack, the list is long and flat. The
largest single entry is the lexer making a string for each name it reads (""" &
thousands(a["names"]["blocks"]) & """ blocks), which upstream does too, mostly without an
allocation: its `EcoString` keeps up to 15 bytes inline, and a name is rarely longer. Nim's
strings have no such small-string storage, so that one stays. Grouped by what
was allocated instead, copies of the same few things kept coming back.
"""

block:
  type Row = object
    what, before, after: string
  var t: seq[Row]
  let sb = a["sites"]["before"]["sites"]
  let sa = a["sites"]["after"]["sites"]
  for k, v in sb:
    t.add Row(what: k, before: thousands(v), after: thousands(sa[k]))
  t.add Row(what: "everything", before: thousands(dhat["before"]["blocks"]),
    after: thousands(dhat["after"]["blocks"]))
  let u = tabella(t, rownameCol = "what"):
    tabHeader "Blocks allocated to compile gleam_stdlib", "thousands of blocks"
    tabSourceNote "DHAT on compile-package of gleam_stdlib, Erlang target, without the BEAM. A copy is counted where it happens (the frames from Nim's =copy or =dup up to the caller), so the rows do not overlap."
    optCssTheme()
  nbTable u

nbText: """
## Moved, as upstream does

Rust moves a value by default: passing a syntax tree to a function hands it over, and the
caller cannot touch it again. Nim copies by default, and moves only when it can prove the
source is not used again, which it does for the last use of a local, but not for a field of a
parameter, an element read out of a table, or a value behind `let`. So the same code, written
the same way, copies in Nim where it moves in Rust.

A module's tree went through several of those on its way to the type checker:

- the parser's result was read with `let`, and the tree copied out of it;
- the module was then copied into its box for the loader, and out of the box into the list of
  modules to compile;
- the type checker sorted the definitions into groups (functions, constants, types, imports)
  by copying each, then copied the functions and constants again to put them in dependency
  order.

Each step now takes its input with `sink` and moves out of it, ending with
`takeGroupedDefinitions`, which moves the definitions out of the module, as upstream's
`into_iter_definitions` does.

Module interfaces had the same story: the interface of each library module was copied out of
the `Option` it was decoded into, and at the end of a module the type checker built its
interface by copying every table of the environment (types, values, constructors, the
references the language server reads) when the environment was about to be dropped. Upstream
moves them; the port does now. One copy is left: the interface goes both into the module and
into the table of interfaces the next modules import, and upstream clones it there too.
"""

nbNote("""
`move` on something reached through a call (`opt.get`) is not JavaScript: Nim's JavaScript
backend resets a moved location by assigning to it. The port has a template for it,
`moveOut`, which moves on C and copies on JavaScript, and the browser build's tests pass as
before.
""", nkNim, "Moving on two backends")

nbText: """
## Borrowed, as upstream does

Where upstream keeps a reference (`&'a T`), the port uses the `Borrowed` of decision 0021, a
pointer to a value that outlives its user:

- The printer of missing patterns copied the names in scope, a set of tables, every time it
  was made, and it is made for every `let assert` whose pattern can fail: the check of a `let`
  computes the patterns it misses before anyone knows whether the error will be kept. It borrows them now.
- The loader kept a second table of every module, by name, to explain an import cycle. Upstream
  keeps references; the port kept a copy of each entry. It keeps pointers now.
- Before typing a function, the type checker looks up the type it registered for it. Upstream
  gets a reference into the scope; the port copied the value, then copied its parts. It gets
  a pointer now (`getVariableRef`), and the scope moves the value it replaces into its undo
  trail instead of copying it.

And two temporary allocations, both in hot loops: reading an integer of the cache format
allocated a `seq` for its bytes, which are now read in place, and every search of a module's
comments allocated a closure for its comparison, which is a template now.

## Types with no cycles

ORC, Nim's memory management, counts references like upstream's `Arc`, and adds a cycle
collector for the cases reference counting cannot free: when a reference to an object that may
be part of a cycle is dropped but not freed, ORC remembers it, and now and then looks for
cycles among what it remembered. Types are such objects, as far as Nim can tell: a type
variable points to a type, and a type can hold a type variable.

They never form a cycle. The unifier's occurs check refuses to link a variable to a type that
contains it, and upstream relies on that: an `Arc` cycle in Rust would never be freed. So the
two type objects, and the nodes of the cache format's encoder and decoder (trees too), are now
marked `{.acyclic.}`, and ORC does not track them.
"""

block:
  type Row = object
    what, before, after: string
  var t: seq[Row]
  for (what, key) in [("the allocator (rawAlloc)", "alloc"), ("freeing (rawDealloc)", "dealloc"),
      ("the cycle collector (rememberCycle)", "cycles")]:
    t.add Row(what: what, before: millions(stdB[key]), after: millions(stdA[key]))
  t.add Row(what: "the whole compile", before: millions(stdB["total"]), after: millions(stdA["total"]))
  let u = tabella(t, rownameCol = "what"):
    tabHeader "Compiling gleam_stdlib", "millions of instructions, inclusive"
    tabSourceNote "callgrind on -d:release builds with debug information. rememberCycle includes the collections it starts."
    optCssTheme()
  nbTable u

nbText: """
The moves and borrows took the standard library from """ & billions(stdB["total"]) & """ to
""" & billions(cg["stdlib"]["copies"]) & """ billion instructions, and the acyclic types to
""" & billions(stdA["total"]) & """. On `alii__arc`, the corpus's largest package, the whole
compile went from """ & billions(arcB["total"]) & """ to """ & billions(arcA["total"]) & """
billion (""" & fewer(arcB["total"], arcA["total"]) & """ per cent fewer), and the cycle
collector from """ & millions(arcB["cycles"]) & """ to """ & millions(arcA["cycles"]) & """
million.

## A region per compile

The side quest that filed this step asked what a region would save: an allocator that hands
out memory by moving a pointer forward and frees nothing until the compile is over, as many
compilers do. Estimating it from the profile is easy: Nim's allocator spends about """ &
$int(round(stdA["alloc"].getFloat / stdA["allocCalls"].getFloat)) & """ instructions per
allocation and """ & $int(round(stdA["dealloc"].getFloat / stdA["deallocCalls"].getFloat)) &
""" per free, where a region spends a handful and nothing. Measuring it is not much harder: a
build that allocates through `malloc`, and twenty-five lines of C (`bump.c` in the data of this
post) loaded in front of the C library, whose `malloc` moves a pointer and whose `free` does
nothing.
"""

block:
  type Row = object
    allocator, instructions, stdlib, stdlib_mb, arc, arc_mb: string
  var t: seq[Row]
  for (name, key) in [("Nim's allocator", "nim"), ("the C library's malloc", "malloc"),
      ("a region (bump.c)", "region")]:
    t.add Row(allocator: name, instructions: billions(arena["instructions"][key]),
      stdlib: secs(median(runs["stdlib"][key]["s"])), stdlib_mb: peakMb(runs["stdlib"][key]["rssKb"]),
      arc: secs(median(runs["arc"][key]["s"])), arc_mb: peakMb(runs["arc"][key]["rssKb"]))
  let u = tabella(t, rownameCol = "allocator"):
    tabHeader "compile-package with three allocators", "time and peak memory"
    colsLabel {"instructions": "gleam_stdlib, billions of instructions",
      "stdlib": "gleam_stdlib, s", "stdlib_mb": "gleam_stdlib, MB",
      "arc": "alii__arc, s", "arc_mb": "alii__arc, MB"}
    tabSourceNote "The port of this step. Seconds: median of 5 runs, the three allocators taking turns. MB: the largest resident set of those runs. Instructions: callgrind."
    optCssTheme()
  nbTable u

nbText: """
The region does save instructions, """ & fewer(arena["instructions"]["nim"],
arena["instructions"]["region"]) & """ per cent against Nim's allocator. It loses on the
clock, because memory that is never reused is always new to the processor and to the
operating system: every page is mapped and faulted in once, and the cache never sees the same
memory twice. A compile of `alii__arc` touched """ & peakMb(runs["arc"]["region"]["rssKb"]) & """ MB of
it. A real region would free per module, or reuse its memory between phases; that is a large
change, through every type that owns memory, for a share of the instructions that the moves
above already cut. Nim's own allocator, with its size classes and free lists, is also faster
here than the C library's `malloc`. So the port keeps it, and the answer goes in the
roadmap: no region.

## On the clock

The benchmark, `tools/bench.sh`, on `main` just before this step and with it, in the same
session:
"""

block:
  type Row = object
    what, reference, port_before, port_after: string
  var t: seq[Row]
  t.add Row(what: "gleam_stdlib", reference: secs(after["reference"]["stdlib"].getFloat),
    port_before: secs(before["port"]["stdlib"].getFloat),
    port_after: secs(after["port"]["stdlib"].getFloat))
  t.add Row(what: "the corpus", reference: secs(after["reference"]["corpus"].getFloat),
    port_before: secs(before["port"]["corpus"].getFloat),
    port_after: secs(after["port"]["corpus"].getFloat))
  for p in projects:
    t.add Row(what: "session " & p, reference: secs(after["reference"]["lsp"][p].getFloat),
      port_before: secs(before["port"]["lsp"][p].getFloat),
      port_after: secs(after["port"]["lsp"][p].getFloat))
  let u = tabella(t, rownameCol = "what"):
    tabHeader "tools/bench.sh", "seconds"
    colsLabel {"reference": "gleam", "port_before": "port before", "port_after": "port after"}
    tabSourceNote "compile-package of gleam_stdlib (median of 9) and of every corpus package with goldens (best of 3, summed); language server sessions: open, then hover and definition at 2,000 names, median of 3."
    optCssTheme()
  nbTable u

nbText: """
The corpus build takes """ & fewer(before["port"]["corpus"].getFloat, after["port"]["corpus"].getFloat) &
  """ per cent less time. The standard library's "before" overlapped with a DHAT run on the
same machine, so it reads slower than it was; timed again with the two builds taking turns
(`tools/speed.nim`), it is """ & secs(a["speed"]["main"].getFloat) & """ s before and """ &
  secs(a["speed"]["allocator"].getFloat) & """ s after, """ & fewer(a["speed"]["main"],
  a["speed"]["allocator"]) & """ per cent less. The sessions open their project with a compile,
and move with it.
"""

nbNote("""
Every output is the same. The corpus difftest finds the port's Erlang and JavaScript identical
to the reference's on every package with goldens; `tools/wildtypes.nim` finds every public type
of every corpus package identical to the reference's; the benchmark's sessions give every
answer as the reference (""" & $after["port"]["lsp_differences"].getInt & """ differ);
`tests/all.nim` passes, and so do upstream's tests on Nim's JavaScript backend and the
browser check. The compiles measured above wrote the same files with every allocator.
""", nkDone, "Same outputs")

nbText: """
## What this changes for the port

- **Moves where upstream moves.** The tree goes from the parser to the type checker without a
  copy (`sink` parameters in the loaders, `takeGroupedDefinitions`, `intoDependencyOrder`), and
  the environment's tables move into the module's interface.
- **Borrows where upstream borrows**: the names of the missing-patterns printer, the loader's
  table of modules, the preregistered value of a function (`getVariableRef`).
- **Acyclic types.** `TypeObj` and `TypeVarObj` are `{.acyclic.}`, and so are the cache
  format's nodes. A cycle through them would now leak, as it would upstream.
- **The porting guide** says where Nim copies what Rust moves (a field of a parameter, a value
  behind `let`, an element of a table) and when a type can be acyclic.
- **No region.** Measured, and not worth it: recorded on the roadmap with this step.
- **The benchmark** has an entry for this step in `docs/data/perf.json`.

## Sources

- The data: [`allocations.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/fewer_allocations/allocations.json),
  [`bench-main.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/fewer_allocations/bench-main.json)
  and [`perf.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/data/perf.json);
  the scripts that made it, `sites.py`, `cgsum.py`, `run.py`, and the region, `bump.c`, are
  in the [same folder](https://github.com/pietroppeter/gleam-in-nim/tree/main/docs/devlog/data/fewer_allocations).
- [DHAT](https://valgrind.org/docs/manual/dh-manual.html), valgrind's heap profiler, and
  [callgrind](https://valgrind.org/docs/manual/cl-manual.html).
- Nim's [ORC and `acyclic`](https://nim-lang.org/docs/destructors.html) and
  [`sink` parameters](https://nim-lang.org/docs/destructors.html#sink-parameters).
- `EcoString`'s inline storage: the documentation of `ecow` 0.3
  ([docs.rs](https://docs.rs/ecow/0.3.0/ecow/)), the crate Gleam
  1.19.2 uses for its strings.
- Upstream's `GroupedDefinitions::new`, `into_dependency_order` and the end of `infer_module`:
  `compiler-core/src/analyse.rs` and `compiler-core/src/call_graph.rs` in the
  [Gleam repository](https://github.com/gleam-lang/gleam/tree/v1.19.2/compiler-core/src), v1.19.2.
- The plan and its profile: [The benchmark and the plan](../the-benchmark/).
"""

nbSave
