## devlog: 2 Dec 2026 O | When two types meet | The second part of the type checker's foundations: unification, where the checker learns what its holes are; the environment, where names live; the hydrator, which turns an annotation into a type; and three tests that ask the Rust and the Nim the same questions.
## kind: port
import std/[options, os, strutils, tables]
import nimib
import ../blocks
import gleam_in_nim/[analyse, ast, build, src_span, typ, uid]
import gleam_in_nim/error/edit_distance
import gleam_in_nim/typ/[environment, error, hydrator, prelude, pretty]

nbInit
nb.usePost()

const here = currentSourcePath().parentDir
const data = here / "data" / "types_meet"
let typecheck = readFile(data / "typecheck.out.txt").strip
let refs = readFile(data / "refs.out.txt").strip
let edit = readFile(data / "edit.out.txt").strip

proc thousands(n: int): string = insertSep($n, ',')

proc numbers(line: string): seq[int] =
  for word in line.replace(",", " ").splitWhitespace:
    if word.allCharsInSet(Digits): result.add parseInt(word)
let
  unifyCases = numbers(typecheck)[0]
  unifyAnswers = numbers(typecheck)[1]
  refScripts = numbers(refs)[0]
  refLines = numbers(refs)[1]
  editCases = numbers(edit)[0]

nbText: """
## The short version

- [What a type knows](../what-a-type-knows/) ported the types. This part ports what the type
  checker **does** with them, short of checking a program: it **unifies** two types (says they
  must be the same, and fills in what was not known), keeps the **environment** (which names
  mean what, here), and **hydrates** annotations (`fn(a) -> List(a)` written in the source
  becomes a type). Also the **prelude**, the module of `Int` and `Result` that every module
  sees, and the **reference tracker**, which records who uses what.
- Upstream tests these through the whole checker. So again a small Rust program links
  upstream's own code and answers random questions beside the port:
  **""" & thousands(unifyCases) & """ pairs of types unified, """ & thousands(refScripts) &
  """ scripts of the reference tracker, """ & thousands(editCases) & """ edit distances: all
  identical.** The printer's 15 upstream tests pass.
- The roadmap step *Types, prelude and unification* is **done**: its tests of unification and
  printing pass, and the next stage, inference, is already being written against this
  environment by another thread.

## Unification, or how a hole is filled

When the checker reads `[1, 2]`, it starts with "a list of *something*": `List(?)`, where `?`
is an unbound type variable, a hole. Then it reads `1`, an `Int`, and says: the elements of
this list and `Int` must be the same type. That *must be the same* is **unification**. It walks
both types side by side; where one has a hole and the other a type, the hole becomes a link to
the type, and everyone who holds the hole sees it.
"""

nbCode:
  let hole = unboundVar(1)
  let list = listType(hole)
  echo unify(list, listType(intType())).isNone  # they can be the same...
  var printer = initPrinter()
  echo printer.prettyPrint(list, 0)              # ...and now we know what the list holds

nbText: """
When the two cannot be the same, unification says why, and the checker turns that into the
error the programmer reads (*Expected type `Int`, found type `String`*):
"""

nbCode:
  let mismatch = unify(listType(intType()), listType(stringType()))
  echo mismatch.get.kind

nbText: """
One more refusal is worth a look. Can a hole `a` be a `List(a)`? Only if `a` is a list of lists
of lists, forever: an infinite type. Before linking a hole, unification looks inside the other
type for the same hole (the *occurs check*), and says no:
"""

nbCode:
  let a = unboundVar(2)
  echo unify(a, listType(a)).get.kind

nbText: """
That is the whole idea; [`unify`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/environment.rs)
is about 150 lines of Rust. The rest is care: a generic variable (the `a` of a function's
signature) is never filled in by unification, and the error says which side was *expected*.

## A borrowed cell

One detail took longer than the rest together. The type variables are Rust `RefCell`s: a box
that checks, while the program runs, that nobody writes into it while somebody reads it. When
unification follows a link on its right-hand side, it holds that cell *borrowed* until it
returns. Later, it tries to shorten a chain of links (`a → b → Int` becomes `a → Int`) by
writing into a cell, with `try_borrow_mut`: *if I may*. If the cell is the one still
borrowed, the answer is no, and upstream quietly leaves the chain long.
"""

nbNote("""
Nim has no `RefCell`: a `ref` can always be written. The port keeps a list of the cells
upstream would hold borrowed, and skips the shortening when the cell is in it. Without the
list, the Nim would make *tidier* types than the Rust: taking the list out makes the test below
fail, and the random cases found the pair of types where it shows. It is kept, as a recorded case, in `tests/golden/types/chosen.txt`.
""", nkNim, "No RefCell")

nbText: """
## The environment: where names live

To check `list.map(xs, f)`, the checker needs to know what `list`, `map`, `xs` and `f` mean
at this point of this module. That is the **environment**: the types and values of the module,
the modules it imports and under which names, the local variables in nested scopes, which
names were used (to warn about the unused ones), and a counter that gives every new type
variable its number.

Every module starts with the **prelude** in scope. It is not parsed from a file: upstream
builds it in code, and so does the port.
"""

nbCode:
  let ids = newUniqueIdGenerator()
  let gleamPrelude = buildPrelude(ids)
  var preludeTypes: seq[string]
  for name in gleamPrelude.types.keys: preludeTypes.add name
  var preludeValues: seq[string]
  for name in gleamPrelude.values.keys: preludeValues.add name
  echo preludeTypes.len, " types, ", preludeValues.len, " values: ", preludeValues

