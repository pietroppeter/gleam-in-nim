## devlog: 8 Dec 2026 E | Typing a whole module | The type checker grows from one function to a whole module: imports, custom types and their records, type aliases, and the order in which functions are typed. Checked against the Rust on upstream's module tests, with no difference.
## kind: port
import std/[algorithm, options, os, strutils, tables]
import nimib
import tabelline, tabelline/nimib
import ../blocks
import gleam_in_nim/[ast, call_graph, dep_tree, parse]
import ../../tools/[debugsort, inferdump, lexdump]

nbInit
nb.usePost()

const golden = currentSourcePath().parentDir / ".." / ".." / "tests" / "golden" / "infer"

# Upstream's module tests, analysed by the Nim analyser and compared, module by
# module, with what the Rust analyser printed for them (the oracle).
type Outcome = object
  outcome: string
  modules: int

var expected: Table[int, string]
block:
  var current = -1
  var lines = readFile(golden / "modules.expected").splitLines
  if lines.len > 0 and lines[^1].len == 0: lines.setLen(lines.len - 1)
  for line in lines:
    if line.startsWith("== "):
      current = parseInt(line[3 .. ^1])
      expected[current] = ""
    elif current >= 0:
      expected[current].add line & "\n"

var identical, different, total = 0
var unportedBy: CountTable[string]
block:
  var index = 0
  for line in readFile(golden / "modules.txt").splitLines:
    if line.len == 0: continue
    inc index
    inc total
    let got = dumpModule(unescapeBytes(line))
    if got.startsWith("unported\n"):
      unportedBy.inc got.splitLines[1]
      continue
    let normalised = normalise(got.strip(leading = false).splitLines).join("\n") & "\n"
    if normalised == expected[index]: inc identical
    else: inc different
var unported = 0
for _, n in unportedBy: unported += n

proc firstWords(reason: string): string =
  ## "case expressions are typed in step infer-patterns" to "case expressions".
  reason.split(" are typed")[0]

nbText: """
## The short version

- Until now the port's type checker could type **one function body**. This step teaches it to
  type a **whole module**: its imports, its custom types (with their constructors, field
  access and record update), its type aliases, its functions, and the order to take them in.
- Three files of upstream are ported whole: `analyse.rs` (the module analyser, 2,200 lines of
  Rust), `analyse/imports.rs` and `call_graph.rs`, plus `dep_tree.rs` and two algorithms of
  the Rust graph library petgraph that they lean on.
- Upstream's module tests are """ & $total & """ small modules. The Nim analyser gives
  **""" & $identical & """ of them exactly the answer the Rust one gives**: the same types for
  every value, the same errors and the same warnings, byte for byte, with """ &
  (if different == 0: "**no difference**" else: "**" & $different & " differences**") &
  """. The other """ & $unported & """ use `case`, constants or bit arrays, which the step on
  patterns is porting now.

## Where we are

The posts so far typed *statements*: [Inferring expressions](../inferring-expressions/) gave
the type checker its walk over a function body, and [Pipes and use](../pipes-and-use/) its
two bits of sugar. But nobody writes a Gleam program as one function body. A program is a set
of **modules**, files that hold definitions, and a definition can use another one written
further down the file, or in another file.

So typing a module is not just typing each function in turn. It raises questions that a
single function never asks:

1. a function calls one written **after** it: what is its type, before we have read it?
2. two functions call **each other**: which one goes first?
3. a function is used at two types (`id(1)` and `id(1.5)`): when does it become generic?
4. a **custom type** `Cat(name: String)` makes a type and a constructor function at once, and
   `cat.name` must know which fields exist.

The module analyser answers them in **passes**, as a careful reader would.
"""

nbPipeline [
  ("imports", stDone), ("types", stDone), ("aliases", stDone), ("signatures", stDone),
  ("constructors", stDone), ("bodies, in order", stDone), ("interface", stDone),
]

