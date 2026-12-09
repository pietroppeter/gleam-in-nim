## devlog: 9 Dec 2026 G | A faster type checker | A fifth of the type checker's time on the corpus's largest package went into suggestions for an error that nobody reads; most of the rest of what could go went into copies, one kind of them new. The port now builds that error only when it shows it, reads the tree in place, and shares the types that do not change: typing a function costs about two thirds of what it did, with every output the same.
## kind: port
import std/[json, math, os, strutils]
import nimib
import tabelline, tabelline/nimib
import gleam_in_nim/rust_enum
import ../blocks

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "a_faster_type_checker"
const perfData = currentSourcePath().parentDir.parentDir / "data" / "perf.json"

# steps.json: callgrind's instructions on compile-package of alii__arc (and gleam_stdlib),
# one row per change. bench-main.json: tools/bench.sh on main just before this step, in the
# same session as the entry of this step in perf.json.
let steps = parseJson(readFile(data / "steps.json"))
let rows = steps["steps"]
let whole = steps["whole"]
let stdlib = steps["stdlib"]
let before = parseJson(readFile(data / "bench-main.json"))
let after = block:
  var found: JsonNode
  for e in parseJson(readFile(perfData))["entries"]:
    if e["step"].getStr == "perf-typer": found = e
  found

proc billions(x: float): string = formatFloat(x / 1e9, ffDecimal, 1)
proc billions(x: JsonNode): string = billions(x.getFloat)
proc times(a, b: float): string = formatFloat(a / b, ffDecimal, 1)
proc percent(a, b: float): string = $int(round(100 * a / b))
proc secs(x: float): string = formatFloat(x, ffDecimal, 2)
proc typing(i: int): float = rows[i]["typing"].getFloat
let last = rows.len - 1
let projects = block:
  var names: seq[string]
  for k, _ in after["port"]["lsp"]: names.add k
  names

nbText: """
## The short version

- The plan of the phase measured the type checker at about a third of a standard library
  compile. On the corpus's largest package, `alii__arc`, it is more: typing its modules took
  """ & billions(whole["before"]["module"]) & """ of the """ & billions(whole["before"]["total"]) &
  """ billion instructions of a `compile-package`, and the bodies of its functions
  """ & billions(whole["before"]["functions"]) & """ billion.
- A fifth of that (""" & percent(steps["suggestModulesBefore"].getFloat, typing(0)) & """ per
  cent) went into one function, `suggestModules`, which looks for the module you might have
  meant when you write `wibble.wobble` and `wibble` is not one. Every record access asks it,
  because it first tries to read `person.name` as a module access, and throws the answer away
  when `person` is a variable. The port now builds that error only when it shows it.
- Most of what was left that could go was copies of the tree, as in [the language
  server](../a-language-server-that-borrows/). One kind is new: `statements[^1]` copies the
  last statement, with everything under it, where `statements[statements.high]` does not.
- Instantiating a type rebuilt it even when nothing in it changed. It now returns the same
  type, which is never changed once built.
- Typing the functions of `alii__arc` now takes """ & billions(typing(last)) & """ billion
  instructions instead of """ & billions(typing(0)) & """ (""" & times(typing(0), typing(last)) &
  """ times fewer), and the whole compile """ & billions(whole["after"]["total"]) & """ billion
  instead of """ & billions(whole["before"]["total"]) & """. Every output is the same as before:
  the corpus difftest, the public types of every corpus package, the tests.

## Where the time went

`compile-package` of `alii__arc`, its dependencies already compiled, under callgrind:
"""

block:
  type Part = object
    part: string
    billions: string
  let b = whole["before"]
  let parts = @[
    Part(part: "the whole compile", billions: billions(b["total"])),
    Part(part: "typing its modules", billions: billions(b["module"])),
    Part(part: "of which the bodies of functions", billions: billions(b["functions"])),
    Part(part: "of which suggestModules", billions: billions(steps["suggestModulesBefore"]))]
  let t = tabella(parts, rownameCol = "part"):
    tabHeader "Before: compile-package of alii__arc", "billions of instructions, inclusive"
    tabSourceNote "callgrind on a -d:release build with debug information, Erlang target, without the BEAM. The rest of the compile is parsing, the cache files and the Erlang code: other steps of the phase."
    optCssTheme()
  nbTable t

nbText: """
## The error nobody reads

In Gleam `wibble.wobble` is two things. If `wibble` is a variable holding a record, it reads a
field; if `wibble` is an imported module, it names a function or a constant of that module.
The type checker cannot tell from the syntax, so upstream's `infer_field_access` tries both: a
module access first, then the record access, and it uses the module access only when the
record access fails. Trying the module access when `wibble` is not a module builds an error,
and the error carries suggestions:
"""

