## devlog: 2 Dec 2026 A | What code generation is | The last stage: a tree that is known to be right becomes a program in another language. Barlume learns to write Erlang and JavaScript, and what it writes is compared, byte for byte, with what Gleam writes.
## kind: research
import std/[strformat, strutils]
import nimib
import tabelline, tabelline/nimib
import ../blocks, ../site
import data/barlume/[series, parser, names, types, cases, erlang, javascript]

nbInit
nb.usePost()

const
  gleamAt = "https://github.com/gleam-lang/gleam/blob/ed41eace2dd89054eb2d744c33925261d1eff32e/"
  nimonyAt = "https://github.com/nim-lang/nimony/blob/4ba90a781b0b22d0821efaa153c129c37cef6143/"

let barlumeDir = docsDir / "devlog" / "data" / "barlume"

# The sizes of Gleam's two generators, from the coverage map.
var gleamErlang, gleamJavaScript = 0
for stage in loadCoverage().stages:
  for module in stage.modules:
    if module.module == "compiler-core/erlang": gleamErlang = module.rustCode
    if module.module == "compiler-core/javascript": gleamJavaScript = module.rustCode
doAssert gleamErlang > 0 and gleamJavaScript > 0

let
  erlangLines = barlumeLines("erlang.nim")
  javascriptLines = barlumeLines("javascript.nim")

proc fence(language, code: string): string =
  ## Generated code as a highlighted block.
  "```" & language & "\n" & code.strip & "\n```"

proc function(code, name: string): string =
  ## One function of a generated module.
  var inside = false
  for line in code.splitLines:
    if line.startsWith("-spec " & name & "(") or
        line.startsWith("function " & name & "(") or
        line.startsWith("export function " & name & "("):
      inside = true
    elif line.startsWith("-spec ") or line.startsWith("function ") or
        line.startsWith("export function "):
      inside = false
    if inside: result.add line & "\n"
  doAssert result.len > 0, name

nbText: &"""
## The short version

- After five stages of checking, the compiler holds a tree it trusts. **Code generation**
  walks that tree and writes a program in another language, the **target**. For Gleam there
  are two: Erlang and JavaScript.
- The walk itself is simple. Every kind of node has a procedure that writes it, and calls
  the procedures of its children. You have seen one already: the printer that showed trees
  as brackets in the parser post was a code generator with a silly target.
- What is hard is that **the two languages disagree**, on what a name may look like, on
  what a value is made of, on what dividing by zero does, and most of all on what may stand
  where. Each disagreement is something the generator has to bridge.
- Erlang is a near target: it has `case` and patterns, and everything in it has a value.
  Its surprises are small ones. A variable cannot be given a second value, so `x` becomes
  `X`, then `X@1`.
- JavaScript is a far target. It has no patterns, so a `case` is written from the
  **decision tree** of the last post. And an `if` there has no value, so the generator must
  always know *where the value is going*.
- Barlume now writes both: {erlangLines} lines of Nim for Erlang, {javascriptLines} for
  JavaScript. For the two programs of this post, what it writes is **identical to what
  Gleam 1.19.2 writes**, to the byte. Gleam's own generators are
  {gleamErlang.thousands} and {gleamJavaScript.thousands} lines of Rust.

This is part six, the last, of a series. Each part built one stage of a compiler for
Barlume, a toy language that is a small piece of Gleam, and then looked at the real thing.
"""

nbText: seriesTable("what-code-generation-is")

