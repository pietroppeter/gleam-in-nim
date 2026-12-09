## The porting guide, docs/porting/index.html: how Rust from the Gleam compiler is written in
## Nim here. Every port step reads it first and adds to it what it learned. Kept up to date.
import nimib
import blocks

nbInit
nb.doc.filename = docsDir / "porting" / "index.html"
nb.usePage(section = "Porting guide", cadence = "kept up to date", title = "Porting guide · gleam in nim",
           homeHref = "../", description = "How the Rust of the Gleam compiler is translated to Nim: ground rules, the idiom map, and the traps.")

nbTitle "Porting guide · kept up to date", "The porting guide", """
How a Rust file of the Gleam compiler becomes a Nim file here. Read it whole before porting
anything: the port is done by many sessions, and it only stays one program if they all translate
the same thing the same way. When a step finds a rule missing or wrong, it changes this page in
the same pull request.
"""

nbToc

nbText: """
## Ground rules

1. **Translate, do not improve.** Same types, same functions, same fields in the same order, same
   control flow, same order of side effects ([decision 0002](../decisions/#0002-this-is-a-port-not-a-rewrite)).
   If the Rust does something odd, the Nim does the same odd thing, with a comment if it helps.
2. **One Rust file, one Nim file.** `compiler-core/src/parse/lexer.rs` is
   `src/gleam_in_nim/parse/lexer.nim`. The tests of a file are ported with it, under `tests/`.
3. **Say what you ported.** The file starts with its origin and its state. The port map and the
   licence notice both read these two lines:

   ```nim
   ## port-of: compiler-core/src/parse/lexer.rs
   ## port-status: draft
   ```

   A crate outside `compiler-core` is one module named after the crate
   (`erlang-term-format/src/lib.rs` is `src/gleam_in_nim/erlang_term_format.nim`). A test that
   calls functions upstream keeps private imports the module with `{.all.}`, so the module
   exports only what upstream makes `pub`. Expected data too long to retype (arrays of bytes)
   is extracted by a script into `tests/data/`, and the test compares it with the reference
   checkout when there is one.

4. **Names.** Types keep their name. Functions, fields and variables go from `snake_case` to
   `camelCase`. Enum values get the short prefix Nim style asks for when they would clash. A name
   that is a Nim keyword, or that ends with an underscore (not allowed in Nim), takes the nearest
   plain word, listed in the table of names below so that everyone picks the same.
5. **Comments come along.** Doc comments (`///`) become `##`, ordinary ones stay where they were.
   They are part of the program we are porting.
6. **Only the standard library** in `src/`, and `bigints`
   ([decision 0009](../decisions/#0009-the-compiler-depends-on-one-package-bigints)). Check the
   licence of a crate before reading its source to port it: `pubgrub` and `version-ranges` are
   MPL-2.0 and are not ported
   ([decision 0011](../decisions/#0011-version-ranges-are-written-here-not-ported-from-version-ranges)). A Rust
   crate is replaced by the standard library or by a small module of ours that is itself a port,
   never by a new dependency without a decision record. A port of a crate under another
   permissive licence keeps that licence, in a file of its own
   ([decision 0014](../decisions/#0014-a-port-of-a-permissively-licensed-crate-keeps-the-crate-s-licence-and-notice)). The TOML crates
   (`toml_parser`, `toml`) are under "MIT OR Apache-2.0": their ports take Apache-2.0, at the
   versions of the reference compiler's lock file, with a header naming the crate instead of
   `port-of`
   ([decision 0015](../decisions/#0015-toml-is-read-by-a-port-of-the-crates-gleam-uses)).
7. **Three states.** `draft` when translated, `verified` when a second pass with fresh eyes has
   read it against the Rust, `conformant` when the upstream tests pass on it
   ([decision 0005](../decisions/#0005-every-file-goes-through-translate-verify-conform)).

## The idiom map

| Rust | Nim |
| --- | --- |
| `struct S { a: T }` | `type S = object` with `a: T`. *A value, copied on assignment, like a Rust struct that is `Clone`* |
| `Arc<T>`, `Rc<T>` | `ref`. *A type that upstream always holds behind a pointer is a `ref object`* |
| `Box<T>` | `ref T`, built with `box(x)` from `rust_enum`. *The nodes of the syntax tree are values; only what upstream boxes is a ref* |
| `enum E { A, B }` | `enum` |
| `enum E { A { x: T }, B(U) }` | an object with `kind: EKind` and one field per variant, `vA: EA` and `vB: U`. *The fields of a struct variant live in an object `EA` that inherits `StructVariant`: see `rust_enum.nim` and [decision 0010](../decisions/#0010-the-syntax-tree-is-generic-like-upstream-s-and-every-enum-with-data-has-one-shape)* |
| `()` as a type parameter | `Unit` from `rust_enum` |
| `Vec1<T>` in the tree | `seq[T]`. *The parser guarantees it is not empty* |
| `match e { ... }` | `case e.kind`. *Never `else` on a kind: a new variant must fail to compile, as in Rust* |
| `match` with guards or nested patterns | `case`, then `if` inside the branch. *Keep the order of the arms* |
| `Option<T>` | `Option[T]` from `std/options`. *Also for refs: do not use `nil` for "none"* |
| `Result<T, E>` and `?` | see *Errors* below |
| `String`, `&str`, `EcoString` | `string`. *Both are UTF-8 bytes, so every offset agrees* |
| `char` | `Rune`. *A Nim `char` is a byte. The lexer keeps its two characters of lookahead as `int32` code points, with `noChar` for `None`, and hands out `Rune`s* |
| `Vec<T>`, `&[T]` | `seq[T]`, `openArray[T]` |
| `Vec1<T>` | `seq[T]`. *With a `doAssert` where upstream builds it* |
| `HashMap<K, V>`, `HashSet<K>` | `Table[K, V]`, `HashSet[K]`. *Never let their order reach the output: see the traps* |
| `im::HashMap` (persistent) | `Table`. *A Nim table is a value: assigning it copies, which gives the same meaning at the cost of the whole table. Where upstream clones one often, keep an undo log instead (`Scope` in `typ/environment.nim`, from [Where the time goes](../devlog/where-the-time-goes/))* |
| `u16`, `u32`, `usize`, `i64` | `int`, `int`, `int`, `int64`. *Byte offsets, spans, arities and indices are `int`: the lexer and the tree settled it. `u8` and `u64` stay `uint8` and `uint64`* |
| `BigInt` | `BigInt` from `pkg/bigints`. *The one dependency of `src/`* |
| `"1.5".parse::<f64>()` | `parseLiteralFloat` from `parse/literals`. *Never `parseFloat`: see the traps* |
| `x.clone()` | `x`. *For a ref, sharing is what `Arc::clone` did; for a value, Nim copies* |
| `&mut self` method | `proc p(self: var S)` or `proc p(self: S)` for a ref |
| `impl Trait for T` (one or two types) | plain procs with the same names |
| `trait` used as `dyn` or with many types | `method`, or an object of proc fields. *Decide per trait, write it in the table of names* |
| `trait` with default methods that a few types override (`Visit`) | a `ref object of RootObj` and one `method` per trait method; an override reaches the default with `procCall Base(v).name(...)`. *[Decision 0013](../decisions/#0013-the-tree-holds-the-types-it-shares-with-the-type-checker-and-a-visitor-is-an-object-with-methods)* |
| two modules that use each other's types (`ast` and `type_`) | the shared types go in a file that one module includes; the other imports and exports that module. *Decision 0013* |
| `Arc<RefCell<T>>` | a `ref`; replacing the value is `x[] = ...`, which works on an object with a `case` too |
| `'a` lifetimes | nothing |
| `#[derive(Debug, Clone, PartialEq, Eq, Hash)]` | nothing for values; `==` and `hash` by hand for refs. *See the traps* |
| `impl Display` | `proc `$`` |
| `format!("{:#?}", x)`, `#[derive(Debug)]` | `debugRepr(x)` of `rust_debug`. *Prints any ported value the way Rust does, from the Nim type alone. A type that upstream prints by hand gets a `rustDebugHook`* |
| `#[derive(Deserialize)]`, `impl Deserialize` (reading TOML) | a proc `read<Type>(v: Value): Type` over the procs of `toml_de`; a struct is a `StructSpec`. *[Decision 0016](../decisions/#0016-what-serde-does-for-gleam-s-config-types-is-a-few-shared-procs); the words and spans of the errors are serde's and toml's* |
| `#[derive(Serialize, Deserialize)]` written with bitcode (the `.cache` files) | nothing per type: the generic walker of `metadata.nim` goes over the Nim value next to the shape of the Rust type, traced from gleam-core into `metadata/serde_shapes.json`. *So a Nim type of the interface keeps the Rust fields and variants in the Rust order, and `checkShapes` (in `test_metadata.nim`) says where it does not. Rust's `type_`, `end` and `return_` are Nim's `typ`, `stop` and `returns`; a new rename goes in the walker's table* |
| `format!("{x}")` and `{x:.1}` of an `f64` | `formatFloat` of `erlang_generation` (to be moved when a second module needs it). *Never `$`: see the traps* |
| a string literal with `\` at the end of a line | `"..." & "..."`. *The backslash joins the next line and drops its leading spaces; a line break without one stays in the text, so write it as `\n`* |
| `panic!`, `unreachable!`, `.expect("...")` | `raiseAssert "..."`, `doAssert`. *Keep the message* |
| `tracing::...` | leave out |
| `#[test] fn name()` | `test "name":` in the test file of the module. *Same name, so a failure can be found upstream* |
| `mod x;` private, and `x` uses the parent's types | `include x` in the parent, after the types. *An import would be a cycle. The test reaches private names with `{.all.}` and `privateAccess`* |
| `a.max(b)`, `a.min(b)`, `Iterator::max` | written out. *When the two are equal in order Rust's `max` gives the second and `min` the first; it shows when `Ord` and `Eq` disagree, as for Hex versions with build metadata* |
| `insta::assert_snapshot!` | compare with the upstream `.snap` through `tools/snapshots.nim`. *Do not create new snapshot files* |
"""

