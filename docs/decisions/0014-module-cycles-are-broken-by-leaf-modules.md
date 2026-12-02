---
title: A cycle of Rust modules is broken by moving what it shares into a leaf module
status: accepted
date: 2026-12-02
---

## Context

Rust lets modules of one crate use each other in a circle. `compiler-core/src/error.rs` uses
`diagnostic.rs` and `parse/error.rs`, and both of them use `wrap` from `error.rs`. Nim does
not allow imports in a circle: a module must be compiled before the modules that import it.
The port keeps one Nim module per Rust file (decision 0002, the porting guide), so a circle
upstream has to be cut somewhere here. The parser met the first case when `ParseErrorType::details`
was ported: its hints call `wrap`.

## Decision

When Rust modules form a circle, the items the others need are moved, unchanged, into a leaf
module that imports none of them. It sits in a folder named after the Rust file it comes from
(`src/gleam_in_nim/error/wrap.nim` for the wrap helpers of `error.rs`), starts with
`## port-part-of:` and says why it exists. The module that ports the rest of the Rust file
imports the leaf and exports it again, so code that imports `error` still sees `wrap`, as in
Rust.

## Consequences

- Every function keeps its upstream name and body; only its address changes. The port map
  counts the leaf as a part of the Rust file.
- Modules that sit inside the circle import the leaf directly (`diagnostic.nim`,
  `parse/error.nim`, `parse.nim` import `error/wrap`), never the full module.
- The next circle (the type checker's errors and `error.rs` are a likely one) is cut the same
  way, without a new record.