nbText: """
## Where we left off

[Checking a case](../checking-a-case/) was the last stage that can say no. Whatever gets
past it is a program in which every name means something, every operation fits, and every
`case` has an answer. Nothing is left to check. But nothing runs yet either: all we have is
a tree in the memory of the compiler.

There are three ways to go from a tree to something that runs.

- **Run the tree.** Walk it and do what it says. That is an *interpreter*. It is the
  simplest, and slow.
- **Write machine code**, the numbers a processor executes. That is what C, Rust and Go
  do, and it is a large job: a compiler for each kind of processor.
- **Write a program in another language** that already runs everywhere you want to be, and
  let its tools do the rest. That is what Gleam does, twice, and what Nim does with C.

The third way has a nickname, *transpiling*, but it is compiling like any other. The output
just happens to be readable.

## You have written one already

In [the parser post](../what-a-parser-is/) there was a small procedure, `sexp`, that showed
a tree as nested brackets. It had one rule per kind of node:

- a number: write its digits;
- an operation: write `(`, the operator, the left side, the right side, `)`, where the two
  sides are written *by the same procedure*.

That is a code generator. Its target language is "brackets". Every generator in this post
has the same shape: **a procedure per kind of node, that writes its own part and asks its
children to write theirs**. The tree does the organising. No searching, no unknowns, no
errors to report.

So where is the work? Not in the walk. It is in the gap between the two languages.

## What two languages can disagree about

Here is the program this series started with:

```gleam
type Shape {
  Circle(Int)
  Rectangle(Int, Int)
}

fn area(shape) {
  case shape {
    Circle(r) -> 3 * r * r
    Rectangle(w, h) -> w * h
  }
}
```

To write it in another language, the generator needs an answer to each of these:

| The question | Gleam | Erlang | JavaScript |
|---|---|---|---|
| What may a variable be called? | `shape` | `Shape`: a capital letter first | `shape` |
| May a name get a new value? | yes, with a new `let` | never | not with a second `let` in the same block |
| What is a `Circle(2)`? | a value of a custom type | a tuple, `{circle, 2}` | an object, `new Circle(2)` |
| Is there a `case` with patterns? | yes | yes | no |
| Does an `if` or a `case` have a value? | yes | yes | no |
| A whole number divided by zero | zero | an error | `Infinity` |

Where the answers are the same, the generator copies. Where they differ, it has to
**translate the meaning, not the words**. The rest of this post is those rows, one by one.

## The whole compiler, in one procedure

First, the six stages in a row. This is all of Barlume:
"""

nbCode:
  type Target = enum toErlang, toJavaScript

  proc compile(name: string,
               target: Target): string =
    let source = readFile(
      barlumeDir / name & ".gleam")
    # 1 and 2: characters, tokens, a tree
    let tree = parse(source)
    # 3: every name finds its definition
    let (module, nameErrors) = resolve(tree)
    doAssert nameErrors.len == 0
    # 4: everything gets a type
    let typed = check(module)
    doAssert typed.errors.len == 0
    # 5: every case has an answer
    let reports = checkCases(module, typed)
    for report in reports:
      doAssert report.missing.len == 0
    # 6: and out it goes
    case target
    of toErlang:
      generateErlang(module, typed, name)
    of toJavaScript:
      generateJavaScript(
        module, typed, reports)

  let shapesErlang = compile("shapes", toErlang)
  echo shapesErlang.strip.countLines,
    " lines of Erlang"

nbText: """
Look at what the last stage is handed. The Erlang generator takes the tree and the types.
The JavaScript one also takes the reports of the exhaustiveness checker, because the
decision trees are in them. Every earlier stage was working for this one.

## A near target: Erlang

This is what Barlume writes for `shapes.gleam`. It is not typed into this page: the page
ran `compile` when it was built and shows the result.
"""

nbText: fence("erlang", shapesErlang)

nbText: """
Even if you have never read Erlang, you can find the program in there. Line by line:

- **The first four lines** say what the file is: a module called `shapes`, some settings
  for the Erlang compiler, and what other modules may use, which is `main` with no
  arguments. `pub` became `-export`.
- **`-type` and `-spec`** are for people and tools. Erlang runs without them. But the
  type checker worked out that `area` takes a `Shape` and gives an `Int`, and it would be a
  waste not to write that down. This is where the types of part four come out again.
- **`{circle, R}`**: Erlang has no custom types, so a `Circle(2)` becomes a *tuple*, a
  fixed row of values, that starts with a name saying which constructor made it. `circle`
  is an *atom*: a name that stands for nothing but itself.
- **`Shape`, `R`, `W`**: in Erlang a word that starts with a small letter is an atom, and
  one that starts with a capital is a variable. So every variable gets a capital.
- **`case Shape of ... end`**: Erlang has `case`, and patterns, and they mean the same.
  One clause becomes one clause.
- **`(3 * R) * R`**: the tree knew all along which multiplication is inside which. The
  generator writes the brackets out instead of trusting Erlang's rules to agree with
  Gleam's.
- **Commas and full stops.** Statements end with a comma, the last one has none, and a
  function ends with a full stop. The value of the last statement is the value of the
  function, as in Gleam.

The names are two small functions:
"""