nbText: """
### Errors

`Result<T, E>` and the `?` operator appear on 417 lines of the core. The lexer and the parser
settled how they are written here, and the parser has about two hundred `?` alone:

| Rust | Nim |
| --- | --- |
| `fn f(&mut self) -> Result<T, E>` inside a module | `proc f(self: var S): T`, which raises the module's private exception (`ParseFailure`, carrying the `ParseError`) |
| `x()?` | `x()`. *The early return is the exception* |
| `return Err(e)`, `parse_error(..)` | `raise`, through a small proc with upstream's name (`parseError`) |
| `Result<Option<T>, E>` | `Option[T]` |
| `match x() { Ok(v) => .., Err(e) => .. }`, `if let Ok(v) = x()`, `.ok()` | `try: .. except ParseFailure: ..`. *Only where upstream looks at the `Result`* |
| a public entry point returning `Result<T, E>` | returns a value: `ParseResult[T]` with `isOk`, `value`, `error`. *The exception is caught once, there* |

Nothing outside a module sees its exception. What makes this safe to read against the Rust is
that a `?` does nothing but return: so a Nim line can raise exactly where the Rust line has a
`?`, and nowhere else. Two things to keep to the letter:

- **State after an error that is swallowed.** Where upstream catches an error and goes on
  (the parser does, to give a better message), whatever was changed before the `?` stays
  changed. `self.token0.take()` empties the slot, and the Rust puts the token back only in some
  arms: port the `take` and each putting back as written, do not "tidy" them.
- **Order.** `f(a()?, b()?)` leaves from `a` before `b` is called. Unfold it in that order.
"""

