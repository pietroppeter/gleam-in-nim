## devlog: 2 Dec 2026 P | Inferring expressions | The type checker proper begins: literals, variables, functions, calls, let, blocks, operators, tuples and lists get their types, and their errors, exactly as the Rust gives them.
## kind: port
import std/[os, strutils, tables]
import nimib
import tabelline, tabelline/nimib
import ../blocks
import gleam_in_nim/[ast, parse]
import gleam_in_nim/typ
import gleam_in_nim/typ/[error, pretty]
import ../../tools/inferdump

nbInit
nb.usePost()

const here = currentSourcePath().parentDir
const data = here / "data" / "inferring_expressions"

type Run = object
  sources: string
  total, identical, different, unported: int

proc readRun(file, name: string): (Run, CountTable[string]) =
  ## A summary of tools/infercompare.nim: `unported N: step` lines, then
  ## `identical I, different D, unported U of T sources`.
  var steps = initCountTable[string]()
  var run = Run(sources: name)
  for line in readFile(data / file).splitLines:
    if line.startsWith("unported "):
      let colon = line.find(':')
      steps.inc line[colon + 2 .. ^1], parseInt(line[9 ..< colon])
    elif line.startsWith("identical "):
      let words = line.replace(",", "").splitWhitespace
      run.identical = parseInt(words[1])
      run.different = parseInt(words[3])
      run.unported = parseInt(words[5])
      run.total = parseInt(words[7])
  (run, steps)

let (golden, goldenSteps) = readRun("golden.out.txt", "upstream's tests")
let (generated, _) = readRun("gen.out.txt", "random statements")
let (mutated, _) = readRun("mutate.out.txt", "real files, a little broken")
let sourceCount = golden.total + generated.total + mutated.total
let typedCount = golden.identical + generated.identical + mutated.identical

proc thousands(n: int): string = insertSep($n, ',')

nbText: """
## The short version

- The type checker now **checks something**. Given a few statements of Gleam, the port works
  out the type of every expression in them, builds the typed tree, and reports the errors it
  finds, for the core of the language: literals, variables, anonymous functions, calls,
  `let` and `let assert`, blocks, binary operators, tuples and lists, `todo`, `panic` and
  `echo`.
- It is a translation of upstream's `type_/expression.rs` (5,219 lines of Rust), with
  `pattern.rs` for the left side of a `let` and `fields.rs` for labelled arguments: about
  2,900 lines of Nim. The parts that belong to later steps (`case`, bit arrays, `use`, pipes,
  records) stop with a note that says which step will port them.
- The Rust type checker and the Nim one were given the same **""" & thousands(sourceCount) &
  """ sources**: upstream's own tests, random statements and pieces of real programs. On the
  """ & thousands(typedCount) & """ that stay inside this step, the two print the same typed
  tree and the same errors, **byte for byte, with no difference**. The roadmap step
  *Inference: the expression core* is done.

## Where we are

[What a type checker is](../what-a-type-checker-is/) built a small one from scratch: unknown
types are holes, every expression adds an equation between types, and **unify** solves the
equations as they come. Then the port built the pieces Gleam's checker stands on:
[the types](../what-a-type-knows/), [unification and the environment](../types-meet/), and
[the typed tree](../the-typed-tree/), the tree in which every expression carries its type.

This step is the walk itself. The type checker takes the syntax tree the
[parser](../the-parser/) gives, visits every expression, asks the environment what each name
means, unifies where the language says two types must agree, and builds the typed tree as it
goes. Here it is on a few sources: each line under a source is the type of one statement,
then come the errors, by kind.
"""

nbCode:
  proc check(source: string) =
    let (typed, errors) = compileStatementSequence(parseStatementSequence(source).value)
    var printer = initPrinter()
    echo source.replace("\n", "; ")
    for statement in typed:
      echo "  ", printer.prettyPrint(statement.typ, 0)
    for error in errors:
      echo "  error: ", ($error.kind)[2 .. ^1]

  check "[1, 2]"
  check "#(1, \"a\").1"
  check "fn(x) { x }"
  check "fn(a, b) { a + b }"
  check "fn(f) { f(1) }"
  check "{ let x = 1 x == 1 }"

