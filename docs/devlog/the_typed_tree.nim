## devlog: 2 Dec 2026 D | The typed tree | The syntax tree after the type checker has been through it: every expression knows its type. Ported with the knot that ties it to the types, the questions it can answer, and the visitor that walks it.
## kind: port
import std/[json, options, os, sets, strformat, strutils]
import nimib
import ../blocks
import gleam_in_nim/typ
import gleam_in_nim/ast/visit

nbInit
nb.usePost()

const docsDir = currentSourcePath.parentDir.parentDir
let portmap = parseJson(readFile(docsDir / "data" / "portmap.json"))

proc thousands(n: int): string = insertSep($n, ',')

proc rustLines(path: string): int =
  for file in portmap["files"]:
    if file["path"].getStr == path: return file["lines"].getInt
  doAssert false, path

proc nimSource(path: string): string =
  readFile(docsDir.parentDir / "src" / "gleam_in_nim" / path)

proc nimLines(path: string): int = nimSource(path).strip.countLines

func count(T: typedesc[enum]): int = ord(high(T)) + 1

let
  rustTree = rustLines("compiler-core/src/ast.rs") + rustLines("compiler-core/src/ast/typed.rs") +
    rustLines("compiler-core/src/ast/untyped.rs") + rustLines("compiler-core/src/ast/constant.rs") +
    rustLines("compiler-core/src/ast/visit.rs")
  nimFiles = ["ast.nim", "ast/typed.nim", "ast/typed_functions.nim", "ast/untyped.nim",
    "ast/constant.nim", "ast/constant_typed.nim", "ast/visit.nim", "typ/in_tree.nim",
    "typ/in_tree_functions.nim", "typ/prelude_in_tree.nim"]
  rustVisit = rustLines("compiler-core/src/ast/visit.rs")
  nimVisit = nimLines("ast/visit.nim")
  visitMethods = nimSource("ast/visit.nim").count("{.base.}")
var nimTree = 0
for file in nimFiles: nimTree += nimLines(file)

nbText: fmt"""
## The short version

- **What**: the second state of Gleam's syntax tree is in Nim. The parser builds a tree of
  what was written; the type checker builds it again with a type on every expression. That
  second tree, `TypedExpr` and the typed patterns, constants and statements, is what both
  back ends read. It has {count(TypedExprKind)} kinds of expression.
- **The knot**: upstream, the file of the tree and the file of the types use each other. Nim
  modules cannot. The types both need now live on the tree's side, in a file the tree
  includes, and one import gives both.
- **What the tree can answer**: is this expression free of side effects, is it a literal, does
  this `case` clause just hand back what it matched, does `256` fit in 8 bits. Upstream asks
  these to warn you; they are ported.
- **The visitor**: upstream has a trait of {visitMethods} methods for walking the typed tree,
  each with a default. In Nim it is an object to inherit from and {visitMethods} methods:
  {thousands(nimVisit)} lines for upstream's {thousands(rustVisit)}.
- **Size**: the five upstream files of the tree are {thousands(rustTree)} lines. Ours are
  {thousands(nimTree)}, with what waits for the language server left out.
- **Checked how**: tests of ours build small typed trees by hand and ask every question.
  **Not checked**: nothing here was compared with the reference compiler, because no type
  checker exists yet to build a real typed tree. The files are `draft`.

The choices are [decision 0013](../../decisions/#0013-the-tree-holds-the-types-it-shares-with-the-type-checker-and-a-visitor-is-an-object-with-methods).
"""

nbText: """
## One tree, twice

[The syntax tree](../the-syntax-tree/) was the tree as the parser leaves it: for `1 + x` it
says "an addition, of the number 1 and the name x". It does not say what `x` is, or whether
adding it to a number makes sense. The type checker (the stage explained from scratch in
[What a type checker is](../what-a-type-checker-is/)) answers that, and writes its answers
down by building the tree a second time. In the second tree every expression carries its
type, and every name carries what it refers to.

Patterns, statements and constants are the same generic types as before, now filled with a
real type instead of the empty `Unit`. Expressions are a type of their own, `TypedExpr`,
because typing changes their shape too: a pipeline `a |> f` becomes a list of assignments, a
field access knows the index of the field, a name knows where it was defined.
"""