nbText: barlume("erlang.nim", "names")

nbText: """
The expressions are the walk described above, a procedure with a branch per kind of node:
"""

nbText: barlume("erlang.nim", "expr")

nbText: """
And a `case` is hardly a translation at all:
"""

nbText: barlume("erlang.nim", "case")

nbFold "Patterns, statements, types and the module":
  nbText: barlume("erlang.nim", "pattern")
  nbText: barlume("erlang.nim", "sequence")
  nbText: barlume("erlang.nim", "types")
  nbText: barlume("erlang.nim", "module")

nbText: """
### Where Erlang says no: a second value

A second program, with the lights of the last post and a few things that do not translate
word for word.
"""

nbFold "lights.gleam, the whole program":
  nbText: fence("gleam", readFile(barlumeDir / "lights.gleam"))

nbText: """
One of its functions:

```gleam
fn share(lamps, rooms) {
  let lamps = lamps * 100
  let lamps = lamps / rooms
  let rounded = case lamps {
    0 -> 1
    other -> other + 1
  }
  rounded / 2
}
```

Three things called `lamps`. In Gleam each `let` makes a new variable and hides the one
before. In Erlang a variable gets its value once, for good: `Lamps = Lamps * 100` is not an
assignment there, it is a claim that the two sides are equal, and the program stops when
they are not.

So the generator must give each one its own name. Here the work was done long ago.
[The name resolver](../names-and-scopes/) already told the three apart, as `lamps.0`,
`lamps.1` and `lamps.2`. The generator only has to spell them the way Gleam does:
"""

nbCode:
  let lightsErlang = compile("lights", toErlang)
  echo lightsErlang.strip.countLines,
    " lines of Erlang"

nbText: fence("erlang", lightsErlang.function("share"))

nbText: """
`Lamps`, `Lamps@1`, `Lamps@2`. And because a `case` is a value in Erlang too, it can sit
on the right of `Rounded =` without any ceremony.

### Where Erlang says no: dividing by zero

Look at `Lamps@2`. The Gleam said `lamps / rooms`. The Erlang is six lines.

Gleam promises that a program that compiles does not crash on arithmetic, and it keeps the
promise by decree: **anything divided by zero is zero**. Erlang's `div` raises an error
instead. The same symbol, two meanings. So the generator writes Gleam's meaning out in
Erlang's words: look at the divisor first, and only divide when it is not zero. The last
line, `Rounded div 2`, needs none of that, because the generator can see that `2` is not
zero.
"""

nbText: barlume("erlang.nim", "division")

nbText: """
`_value` is a variable the programmer never wrote. The generator made it up, and so it must
make sure the name is free: that is what the counter is for.

This is the smallest example of the rule of the whole stage. **The target language is not
the specification. The source language is.** Wherever the two differ, the generated code
says what the source meant.

## A far target: JavaScript

Now the same two programs for JavaScript. Here is `shapes.gleam`:
"""

nbCode:
  let shapesJavaScript =
    compile("shapes", toJavaScript)
  echo shapesJavaScript.strip.countLines,
    " lines of JavaScript"

nbText: fence("js", shapesJavaScript)

