---
title: A reference kept in a struct is a key or a pointer, not a copy
status: accepted
date: 2026-12-08
---

## Context

Rust code often keeps a borrowed reference in a struct or an `Option`: the type checker's
`imported_modules` holds a `&'a ModuleInterface` for each import, record access holds an
`Option<&AccessorsMap>`, the TypeScript generator holds a `&'a TypedModule`. Written the obvious
way in Nim (a field or an `Option` of the value type), each one is a deep copy of what upstream
only points at. The side quest *Where the time goes, part two* found these copies to be about a
quarter of the first compile of the largest project of the corpus: a copy of a whole module
interface per import, the accessors of a type per record access, every function of a module
per TypeScript declaration file.

## Decision

A borrowed reference that Rust keeps beyond one expression is written, in this order of
preference:

1. As a **key** into the table that owns the value, when there is one: `importedModules` keeps
   the module's name, and `importedModule(alias)` reads the interface in place from
   `importableModules`.
2. As a **parameter**, when the borrow lives only inside one call: record access passes the
   `AccessorsMap` down to a helper (`inferRecordAccessWith`) instead of holding it in an
   `Option`. Nim passes a large parameter by reference.
3. As a **`ptr`**, when neither works and the owner provably outlives the holder: the
   TypeScript generator, which lives only inside `tsDeclaration(module)`, holds `ptr
   TypedModule`. The field's doc comment says who owns the value and why it outlives the
   holder. This works on Nim's JavaScript backend too (`tests/test_wasm.nim`).

A `ref object` stays the answer where the value is handed on and shared (decision 0019,
`LspModule`).

## Consequences

- Each of these reads the owner's current value, as the borrow does: safe because, as in
  Rust, nothing writes to the owner while the holder lives. A later change that writes to the
  owner in that time must copy first.
- A `ptr` is unchecked: a holder that outlives its owner reads freed memory. Use it only in
  the third case, with the comment.