nbFold "The helpers that build the small trees of this page":
  nbCode:
    func span(start, stop: int): SrcSpan = initSrcSpan(start, stop)

    func origin(name: string): VariableOrigin =
      VariableOrigin(
        syntax: VariableSyntax(kind: vsVariable, vVariable: name),
        declaration: VariableDeclaration(kind: vdLetPattern),
      )

    func intExpr(value: int): TypedExpr =
      TypedExpr(kind: teInt, vInt: TypedExprInt(
        location: span(0, 1), typ: intType(), value: $value, intValue: initBigInt(value)))

    func stringExpr(value: string): TypedExpr =
      TypedExpr(kind: teString, vString: TypedExprString(
        location: span(0, 1), typ: stringType(), value: value))

    func localVar(name: string, typ: Type): TypedExpr =
      ## A name that refers to a local variable of the given type.
      TypedExpr(kind: teVar, vVar: TypedExprVar(
        location: span(0, 1), name: name,
        constructor: ValueConstructor(
          publicity: Publicity(kind: pbPrivate), typ: typ,
          variant: ValueConstructorVariant(kind: vcLocalVariable,
            vLocalVariable: ValueConstructorVariantLocalVariable(
              location: span(0, 1), origin: origin(name))))))

    func call(fun: TypedExpr, typ: Type, arguments: varargs[TypedExpr]): TypedExpr =
      var callArguments: seq[TypedCallArg]
      for argument in arguments:
        callArguments.add TypedCallArg(location: span(0, 1), value: argument)
      TypedExpr(kind: teCall, vCall: TypedExprCall(
        location: span(0, 9), typ: typ, fun: box(fun), arguments: callArguments))

    func moduleFunction(module, alias, name: string, purity: Purity): TypedExpr =
      ## A function taken from another module: `io.println`.
      TypedExpr(kind: teModuleSelect, vModuleSelect: TypedExprModuleSelect(
        location: span(0, 9), typ: nilType(), label: name, moduleName: module,
        moduleAlias: alias,
        constructor: ModuleValueConstructor(kind: mvFn, vFn: ModuleValueConstructorFn(
          location: span(0, 9), module: module, name: name, purity: purity))))

    func intConstant(value: int): TypedConstant =
      TypedConstant(kind: coInt, vInt: ConstantInt(
        location: span(0, 1), value: $value, intValue: initBigInt(value)))

    func listConstant(elements: seq[TypedConstant], tail = none(ref TypedConstant)): TypedConstant =
      TypedConstant(kind: coList, vList: ConstantList[Type](
        location: span(0, 9), elements: elements, typ: intType(), tail: tail))

    func varPattern(name: string, typ: Type): TypedPattern =
      TypedPattern(kind: paVariable, vVariable: PatternVariable[Type](
        location: span(0, 1), name: name, typ: typ, origin: origin(name)))

nbCode:
  # x + 1, where x is an Int. Every node answers `typ`.
  let sum = TypedExpr(kind: teBinOp, vBinOp: TypedExprBinOp(
    location: span(0, 5), typ: intType(), operator: boAddInt, operatorStart: 2,
    left: box(localVar("x", intType())), right: box(intExpr(1))))
  echo sum.typ.vNamed.name, " ", sum.vBinOp.left[].typ.vNamed.name
  # A block has the type of its last statement.
  let blockOfTwo = TypedExpr(kind: teBlock, vBlock: TypedExprBlock(
    location: span(0, 20),
    statements: @[
      TypedStatement(kind: stExpression, vExpression: sum),
      TypedStatement(kind: stExpression, vExpression: stringExpr("done")),
    ]))
  echo blockOfTwo.typ.vNamed.name

nbText: """
## The knot

In the Rust compiler, `ast.rs` (the tree) and `type_.rs` (the types) use each other. The tree
holds types, that is the point of it. And the records of the type checker hold pieces of
tree. The tightest loop takes three types:
"""