nbText: """
Data first. Each constructor became a **class**, and `Circle(2)` became `new Circle(2)`.
The fields have no names in Barlume, so they are numbered: `shape[0]`. `$CustomType` comes
from a file called the **prelude**, a little JavaScript that every compiled Gleam program
brings along. A language's prelude, or *runtime*, is the part of it that is not generated
but simply shipped.

Then the two real differences.

### An `if` is not a value

In Gleam, and in Erlang, a function's value is the value of its last expression, and a
`case` is an expression like any other. In JavaScript there are two kinds of thing.
*Expressions* have a value: `w * h`. *Statements* do something: `if`, `let`, `return`. You
cannot write `return if (...) {...}`.

So when the generator meets a `case`, it cannot just write it and hand back the text. It
has to know **where the value is supposed to go**, and push that inwards, to the end of
every branch. Look at `area` again: there is no `return` in front of the `if`, there is one
inside each branch.

In Barlume's generator that knowledge is a parameter called `into`. It is either `"return"`
or the name of a variable:
"""

nbText: barlume("javascript.nim", "statements")

nbText: """
The second half of `statements` is the awkward case, `let rounded = case ...`. The value
of the `case` should go into a variable, but the `if` cannot be put on the right of a `=`.
So: declare a variable with nothing in it, write the `if` with every branch filling it,
then give it its name. Here is `share` again, in JavaScript:
"""

nbCode:
  let lightsJavaScript =
    compile("lights", toJavaScript)
  echo lightsJavaScript.strip.countLines,
    " lines of JavaScript"

nbText: fence("js", lightsJavaScript.function("share"))

nbText: """
`_block` is the empty variable. The same tree, and in Erlang it was `Rounded = case`.

The three `lamps` are here too, as `lamps`, `lamps$1` and `lamps$2`, because JavaScript
does not allow a second `let lamps` in the same block. The division by zero is here as
well: `divideInt` is a function of the prelude that checks for zero, and
`Math.trunc(rounded / 2)` is there because JavaScript's numbers have fractions and Gleam's
`Int` does not.
"""

nbFold "How a name is chosen, and the expressions":
  nbText: barlume("javascript.nim", "declare")
  nbText: barlume("javascript.nim", "expr")

nbText: """
### No patterns: the tree of questions comes back

JavaScript has no `case` with patterns. It has `if`. So what `if`s should be written for
this?

```gleam
fn count(pair) {
  case pair {
    Pair(On, On) -> 2
    Pair(Off, other) -> lit(other)
    Pair(_, _) -> 1
  }
}
```

The obvious way is one `if` per clause, each testing its whole pattern: is it a pair of
`On` and `On`? No? Is it a pair of `Off` and anything? That works, and it asks the same
question about the first lamp twice.

We already have something better. The last post turned every `case` into a **decision
tree**: the questions to ask of a value, one at a time, never twice, with the winning
clause at each leaf. It was built to find missing patterns. It is also, read aloud, a
program made of `if` and `else`. So the generator does not look at the patterns at all. It
prints the tree:
"""

nbText: barlume("javascript.nim", "decision")

nbText: """
A leaf becomes the body of its clause, after a `let` for each name the pattern gave. A
switch becomes an `if` chain, one link per constructor, and the last constructor needs no
question: if it is none of the others, what else could it be? The checker proved there is
nothing else. That is the exhaustiveness check paying a second time.

`paths` is how the tree's own variables are found in the running program. The tree called
the fields of the pair `$1` and `$2`. In JavaScript they are `pair[0]` and `pair[1]`.
"""

nbText: fence("js", lightsJavaScript.function("count"))

nbText: """
Three clauses went in. What came out asks about the first lamp once, and about the second
only when it matters. A type with one constructor, like `Pair`, is not asked about at all.
And `other` is `pair[1]`, exactly what the tree had noted.
"""

nbFold "The case, the classes and the module":
  nbText: barlume("javascript.nim", "case")
  nbText: barlume("javascript.nim", "module")

nbText: """
## Is it right? Ask the real one

A generator is easy to get almost right. So the same two programs were given to the real
Gleam compiler, version 1.19.2, and its output is kept next to Barlume's source. Barlume is
a piece of Gleam, so every Barlume program is a Gleam program. The page compares the two as
it is built:
"""

