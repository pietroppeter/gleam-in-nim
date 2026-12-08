## devlog: 8 Dec 2026 A | Pipes and use | The two bits of Gleam syntax that are only sugar: how the type checker turns a pipe into calls and a `use` into a callback, ported from the Rust and checked against it on thousands of sources.
## kind: port
import std/[json, os, strutils, tables]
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
const data = here / "data" / "pipes_and_use"

type Run = object
  sources: string
  total, identical, different, unported: int

proc readRun(file, name: string): Run =
  ## The summary line of tools/infercompare.nim:
  ## `identical I, different D, unported U of T sources`.
  result = Run(sources: name)
  for line in readFile(data / file).splitLines:
    if line.startsWith("identical "):
      let words = line.replace(",", "").splitWhitespace
      result.identical = parseInt(words[1])
      result.different = parseInt(words[3])
      result.unported = parseInt(words[5])
      result.total = parseInt(words[7])

let runs = @[
  readRun("golden.out.txt", "upstream's tests"),
  readRun("cases.out.txt", "pipes and use, by hand"),
  readRun("gen.out.txt", "random statements"),
  readRun("mutate.out.txt", "real files, a little broken"),
]
var sourceCount, typedCount, differentCount = 0
for run in runs:
  sourceCount += run.total
  typedCount += run.identical
  differentCount += run.different
let sugar = parseJson(readFile(data / "sugar.json"))

proc thousands(n: int): string = insertSep($n, ',')

nbText: """
## The short version

- Gleam has two pieces of syntax that add nothing the language could not already say:
  the **pipe** `a |> f(b)`, and **`use`**. The type checker does not type them as they are
  written. It rewrites them into plain calls and functions first, and types those.
- This step ports that rewriting: all of upstream's `type_/pipe.rs` (the pipe typer, about
  500 lines of Rust) and the `use` part of `type_/expression.rs`. With it, every kind of
  expression is ported except what the step on `case` and patterns is porting now.
- The Rust and the Nim type checkers were given the same **""" & thousands(sourceCount) &
  """ sources**. On the """ & thousands(typedCount) & """ that do not need `case` or bit arrays,
  they print the same typed tree, the same errors and the same types, **with """ &
  (if differentCount == 0: "no difference" else: $differentCount & " differences") & """**.
  Of those sources, """ & $sugar["pipes"].getInt & """ have a pipe and """ &
  $sugar["uses"].getInt & """ a `use`.

## Where we are

The step before this one, [Inferring expressions](../inferring-expressions/), ported the walk
of the type checker over the expressions of a function: literals, variables, functions,
calls, `let`, blocks, operators, tuples and lists. It left a few kinds of expression for
later, each stopping with a note that says which step ports it. Two of those notes were
*pipelines* and *use*, and they are this step.

What they have in common is that they are **sugar**: a nicer way to write something the
language already has. A compiler can deal with sugar in two places. It can *desugar* early,
rewriting the syntax tree before anything else looks at it, or it can keep the sugar in the
tree and translate it later. Gleam does something in between: the parser keeps the pipe and
the `use` as they were written (so the formatter can print them back), and the type checker
rewrites them while it types them. The typed tree it builds keeps a trace of the sugar, so
the code generators can still write a pipe as a pipe where that reads better.

## A pipe is a call, in one of four ways

`a |> f` means *call `f` with `a`*. But what goes on the right of a pipe is not always a bare
function name, and the type checker has to decide which call the programmer meant. It looks
at the step and picks one of four rewrites. Here is the port deciding, on a few sources; each
line shows the type of the result and, for each step of the pipe, the rewrite it chose:
"""

nbCode:
  proc show(source: string) =
    let parsed = parseStatementSequence(source)
    let (typed, errors, warnings) = compileStatementSequenceWithWarnings(parsed.value)
    var printer = initPrinter()
    echo source.replace("\n", "; ")
    let last = typed[^1]
    echo "  type: ", printer.prettyPrint(last.typ, 0)
    if last.kind == stExpression and last.vExpression.kind == tePipeline:
      var steps: seq[string]
      for (_, kind) in last.vExpression.vPipeline.assignments:
        steps.add ($kind.kind)[2 .. ^1]
      steps.add ($last.vExpression.vPipeline.finallyKind.kind)[2 .. ^1]
      echo "  steps: ", steps.join(", ")
    for error in errors:
      var line = "  error: " & ($error.kind)[2 .. ^1]
      if error.kind == erCouldNotUnify and error.vCouldNotUnify.situation.isSome:
        line.add ", situation: " & ($error.vCouldNotUnify.situation.get.kind)[3 .. ^1]
      echo line
    for warning in warnings:
      echo "  warning: ", ($warning.kind)[2 .. ^1]

  show "let add = fn(a, b) { a + b }\n1 |> add(2)"
  show "let add = fn(a, b) { a + b }\n1 |> add(2, _)"
  show "let double = fn(x) { x * 2 }\n1 |> double |> fn(x) { x + 1 }"
  show "\"a\" |> echo |> echo as \"twice\""