nbText: """
`fn(x) { x }` is the identity: it gives back what it gets, whatever that is, so its type has
a variable, `fn(a) -> a`. In `fn(a, b) { a + b }` nothing says what `a` is until `+`, which in
Gleam is for `Int` only (`+.` is for floats), so both arguments become `Int`. And
`fn(f) { f(1) }` learns two things from one call: `f` is a function, and it takes an `Int`.
What it gives back is never used, so it stays a variable, and the whole function gives back
whatever `f` does.

`compileStatementSequence` is upstream's test helper, translated: it builds the prelude and an
environment for a module called `themodule` of a package called `thepackage`, and types the
statements as one function body. Every `assert_infer!` test upstream goes through it.

## A list, line by line

The translation follows the Rust closely, function for function, so that a later reader can
put them side by side. This is how a list gets its type upstream:
"""

nbText: """
```rust
fn infer_list(&mut self, elements: Vec<UntypedExpr>, tail: Option<Box<UntypedExpr>>,
              location: SrcSpan) -> TypedExpr {
    let type_ = self.new_unbound_var();
    // Type check each elements
    let mut inferred_elements = Vec::with_capacity(elements.len());
    for element in elements {
        let element = self.infer(element);
        if let Err(error) = unify(type_.clone(), element.type_()) {
            self.problems.error(convert_unify_error(
                error.list_element_mismatch(),
                element.location(),
            ));
        }
        inferred_elements.push(element);
    }
    // ... then the same for the `..tail`, which must be a list of the same type
```

A hole for the type of the elements, then one equation per element: *this element's type is
the hole*. The first `Int` fills the hole; every element after it must agree. In Nim:

```nim
proc inferList(self: var ExprTyper, elements: seq[UntypedExpr],
               tail: Option[ref UntypedExpr], location: SrcSpan): TypedExpr =
  let elementType = self.newUnboundVar()
  # Type check each elements
  var inferredElements = newSeqOfCap[TypedExpr](elements.len)
  for element in elements:
    let element = self.infer(element)
    let error = unify(elementType, element.typ)
    if error.isSome:
      self.problems[].error(convertUnifyError(error.get.listElementMismatch, element.location))
    inferredElements.add element
```

Note what happens on a mismatch: the error is **recorded**, and the loop goes on. That is the
subject of the next section.
"""

nbText: """
## An error does not stop the checker

A compiler that stops at the first error makes you fix one mistake per build. Gleam's type
checker keeps going: it records the error, puts an *invalid* expression in the typed tree where
the bad one was, gives it a fresh hole for a type so the code around it can still be checked,
and carries on. One source can give many errors, and each is where it should be:
"""

nbCode:
  check "[1, \"a\", 2.0]"
  check "let x = 1 + \"a\"\nlet y = x <> 2"
  check "nope(1)"

nbText: """
In the second source, `1 + "a"` is wrong, but `+` still gives an `Int`, so `x` is an `Int`;
then `x <> 2` is wrong twice, because `<>` joins strings and neither side is one.

In the Rust this is done with `Result`. Most functions return `Result<TypedExpr, Error>` and
pass an error up with `?`; a few places catch it, record it, and return an invalid expression
instead. The main one is `infer`, which every child expression goes through:

```rust
pub fn infer(&mut self, expression: UntypedExpr) -> TypedExpr {
    let location = expression.location();
    match self.infer_or_error(expression) {
        Ok(result) => result,
        Err(error) => {
            // ...
            self.problems.error(error);
            self.error_expr_with_information(location, information)
        }
    }
}
```
"""

nbNote("""
Nim has no `?`. Writing every `Result` out by hand would hide the logic under `if isErr:
return` lines, so the port raises an exception where upstream returns `Err` (a `TypeFailure`
that carries the `Error`), lets it pass through where upstream writes `?`, and catches it
where upstream matches on the result. `infer` above becomes a `try`, and `infer_or_error`
keeps its name and its body.

One place needs care: a new scope. Upstream opens a scope for a block or a function, runs the
body, and closes the scope whether the body failed or not. In the port a template,
`inNewScope`, does the same with `try` and `except`: if the body raises, it closes the scope
as failed and raises again. The two agreed on this with the thread that ported the
environment, so the environment's own functions raise the same way.
""", nkNim, "Result becomes an exception")

nbText: """
## A `let` is not generic

[What a type checker is](../what-a-type-checker-is/) showed *generalisation*: after a function
is checked, the holes that are left become type parameters, so `id` can be used on an `Int`
and on a `String`. Gleam generalises the functions of a module, but **not** a function stored
in a local variable. The first call decides:
"""

nbCode:
  check "let id = fn(x) { x }\nid(1)\nid(\"a\")"

