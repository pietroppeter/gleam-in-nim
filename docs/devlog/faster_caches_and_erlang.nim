## devlog: 9 Dec 2026 H | Faster caches and Erlang | The second step of the performance phase: the port reads and writes its cache files with a third of the work, and writes Erlang with less than two thirds, every file the same as before.
## kind: port
import std/[json, strutils]
import nimib
import tabelline, tabelline/nimib
import ../blocks

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "faster_caches_and_erlang"

# steps.json: callgrind's instructions of a gleam_stdlib compile-package, one row per change.
# bench.json: tools/speed.nim with the reference and both builds taking turns, and the two
# runs of tools/bench.sh (main, then this branch).
let steps = parseJson(readFile(data / "steps.json"))["steps"]
let bench = parseJson(readFile(data / "bench.json"))

proc millions(x: float): string = $int(x / 1e6 + 0.5)
proc billions(x: float): string = formatFloat(x / 1e9, ffDecimal, 2)
proc percent(x: float): string = $int(x * 100 + 0.5) & "%"
proc secs(x: float): string = formatFloat(x, ffDecimal, 2)

let first = steps[0]
let last = steps[steps.len - 1]
proc part(row: JsonNode, name: string): float = row[name].getFloat
proc cut(name: string): float = 1 - last.part(name) / first.part(name)
proc b(build, what: string): float = bench[build][what].getFloat
proc bb(run, what: string): float = bench[run]["reference"][what].getFloat

nbText: """
## The short version

- This is the step of the performance phase ([roadmap](../../roadmap/), phase 7) for what a
  build does after typing. [The benchmark and the plan](../the-benchmark/) found two parts of
  it worth a look on the standard library: the `.cache` files, read and written, and the
  Erlang generator.
- """ & $(steps.len - 1) & """ changes, measured one at a time in instructions. Reading the
  caches takes """ & percent(cut("reading caches")) & """ less work, writing them """ &
  percent(cut("writing caches")) & """ less, writing Erlang """ &
  percent(cut("generating Erlang")) & """ less. The whole compile of `gleam_stdlib` went from """ &
  billions(first.part("total")) & """ to """ & billions(last.part("total")) &
  """ billion instructions, """ & percent(cut("total")) & """ less.
- On the clock, with the reference and both builds taking turns: `gleam_stdlib` compiles in """ &
  secs(b("after", "stdlib")) & """ s instead of """ & secs(b("before", "stdlib")) &
  """ s (the reference: """ & secs(b("reference", "stdlib")) & """ s), and the corpus in """ &
  secs(b("after", "corpus")) & """ s instead of """ & secs(b("before", "corpus")) &
  """ s (the reference: """ & secs(b("reference", "corpus")) & """ s).
- Every file is the same as before: the Erlang of the corpus, and every `.cache` file, which
  the reference compiler reads back equal to its own.

## How it was measured

The profile of the plan step runs callgrind on the port compiling `gleam_stdlib` to Erlang
(`compile-package --no-beam`), a build with `-d:release --debugger:native`, and reads the
inclusive count of three functions: `metadata.decode` (reading a cache), `metadata.encode`
(writing one) and `codegen.render` for Erlang. Each change below was measured that way, on
top of the ones before it, and the output directory was compared with the one of the build
before the step, file by file.

For the Erlang generator one more option helped: `--toggle-collect='codegen::render*'` makes
callgrind count only inside that function, so every copy and allocation in the list belongs to
the generator and not to the type checker that ran before it.
"""

block:
  type Row = object
    change, reading, writing, erlang, total: string
  var rows: seq[Row]
  for step in steps:
    rows.add Row(change: step["change"].getStr,
      reading: millions(step.part("reading caches")),
      writing: millions(step.part("writing caches")),
      erlang: millions(step.part("generating Erlang")),
      total: millions(step.part("total")))
  let t = tabella(rows, rownameCol = "change"):
    tabHeader "One change at a time", "millions of instructions, compile-package of gleam_stdlib"
    tabSourceNote "callgrind, inclusive counts of metadata.decode, metadata.encode and codegen.render (Erlang), and the whole program."
    optCssTheme()
  nbTable t