nbText: """
## Reading a module in passes

Here is what the analyser does with a module, pass by pass. Each pass only needs what the
passes before it have put in the **environment**, the type checker's table of every name it
knows and what that name's type is.

1. **Imports.** Every `import` puts a module in scope, and the names imported unqualified
   (`import gleam/list.{map}`). Imports go first, so anything imported can be used anywhere
   below. An import of a module that does not exist is an error now, with a suggestion.
2. **Types.** Every custom type's *name* is registered (`Cat`, with its parameters), but not
   its constructors yet: a constructor's fields may mention a type defined further down.
3. **Type aliases**, in the order of their dependencies (more on this below).
4. **Signatures.** Each function is registered with the type its annotations give it.
   Without annotations that type is mostly *unknown*: `fn twice(x)` is `fn(?) -> ?`, two
   type variables that later steps will fill in. This is how question 1 is answered: a
   function can call one defined later, because a provisional type for it is already there.
5. **Constructors.** Now every type is known, so each variant of a custom type becomes a
   value: `Cat` is a function `fn(String) -> Cat`, and the type's fields become
   **accessors**, the table that `cat.name` and the record update `Cat(..cat, name: "Nori")`
   look things up in.
6. **Bodies.** Functions and constants are typed, in an order chosen so that what a
   definition uses is typed before it (question 2), and each finished group is
   **generalised** (question 3).
7. **Interface.** What is left is the module's *interface*: its public types and values, the
   only part other modules will see. Warnings about unused things are emitted here, and a
   public function whose type mentions a private type is an error (a *type leak*).
"""

nbNote("""
The Nim follows the Rust function by function: `infer_module`,
`register_types_from_custom_type`, `register_value_from_function`, `infer_function`,
`generalise_function` and the rest keep their names and their bodies, with the comments of
upstream. Where Rust returns a `Result`, the Nim raises, as everywhere in the port's type
checker.
""", nkGleam, "Same passes, same names")

nbText: """
## The order of the bodies

Take three functions:

```gleam
pub fn a() { c(1, b()) }
pub fn b() { 123 }
pub fn c(x, y) { x }
```

`a` calls `b` and `c`, so their types should be known before `a` is typed. The analyser
builds a **call graph**, a node per function and an arrow from each function to the ones it
calls, and reads off an order from it. This is upstream's own test `ref_in_call_argument`,
replayed here by the port's `intoDependencyOrder`:
"""

nbCode:
  proc order(src: string): seq[seq[string]] =
    ## The groups in which the analyser types the functions of a module.
    var warnings: ParserWarnings
    let parsed = parseModule(src, warnings)
    var functions: seq[UntypedFunction]
    for definition in parsed.value.module.definitions:
      if definition.definition.kind == dfFunction:
        functions.add definition.definition.vFunction
    for group in intoDependencyOrder(functions, @[]):
      var names: seq[string]
      for node in group: names.add node.vFunction.name.get[1]
      result.add names

  echo order("pub fn a() { c(1, b()) }  pub fn b() { 123 }  pub fn c(x, y) { x }")

nbText: """
Each inner list is a **group**. Most groups hold one function. A group holds more when
functions call each other, directly or round a loop, because then no order puts each one
after the others:
"""

nbCode:
  echo order("""
pub fn is_even(n) { n == 0 || is_odd(n - 1) }
pub fn is_odd(n) { n != 0 && is_even(n - 1) }
pub fn main() { is_even(10) }
""")

nbText: """
`is_even` and `is_odd` are typed together, as one group, and `main` after them. In graph
words, a group is a **strongly connected component**: a set of nodes that can all reach each
other. The Rust uses petgraph's `tarjan_scc` to find them, an algorithm from 1972 (Robert
Tarjan's) in a later, leaner form (David Pearce's), and it hands the components back
dependencies first, which is just the order the analyser wants.
"""

nbNote("""
`tarjan_scc` is not part of Gleam: it comes from petgraph, a Rust crate (MIT or Apache-2.0).
The port carries a translation of the 50 lines it uses, in `call_graph.nim`, with the credit
in its header. The order of the groups is only partly fixed by the arrows (two independent
functions can go either way), and the order decides the numbers of type variables and so the
text of some error messages. So the translation keeps petgraph's details exactly: the
neighbours of a node are visited newest arrow first, as petgraph's graph stores them.
Upstream's 52 tests of the call graph pass unchanged.
""", nkNim, "petgraph, translated")

