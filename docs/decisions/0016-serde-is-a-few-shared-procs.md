---
title: What serde does for Gleam's config types is a few shared procs
status: accepted
date: 2026-12-02
---

## Context

[Decision 0015](#0015-toml-is-read-by-a-port-of-the-crates-gleam-uses) ported the crate `toml`
down to its table of values and left serde out: Gleam's config types would be read from the
table "by procs written for them", with serde's words. Writing the first of those procs, for
`manifest.toml`, showed that most of what a user sees comes from serde and toml's deserializer
together, and that it is the same for every type:

- the words: `invalid type: integer `1`, expected a string`, `missing field `name``,
  `unknown variant `x`, expected one of ...`, written by serde from what a visitor expects and
  what it got;
- the place: an error without a span takes the span of the value it came from, and the key of
  each table it leaves (toml's `ValueDeserializer` and `TableMapAccess`);
- the exceptions: an internally tagged enum (`#[serde(tag = "source")]`), an untagged one
  (`Requirement`) and a flattened field first copy the value into serde's buffer, `Content`,
  and an error read from there has no span: it takes the span of the whole table. An untagged
  enum drops the errors of its variants and says only `data did not match any variant`.

Writing that again in every reader would copy the same twenty decisions into each, and get some
of them wrong.

## Decision

- `src/gleam_in_nim/toml_de.nim` holds what serde and toml's deserializer do for any type: the
  messages, the two ways a value is read (directly, or from the buffer), structs as
  `#[derive(Deserialize)]` writes them (from a table or from an array, with defaults, aliases,
  duplicates, unknown fields ignored or refused, a flattened field), enums of unit variants,
  internally tagged and untagged enums, and `toml::from_str`. Its header names the files of the
  crates `toml`, `serde` and `serde_core` it follows.
- A Rust `Deserialize` impl, derived or written by hand, is a proc `read<Type>(v: Value)` in
  the module that ports the type, calling those procs. A visitor's `expecting` text is an
  argument. A struct is a `StructSpec`: its fields, in order, and what a missing one does.
- Errors are a private exception inside (`DeFailure`) and a value outside (`FromStrResult`), as
  the porting guide does for parsers.
- serde's generic machinery (`Deserializer`, `Visitor`, `SeqAccess`, `MapAccess`) is still not
  ported: there are a handful of types to read and one format.
- The reference for these readers is the compiler itself: a Rust driver that depends on
  `gleam-core` at the pinned commit and prints `toml::from_str::<Manifest>` (and later
  `PackageConfig`) as serde_json writes the value, or the error as toml renders it
  (`tests/differential/config`).

## Consequences

- A new config type costs its fields and its custom visitors, not a new reading of serde.
- The layer covers what Gleam's types use and no more. A type that needs more of serde (a map
  with integer keys, an adjacently tagged enum) adds it here, checked against the reference.
- The reference driver builds a copy of the compiler's source with one line changed, because
  the Rust of this sandbox (1.97) treats a method that `config.rs` calls,
  `Option::map_or_default`, as unstable; the copy calls `map_or(String::new(), ..)`, which
  does the same.
