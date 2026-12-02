---
title: The tree holds the types it shares with the type checker, and a visitor is an object with methods
status: accepted
date: 2026-12-02
---

## Context

Upstream's `ast.rs` and `type_.rs` use each other's types. The tree holds types
(`TypedExpr::Int { type_: Arc<Type> }`), and the type checker's records hold pieces of tree. The
tightest knot is three types long: a constant that names a value keeps its `ValueConstructor`,
whose `ValueConstructorVariant::ModuleConstant` keeps the constant it stands for, a
`Constant<Arc<Type>>`. Rust modules of one crate may import each other. Nim modules may not, and
Nim wants types that mention each other in one `type` section. Decision 0010 left this open, with
empty placeholders in `typ.nim`.

The typed tree also brings three smaller questions. How to write `Arc<Type>` and
`Arc<RefCell<TypeVar>>`. What to do with upstream's `Visit` trait, 82 methods with default bodies
that the language server overrides in forty places. And what to do with the functions that only
the language server calls.

## Decision

- **The shared types live on the tree's side.** `ast.nim` includes `typ/in_tree.nim`, a file of
  types only: `Type`, `TypeVar`, `PatternConstructor`, `Deprecation`. `ValueConstructor` and
  `ValueConstructorVariant` are in the `type` section of `ast/constant.nim`, next to `Constant`.
  `ModuleValueConstructor` is in `ast/typed.nim`, before `TypedExpr`. Each says where it is
  upstream. `typ.nim` imports `ast` and exports it, so `import typ` gives everything `type_.rs`
  has, and `ast` never imports `typ`.
- **The functions of `type_.rs` that the tree's functions call** are included by `ast.nim` too:
  `typ/in_tree_functions.nim` and `typ/prelude_in_tree.nim`. Everything else of `type_.rs` goes
  in `typ.nim` and below it, with the `types` step, whose owner also checks these definitions
  against the Rust.
- **`Arc<Type>` is `Type`, a `ref`. `Arc<RefCell<TypeVar>>` is `TypeVar`, a `ref`.** A type is
  shared and never copied. A type variable is the one thing in the tree that changes after it is
  built: unification links it by assigning the whole object,
  `v[] = TypeVarObj(kind: tvLink, ...)`. No `==` is defined on `Type` in the included file: on a
  `ref`, `==` is identity, and upstream's comparisons (`same_as`) are written with `typ.nim`.
- **The builders of prelude types end with `Type`**: `intType()`, `boolType()`, `stringType()`
  for upstream's `type_::int()`, `bool()`, `string()`, which are type names in Nim.
- **A method named like a field gets another name.** Upstream `BoundVariable` has a field `name`
  and a method `name()`, `TypedClause` a field `location` and a method `location()` that answers
  something else. In Nim `x.name` is always the field. The method is `variableName`,
  `clauseLocation`; the table `methodRenames` in `ast.nim` lists them.
- **`Visit` is an object to inherit from, and each trait method is a Nim `method`**
  (`ast/visit.nim`). The base method is the default walk. An override that wants to keep walking
  calls it with `procCall Visit(v).visitTypedExpr(expr)`, where upstream calls the free function
  `visit::visit_typed_expr(self, expr)`. A method for a variant takes the object that holds the
  variant's fields (`visitTypedExprInt(node: TypedExprInt)`), not the fields one by one.
- **`find_node`, `find_statement` and `Located` wait for the language server** (roadmap step
  `lsp-engine`). They return references into the tree, which is its own question.
- **`u16` is `int`**, like `u32` and `usize`: upstream uses it for arities and indices.

## Consequences

- One import gives the tree and its types, and the cycle is gone without merging two upstream
  files into one Nim module. The cost: `ast.nim` now includes eight files, and a reader has
  to know that `Type` is defined in `typ/in_tree.nim` but belongs to the module `ast`.
- The small modules that `ast` imports (`typ/error`, `typ/expression`, `typ/fields`,
  `typ/printer`) hold only what the tree needs. When the rest of those upstream files is ported
  and needs `Type`, it cannot go in the same module: the rest goes in a module that imports
  `ast`, or the tree's part moves into an included file like `typ/in_tree.nim`.
- A visitor is dispatched at run time, where upstream's trait is compiled per visitor. The
  visitors are the language server's: none is on the path from source to output.
- A Nim visitor that keeps a node keeps a copy of it, where upstream keeps a `&'ast` reference.
  The language server step decides whether that is good enough or nodes need an identity.
- Linking a type variable changes every type that holds it, in every tree that holds those
  types. That is what upstream does too; it is the reason `Type` has no value semantics here.
