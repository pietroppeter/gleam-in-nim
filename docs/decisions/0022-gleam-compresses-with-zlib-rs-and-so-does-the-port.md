---
title: Gleam compresses with zlib-rs, and so does the port
status: accepted
date: 2026-12-08
---

## Context

`gleam publish` and `gleam export hex-tarball` write a Hex package: a tar holding
`contents.tar.gz`, and a checksum of it all. `gleam export escript` writes a ZIP archive of
deflated BEAM files. For the port to write the same bytes (and so the same checksum), it has to
compress exactly as the reference does, and DEFLATE is not one answer: every compressor picks
its own matches.

The reference compresses with the crate flate2 1.1.9, and the crate `zip` 8.6 (whose `deflate`
feature Gleam turns on) asks for flate2's `zlib-rs` backend: so both the gzip of a tarball and
the deflate of an escript come from zlib-rs 0.6.7, a Rust port of zlib-ng, at level 6. A first
translation of miniz (flate2's default backend) wrote valid gzip that was not the reference's.

zlib-ng's output also depends on how the input is cut into calls: its hash reads four bytes,
some of them past the input given so far, and `deflate_medium` forgets its look-ahead between
calls. So the writers above it matter too: tar's `Builder` (a header, the data in the 8 KiB
pieces of `io::copy`, the padding), zip's `io::copy`, and flate2's 32 KiB of output room.

## Decision

- `src/gleam_in_nim/zlib_rs/deflate.nim` translates the compressor of zlib-rs 0.6.7 that level
  6 uses (`deflate_medium`, the standard hash, the trees). It is under the zlib licence, as the
  crate is, in its own file with an SPDX header, the licence text in `LICENSES/` and a
  paragraph in `NOTICE`. Only levels 3 to 6 are there.
- `src/gleam_in_nim/gz_encoder.nim` translates flate2's `GzEncoder`, `DeflateEncoder` and
  `zio::Writer` (MIT OR Apache-2.0, taken under Apache-2.0), and
  `src/gleam_in_nim/tar_builder.nim` the writing half of tar 0.4.46 (the same licences). Both
  keep the cuts of the Rust: each write of the caller is a write here.
- `src/gleam_in_nim/zip_writer.nim` deflates each file as zip 8.6 does with its default
  options, through the same encoder.
- Each is checked against the crates themselves, byte for byte, by a Rust driver in
  `tests/differential/` (`deflate`, `tarwrite`, `zip`), and the whole tarball by
  `tools/hextarballcheck.nim` against the reference `gleam`.
- `flate.nim` (decision 0018) stays the decompressor: reading needs no particular compressor.

## Consequences

- A tarball the port writes has the reference's checksum, but where upstream itself is not
  deterministic: the requirements of `metadata.config` come from a `HashMap`, so their order
  (and the checksum) changes from one run of the reference to the next. The port writes them in
  the order of `gleam.toml` (`docs/divergences.md`).
- Escripts are the reference's bytes; the divergence "The archive of an escript is stored" is
  gone.
- A change of flate2, zlib-rs, tar or zip in a later snapshot of Gleam means a new translation,
  found by the differential tests (they pin the versions).