nbText: """
```rust
// ast/constant.rs: a constant that is a name keeps what the name refers to
Constant::Var { name: EcoString, constructor: Option<Box<ValueConstructor>>, type_: T, .. }

// type_.rs: what a name refers to
pub struct ValueConstructor { pub variant: ValueConstructorVariant, pub type_: Arc<Type>, .. }

// type_.rs: ...and when it refers to a constant, it keeps that constant
ValueConstructorVariant::ModuleConstant { literal: Constant<Arc<Type>>, .. }
```
"""

nbNote("""
Modules of one Rust crate may use each other freely, so upstream never had to choose where
this loop lives: `Constant` is in the tree's file, `ValueConstructor` in the types' file, and
each names the other.
""", nkGleam, "How the original does it")

nbNote("""
A Nim module cannot import a module that imports it, and types that mention each other must
be in one `type` section. So the loop has to be in one place, and we put it on the tree's
side:

- `typ/in_tree.nim` holds `Type`, `TypeVar`, `PatternConstructor` and `Deprecation`, types
  only. It is not a module: `ast.nim` includes it, as it already includes the files of
  constants and expressions.
- `ValueConstructor` and its variants sit in the same `type` section as `Constant`.
- `typ.nim`, the module of the type checker, imports `ast` and exports it again.

Each moved type says where it is upstream. Whoever writes `import typ` gets everything
`type_.rs` has, and the tree never imports the type checker. The thread that ports the type
checker agreed to this split before a line was written, and will check these definitions
against the Rust when it gets there.
""", nkNim, "How the port does it")

nbText: """
The loop is useful, not an accident. It is how the compiler knows the elements of a list
constant whose tail is another constant:
"""

nbCode:
  # pub const numbers = [3, 4]
  # pub const all = [1, 2, ..numbers]
  let numbers = listConstant(@[intConstant(3), intConstant(4)])
  let theName = TypedConstant(kind: coVar, vVar: ConstantVar[Type](
    location: span(0, 7), name: "numbers", typ: intType(),
    constructor: some(box(ValueConstructor(
      publicity: Publicity(kind: pbPublic), typ: intType(),
      variant: ValueConstructorVariant(kind: vcModuleConstant,
        vModuleConstant: ValueConstructorVariantModuleConstant(
          location: span(0, 7), module: "themodule", name: "numbers", literal: numbers)))))))
  let all = listConstant(@[intConstant(1), intConstant(2)], some(box(theName)))
  for element in all.listElements.get:
    stdout.write element.vInt.value, " "
  echo ""
  echo all.referencedVariables

nbText: """
## A type is shared, a type variable changes

Everything else in the tree is a value: built once, never changed, copied when assigned. Two
things are not.

A `Type` is shared. Upstream writes `Arc<Type>`, a counted pointer, and the list type
`List(Int)` of a thousand expressions is one object. In Nim `Type` is a `ref`.

A `TypeVar` changes. While the checker works, the type of something not known yet is a
variable, "unbound". When the checker finds out, it does not go back to rewrite every
expression that mentions the variable: it *links* the variable to the answer, and every type
that holds it sees the answer at once. Upstream writes `Arc<RefCell<TypeVar>>`, a shared
pointer to a cell that may be overwritten. In Nim it is a `ref` again, and linking is
assigning the whole object:
"""

nbCode:
  let unknown = TypeVar(kind: tvUnbound, vUnbound: TypeVarUnbound(id: 1))
  # Two types, in two places of a tree, that are "whatever that variable turns out to be".
  let here = Type(kind: tpVar, vVar: TypeVarFields(typ: unknown))
  let there = Type(kind: tpVar, vVar: TypeVarFields(typ: unknown))
  echo here.isInt, " ", there.isInt
  # The checker finds out: it is an Int.
  unknown[] = TypeVarObj(kind: tvLink, vLink: TypeVarLink(typ: intType()))
  echo here.isInt, " ", there.isInt

nbText: """
That is why a function such as `isInt` follows links before it answers, and why there is no
`==` on `Type` in this step: on a `ref`, Nim's `==` asks "the same object?", which is not the
question the checker asks. The real comparisons come with the type checker.

## What the tree can answer

Most of the functions upstream writes on the typed tree are small questions, asked to decide
whether to warn you. Three of them show the style.

**Is this a pure value?** An expression whose result is thrown away is suspicious if it could
not have done anything. `1 + 2` on a line of its own is a mistake; `io.println("hi")` is not.
"""

