---
title: A port of a permissively licensed crate keeps the crate's licence and notice
status: accepted
date: 2026-12-02
---

## Context

The repository is Apache-2.0, like Gleam ([decision 0007](#0007-ported-files-name-their-origin-and-the-port-is-apache-2-0)).
The porting guide replaces a Rust crate that the compiler depends on with "a small module of
ours that is itself a port". Until now those crates were under Apache-2.0 (codespan-reporting)
or under licences that ask for little (termcolor, unicode-width), and their ports carry the
repository's `SPDX-License-Identifier: Apache-2.0` with a header naming the crate.

Source maps bring the first crate under the BSD 3-clause licence:
[sourcemap](https://github.com/getsentry/rust-sourcemap) 9.3.2, by Armin Ronacher and
contributors. The BSD licence allows a translation and allows shipping it inside an Apache-2.0
work. It asks that the copyright notice, the conditions and the disclaimer stay with the source,
and that the names of the contributors are not used to endorse what we make. A translation into
Nim derives from the files it translates, so it is the crate's licence that applies to it.

## Decision

- A crate under a permissive licence (BSD, MIT, ISC, zlib and the like) may be ported. The Nim
  file that translates it says the crate's licence in its `SPDX-License-Identifier`, the
  crate's copyright in `SPDX-FileCopyrightText`, and the crate, version and files it comes from.
- The text of that licence, with the crate's copyright notice, is in `LICENSES/`, named after
  the licence and the crate (`LICENSES/BSD-3-Clause-sourcemap.txt`). `NOTICE` lists the file.
- Such a file holds the port of the crate and nothing else, so that the boundary of the
  licence is the boundary of the file. Code that uses it imports it.
- Today that is `src/gleam_in_nim/sourcemap.nim`.
- This record does not change the earlier ports: their crates ask for no such file, or are
  Apache-2.0 already. A crate under a copyleft licence is a different question (an MPL-2.0
  crate is the subject of a proposal of its own, waiting for Pietro).

## Consequences

- The repository is "Apache-2.0, except the files that say otherwise". `grep -r
  SPDX-License-Identifier src` lists the exceptions.
- Whoever ships the compiler keeps `LICENSES/` and `NOTICE` with it, as the BSD licence asks.