nbText: """
```rust
.ok_or_else(|| Error::UnknownModule {
    name: module_alias.clone(),
    location: *module_location,
    suggestions: self
        .environment
        .suggest_modules(module_alias, Imported::Value(label.clone())),
})?;
```

`suggest_modules` goes through every module the package could import, asks each whether it
has a public value with that label, and ranks the names by edit distance. That is the right
work for an error message and a lot of work for an error nobody sees: for `person.name` the
record access succeeds, and the error is dropped. Upstream pays for it too; in the port it was
a fifth of typing a function body.

The port now checks first whether `wibble` is an imported module at all. When it is not, it
remembers that, and builds the error (suggestions and all) in the one branch that reports it:
the record access failed too, and no variable called `wibble` hides the module. The error is
the same, and so is the order of everything the type checker records on the way.
"""

nbNote("""
Building the error late is safe because nothing between the two attempts can change its
answer: the record access does not import modules, and the suggestions read only the modules
the package can import and the ones it did.
""", nkNim, "Same error, later")

nbText: """
## Copies, a third kind

[A language server that borrows](../a-language-server-that-borrows/) found two ways a loop or
an argument copies a part of the tree. The type checker had those, and one more: the last
element of a sequence. `xs[^1]` on a `seq` that is not `var` goes to the standard library's
`[]` for an `openArray`, which returns the element by value. The type checker asks for the
last statement of a block to know where the block ends, so `statements[^1].location` copied a
whole statement and the tree under it, at every block.

The fix is two overloads, for a `seq`, in `rust_enum.nim`: a `seq` is more specific than an
`openArray`, so they win, and every module that imports `ast` gets them. One returns a borrow,
`lent`, the other a `var`. On this page they are imported too, so the same expression borrows,
and calling the standard library's version by name copies:
"""

nbCode:
  type Statement = object
    tree: seq[int]
  var copies = 0
  proc `=copy`(a: var Statement, b: Statement) =
    inc copies
    a.tree = b.tree
  proc size(s: Statement): int = s.tree.len
  proc lastSize(statements: seq[Statement]): int = size(statements[^1])
  proc lastSizeSystem(statements: seq[Statement]): int = size(system.`[]`(statements, ^1))

  let block1 = @[Statement(tree: @[1, 2, 3]), Statement(tree: @[4, 5])]
  copies = 0
  discard lastSizeSystem(block1)
  echo "the standard library's xs[^1]: ", copies, " copy"
  copies = 0
  discard lastSize(block1)
  echo "with rust_enum's overload:      ", copies, " copies"

nbText: """
The other copies were of the two kinds already known, in new places:

- `let statement = untyped[i]` in the loop over a block's statements, `let clauses =
  clauses.get` in a `case`, `let arg = arguments[i]` in a call: each named a part of the tree
  and copied it. They are templates now, as the porting guide asks.
- A `use` is typed by turning the rest of the block into a function, and the port handed it the
  rest as a slice, `untyped[i .. ^1]`: a copy of every following statement, at every `use`,
  so a block of `use` lines copied its tail once per line. It now hands over a view
  (`toOpenArray`); upstream hands over the rest of its iterator.
- A value read from the scope was copied whole, then again for its parts; each part is now
  copied once, straight from the scope. A function's field map (its labels) was copied out of
  the constructor to reorder the arguments of each call; it is borrowed now.
- The exhaustiveness checker gathered a clause's patterns and alternatives into a new sequence
  before registering them, and copied each pattern it looked at while simplifying a branch:
  both now read in place. The call graph, which orders a module's functions before typing,
  copied every `case` it walked through.

## Types that do not change

`instantiate` turns the generic variables of a type into fresh ones, each time a function or a
constructor is used: `List(a)` becomes `List(t42)`. Upstream builds a new type at every level,
also where nothing changes: `Int` is rebuilt as `Int`, with its module and its name, at every
use of anything that mentions it. In Rust that costs a few reference counts. In the port it
copied three strings per level.

A type is never changed after it is built; only its variables are, and they are shared, not
copied. So the port's `instantiate` now returns the type it was given when nothing inside it
changed, and the exhaustiveness checker does the same when it specialises a type with no
variables in it. Upstream compares types by their structure, never by identity, so sharing
cannot change an answer.

## One change at a time
"""

block:
  type Row = object
    change, typing: string
  var t: seq[Row]
  for r in rows:
    t.add Row(change: r["change"].getStr, typing: billions(r["typing"]))
  let u = tabella(t, rownameCol = "change"):
    tabHeader "Typing the functions of alii__arc", "billions of instructions"
    colsLabel {"typing": "typing functions"}
    tabSourceNote "callgrind, collecting only inside analyse.inferFunction; each row adds a change to the one above."
    optCssTheme()
  nbTable u

