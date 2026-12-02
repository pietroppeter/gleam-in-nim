## devlog: 2 Dec 2026 L | What a type knows | The first part of the type checker's own types: what a type is made of, the questions the checker asks it, how it prints, and a test that asks the Rust and the Nim the same seven million questions.
## kind: port
import std/[json, os, strformat, strutils]
import nimib
import ../blocks
import gleam_in_nim/typ
import gleam_in_nim/typ/pretty

nbInit
nb.usePost()

const here = currentSourcePath().parentDir
const data = here / "data" / "what_a_type_knows"
let sizes = parseJson(readFile(data / "sizes.json"))
let typecheck = readFile(data / "typecheck.out.txt").strip

proc thousands(n: int): string = insertSep($n, ',')

# "ok: N cases, N answers identical"
proc numbers(line: string): seq[int] =
  for word in line.replace(",", " ").splitWhitespace:
    if word.allCharsInSet(Digits): result.add parseInt(word)
let fuzz = numbers(typecheck.splitLines[^1])
let
  cases = fuzz[0]
  answers = fuzz[1]
  perCase = sizes["answers_per_case"].getInt
  sameAsTrue = sizes["same_as_true"].getInt

nbText: fmt"""
## The short version

- The type checker is the next big stage of the port, and it is ported in parts. This is the
  first: the **types themselves**, as the checker holds them, and the questions it asks of
  them. *Is this a list? What does this function return? Are these two the same type?* Plus
  the small printer that writes a type as Gleam does, `fn(a) -> List(a)`.
- None of this has tests upstream of its own: Gleam tests it through the whole type checker,
  which the port does not have yet. So the test asks the questions of **upstream's own code**:
  a small Rust program links the real `type_.rs`, and both read the same random types.
  **{thousands(cases)} cases, {perCase} questions each, {thousands(answers)} answers,
  identical.**
- The printer comes with its tests from upstream, which pass.
- Two things a Nim port has to watch for here, both told below: a type is **shared** where
  Rust would copy it, and a function called `isNil` breaks every `Option` in the program.

## What a type is made of

When the checker reads `let x = [1, 2]`, it must find out that `x` is a `List(Int)`. It does
not know that at once: it reads `[`, and all it knows is "a list of *something*". So a type in
the checker can have holes, and the holes are filled in as the checker learns more. That is
what *unification* will do, in the next part.

A Gleam type, inside the compiler, has four shapes:

| Shape | Gleam | Holds |
| --- | --- | --- |
| `Named` | `Int`, `List(a)`, `wibble.Wobble` | a package, a module, a name, the arguments, whether it is public |
| `Fn` | `fn(Int) -> String` | the arguments and the return type |
| `Tuple` | `#(Int, Bool)` | the elements |
| `Var` | `a`, or a hole | a **type variable** |

and a type variable is one of three things:

| Variable | Means |
| --- | --- |
| `Unbound` | a hole: some type, not known yet |
| `Link` | a hole that has been filled: "I am this other type" |
| `Generic` | a parameter: `a` in `fn identity(x: a) -> a`, which stands for any type |

The one thing in a type that changes after it is built is the variable: when the checker
learns that the hole is an `Int`, it turns the `Unbound` into a `Link` to `Int`, in place, and
everyone who holds the variable sees it. Here it is, with the port. The page runs this code as
it is built.
"""

nbCode:
  # A list of something: the something is a hole, variable 7.
  let hole = unboundVar(7)
  let list = listType(hole)
  var printer = initPrinter()
  echo printer.prettyPrint(list, 0)
  echo "is a list of Int? ", list.listInnerType.get.isInt

  # The checker learns that the hole is an Int: the variable becomes a link.
  hole.vVar.typ[] = TypeVarObj(kind: tvLink, vLink: TypeVarLink(typ: intType()))
  printer = initPrinter()
  echo printer.prettyPrint(list, 0)
  echo "is a list of Int? ", list.listInnerType.get.isInt

nbText: """
Every question follows the links: `isInt` on a variable that links to `Int` is true. There are
a few dozen such questions in `type_.rs` (`is_list`, `is_result`, `return_type`,
`named_type_name`...), each written twice, once for a type and once for a variable, because
each calls the other. In Nim they are overloads with the same name, and the type ones are
declared first so the two halves can see each other.

## When are two types the same?

`same_as` answers it, and it is generous in two ways. An **unbound** variable is the same as
anything, since it could still become anything. And the *inferred variant* does not count: the
checker notes that a value is `True` and not just any `Bool` (that lets it allow some record
updates), but `True` and `False` still have the same type.

`generalise` is the step after a function has been checked: the holes that are still open are
the parameters of the function, so each unbound variable becomes a generic one. That is how
`fn(x) { x }` ends up as `fn(a) -> a`:
"""

nbCode:
  let x = unboundVar(1)
  let identity = fnType(@[x], x)
  echo "same as fn(Int) -> Int? ", identity.sameAs(fnType(@[intType()], intType()))
  let general = generalise(identity)
  echo "after generalise:        ", general.sameAs(fnType(@[intType()], intType()))
  printer = initPrinter()
  echo printer.prettyPrint(general, 0)

