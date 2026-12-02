---
title: TOML is read by a port of the crates Gleam uses
status: accepted
date: 2026-12-02
---

## Context

Every Gleam project has a `gleam.toml`, and every build reads or writes a `manifest.toml`.
Upstream reads both with the Rust crate `toml` (1.1.4 in the reference compiler's
`Cargo.lock`), which lexes and parses with the crate `toml_parser` (1.1.3) and keeps dates in
`toml_datetime` (1.1.1). When a file is broken, Gleam prints the crate's error as it is, with
line, column and a caret:

```
error: File IO failure
...
    TOML parse error at line 2, column 11
  |
2 | version = "1.0"
  |           ^^^^^
missing patch version: 1.0
```

The port must print the same text (decision 0004). The error is the crate's, its words and its
spans, so a TOML reader of our own, or a Nim TOML library, would print something else on every
broken file. The crates are under "MIT OR Apache-2.0": they may be translated, and the
licence of the translation may be chosen between the two. Taking Apache-2.0 keeps these files
under the repository's licence, so the rule of
[decision 0014](#0014-a-port-of-a-permissively-licensed-crate-keeps-the-crate-s-licence-and-notice)
for crates under another licence (a file of their own, a text in `LICENSES/`) is not needed.

## Decision

- The reading half of the crates is ported: all of `toml_parser`, and from `toml` the
  deserializer, its error type and its `Display`, plus what of `toml_datetime` and
  `serde_spanned` it needs. The writing half (`toml_writer`, `ser/`) is not ported until the
  port writes a `manifest.toml`; `toml_edit` is not used by the reference compiler for reading.
- The versions are those of the reference compiler's `Cargo.lock`, and the test drivers pin
  them with the same lock file.
- A ported crate is a module named after it, with its files in a directory of the same name
  when they are many (`src/gleam_in_nim/toml_parser.nim` and `toml_parser/`). Each file starts
  with an SPDX header naming the crate, its version, its licence and the Rust files it comes
  from, like `codespan_reporting.nim`. It has no `port-of` line, which names files of the Gleam
  repository only.
- serde is not ported. Gleam's config types are read from the crate's table of values by
  procs written for them, in the modules that port those types; they report the errors serde
  would, with the same words.
- Where Nim cannot say what Rust says the same way (a trait with many implementations, a
  borrowed `&str`), the file's header lists the differences. Behaviour does not change: the
  port is held to the crate by a differential test (`tests/differential/toml`), a Rust driver
  over the pinned crates that prints tokens, events, decoded values and errors for each
  document, compared line by line with the Nim.

## Consequences

- A broken `gleam.toml` gets the same message from the port as from `gleam`.
- About 3,500 lines of `toml_parser` and 2,500 of `toml` are ported for one feature, error
  messages. In exchange, nothing about reading TOML is a guess.
- When the reference compiler is updated, the crates' versions in its lock file are checked,
  and the differential test is rerun on the new versions.