nbText: """
The whole compile, before and after, and the same for the standard library, where typing was a
smaller share to begin with:
"""

block:
  type Row = object
    package, part, before, after: string
  var t: seq[Row]
  for (name, d) in [("alii__arc", whole), ("gleam_stdlib", stdlib)]:
    for (part, key) in [("whole compile", "total"), ("typing modules", "module"),
        ("typing functions", "functions")]:
      t.add Row(package: name, part: part, before: billions(d["before"][key]),
        after: billions(d["after"][key]))
  let u = tabella(t):
    tabHeader "compile-package", "billions of instructions, inclusive"
    tabSourceNote "callgrind, full runs of the same command. Typing a module includes typing its functions, the call graph and the checks of unused values."
    optCssTheme()
  nbTable u

nbText: """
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
    tabSourceNote "compile-package of gleam_stdlib (best of 9) and of every corpus package with goldens (best of 3, summed); language server sessions: open, then hover and definition at 2,000 names, median of 3."
    optCssTheme()
  nbTable u

proc fewer(a, b: float): string = $int(round(100 * (a - b) / a))
nbText: """
The corpus build takes """ & fewer(before["port"]["corpus"].getFloat, after["port"]["corpus"].getFloat) &
  """ per cent less time, and the session of `alii__arc`, which is mostly the compile of the
project when it opens, """ & fewer(before["port"]["lsp"]["alii__arc"].getFloat,
  after["port"]["lsp"]["alii__arc"].getFloat) & """ per cent less. The standard library and the
other two sessions moved by less than a tenth, about as much as gleam's own times moved between
the two runs: their typing was a small share to begin with, and the rest of their time is in the
other steps of the phase.
"""

nbNote("""
Every output is the same. The corpus difftest finds the port's Erlang and JavaScript identical
to the reference's on every package with goldens; `tools/wildtypes.nim` types every package
of the corpus and finds every public type identical to the reference's, as before; the
benchmark's sessions give every answer as the reference
(""" & $after["port"]["lsp_differences"].getInt & """ differ). `tests/all.nim` passes, and so do
upstream's tests on Nim's JavaScript backend. Each change was also checked on its own: the
compile of `alii__arc` wrote the same files after each.
""", nkDone, "Same outputs")

nbText: """
## What is left

In the profile of `alii__arc` after this step, the largest parts outside the type checker are
the cache files: encoding and decoding the interface of each module, and checking the field
names of the format as it goes. They are the step *perf-back-end*, which another thread has.
One finding, passed on to that thread, which had already fixed it on its branch: writing a
module's cache sorts its tables of label references by key, and the keys were compared through
their text (`$`), which built two strings for every comparison.

Inside the type checker the cost is now spread out: unification, the exhaustiveness checker
(which specialises the constructors of a custom type at each split, building new types and
names as upstream does), the scopes copied when a function opens one. Each is a few per cent.
The type checker still raises a Nim exception where upstream returns a `Result`; the profile
shows almost nothing spent raising, so that stays as it is.

## What this changes for the port

- **The module error of a record access** is built only where it is reported
  (`inferFieldAccess`, `unknownModuleError` in `typ/expression.nim`).
- **`xs[^1]` borrows.** `rust_enum.nim` has the two overloads, and `tests/test_no_copies.nim`
  fails if `xs[^1]` on a `seq` copies the element again.
- **`instantiate` and the exhaustiveness checker share types** that come out unchanged.
- **The porting guide** has the new trap, the slice handed to a callee, and when to build an
  error late.
- **The benchmark** has an entry for this step in `docs/data/perf.json`.

## Sources

- The data: [`steps.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/a_faster_type_checker/steps.json),
  [`bench-main.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/a_faster_type_checker/bench-main.json)
  and [`perf.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/data/perf.json).
- Upstream's `infer_field_access`, `infer_module_access` and `Environment::instantiate`:
  `compiler-core/src/type_/expression.rs` and `compiler-core/src/type_/environment.rs` in the
  [Gleam repository](https://github.com/gleam-lang/gleam/tree/v1.19.2/compiler-core/src), v1.19.2.
- The plan and its profile: [The benchmark and the plan](../the-benchmark/).
- Nim's [`lent`](https://nim-lang.org/docs/destructors.html#lent-type) and the
  [`^` operator](https://nim-lang.org/docs/system.html#%5E.t%2Cint) of the standard library.
"""

nbSave