nbText: """
- **FirstArgument**: `1 |> add(2)` becomes `add(1, 2)`. This is the common case, and the
  reason pipes read well: the value being worked on goes first.
- **Hole**: `add(2, _)` is a function capture, a function with one hole, and the pipe fills
  the hole: `add(2, 1)`.
- **FunctionCall**: a bare function, or an anonymous one, is simply called with the value:
  `double(1)`.
- **Echo**: `echo` on its own in a pipe prints the value and passes it on unchanged, so its
  type is the type of what came before it.

Under the hood the pipe becomes a sequence of assignments to a hidden variable called
`_pipe`: each step is typed with `_pipe` standing for the value so far, and its result becomes
the next `_pipe`. A name that starts with an underscore is a discard in Gleam, so no program
can mention `_pipe` (the parser refuses it), and the type checker also puts the scope back as
it was when the pipe ends, so the variable never outlives it.

There is a fifth case, and it is a warning. If `add(2)` *already* returns a function that
takes one argument, should `1 |> add(2)` mean `add(1, 2)` or `add(2)(1)`? Gleam reads it as
the second, so the same pipe can mean two different calls depending on the type of `add`. That
reading is deprecated: the checker warns, and suggests writing `1 |> add(2)()` instead:
"""

nbCode:
  show "let add = fn(a) { fn(b) { a + b } }\n1 |> add(2)"
  show "let add = fn(a, b) { a + b }\n1 |> add(_, 2)"

nbText: """
The second warning is a small kindness: `add(_, 2)` in a pipe is exactly what `add(2)` already
does, so the hole is redundant.

## When the pipe does not fit

A pipe that does not type is a common mistake, and the error has to point at the right thing.
When `a |> f` fails, the checker looks at *why*: if `f` is a function whose first argument
does not match the value coming down the pipe, the error says so in the words of a pipe
(*this function does not accept the piped value*), instead of the generic *expected this
type, got that one*:
"""

nbCode:
  show "let add = fn(a, b) { a + b }\n\"a\" |> add(2)"
  show "let shout = fn(s) { s <> \"!\" }\n1 |> shout"
  show "1 |> 2"

nbText: """
All three are `CouldNotUnify`, the error of two types that should be equal and are not. Only
the second carries the *situation* `PipeTypeMismatch`, which the [type error
messages](../type-error-messages/) use to pick their wording: there `shout` is a function of
one argument, a `String`, and the pipe gives it an `Int`. In the first, `add(2)` is checked
as the call `add("a", 2)`, so the error is an ordinary argument mismatch; in the third, `2` is
not a function at all. That is the one subtle piece of
`pipe.rs`, a function called `check_if_pipe_type_mismatch`, and the port follows it to the
letter: it only looks at function types *as they are*, without following a type variable
that has since been linked to a function, because the Rust does not.

## `use` is a callback, turned inside out

`use` is the other sugar, and a more unusual one. In Gleam, many functions take a callback:
`result.try(value, fn(x) { ... })` runs the callback only if `value` is `Ok`. Chaining a few
of those nests the code deeper and deeper. `use` flattens it: everything **after** a `use`
line, to the end of the block, becomes the body of the callback.

```gleam
use x <- result.try(parse(input))
use y <- result.try(check(x))
Ok(x + y)

// is, for the type checker:
result.try(parse(input), fn(x) {
  result.try(check(x), fn(y) {
    Ok(x + y)
  })
})
```

The type checker does exactly this rewrite, then types the call. So `use` has no typing rule
of its own: whatever the call allows, `use` allows. Here is the port on a few sources, with a
local function standing in for `result.try`:
"""

nbCode:
  show "let try = fn(g) { g(1) }\nuse x <- try\nx + 1"
  show "let pair = fn(g) { g(#(1, \"a\")) }\nuse #(n, s) <- pair\ns"
  show "let both = fn(g) { g(1, 2) }\nuse a, b <- both\na + b"
  show "let try = fn(g) { g(1) }\nuse x <- try"

nbText: """
Three details are worth seeing:

- A `use` with a **pattern** on the left, like `#(n, s)`, cannot be a function argument
  directly (Gleam's function arguments are names, not patterns). So the callback gets an
  argument with a generated name, `_use0`, and its body starts with `let #(n, s) = _use0`.
  The typed tree then puts the typed patterns back on the `use`, so the language server can
  show them where they were written.
- A `use` with **nothing after it** has no body for its callback. The checker gives it a
  body, a `todo`, and warns: the last source above. Its type is a fresh variable, the type of
  `todo`.
- When the call does not fit, the errors talk about `use`, not about a callback the
  programmer never wrote:
"""