nbNote("""
A small `Result` type with a `?` template was the other candidate, and this guide recommended
it before the parser was written. In the parser nearly every call can fail, so the template
would have been on nearly every line, and Nim's templates cannot return from the middle of an
expression the way `?` does: each nested call would have needed a line of its own. The
exception keeps one Nim line per Rust line. The price: an early return is no longer visible in
the Nim, so the reader must know that any call into the module may leave.
""", nkNim, "Why exceptions inside, values outside")

nbText: """
## Names that change

| Rust | Nim | Why |
| --- | --- | --- |
| `type_` (module and fields) | `typ` | Nim identifiers cannot end with an underscore |
| `end` (the field of `SrcSpan`, and every `end` variable) | `stop` | `end` is a Nim keyword |
| `Token::LeftParen` and the other tokens | `tkLeftParen` | enum values share one namespace in Nim; the Rust name is the Nim name without `tk` |
| `LexicalErrorType` (the enum) | `LexicalErrorKind` for the kinds, `LexicalErrorType` for the object | an enum with data is a kind plus an object |
| `tokenize`, `escape` and other names of `std/strutils` | another name (`lex`, `escapeBytes`) | Nim resolves a call across every imported module and can pick the standard library's without a word |
| `return_` (the field of `TypeAstFn`) | `returns` | `return` is a keyword |
| `tuple` (a field of `TupleIndex`) | `tupl` | `tuple` is a keyword |
| `Pattern::Constructor { .. }` (its fields) | `PatternConstructorFields` | `PatternConstructor` is a type of `type_.rs` |
| `break_` (pretty printer) | `breakDoc` | `break` is a keyword |
| `nil` (pretty printer) | `emptyDocument` | `nil` is a keyword |
| `lexer::Error`, `parser::Error` (Hex versions) | `LexerError`, `ParserError` | the two submodules are included in one Nim module |
| `and` (Hex version lexer) | `andToken` | `and` is a keyword |
| `Result<T, parser::Error>` (Hex versions) | `ParseResult[T]` | a private exception inside the module, a value outside, as in the lexer |
| `int`, `float`, `string`, `tuple`, `block`, `case`, `pattern`, `use_`, `assert`, `echo`, `pub_`, `doc_comments` (formatter) | the name and `Doc`: `intDoc`, `tupleDoc`, `useDoc`, `pubDoc`, `docCommentsDoc`... | keywords, types or routines of Nim's `system` |
| `ErlangBuilder` (the trait of `erlang-generation`) | no type: each builder has procs with the names of the trait's functions | two implementations, so plain procs; code for both builders is generic |
| `()` as the associated types of `ErlangBuilder` | `Unit` of `rust_enum` | a `start` proc must return a value for its `end` proc to take |
| `string` (the function of `ErlangBuilder`) | `stringExpression` | `string` is the type |
| `type_::int()`, `bool()`, `float()`, `string()`, `nil()`, `tuple(..)`, `bit_array()` | `intType()`, `boolType()`, `floatType()`, `stringType()`, `nilType()`, `tupleType(..)`, `bitArrayType()` | `int`, `bool`, `float`, `string` are types, `nil` and `tuple` keywords |
| `finally` (a field of `TypedExpr::Pipeline`) | `final` | `finally` is a keyword |
| `Type::Var { .. }` (its fields) | `TypeVarFields` | `TypeVar` is the variable itself |
| `type_::list(..)`, `result(..)`, `fn_(..)`, `named(..)`, `utf_codepoint()`, `link(..)` | `listType(..)`, `resultType(..)`, `fnType(..)`, `namedType(..)`, `utfCodepointType()`, `linkType(..)` | like the other builders of `prelude.rs`; `result` is Nim's return variable |
| `Type::list_type()` | `listInnerType` | `listType` builds a list type, as `Type::list` does |
| `Type::is_nil()`, `TypeVar::is_nil()` | `isNilType` | an `isNil` on a `ref` replaces the system's, which `std/options` calls on every `Option[Type]` (a crash on the `nil` of a `none`) |
| `BoundVariable::name()`, `TypedClause::location()` | `variableName`, `clauseLocation` | the type has a field of that name, and `x.name` is always the field in Nim |
| `Visit::visit_typed_module(module)` | `visitTypedModule(definitions)` | it reads only the definitions, and `TypedModule` needs the type checker |

Add a row when a name cannot be kept. Search this table before inventing one.

## Traps

Places where Rust and Nim look alike and behave differently. Each was either measured here or
found by a verification pass. The code runs when this page is built.
"""