nbText: """
The first line prints `fn(Int) -> Int` because the type is printed after the whole source is
checked, and by then `id(1)` has filled the hole. The Rust checker gives the same error, on the
same span. This is a choice of the language, not a shortcut of the port: local functions stay
simple, and a function meant to be generic is written at the top of the module.

## Labels, names and patterns

Three smaller files came with this step, because the expressions need them:

- **`fields.rs`**, labelled arguments. A call may name its arguments in any order
  (`wibble(b: 2, a: 1)`), and the checker reorders them to the order of the definition before
  it unifies anything, with an error for a label that does not exist, is given twice, or comes
  before an unlabelled argument.
- **`analyse/name.rs`**, in part: Gleam checks that a variable is `snake_case` and a type is
  `PascalCase`. Upstream uses regular expressions; the port uses loops that accept the same
  names, since the compiler's only dependency is `bigints`.
- **`pattern.rs`**, the left side of `let`: `let #(a, b) = pair` or `let assert [first, ..] =
  list` binds names while it unifies the pattern with the value. This step ports the patterns
  of the core (names, discards, literals, `as`, string prefixes, lists and tuples), and the
  `let assert` check that asks the [case checker](../checking-a-case/) which values a pattern
  misses. Constructor and bit array patterns come with `case`, in the next step.

## How it was checked

The judge is the same as for the parser: a small Rust program, in
`tests/differential/analyse`, that links upstream's own type checker and prints what it makes
of each source with Rust's `{:#?}`, the whole typed tree with every type and location, or every
error with every field. `tools/inferdump.nim` prints the port's typed tree in the same format,
and the two outputs are compared byte for byte. Three sets of sources went through both:
"""

nbCode:
  let runs = @[golden, generated, mutated]
  let t = tabella(runs, rownameCol = "sources"):
    tabHeader "The Nim type checker against the Rust one", "sources by outcome"
    fmtInteger()
    tabSourceNote "Unported: the source reaches a part of the language that a later step ports, and the Nim checker stops with a note saying which."
    optCssTheme()
  nbTable t

nbText: """
- **Upstream's tests**: the sources of every `assert_infer!` and `assert_error!` of
  `type_/tests` that type a few statements, harvested from the Rust test files. Their outputs
  are in `tests/golden/infer`, so CI replays them without cargo; the test fails if a source
  differs or if the number of unported ones grows.
- **Random statements**, from the generator that tested the parser, and **pieces of real
  Gleam files** (from upstream's repository), cut and a little broken, so most of them have
  type errors. Errors are where a translation goes wrong most quietly, so these count.

The unported sources of upstream's tests say what the next steps will need:
"""

nbCode:
  var steps = goldenSteps
  steps.sort()  # the most frequent first
  for step, count in steps:
    echo align($count, 3), "  ", step

nbText: """
Two things found on the way, both in the port, both fixed before this post: a type variable
printed without the `RefCell { value: ... }` that Rust's `{:#?}` writes around it, and an
argument printed as `TypedArg` where Rust prints `Arg` (an alias in Nim, a generic in Rust).
The Rust checker, for its part, panicked on one random source during the work, a string
prefix pattern with an escape in it, inside the case checker. The oracle now catches a panic
and prints it, so such a source shows up as a difference instead of ending the run.

## What this changes for the port

- New in `src/gleam_in_nim/typ/`: `expression.nim` (the expression typer),
  `pattern.nim` (the pattern typer), and all of `fields.nim` (labelled arguments); the
  `FieldMap` type moved to `fields_in_tree.nim`, included by `ast.nim` like the other types of
  the tree. `FunctionDefinition` moved to `expression_in_tree.nim`, since both typers use it.
- The tools: `tools/inferdump.nim` (the port's side of the comparison),
  `tools/infercompare.nim`, and `tools/infercheck.sh compare | gen | mutate`. The test
  `tests/test_infer.nim` replays the goldens in CI.
- The roadmap step *Inference: the expression core* is **done**. The next ones type `case`
  and the other patterns, custom types and records, and the rest (`use`, pipes); each
  lowers the count of unported sources, and the test makes sure it never grows.

## Sources

- [`type_/expression.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/expression.rs),
  [`type_/pattern.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/pattern.rs),
  [`type_/fields.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/fields.rs),
  [`analyse/name.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/analyse/name.rs)
  and the test helpers of
  [`type_/tests.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/tests.rs),
  Gleam v1.19.2.
- The numbers above are in `docs/devlog/data/inferring_expressions/`, with the script that
  regenerates them.
"""

nbSave