nbText: """
## The cache files

A `.cache` file holds a module's interface, its types and values, written with the Rust crate
`bitcode` through `serde` (the post [The cache of a module](../the-cache-of-a-module/) tells
how the port writes the same bytes). Upstream derives the code of the walk for each type. The
port has one generic walker that goes over the Nim value next to the serde *shape* of its Rust
type, a table traced from the Rust compiler, so that a field missing or moved is an error and
not a file the reference cannot read.
"""

nbNote("""
The walker checked the names at every value: for each field of each record, that the Nim name
and the Rust name are the same once `snake_case` and `camelCase` are set aside, and for each
variant, its name, lowering both with a new string each time. The shape of a type does not
change from one value to the next, and `checkShapes` already walks every type and every
variant once, for the tests. Now `encode` and `decode` call it once, the first time either
runs, and the walk itself only counts fields.
""", nkNim, "The largest change: a check that belongs to the type")

nbText: """
The rest of that first row is the lookup of a shape by its name: a hash of the name in a
table, at every value. Each named shape is now found once, when the table is read, and kept
next to the name.

**Bitcode.** The crate gives each field of each struct its own buffer, so the port's
deserializer handed the walker the list of a struct's field nodes: a new sequence for every
struct read or written. It hands the struct's node now, and the walker asks for field `i`.
The strings of a buffer were built one character at a time and checked for UTF-8 one copy
later; they are cut from the buffer whole now, and each string is moved to the value that
reads it, since it is read once.

**Renumbering.** After reading, every type variable gets a fresh id, as upstream does. The
port took each value out of its table, renumbered it and put it back; it does it in place now.

**Sorting keys.** Upstream writes its hash maps in their own order, which is random; the port
writes them sorted (decision 0012). A few key types have no order of their own and are sorted
by their text, `$key`, which the sort printed again at every comparison: each key is printed
once now. The order is the same.

## The Erlang generator

Nothing here was one large cost: the generator's time was spread over copies and small
strings, each one or two percent. In order of what they saved:

- **The typed tree.** `let c = expression.vCall` copies the call and every argument under it
  when `expression` is not a `var`, and the generator does this for every node it reads, in
  59 places. In 58 of them it is a template now, which reads in place; the last one, named
  `value`, is a `{.cursor.}` variable, because a template of that name did not compile there
  (and `variant`, the name of a macro, stays a copy). An assert on a
  binary operator looped over `[left[], right[]]`, a copy of both sides: it loops over the
  two references.
- **Indentation.** Two places wrote `" ".repeat(indentation)`, which strutils builds by
  copying a string of one character, n times, and then added to the code: they grow the code
  by n spaces now.
- **Integers.** Each integer literal is a big integer, printed by repeated division; one that
  fits in 64 bits is printed as one.
- **Atoms.** `code.add quoteAtomName(name)` built a new string for each atom: the quotes and
  the name are added to the code directly. Before that, a `case` over Erlang's reserved words
  hashed every name; none of them is longer than 7 letters, and most names are.
- **Strings.** A literal string with no backslash in it needs no escaping and is now added as
  it is. A doc comment was escaped with two `replace`, now in one pass; a module name with no
  `/` is not searched for one twice.
- **The stack of positions.** `position[^1]` on a builder that is not a `var` copies the last
  position, in `isAt`, which runs before almost every piece of code written:
  `position[position.high]` does not.
"""

nbNote("""
A template reads its source every time it is used, so it is only a copy's equal while that
source does not change. One place broke that: the concatenation of constant strings takes
`items[0]` and then deletes it from `items`, so the template read the next item instead. The
standard library has no such constant, and the profile's output was the same; the corpus
benchmark crashed on `lustre`. That one is a copy again, and a script checked the other 58: in
none of them does the procedure assign, add to or delete from the template's source.
""", nkWarning, "One alias too many")

nbNote("""
Most of these are the same mistake as the copies of the type checker and the parser in the
earlier steps, in a new place. [A faster type checker](../a-faster-type-checker/), written in
the same hours, found `seq[^1]` too, and fixed it for every sequence of the tree in
`rust_enum.nim`; the porting guide's *Copies that cost* now also has the two other forms found
here (a variant read with `let`, an array literal of dereferences).
""", nkInfo, "The same copies, again")