nbText: """
Before `generalise`, the hole could still become an `Int`, so the two types are the same.
After it, `a` stands for any type, and a function for any type is not the same as one for
`Int`.

## Shared, or copied?

In Rust a type is an `Arc<Type>`, a pointer that many can hold. Two functions change one:
`set_custom_type_variant` (this value is `True`) and its undo. Upstream calls them through
`Arc::make_mut`, which **copies the type first if anyone else holds it**. Nim's `ref` has no
such thing: change it, and everyone sees the change.
"""

nbNote("""
The port never changes a `Type` in place: these two procs take a `var Type`, build a new type
and assign it, so whoever held the old one still has it, unchanged, as with `make_mut`. A
variable is the exception, as upstream: it lives in a `RefCell` that its holders share, and the
random test has cases where two types share one, to check that both see the same thing.
""", nkNim, "Copy on write, by hand")

nbCode:
  var value = boolType()
  let before = value
  value.setCustomTypeVariant(0)  # this Bool is known to be True
  echo "before: ", before.customTypeInferredVariant, ", after: ", value.customTypeInferredVariant
  echo "same type? ", before.sameAs(value)

nbText: """
## The function that broke `Option`

Upstream's `is_nil` asks whether a type is `Nil`, Gleam's unit type. The first port called it
`isNil`, like every other name, and the first test crashed inside `std/options`, in a line
that had nothing to do with types.

The reason: an `Option` of a `ref` keeps `none` as a `nil` pointer, and `isNone` asks
`isNil(value)`. Nim looks for `isNil` among every visible proc, found ours, which takes a
`Type`, and preferred it to the system's generic one. Ours then read the kind of a `nil`
type. So upstream's `is_nil` is `isNilType` here, and the porting guide has a row for it.
"""

nbNote("""
A proc named like one of the system's, on a type of ours, does not stay ours: any generic code
that calls that name on our type calls it too. The porting guide's table of names now lists
`isNil`; the same holds for `$`, `==` and `hash`, which the port already defines on purpose.
""", nkWarning, "For later ports")

nbText: fmt"""
## The printer

`type_/pretty.rs` writes a type as Gleam does. It gives letters to the variables in the order
it meets them (`a` to `z`, then `aa`, `ab`...), and it writes a type's module only when two
types of the same name from different modules are printed together:
"""

nbCode:
  let customBool = namedType("wibble", "one/two", "Bool", Publicity(kind: pbPublic), @[])
  printer = initPrinter()
  echo printer.prettyPrint(tupleType(@[boolType(), customBool]), 0)
  printer = initPrinter()
  echo printer.prettyPrint(tupleType(@[customBool, boolType()]), 0)

nbText: fmt"""
Upstream's tests of the printer are three in `pretty.rs` (the letters, a few types, long
functions that break over lines) and three snapshots; all six are in `tests/test_typ.nim` and
pass. The error messages use another printer, `type_/printer.rs`, which knows the names of the
imports; it comes with the errors.

## The test: the same questions, asked twice

Since upstream has no tests of these functions alone, the test is differential, like the ones
of the lexer and the parser:

- `tools/typedump.nim` writes random types: the shapes nest at random, the names come from a
  small pool (`Int`, `List`, `Result`, `Wibble`...) in the prelude's module and in others,
  with every kind of publicity, and up to four variables that several parts of a type can
  share. The second type of a case is often the first one again, so that `same_as` has
  something to say yes to ({thousands(sameAsTrue)} times of {thousands(cases)}).
- `tests/differential/types` is a small Rust program that links `gleam-core` at the pinned
  commit, reads the same cases, and asks the {perCase} questions of upstream's functions:
  every `is_*`, `same_as` both ways, `collapse_links`, `generalise`, `find_private_type`,
  and the two that change a type, with what the other types see after.
- `tools/typecheck.sh fuzz N SEED` runs both and compares.

```
{typecheck}
```

To be sure the test can fail, one line of `same_as` was broken by hand, and it failed within the
first two thousand cases. The test suite replays 300 cases recorded from the Rust, so CI needs no
cargo.

## What this changes for the port

- `src/gleam_in_nim/typ.nim` now has the functions of `type_.rs` on types and variables,
  the record accessors, the type and alias constructors, and the helpers of value
  constructors. `typ/pretty.nim` is the printer, verified.
- `isFun` is exported: the type errors (another thread's work) needed it.
- Next, part two: the environment, instantiation, unification and generalisation, with
  `ModuleInterface` and the rest of the prelude. The roadmap step *Types, prelude and
  unification* stays started until then.

## Sources

- [`compiler-core/src/type_.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_.rs),
  [`type_/pretty.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/pretty.rs),
  [`type_/prelude.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/prelude.rs)
  and [`type_/tests/pretty.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/type_/tests/pretty.rs),
  Gleam v1.19.2.
- [`Arc::make_mut`](https://doc.rust-lang.org/std/sync/struct.Arc.html#method.make_mut), in
  Rust's standard library.
- [`std/options`](https://nim-lang.org/docs/options.html), in Nim's standard library.
"""

nbSave