nbCode:
  show "let try = fn(g) { g(1) }\nuse x, y <- try\nx"
  show "let try = fn(g) { g(\"a\") }\nuse x <- try\nx + 1"
  show "use x <- 1\nx"

nbText: """
To word those errors, the call is typed with a special *call kind*, `Use`, which carries
where the `use` line is, where its patterns are, and which statement is the last of the block.
The [type error messages](../type-error-messages/) already knew what to do with it: they were
ported, word for word, two steps ago.
"""

nbNote("""
Upstream wraps the typing of a `use` call in `stacker::maybe_grow`, which gives the Rust
program a bigger stack when it runs low: a long chain of `use` lines nests one callback inside
the next, and each level is a few calls deep in the type checker
([gleam-lang/gleam#4287](https://github.com/gleam-lang/gleam/issues/4287)). Nim has no such
library in its standard library, and the port's only dependency is `bigints`. The port leaves
it out for now; a module with thousands of `use` lines in one function could overflow the
stack in the Nim checker where the Rust one survives. It is noted for the step that runs the
port on the whole corpus.
""", nkNim, "No stacker")

nbText: """
## Two files that call each other

In the Rust, the pipe typer is its own file, `pipe.rs`, with a `PipeTyper` that *borrows* the
expression typer for as long as it types a pipe. The two call each other: the expression typer
asks the pipe typer to type a pipe, and the pipe typer asks the expression typer to type each
step. Rust modules can do that; Nim modules cannot import each other.

The port keeps the file anyway, as `typ/pipe.nim`, and `expression.nim` *includes* it at the
end, so the two are one module for the compiler and two files for a reader comparing them with
the Rust. The borrow becomes a pointer to the expression typer, held only while a pipe is
typed. The [inferring expressions](../inferring-expressions/) step had used the same trick for
the types of the tree, and the step on `case` uses it for constants and guards.

## How it was checked

As in the step before, the judge is upstream's own type checker, linked into a small Rust
program (`tests/differential/analyse`) that prints the whole typed tree, every type and every
error with Rust's `{:#?}`; `tools/inferdump.nim` prints the port's in the same format, and the
two are compared byte for byte. Four sets of sources:
"""

nbCode:
  let t = tabella(runs, rownameCol = "sources"):
    tabHeader "The Nim type checker against the Rust one", "sources by outcome"
    fmtInteger()
    tabSourceNote "Unported: the source needs case, bit arrays or constructor patterns, which the step infer-patterns is porting."
    optCssTheme()
  nbTable t

nbText: """
- **Upstream's tests**: the `assert_infer!` and `assert_error!` sources of the type checker's
  tests, replayed in CI from `tests/golden/infer`. Upstream's own pipe tests are module
  tests, with functions defined at the top level, so they wait for the step that types whole
  modules; the `use` tests are mostly statements, and they are here.
- **Pipes and use, by hand**: """ & $runs[1].total & """ sources written for this post
  (`docs/devlog/data/pipes_and_use/cases.txt`), one for each rewrite, warning and error above
  and a few more: labels, `echo` with a message, a `panic` before a `use`, three `use` in a
  row, a `use` on something that is not a function.
- **Random statements** and **pieces of real Gleam files**, cut and a little broken: the same
  generators as before, now reaching pipes and `use` instead of stopping at them.

One thing the port found in itself: the test that replays upstream's goldens had never
compared the **last** source of the file, because until now it was a `use` and so unported.
Once it was typed, the test failed by one newline: the file's own final newline was counted
as part of the last expected output. The test reads the file correctly now.

## What this changes for the port

- New: `src/gleam_in_nim/typ/pipe.nim`, the whole of upstream's `type_/pipe.rs`, included by
  `typ/expression.nim`. In `expression.nim`, `use` (`infer_use` and its helpers) replaces the
  last two stops of this step.
- `tests/test_infer.nim`: the count of unported sources goes from 162 to 126, and every one of
  those left belongs to the step on `case` and patterns. `tools/inferdump.nim` can also return
  the warnings, for this post.
- The roadmap step *Inference: pipes, use, todo, panic, echo* is **done** (`todo`, `panic` and
  `echo` had come with the expression core). Constants, first planned here, moved to the step
  on patterns, which ports them with the guards of `case`.
- Left for the step that types whole modules: upstream's pipe and `use` module tests, which
  this step could not run yet.

## Sources

- [`type_/pipe.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/pipe.rs)
  and `infer_use` in
  [`type_/expression.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/expression.rs),
  Gleam v1.19.2; the tests in
  [`type_/tests/pipes.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/tests/pipes.rs)
  and [`type_/tests/use_.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/tests/use_.rs).
- Gleam's documentation of [`use`](https://tour.gleam.run/advanced-features/use/) in the
  language tour.
- The numbers above are in `docs/devlog/data/pipes_and_use/`, with the script that
  regenerates them.
"""

nbSave