nbText: """
## On the clock

The benchmark of the phase, `tools/bench.sh`, ran on main and then on this branch, an hour
apart. The machine was not the same machine both times, in effect: the reference compiler,
which did not change, took """ & percent(bb("bench_after", "stdlib") / bb("bench_before", "stdlib") - 1) &
""" longer on the standard library in the second run. So the two builds were also timed in one
run of `tools/speed.nim`, which takes turns between the compilers (seconds, median of runs):
"""

block:
  type Row = object
    build, stdlib, corpus: string
  var rows: seq[Row]
  for (build, name) in [("reference", "the reference gleam"), ("before", "the port before"),
                        ("after", "the port after")]:
    rows.add Row(build: name, stdlib: secs(b(build, "stdlib")), corpus: secs(b(build, "corpus")))
  let t = tabella(rows, rownameCol = "build"):
    tabHeader "compile-package to Erlang", "seconds, the three compilers taking turns"
    tabSourceNote "tools/speed.nim: gleam_stdlib, median of 15; every corpus package with goldens, median of 3 each, summed."
    optCssTheme()
  nbTable t

nbText: """
The corpus compiles in """ & percent(1 - b("after", "corpus") / b("before", "corpus")) &
""" less time, the standard library in """ & percent(1 - b("after", "stdlib") / b("before", "stdlib")) &
""" less. The port was """ & formatFloat(b("before", "corpus") / b("reference", "corpus"), ffDecimal, 1) &
""" times as slow as the reference on the corpus, and is """ &
formatFloat(b("after", "corpus") / b("reference", "corpus"), ffDecimal, 1) & """ times now.
"""

nbText: """
The language server sessions of `tools/bench.sh` write no Erlang, and what they spend on cache
files is small next to answering requests: between the two runs their times moved both ways,
one session faster and one slower, which says more about the machine than about this step. They are in `docs/data/perf.json` with the rest; the language server
is the step `perf-lsp`.
"""

nbNote("""
The tests pass (`tests/all.nim`), and upstream's tests on Nim's JavaScript backend, which runs
the same cache code. `tools/metadatacheck.nim`: the port reads, and writes again, all 435
`.cache` files of the fixtures and of the corpus, and the reference compiler reads every one
back equal to its own. `tools/difftest.nim`: the corpus compiles to the same Erlang (225 of
225 packages) and JavaScript (95 of 95) as the reference. `tools/projectcheck.nim` builds whole
corpus projects with both compilers, caches included: 502 of 502 builds identical. The output directory of the profiled build is the same as before,
`.cache` files included, at each of the rows of the table.
""", nkDone, "Same output")

nbText: """
## What this changes for the port

- **The porting guide** has two more forms of the silent copy in *Copies that cost*: a
  variant read with `let`, and an array literal of dereferenced boxes. And a rule: a check
  that depends only on types is done once for every type, not at every value.
- **Callgrind's `--toggle-collect`** keeps a profile to one function and what it calls. It is
  how the generator's costs showed up under the type checker's; *For coding agents* says so
  next to the benchmark.
- **Left for the later steps.** Most of what is left of a build is the type checker (the step
  `perf-typer`, [A faster type checker](../a-faster-type-checker/)): in this step's profile it
  still copied value constructors out of the environment's tables (`getVariable`). The JavaScript generator was not part
  of this step's profile; the same three forms of copy are worth a search there.

## Sources

- The data: [`steps.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/faster_caches_and_erlang/steps.json)
  and [`bench.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/faster_caches_and_erlang/bench.json).
- Upstream's metadata and Erlang generator, `compiler-core/src/metadata.rs` and
  `compiler-core/src/erlang.rs`, in the
  [Gleam repository](https://github.com/gleam-lang/gleam/tree/v1.19.2/compiler-core/src), v1.19.2;
  the crate [bitcode](https://github.com/SoftbearStudios/bitcode) 0.6.9.
- The plan and the first profile: [The benchmark and the plan](../the-benchmark/).
- [Callgrind's manual](https://valgrind.org/docs/manual/cl-manual.html), for `--toggle-collect`.
"""

nbSave