nbCode:
  for name in ["shapes", "lights"]:
    for (target, extension) in [(toErlang, ".erl"),
                                (toJavaScript, ".mjs")]:
      let ours = compile(name, target)
      let gleams = readFile(
        barlumeDir / "expected" / name & extension)
      echo name, extension, ": ",
        (if ours == gleams: "identical" else: "DIFFERENT"),
        ", ", gleams.strip.countLines, " lines"
      doAssert ours == gleams

nbNote """
Byte for byte, on these two programs. That is a smaller claim than it sounds, and it is
worth saying how small. The two programs were chosen, and changed, until they stayed inside
what Barlume's generators know. Three things found on the way that they do **not** do like
Gleam:

- Gleam's JavaScript is laid out by a pretty printer that breaks lines longer than 80
  columns. Barlume never breaks a line. One line of `main` was shortened for that.
- When a clause for `0` gives back a `0`, Gleam writes the variable it already has instead
  of the number. Barlume writes the number.
- A `case` in the middle of an expression becomes, in Gleam's JavaScript, a small function
  that is called at once. Barlume does that too, but Gleam sometimes gives a field a name
  first, where Barlume always reaches it through the value it is in.

The JavaScript was also run: with Node 22 and Gleam's prelude, `main` of the two programs
gives `24` and `"bright"`. The Erlang was not run. There is no Erlang in the sandbox this
was written in, and since the text is identical to Gleam's, running it would test Gleam,
which [the smoke test](../erlang-in-ci/) does on every change.
""", nkDone, "What was checked"

nbText: """
## Who puts the spaces?

Half of both generators is not about meaning at all. It is `indent + 4`, `"\n"`, and where
the comma goes. Barlume counts spaces by hand, which is fine for a toy and miserable at
scale: every procedure has to know how deep it is.

Gleam does not count spaces, and it avoids it in two different ways.

- For **JavaScript** the generator does not build text. It builds a *document*: pieces of
  text with marks that say "a line may break here" and "this part is nested". A separate
  module, the pretty printer, decides the layout for a given width. It is the same one the
  code formatter uses, and it was the first file of the port:
  [The pretty printer](../the-pretty-printer/).
- For **Erlang** the generator makes *calls* on a builder: start a function, start a
  tuple, here is an atom, end the tuple. The builder knows where it is and writes the
  commas and the indentation. It is ported too:
  [Erlang, one call at a time](../the-erlang-builder/).

Both are the same idea. Separate **what to say** from **how it looks on the page**.

## What this stage does not do

It does not make the program **faster**. Compilers that write machine code spend most of
their effort between the type checker and the generator, rewriting the program into
simpler and quicker forms: this is *optimisation*, and the forms are *intermediate
representations*. Barlume has none of it, and Gleam very little, on purpose, as
[How the Gleam compiler is made](../how-gleam-compiles/) found. Its targets are languages
with mature compilers of their own. The Erlang goes to the Erlang
compiler and becomes bytecode for [the BEAM](../the-beam/). The JavaScript goes to an
engine that compiles it while it runs. The fast part is somebody else's job.

It also does not **run** anything. The last thing a compiler does is write files.

## The six stages, side by side
"""

block:
  type Row = object
    stage, file, gives: string
    lines: int
  var rows: seq[Row]
  for (stage, files, gives) in [
      ("Lexer", @["lexer.nim"], "tokens"),
      ("Parser", @["ast.nim", "parser.nim"], "a syntax tree"),
      ("Names and scopes", @["names.nim"], "a tree where each name is one thing"),
      ("Type checker", @["types.nim"], "a type for every expression"),
      ("Exhaustiveness", @["cases.nim"], "a decision tree for every case"),
      ("Code generation", @["order.nim", "erlang.nim", "javascript.nim"],
       "Erlang and JavaScript")]:
    var row = Row(stage: stage, file: files.join(", "), gives: gives)
    for file in files: row.lines += barlumeLines(file)
    rows.add row
  let t = tabella(rows, rownameCol = "stage"):
    tabHeader "Barlume, complete", "a compiler for a small piece of Gleam, in Nim"
    colsLabel {"file": "files", "gives": "it gives", "lines": "lines of code"}
    grandSummaryRows:
      total: agg.sum
      columns = ["lines"]
      missingText = ""
    optCssTheme()
  nbTable t