nbText: """
## When a function becomes generic

Inside a group, the types are still provisional: a function's own recursive calls must all
agree on one type. Only when the whole group is typed does the analyser **generalise**: every
type variable still unknown becomes a *generic* one, a placeholder that each later use can
fill in differently. That is how one `id` serves both an `Int` and a `Float`. Here is the Nim
analyser on a module from upstream's tests, printing the module's interface as the Rust
oracle prints it:
"""

nbCode:
  proc moduleInterface(src: string): string =
    ## The values and types of a module's interface, as `inferdump modules` prints them.
    let dump = dumpModule(src)
    dump.split("-- errors")[0]

  echo moduleInterface("""
@external(erlang, "", "")
fn id(a: a) -> a
pub fn i(x) { id(x) }
pub fn a() { id(1) }
pub fn b() { id(1.0) }
""")

nbText: """
`fn(a) -> a` is a generic type: `a` and `b` each got their own copy, one with `Int`, one with
`Float`. Had `a` and `b` been in the same group as `id` (if `id` called them back), they would
have had to agree, and the module would not type. This is **let-polymorphism**, the idea at
the heart of the Hindley-Milner family of type systems that Gleam belongs to, and the call
graph is there to make it as generous as it can be.

## Custom types, fields and records

A custom type is a type and a set of constructor functions at once. The analyser registers
both, and for a record also its **accessors**: the fields that every variant has with the
same label and the same type, which is what makes `cat.name` legal even when `Cat` has more
than one variant. The record update `Cat(..cat, lives: 9)` uses them too: it builds a new
record from an old one and some fields, and checks that the variant is known.
"""

nbCode:
  echo moduleInterface("""
pub type Cat {
  Cat(name: String, lives: Int)
}

pub fn name(cat: Cat) { cat.name }

pub fn reborn(cat: Cat) { Cat(..cat, lives: cat.lives - 1) }
""")

nbText: """
Field access, module access (`list.map`) and record update are the expression side of this
step. They were ported first and merged on their own (pull request 64), and the step on
patterns uses them for its guards.

## Type aliases, in order

A type alias names another type: `type Name = String`. Aliases can be built on each other, so
they are registered in the order of their dependencies, and an alias that ends up depending
on itself is an error, `RecursiveTypeAlias`, which names the loop. The sort is upstream's
`dep_tree.rs`, on petgraph's `toposort`, also translated:
"""

nbCode:
  echo toposortDeps(@[("Pair", @["Name"]), ("Name", @[]), ("Names", @["Pair"])])
  try:
    discard toposortDeps(@[("A", @["B"]), ("B", @["C"]), ("C", @["A"])])
  except DepTreeFailure as failure:
    echo "cycle: ", failure.error.vCycle

nbText: """
## Checked against the Rust

The step was checked the way the type checker's other steps were: upstream's tests are
replayed, and both analysers print what they make of each module (the type of every value
and type of the interface, the errors, the warnings), which is then compared byte for byte.
The Rust side is the *oracle* of [What a type knows](../what-a-type-knows/), which runs the
real analyser of Gleam v1.19.2. These numbers are computed while this page is built:
"""

nbCode:
  var rows = @[
    Outcome(outcome: "identical", modules: identical),
    Outcome(outcome: "different", modules: different),
  ]
  var reasons: seq[(string, int)]
  for reason, n in unportedBy: reasons.add (reason, n)
  reasons.sort(proc (a, b: (string, int)): int = cmp(b[1], a[1]))
  for (reason, n) in reasons:
    rows.add Outcome(outcome: "unported: " & firstWords(reason), modules: n)
  let t = tabella(rows, rownameCol = "outcome"):
    tabHeader "Upstream's module tests", "the Nim analyser against the Rust one"
    fmtInteger()
    tabSourceNote "Unported: the module uses something a later step ports; all of it is in the step on patterns, case and constants."
    optCssTheme()
  nbTable t