nbCode:
  let printing = call(moduleFunction("gleam/io", "io", "println", puImpure), nilType(), stringExpr("hi"))
  let identity = call(moduleFunction("gleam/function", "function", "identity", puPure), intType(), intExpr(1))
  echo sum.isPureValueConstructor, " ", printing.isPureValueConstructor, " ", identity.isPureValueConstructor
  echo printing.isPrintln

nbText: """
**Does this clause hand back what it matched?** In `case x { Ok(a) -> Ok(a)  other -> other }`
every clause rebuilds the value it was given, so the whole `case` is `x`. `returnedSubject`
says which subject a clause returns unchanged, if any.
"""

nbCode:
  func clause(pattern: TypedPattern, then: TypedExpr): TypedClause =
    TypedClause(location: span(0, 9), pattern: @[pattern], then: then)

  # n -> n
  echo clause(varPattern("n", intType()), localVar("n", intType())).returnedSubject
  # n -> n + 1
  echo clause(varPattern("x", intType()), sum).returnedSubject

nbText: """
**Does the number fit?** In a bit array, `<<256:8>>` asks to store 256 in 8 bits. Erlang
keeps the low 8 bits and says nothing, so the byte is 0. Upstream warns, and to do so it
computes what would be left:
"""

nbCode:
  func segment(value, size: int): TypedExprBitArraySegment =
    TypedExprBitArraySegment(
      location: span(0, 9), value: box(intExpr(value)), typ: intType(),
      options: @[BitArrayOption[TypedExpr](kind: baSize, vSize: BitArrayOptionSize[TypedExpr](
        location: span(0, 1), value: box(intExpr(size)), shortForm: true))])

  for (value, size) in [(255, 8), (256, 8), (258, 8), (-129, 8), (70000, 16)]:
    let truncation = segment(value, size).checkForTruncatedValue
    if truncation.isSome:
      echo value, ":", size, " is stored as ", truncation.get.truncatedInto
    else:
      echo value, ":", size, " fits"

nbText: """
There is also `syntacticallyEq`, which says whether two pieces of code are written the same
way wherever they stand in the file. The language server uses it to offer merging two `case`
branches that do the same thing.

## A field and a method with one name

Rust keeps fields and methods apart: `clause.location` is the field, `clause.location()` the
method, and upstream uses both on a `case` clause, with different answers. The field is the
span the parser recorded; the method computes the span from the first pattern to the end of
the body. In Nim `clause.location` is one thing, and the field wins without a word. A test
caught it: the method was there, compiled, and was never called.

So a method that has the name of a field gets another name here: `clauseLocation`, and
`variableName` for the same clash on a bound variable. Both are in a table, `methodRenames`,
next to the table of renamed fields.

## The visitor

Many jobs need to walk a whole tree and stop at a few kinds of node: collect every variable,
find every call of a function, find the expression under the cursor. Writing the walk each
time means writing "for an addition, go left, then right; for a call, the function, then
every argument" for all the kinds of node, each time.

A *visitor* writes the walk once. It has one procedure per kind of node, and each one, left
alone, just walks into the node's children. A job replaces only the procedures for the nodes
it cares about.
"""

nbNote(fmt"""
`ast/visit.rs` is a trait, `Visit`, with {visitMethods} methods. Each has a default body that
calls a free function of the same name, which does the walking. A type that implements
`Visit` overrides a few methods, and calls the free function when it wants the walk to
continue below the node. The language server does this in dozens of places.
""", nkGleam, "How the original does it")

nbNote("""
`Visit` is an object to inherit from, and each trait method is a Nim `method`, chosen at run
time by the type of the visitor. The base method is the walk. An override that wants to go on
calls the base with `procCall`, which is Nim's way of saying "the method of my parent".

One more difference. Upstream's method for an integer takes its four fields one by one. Here
every kind of node already has an object holding its fields, so the method takes that
object.
""", nkNim, "How the port does it")