nbText: """
Characters, tokens, a tree, a tree with names resolved, a tree with types, trees of
questions, text again. Every arrow in that chain is one of these posts, and none of them
needed anything but procedures that call themselves, a table or two, and a stack.

## Words you will meet

| Word | What it means |
|---|---|
| target | the language or machine a compiler writes for |
| back end | the stages after the checks: here, this one |
| code generation, codegen, emit | writing the program in the target |
| transpiler, source to source | a compiler whose target is a language people also write by hand |
| lowering | rewriting something the target lacks into simpler things it has: a `case` into `if`s |
| intermediate representation, IR | a form of the program between the tree and the output, made to be easy to rewrite |
| optimisation | rewriting the program so it does the same and costs less |
| runtime, prelude | code that is shipped with every compiled program instead of generated |
| name mangling | changing names so they are legal and unique in the target: `Lamps@1`, `lamps$1` |
| statement, expression | something that does, something that has a value |
| tail position | the place whose value is the value of the whole function |
| temporary | a variable the generator made up: `_block`, `_value` |
| bytecode | instructions for a virtual machine, such as the BEAM |

## The choices every language makes

| | Barlume | Gleam | Nim 2 | Nimony |
|---|---|---|---|---|
| Targets | Erlang, JavaScript | Erlang, JavaScript | C, C++, JavaScript | C, LLVM, native code |
| Between the checks and the output | nothing | almost nothing | a pass of transformations on the tree | two intermediate representations, about ten passes |
| Layout of the output | spaces counted by hand | a builder, a pretty printer | not meant to be read | not meant to be read |
| `case` becomes | `case`, or `if` from a decision tree | the same | a C `switch` | lowered in steps |
| A `case` used as a value | passed inwards as `into` | passed inwards as a position | a temporary and `result` | a pass of its own removes them |
| Makes it fast | the target does | the target does | the C compiler does | its own optimiser, then the C compiler |
"""

nbNote &"""
Gleam's two generators are [`erlang.rs`]({gleamAt}compiler-core/src/erlang.rs) and
[`javascript.rs`]({gleamAt}compiler-core/src/javascript.rs) with the files in
[`javascript/`]({gleamAt}compiler-core/src/javascript). What Barlume copied from them, and
what it left out:

- **Names.** In `erlang.rs`, `new_erlang_variable` "assigns a name to this new variable
  making sure it's not shadowing any existing one": the first `wibble` is `Wibble`, the next
  `Wibble@1`. Variables the generator makes up are `_value`, `_value@1`. In JavaScript a
  name that is a reserved word, such as `class`, gets a `$` at the end. Barlume skips that.
- **Where the value goes.** Barlume's `into` is, in
  [`javascript/expression.rs`]({gleamAt}compiler-core/src/javascript/expression.rs), a type
  called `Position` with four values: `Tail` ("it should use `return`"), `Statement` (the
  value is not used), `Expression`, and `Assign`, for which the comment says "we must assign
  to the `_block` variable at the end of the scope, because blocks are not expressions in
  JS".
- **The decision tree.** [`javascript/decision.rs`]({gleamAt}compiler-core/src/javascript/decision.rs)
  prints the tree that the exhaustiveness checker left in the typed tree. The Erlang
  generator does not use it. It writes clauses as clauses.
- **Dividing.** `how_to_divide` in `erlang.rs` knows four cases, among them a division by
  a zero that is written in the source, which becomes `0` without dividing at all. Barlume
  knows two.
- **Callees first.** Both outputs list a function after the ones it calls. That order comes
  from the analysis, which needs it for inference
  ([`call_graph.rs`]({gleamAt}compiler-core/src/call_graph.rs), `into_dependency_order`).
  Barlume's type checker used the same order in part four, and `order.nim` computes it
  again.
- **One generator, two forms of Erlang.** Since 1.19 the Erlang generator talks to a
  builder, and there are two: one writes text, the other the binary form that goes
  straight to the Erlang compiler.
- **Also written.** For JavaScript, Gleam can write TypeScript declarations beside each
  module ([`javascript/typescript.rs`]({gleamAt}compiler-core/src/javascript/typescript.rs)),
  so that the types reach people who call the code from TypeScript.
- **What makes them long.** Everything Barlume does not have: floats, lists, tuples,
  records with named fields, strings with escapes, bit arrays, anonymous functions,
  pipelines, constants, functions written in the target language, `todo`, `panic` and
  `echo`.
""", nkGleam, "How Gleam does it"