nbText: """
The first full run was not this clean: 24 modules differed, all 24 for one reason, in the
warnings of `todo`. A warning carries the
names in scope (to print types the way the module would write them), and two of those tables
are, upstream, a `BiMap` from the bimap crate, which prints its entries as `key <> value`
where a map prints `key: value`. The port had them as plain tables.
"""

nbNote("""
The first fix was a hook, `rustDebugHook` for `Names`, the way the port prints other types
that do not follow its conventions. It passed alone and failed in the full test suite: Nim
compiles a generic procedure once per type, and which hooks it can see is decided where it is
first used. One test module printed a `Names` before any module that sees the hook, and from
then on every `Names` printed the old way. The fix that holds is a type: `BiMap` in
`bimap.nim`, a small table that the Debug printer and the Debug reader know by name. Lesson
for the port: a hook is only safe for a type whose every printer imports it.
""", nkNim, "A Debug trap")

nbText: """
## What is still missing

- **Constants.** A module constant is typed by `infer_const` (`type_/constant.rs`), which the
  step on patterns is porting along with the guards of `case`. Until it lands, a module with a
  constant stops with a note, and that is """ & $unportedBy.getOrDefault(
    "module constants are typed in step infer-patterns (type_/constant.rs)") & """ of the
  unported modules.
- **Package configuration.** The analyser reads three things from `gleam.toml` (the package's
  name, its Gleam version range and its internal modules). `config.rs` is not ported yet, so
  the analyser takes a small `AnalysedPackage` with just those, to be replaced by the real
  `PackageConfig`.
- **Other modules.** The tests analyse each module alone, with only the prelude to import, as
  upstream's tests do. Analysing a package, where modules import each other in the order of
  their own dependencies, is the package compiler's job, the next step of that thread.

## What this changes for the port

- New, ported whole: `src/gleam_in_nim/analyse.nim` (from `analyse.rs`),
  `analyse/imports.nim`, `call_graph.nim` (with petgraph's `tarjan_scc`) and `dep_tree.nim`
  (with petgraph's `toposort`). `Inferred` and `TargetSupport` move to a leaf module,
  `analyse/inferred.nim`, as [decision 0014](../../decisions/#0014-a-cycle-of-rust-modules-is-broken-by-moving-what-it-shares-into-a-leaf-module) says for a circle of
  Rust modules. `Outcome` joins `build.nim`, `TypedModule` joins
  `typ/module_interface.nim`, and `bimap.nim` stands in for the bimap crate.
- Tests: `tests/test_call_graph.nim` replays upstream's 52 call graph tests,
  `tests/test_dep_tree.nim` the tests of `dep_tree.rs`, and `tests/test_infer.nim` has a
  second suite for upstream's module tests (`stillUnportedModules`, """ & $unported & """
  now). `tools/inferdump.nim` has a `modules` mode that prints what the oracle prints.
- The roadmap steps *Inference: custom types and records* and *Module analysis* are
  **done**. The step on patterns wires `infer_const` into the analyser when it lands; the
  package compiler, next, calls the analyser for each module of a package.

## Sources

- [`analyse.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/analyse.rs),
  [`analyse/imports.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/analyse/imports.rs),
  [`call_graph.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/call_graph.rs)
  and its tests
  [`into_dependency_order_tests.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/call_graph/into_dependency_order_tests.rs),
  and [`dep_tree.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/dep_tree.rs),
  Gleam v1.19.2.
- [petgraph](https://github.com/petgraph/petgraph) 0.8.3, `src/algo/tarjan_scc.rs` and
  `toposort` in `src/algo/mod.rs` (MIT or Apache-2.0).
- Robert Tarjan, *Depth-first search and linear graph algorithms*, SIAM Journal on Computing,
  1972; David J. Pearce, *A space-efficient algorithm for finding strongly connected
  components*, Information Processing Letters, 2016. Neither paper was read for this post;
  they are the references petgraph gives.
- The module tests are upstream's own, gathered in `tests/golden/infer/modules.txt` with
  what the Rust analyser printed for them in `modules.expected`.
"""

nbSave
