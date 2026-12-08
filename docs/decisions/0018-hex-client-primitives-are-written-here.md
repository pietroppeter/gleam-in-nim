---
title: The Hex client's hashes, signatures and gzip are written here; only TLS comes from the system
status: accepted
date: 2026-12-08
---

## Context

Gleam downloads packages from Hex. To read Hex's registry, the client gunzips a record, decodes
it from protobuf, and checks its RSA signature over a SHA-512 digest; to trust a package, it
checks the SHA-256 of the tarball, which is itself gzipped inside. Upstream does this with Rust
crates: flate2 (gzip), prost (protobuf), ring (RSA and SHA-2) and x509-parser (the PEM key),
and talks HTTPS through reqwest with rustls.

The compiler uses Nim's standard library and one package, `bigints`
([decision 0009](#0009-the-compiler-depends-on-one-package-bigints)). Nim's standard
library has no gzip reader, no SHA-2, no RSA and no protobuf. It does have an HTTP client, which
speaks TLS through OpenSSL, loaded at run time (`-d:ssl`).

## Decision

- Inflate and the gzip wrapper (RFC 1951, RFC 1952), SHA-256 and SHA-512 (FIPS 180-4), and
  RSASSA-PKCS1-v1_5 verification with SHA-512 (RFC 8017, with the key read from DER) are
  written in Nim, from those standards: `src/gleam_in_nim/flate.nim` and
  `src/gleam_in_nim/crypto/`. RSA's arithmetic is `bigints`.
- The protobuf messages of the registry are decoded by hand in `hexpm/proto.nim`, following
  prost's rules (unknown fields skipped, packed or unpacked repeated scalars, UTF-8 checked).
- Only the transport comes from outside the repository: HTTPS through `std/httpclient` and the
  system's OpenSSL, when the client starts sending requests.
- These are checked against the crates, not only against the standards: the differential test
  `tests/differential/hexpm` reads real Hex records with the hexpm crate and with the port.

## Consequences

- Hundreds of lines of code that a crate would have given us, and they are ours to keep right.
  They are small and each follows one standard, and they are tested against Python's hashlib
  and gzip, OpenSSL's signatures, and the crate.
- Reading the registry, checking a tarball and unpacking it work without OpenSSL, so the tests
  run anywhere. Only a real download needs it.
- Compression (for `gleam publish`) is not written yet; it comes with publishing.
