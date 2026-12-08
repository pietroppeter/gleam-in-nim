---
title: Tar archives are read by a port of the tar crate
status: accepted
date: 2026-12-08
---

## Context

A Hex package is a tar file that holds `contents.tar.gz`, a gzipped tar of the package's
files. Gleam reads both with the Rust crate `tar` (0.4.46 in the pinned `Cargo.lock`), through
`Downloader::extract_package_from_cache` in `compiler-core/src/hex.rs` and `Untar` in
`compiler-cli/src/dependencies.rs`. What the crate does is what a user sees: which entries are
written and which are skipped (a `..` part, a link out of the directory), the modes and
modification times of the files, and the text of an error, which Gleam prints as it is.

Nim's standard library has no tar reader. The choices were a Nim package, the system's `tar`
command, or porting what the crate does.

## Decision

- `src/gleam_in_nim/tar.nim` ports the reading side of the crate (headers, ustar prefixes, GNU
  long names and sparse files, pax extensions) and `Archive::unpack`, with the settings Gleam
  keeps (no mask, mode & 0o777, modification times kept, ownerships not, overwrite on). Its
  error texts are the crate's.
- The crate is MIT OR Apache-2.0; the port takes it under Apache-2.0 and names its authors in
  the file's header.
- Archives are read from memory. A gzipped one is decoded by `flate.gunzipPrefix`, which gives
  the bytes decoded before a problem and the problem, raised only by a read that reaches it, as
  flate2's lazy `GzDecoder` does.
- `tests/differential/tar` checks it against gleam-core itself: real packages from Hex, broken
  ones and crafted ones, unpacked by both, compared by the files left on disk and the error
  printed.

## Consequences

- No new dependency, no shelling out, and the same answers as Gleam, broken tarballs included.
- About 600 lines that are ours to keep right; the differential test and its mutants
  (`tests/differential/tar/mutants.sh`) say when they drift.
- Writing tar files (for `gleam publish` and `gleam export`) is not ported; it comes with
  those commands.
- Unix only, like the rest of the port's file system code.