nbText: """
## Aside: Nim writes C, and Nimony takes the long way round

Nim is a transpiler too. Its main target is C, and a C compiler finishes the job. Here is
`area` in Nim, with an object variant for the shape as in the last post:

```nim
proc area(shape: Shape): int =
  case shape.kind
  of Circle: 3 * shape.r * shape.r
  of Rectangle: shape.w * shape.h
```

And this is the C that Nim 2.2.4 wrote for it, with the long generated names of the two
types shortened to `Shape` and `ShapeKind`, and nothing else changed:

```c
N_LIB_PRIVATE N_NIMCALL(NI, area__shapes_u12)(Shape shape_p0) {
	NI result;
	NI colontmpD_;
	NI colontmpD__2;
	colontmpD_ = (NI)0;
	colontmpD__2 = (NI)0;
	switch (shape_p0.kind) {
	case ((ShapeKind)0):
	{
		colontmpD_ = (NI)((NI)(((NI)3) * shape_p0.r) * shape_p0.r);
		result = colontmpD_;
	}
	break;
	case ((ShapeKind)1):
	{
		colontmpD__2 = (NI)(shape_p0._kind_2.w * shape_p0._kind_2.h);
		result = colontmpD__2;
	}
	break;
	default: __builtin_unreachable();
	}
	return result;
}
```

Everything in this post is in there.

- **Names are mangled.** `area` is `area__shapes_u12`, `shape` is `shape_p0`: the module
  and a number are added so that no two names can meet.
- **A `case` is not a value in C either.** So there is a variable, `result`, declared
  empty, and each branch fills it. It is `_block` under another name. The `colontmpD_`
  variables are temporaries the generator made up.
- **Brackets everywhere**, because the tree knows the order and C is not trusted to agree.
- **`default: __builtin_unreachable()`** tells the C compiler that no other case exists.
  Nim can say so because it checked the `case` for exhaustiveness. A check from the front
  end, used by the back end, once more.

Nobody is meant to read this C, so Nim spends nothing on its layout. Before generating it,
Nim runs a pass that its source describes as one that "transforms the syntax tree to ease
the work of the code generators": it inlines iterators and turns closures into plain
procedures, among other things. That is lowering, done on the tree.

**Nimony** turns that one pass into a pipeline. Its design document lists sixteen phases,
and the ones between the checks and the output are all lowerings, each with one job:
inline the iterators, lift the closures, inject the destructors. One of them is the subject
of half this post:

> Lower control flow *expressions* to *statements*. This means `if` and `case` do not
> produce values anymore.

What Gleam's JavaScript generator does on the fly, with a position passed inwards, Nimony
does once, as a pass of its own, before any generator sees the program. After the passes
the program is in **Leng**, an intermediate representation that the document calls "easier
to generate than generating C/C++ code directly". Only then does a last tool, `lengc`,
write C or LLVM code from it.

And the names? A symbol in Nimony's format has the form `identifier.<number>`, and for C
"the `.` is replaced by `_`". That is `lamps.1` becoming `Lamps@1`, in another compiler,
for the same reason.

The difference in size of the middle is not a difference in taste. Nim has to bring its
own memory management, closures, iterators and exceptions to a language, C, that has none
of them. Gleam's targets have garbage collection and closures already, and its language
was designed to need nothing they lack. A language is easy to generate when its targets
were chosen first.
"""