nbCode:
  # Equality of refs is identity. Rust's derived == looks inside an Arc.
  type Node = ref object
    name: string
  proc same(a, b: Node): bool = a.name == b.name   # what the port must define as `==`
  let a = Node(name: "wibble")
  let b = Node(name: "wibble")
  echo a == b, " ", same(a, b)

nbText: """
So: every type that upstream derives `PartialEq` for, and that is a `ref` here, gets an `==`
written by hand that compares the fields (and a `hash` if upstream derives `Hash`). The same
goes for object variants, which Nim refuses to compare by default.
"""

nbCode:
  import std/unicode
  # .len() is bytes on both sides. .chars().count() is runeLen. A char is a Rune.
  let name = "wibblé"
  echo name.len, " ", name.runeLen
  for r in "é".runes: echo r.int32   # one scalar, not two bytes

nbCode:
  # Unsigned arithmetic wraps silently; signed raises. Rust panics in debug for both.
  var x = 0'u32
  x -= 1
  echo x

nbText: """
Byte offsets are `int` in the port, so a subtraction that upstream would never let go below
zero gives a negative number here instead of a panic or a wrap. Where upstream subtracts two
`u32` (span arithmetic is the usual place), check which one is bigger the way upstream's logic
guarantees. Where a `u8` or a `u64` is kept unsigned, mind the wrap.

- **Order of a hash table.** Rust's `HashMap` iterates in a random order, so upstream already
  sorts, or uses an ordered map, wherever the order can be seen in an output. Port the sort with
  its exact key. Never iterate a `Table` or a `HashSet` on the way to an output without one.
- **A hash that disagrees with `==`.** Upstream hashes a float literal by its bits but compares
  it as a float, so `0.0` and `-0.0` are equal with different hashes, and a `HashMap` finds one
  from the other only when the random seed makes their hashes collide. Keep the bit hash and
  let Nim's table compare hashes first: it gives the answer the Rust gives in almost every run
  (`docs/divergences.md`, found by the exhaustiveness oracle).
- **Copies.** Assigning a Nim `object`, `seq`, `string` or `Table` copies it; assigning a `ref`
  shares it. Rust makes this visible (`clone()`, `&`, `&mut`), Nim does not. When upstream
  mutates through `&mut` something it got from a collection, take it with `addr` or `mitems`, or
  write it back: a silent copy is the commonest wrong translation.
- **Copies that cost.** The same silent copy is also the commonest slow translation. `let m =
  table[key]` copies the entry, and `for k, v in table` copies every value; upstream's
  `.get(key)` lends a reference for free. For a big value (a `ModuleInterface`, a scope) read it
  in place: `template m: untyped = table[key]`, or loop over `keys`. Measure before and after
  with `tools/speed.nim`. Found by the side quest
  [Where the time goes](../devlog/where-the-time-goes/), where such copies were more than half
  of the type checker's time. Where the value is handed on (an answer of the language server
  takes the module it was asked about), make the type a `ref object`, which is what the borrow
  meant: `LspModule` is one, from [Hover over the corpus](../devlog/hover-over-the-corpus/).
  `tests/test_no_copies.nim` fails on a `let` or `var` taken out of a table of module interfaces.
  A `let x = option.get.vVariant` copies as well: `move` it out of a `var` when it is not read
  again (the parser's anonymous functions, from the same quest). A reference upstream keeps in
  a struct or an `Option` (`&'a ModuleInterface`, `Option<&AccessorsMap>`) is a key, a
  parameter or a `ptr`, never a copy
  ([decision 0021](../decisions/#0021-a-reference-kept-in-a-struct-is-a-key-or-a-pointer-not-a-copy)).
  `for i, x in aSeq` copies each element into the tuple `pairs` yields; `for x in aSeq` does
  not. A Rust function that takes a value by value and passes it on (`compile(branches)`) takes
  a `sink` parameter in Nim, and the caller writes `move` at the last use. From
  [Where the time goes, part two](../devlog/where-the-time-goes-part-two/), which also found
  that callgrind's inclusive cost misleads on a recursive function: look at what the copies'
  callers are (`callgrind_annotate --tree=caller`), not at the biggest inclusive number. A copy of
  a value that grows, inside the loop that grows it, is a square, not a constant: the parser
  copied a pipeline at each of its steps. And a stand-in for a crate keeps the crate's costs
  as well as its behaviour: `bimap.nim` first dropped the index of the right side and made
  each insert a scan. From [Where the time goes, part three](../devlog/where-the-time-goes-part-three/).
  Rust's `option.unwrap()` moves, Nim's `option.get` reads: `results.add item.get` copies the
  item, so at the last use write `moveOut(item.get)` on a `var` (a `move` that JavaScript can
  do, below). A slot upstream takes out and puts back (`self.tok0.take()`) can often be read
  in place. From [Where the time goes, part four](../devlog/where-the-time-goes-part-four/).
  A parameter that keeps its argument (`emit(spanned)`, `ok(value)`, `makeCall(fun, arguments)`)
  is a `sink`, or each call copies. `let (start, token, stop) = t0.get` copies every field:
  `moveOut(t0.get)` where `t0` is not read again. Values shifted through `Option` slots
  (upstream's `take()` chains, `tok0 = tok1.take()`) move with no hooks at all with `swap`.
  From [A faster lexer and parser](../devlog/a-faster-lexer-and-parser/).
  `for x in aSeq` does not copy, but `for x in self.vCall.arguments` (a field of a case object,
  read through a parameter) did, in `located.nim`: Nim binds the iterator's argument to a
  temporary, and there the temporary was a copy of the whole sequence and its subtrees. The
  generated C shows it (`eqcopy` before the loop); `for x in inPlace(...)`, an `openArray`
  view, does not copy. A value that only points into the tree, as upstream's `Located<'a>`
  does, holds `Borrowed[T]`: a copy of the node it names is cheap once, but a large value
  returned through every level of a recursive walk is zeroed and moved at each. Take a borrow
  in a `let` before the call: in `f(x, node[], g())` Nim reads `node[]` into a stack temporary
  before it calls `g`, to keep the order of evaluation, and `f` borrows the temporary. A build
  with `-d:checkBorrows` fails on such a borrow in `located.nim`. From
  [A language server that borrows](../devlog/a-language-server-that-borrows/).
  `xs[^1]` on a `seq` that is not `var` is system's `[]` for an `openArray`, which returns
  the element by value: `statements[^1].location` copied a whole statement and the tree under
  it. `rust_enum.nim` adds two overloads for a `seq` that return a borrow, and every module
  that imports `ast` gets them. `let statement = statements[i]` and `let clauses =
  clauses.get` in a walk copy too: name the place with a `template`. A slice handed to a
  callee (`untyped[i .. ^1]`) is a copy; `toOpenArray` is a view. An error upstream builds and
  throws away (a record access first tries a module access, and keeps its error only if the
  record access fails too) is built where it is used, when building it costs: the module
  suggestions walk every importable module. A type is never changed once built (only its
  variables are), so a step that would rebuild it unchanged (`instantiate` of a type with no
  generic variable) returns it. From [A faster type checker](../devlog/a-faster-type-checker/).
  `let x = expression.vCall` copies the variant's whole subtree when the argument is not a
  `var`: write `template x: untyped = expression.vCall` (or `let x {.cursor.} = ...`; a template
  named `variant` or `value` can clash with a macro or a field, use the cursor there).
  `for side in [a[], b[]]` copies both trees into the array: loop over the refs. A check that
  depends only on types (a name, a variant) is done once for every type, not at every value
  (`metadata.nim`'s `checkShapesOnce`). From
  [Faster caches and Erlang](../devlog/faster-caches-and-erlang/).
  Rust moves by default and Nim moves only the last use of a local: a field of a parameter
  (`uncompiled.ast`), a value behind `let` (`parsed.value.module`), an element of a table or a
  `seq`, and a value an iterator yields are copied unless the code says `move`. Follow the
  value upstream moves from owner to owner (the tree from the parser to the type checker, the
  environment's tables into the module's interface) and give each step a `sink` parameter and
  a `move`. A value about to be overwritten moves out first (`Scope`'s undo trail). A closure
  that captures a variable allocates its environment at each call: in a hot loop pass a
  template instead (`binarySearchIt`). Count allocations with valgrind's DHAT on a
  `-d:useMalloc` build, and group them by the code that copies (`sites.py` in the data of
  the post). A `ref` type that can only form trees, as upstream's `Arc` assumes (a type: the
  occurs check keeps a variable out of the type it links to), is `{.acyclic.}`, so ORC's cycle
  collector does not track it; a cycle through it would leak, as upstream's would. From
  [Fewer allocations](../devlog/fewer-allocations/).
- **A field and a method of one name.** Rust keeps them apart: `clause.location` is the field,
  `clause.location()` the method. In Nim `clause.location` is always the field, and a `func
  location(clause)` beside it compiles and is never called. Give the method another name and
  add it to `methodRenames` in `ast.nim`.
- **Evaluation order of `?` in arguments.** `f(a()?, b()?)` returns early from `a` before calling
  `b`. Keep that order when unfolding it.
- **String formatting.** `format!("{:?}", s)` is Rust's debug form (quotes, escapes), not `$`.
  Where an output contains a debug form, use `rust_debug`: it has the escaping rules (with
  Rust's own table of the code points it escapes) and Rust's shortest digits for a float, which
  differ from Nim's `$` on a tie (`2.9802322387695313e-8` in Rust ends in `312` in Nim).
- **Integer division and remainder** agree for positive numbers and both truncate toward zero
  (`div`, `mod`). Shifts on signed numbers do not: use the unsigned type upstream uses.
- **`for x in value` inside a generic proc.** The loop calls `items`, and in a generic proc
  that is looked up where the proc is *instantiated*: a loop over a type of ours compiles in a
  small test and fails when another module calls the proc. Loop over a named iterator (`ids` in
  `pubgrub/internal/arena.nim`) or over a `seq`. Found by the translation of pubgrub.
- **Joining paths.** `Utf8Path::join` glues two paths and keeps a `..` as it is; std/os's `/`
  and `joinPath` normalise it away (`"/app" / "../wibble"` is `/wibble`, where upstream has
  `/app/../wibble`). Use `io.joinPath`, which is `Utf8Path::join`. Found by the audit's part two:
  a local dependency's path lost its `..` in `cli/config.nim`.
- **Order of a map that upstream keeps ordered.** `IndexMap` keeps insertion order, and
  `swap_indices` or `shift_remove` move entries in ways `OrderedTable` cannot: write the few
  operations used over a `seq` (as `pubgrub/internal/partial_solution.nim` does), not a
  `Table`.
- **A crate under another licence.** A crate that is not Gleam's is translated only if its
  licence allows it; an MPL-2.0 crate becomes MPL-2.0 files of their own
  ([decision 0017](../decisions/#0017-a-translation-of-an-mpl-2-0-crate-keeps-the-mpl-2-0-file-by-file)).

### On Nim's JavaScript backend

The compiler also builds with `nim js`, for the browser (`src/gleam_in_nim/wasm.nim`; the post
[The compiler in the browser](../devlog/compiler-in-the-browser/)). `nim js -d:nodejs -r
tests/test_wasm.nim` and `tools/browsercheck.nim` catch what breaks; these are the traps they
found:

- **No field named `constructor`** (nor `toString`, `valueOf`, `hasOwnProperty` or another name
  of JavaScript's `Object.prototype`): a fresh object already has it, inherited, so Nim's copy
  of the object writes into the inherited one, shared by every object. Keep the Rust name and
  give the field another name in JavaScript: `constructor* {.exportc: "constructor_".}: T`.
- **No `cast` to reinterpret bits or bytes.** A float's bits, a `seq[byte]` as a `string`:
  use `toBits`, `fromBits`, `asBytes` and `asString` of `reinterpret.nim`, which are the casts
  on C.
- **No address of a parameter** kept in an object (upstream's `&'a T` in a struct): use
  `Borrowed[T]` and `borrow` of `reinterpret.nim`, a pointer on C and a copy behind a `ref` on
  JavaScript.
- **`int` is 32 bits when the compiler checks a constant**: `int(high(uint32))` does not
  compile. A sentinel is `high(int)`.
- **No `ref seq`**: the backend cannot dereference it. Wrap the `seq` in a `ref object`.
- **No `stdout` or `stderr`**: `echo` works on both.
- **No `move` of a call's result** (`move(opt.get)`, `move deque[i]`): the backend resets the
  moved location by assigning to it, and `get(opt) = ...` is not JavaScript (a `ReferenceError`
  when it runs). Write `moveOut(opt.get)` of `reinterpret.nim`: a move on C, a copy on JavaScript.
- **`toOpenArray` copies.** On JavaScript it is a `slice`, and std/unicode's procs on a
  `string` (`runeLenAt`, `runeAt`) call their `openArray` twins through it: the whole string,
  copied at each call. Inside a loop over a source, read the bytes (`runeLenAt` over every
  module took three quarters of the time of compiling gleam_stdlib).

## A port step, from start to finish

1. `nim r tools/portmap.nim todo` and the [roadmap](../roadmap/) say what is next. Read the Rust
   file and its tests whole before writing.
2. Translate, following this page. Port the tests with it, replaying upstream cases with
   `tools/snapshots.nim` and `tools/harvest.nim` instead of retyping them. Status `draft`.
3. Verify: a second pass, without the memory of the first, reads the Nim against the Rust,
   function by function, and lists every difference in behaviour. Fix them. Add any new trap to
   this page. Status `verified`.
4. Conform: the upstream tests of the file pass, and `tools/difftest.nim` agrees where the stage
   can be reached from the command line. Status `conformant`.
5. Write the explainer, update the roadmap, run `nim r tools/portmap.nim`, open the pull request.

## The commands

```sh
sh tools/setup.sh                          # once per sandbox
nim r tools/portmap.nim                    # where the port stands, writes docs/data/portmap.json
nim r tools/portmap.nim todo               # what nobody ported yet, smallest first
nim r tools/snapcorpus.nim list compiler-core/src/parse   # upstream snapshots of a folder
nim r tools/harvest.nim cases format/src --macro:assert_format   # upstream test cases as JSON
nim r -d:release tools/difftest.nim format --candidate:PATH --fast:10   # compare with gleam
nim r tools/golden.nim list | nim r tools/difftest.nim erlang --candidate:PATH --cases:-   # compare with the corpus goldens
bash tools/exhaustoracle.sh                # the case compiler against the Rust one, on recorded cases
bash tools/errorcheck.sh                   # the error messages against the Rust ones, on recorded errors
tools/parsecheck.sh gen 20000 1            # the parser against the Rust parser, on random sources
nim r tests/all.nim                        # our tests
```

The tools look for the Gleam checkout in `reference/gleam` or `$GLEAM_REF`, and for the
reference binary in `$GLEAM_BIN` or on the `PATH`.
"""

nbSave