nbCode:
  type Names = ref object of Visit
    ## Collects the name of every variable that is read, and counts the calls.
    names: seq[string]
    calls: int

  method visitTypedExprVar(v: Names, node: TypedExprVar) =
    v.names.add node.name

  method visitTypedExprCall(v: Names, node: TypedExprCall) =
    inc v.calls
    # Keep walking below the call: the default.
    procCall Visit(v).visitTypedExprCall(node)

  # wibble(x + 1, wobble(y))
  let nested = call(localVar("wibble", intType()), intType(),
    sum, call(localVar("wobble", intType()), intType(), localVar("y", intType())))
  let names = Names()
  names.visitTypedExpr(nested)
  echo names.names, " in ", names.calls, " calls"

nbText: """
A visitor of upstream may keep references to the nodes it met, and the borrow checker makes
sure the tree outlives them. A Nim visitor that keeps a node keeps a copy. That is correct
and may be slow, and the language server is the step that will find out.

## What waits

Two things in these files were left out on purpose, and the header of each file says so.

- `find_node` and `find_statement`, which answer "what is at byte 1,234 of this file" and are
  most of what the language server asks. They return references into the tree, which is the
  same open question as the visitor's.
- `TypedModule`, the typed tree of a whole file. It carries the module's interface, a type of
  the type checker that does not exist yet. The visitor takes the module's definitions
  instead, which is the only part it reads.
"""

nbNote(fmt"""
- `tests/test_ast_typed.nim` builds typed expressions, patterns, clauses, guards, constants,
  bit array segments and a function by hand, and calls the functions of this step on them:
  types, purity, literals, definition locations, `syntacticallyEq`, `returnedSubject`, bound
  variables, truncation, and the knot through a constant.
- The visitor is run on a function with a `case`, a guard, patterns and annotations. The test
  checks the order of the walk, that an override which does not call the default stops the
  walk, and that a type annotation is walked together with the type inferred for it.
- The names of the visitor's methods were compared with upstream's by a script: all
  {visitMethods} are there, and no other.
- **Not verified**: upstream tests these functions through the type checker and the language
  server (`ast/tests.rs`, and the language server's snapshots). None of that can run before
  the type checker exists, so nothing here has met the reference compiler. The truncation
  arithmetic was checked by hand on the cases above, not against Rust. Nobody has read the Nim
  against the Rust a second time. Everything is `draft`.
""", nkDone, "What was verified, and what was not")

nbText: """
## What this changes for the port

- The type checker and both back ends have the types they produce and consume. The roadmap
  step `typed-ast` is done as far as it can be before a type checker exists.
- The split between `ast` and `typ` is settled and recorded: shared types on the tree's side,
  `typ` imports `ast`. The small modules that the tree imports (`typ/error`,
  `typ/expression`, `typ/fields`, `typ/printer`) will meet the same problem when the rest of
  their upstream files is ported: the decision record says what to do then.
- The [porting guide](../../porting/) has three new rows (a trait with default methods, two
  modules that use each other, `Arc<RefCell<T>>`) and `u16` joined the integers that are `int`. Its table of names has the
  prelude builders (`intType()` for `type_::int()`) and the renamed methods.
- A trap for every later step: when upstream has a field and a method of the same name, the
  Nim compiles and silently reads the field.

## Sources

- `compiler-core/src/ast.rs`, `ast/typed.rs`, `ast/constant.rs`, `ast/visit.rs`, `type_.rs`,
  `type_/prelude.rs` and `bit_array.rs` in
  [gleam-lang/gleam v1.19.2](https://github.com/gleam-lang/gleam/tree/v1.19.2/compiler-core/src).
- Upstream's visitor says it follows
  [`syn::visit`](https://docs.rs/syn/latest/syn/visit/index.html), the visitor of Rust's own
  syntax tree library. That page could not be opened from here; the link is upstream's.
- The truncation rule is credited in upstream's source to "Björn", answering on the
  [Erlang forums](https://erlangforums.com/t/what-happens-when-a-bit-array-segment-size-is-smaller-than-its-value/4650/2).
  The forum could not be opened from here either; the quote is in `ast.rs`.
- [The syntax tree](../the-syntax-tree/), the step before this one;
  [What a type checker is](../what-a-type-checker-is/), for where types come from; the
  [roadmap](../../roadmap/).
"""

nbSave