nbNote """
The Nim program was compiled with Nim 2.2.4 and `-d:danger`, which leaves out the run time
checks, and the C is what was in its cache folder. The sentence about the transforming pass
is the first comment of `compiler/transf.nim` in that version. The quotes about Nimony are
from its design document and its description of Leng, at the commit linked in the sources.
Nothing of Nimony was built or run.
""", nkDone, "Read, and what was run"

nbText: &"""
## What this changes for the port

- **The generators are the largest stage, and the most exposed.** Their output is what
  the difference test compares, byte for byte, and this post shows what that means in
  practice: the brackets, the blank line between two clauses, the empty line at the end of
  the file, `Lamps@1` and not `Lamps_1`. Every one of those is a decision somebody made in
  Rust, and the port has to make the same one.
- **Three pieces are already there.** The pretty printer and the Erlang builder are ported,
  so the port's generators will not count spaces. The decision tree comes with the
  exhaustiveness step. What is left is the walk, and the walk is long, not deep.
- **Erlang first is the right order.** It is the near target. A clause stays a clause, and
  nothing needs to know where its value goes. The JavaScript generator depends on the
  decision tree and on positions. The roadmap already has it later.
- **The names come from the generator, not from the analysis.** Gleam renames variables
  while it generates, with a counter per function. Barlume got away with using the
  resolver's numbers. The port must follow Gleam: the numbers have to match.
- **Barlume is complete.** Six stages in `docs/devlog/data/barlume/`, and for two small
  programs the same output as the compiler it imitates. It stays a toy: its job was to make
  the words of this port readable, and it is done.

That is the series. The next time a post of this devlog says "the type checker unifies" or
"the JavaScript backend prints the decision tree", there is a page that says what that
means, with code small enough to read on a phone.

## Sources

- Gleam at the pinned commit:
  [`erlang.rs`]({gleamAt}compiler-core/src/erlang.rs) (`new_erlang_variable`,
  `how_to_divide`, `int_division`),
  [`javascript.rs`]({gleamAt}compiler-core/src/javascript.rs),
  [`javascript/expression.rs`]({gleamAt}compiler-core/src/javascript/expression.rs)
  (`Position`, `child_expression`, `div_int`),
  [`javascript/decision.rs`]({gleamAt}compiler-core/src/javascript/decision.rs),
  [`call_graph.rs`]({gleamAt}compiler-core/src/call_graph.rs), and the prelude,
  [`templates/prelude.mjs`]({gleamAt}compiler-core/templates/prelude.mjs).
- The expected output in `docs/devlog/data/barlume/expected/` was written by the reference
  compiler, Gleam 1.19.2, with `gleam compile-package` for each target.
- Nimony at commit `4ba90a7`: [`doc/design.md`]({nimonyAt}doc/design.md) (the phases, and
  the section on lowering) and
  [`doc/internals/leng-spec.md`]({nimonyAt}doc/internals/leng-spec.md) (Leng and its name
  mangling).
- Nim 2.2.4: `compiler/transf.nim`, and the C its compiler wrote for the example.
- Robert Nystrom's *Crafting Interpreters* is the book to read next. Its second half builds
  a compiler to bytecode, the road this post did not take. It could not be opened from the
  sandbox this was written in, so nothing here is quoted from it.
- Earlier parts: [What a lexer is](../what-a-lexer-is/), [What a parser is](../what-a-parser-is/),
  [Names and scopes](../names-and-scopes/), [What a type checker is](../what-a-type-checker-is/),
  [Checking a case](../checking-a-case/). On this site: [The BEAM, explained](../the-beam/),
  [The pretty printer](../the-pretty-printer/), [Erlang, one call at a time](../the-erlang-builder/),
  [Erlang in CI](../erlang-in-ci/).
"""

nbSave