nbText: """
When a name is not found, Gleam suggests one. For a module (`import lsit`) it measures how
far the name is from every module it could import, with the *edit distance*: how many letters
must be added, removed, changed or swapped. Upstream copied the function from the Rust
compiler, and so the port has it too:
"""

nbCode:
  echo editDistance("lsit", "list", 2)      # one swap
  echo editDistance("strng", "string", 2)   # one letter added
  echo editDistance("wibble", "list", 2)    # too far: no suggestion

nbText: """
## The hydrator: from annotation to type

The parser reads `fn(element) -> List(element)` as a tree of names. The **hydrator** makes it
a type: it looks every name up in the environment, checks that `List` gets one argument (and
that `Int()` is not called like a function), gives the type variable `element` a number, and
uses the same variable the second time the name appears.
"""

nbCode:
  proc named(name: string, arguments: seq[TypeAst] = @[]): TypeAst =
    TypeAst(kind: tyConstructor, vConstructor: TypeAstConstructor(
      name: TypeAstConstructorName(kind: tnUnqualified,
        vUnqualified: TypeAstConstructorNameUnqualified(name: name)),
      arguments: arguments))
  proc variable(name: string): TypeAst =
    TypeAst(kind: tyVar, vVar: TypeAstVar(name: name))

  # fn(element) -> List(element)
  let annotation = TypeAst(kind: tyFn, vFn: TypeAstFn(
    arguments: @[variable("element")],
    returns: box(named("List", @[variable("element")]))))

  var modules: Table[string, ModuleInterface]
  modules[PRELUDE_MODULE_NAME] = gleamPrelude
  let env = newEnvironment(EnvironmentArguments(
    ids: ids, currentModule: "example", target: tgErlang,
    importableModules: modules, targetSupport: tsEnforced, currentOrigin: orSrc))
  var problems = initProblems()
  let hydrated = newHydrator().typeFromAst(annotation, env, problems)
  var names = newPrinter(env.names)
  echo names.printType(hydrated)

nbText: """
The printer here is the second one of `printer.rs`, the one error messages use: it prints a
type with the names it has *in this module*, so an imported `option.Option` prints as
`Option` if it was imported unqualified, and a variable keeps the name the programmer gave it.
Its 15 tests come from upstream and pass.

## The reference tracker

The last piece records, while the checker works, every place a type or value is used: a graph
whose nodes are the module's definitions and whose edges are *uses*. The compiler asks it which
private definitions nobody reaches (the warning *Unused private function*), and the language
server asks it for *find references* and *rename*. It is a small graph, but upstream keeps two
maps in step (a bidirectional map) and the order in which it overwrites them is visible in the
answers: a port that overwrites in the other order fails the test below.

## The tests

Upstream tests all of this through the type checker, which the port does not have yet. So the
differential program of part one, `tests/differential/types`, grew two modes, and the port's
`tools/typecheck.sh` runs them:

- `fuzz`: random pairs of types, with shared variables and links, and the 36 questions of
  part one, now including `unify` and what both types look like after it.
- `refs`: random scripts of calls to the reference tracker (enter a definition, register a
  use, leave it), then every question it answers.
- `edit`: random pairs of short names, close to each other, with letters from a few alphabets.

```
""" & typecheck & "\n" & refs & "\n" & edit & """
```

That is """ & thousands(unifyAnswers) & """ answers about types and """ & thousands(refLines) &
""" lines of reference tracker output, identical. As in part one, a line of each was broken by
hand to see the tests fail, and they did. CI replays 300 recorded cases of each, so it needs
no cargo.

The environment and the hydrator have no test of their own upstream: they are tested by every
program the checker checks. The port has a few hand-written cases (an unknown type, a wrong
number of arguments, a hole where none is allowed, a badly named type variable); the real
test is the next step's, which checks upstream's programs.

## What this changes for the port

- New in `src/gleam_in_nim/`: `typ/environment.nim` (unify and the environment),
  `typ/hydrator.nim`, `typ/prelude.nim`, `typ/module_interface.nim`, `typ/type_printer.nim`,
  `reference.nim` and `reference_tracker.nim`, `uid.nim`, and `error/edit_distance.nim`.
- `ModuleInterface` lives in a module of its own: the type errors import the exhaustiveness
  checker, which imports the types, so the types cannot import the errors. Where upstream
  returns `Err` in the checker, the port raises an exception (`TypeFailure`, agreed with the
  inference thread), and catches it where upstream matches on the error.
- The roadmap step *Types, prelude and unification* is done. Inference, the next step, is in
  progress in another thread and already compiles against this environment.

## Sources

- [`type_/environment.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/environment.rs),
  [`type_/hydrator.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/hydrator.rs),
  [`type_/prelude.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/prelude.rs),
  [`type_/printer.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/printer.rs),
  [`reference.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/reference.rs),
  [`uid.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/uid.rs) and
  `edit_distance` in [`error.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/error.rs),
  Gleam v1.19.2.
- [`RefCell`](https://doc.rust-lang.org/std/cell/struct.RefCell.html), in Rust's standard
  library.
- The edit distance upstream copied:
  [`rustc_span/src/edit_distance.rs`](https://github.com/rust-lang/rust/blob/03994e498df79aa1f97f7bbcfd52d57c8e865049/compiler/rustc_span/src/edit_distance.rs).
"""

nbSave
