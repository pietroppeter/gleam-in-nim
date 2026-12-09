---
title: The encryption of the Hex token (age with a passphrase) is written here too
status: accepted
date: 2026-12-09
---

## Context

`gleam publish` and the Hex account commands sign in to Hex and keep the token on disk,
encrypted with a password the user chooses (`compiler-core/src/encryption.rs`). Upstream does
this with the crate age 0.12.1: a passphrase recipient (scrypt), ChaCha20-Poly1305 in age's
STREAM construction, HKDF and HMAC with SHA-256, and the ASCII armor. The file is
`~/.cache/gleam/hex/hexpm/credentials.toml`, and the same file is read by whichever compiler
the user runs next, so the port must read what the reference wrote and write what it reads.

[Decision 0018](#0018-the-hex-client-s-hashes-signatures-and-gzip-are-written-here-only-tls-comes-from-the-system) wrote the hashes, signatures and
gzip of the Hex client in Nim, from their standards, and kept only TLS outside. Nim's standard
library has none of these primitives either.

## Decision

- HMAC, HKDF and PBKDF2 with SHA-256 (RFC 2104, RFC 5869, RFC 8018), scrypt with p = 1
  (RFC 7914), ChaCha20 and Poly1305 and their AEAD (RFC 8439) are written in Nim, in
  `src/gleam_in_nim/crypto/`, on the SHA-256 of decision 0018.
- The part of age that Gleam uses (encrypting to a passphrase, armored; decrypting with one)
  is a port of the crates age 0.12.1 and age-core 0.12.0, `src/gleam_in_nim/age.nim`,
  including the order in which its parser gives up on a broken file, so that every error is the
  same kind of error.
- They are checked against the standards' vectors (`tests/test_age.nim`) and against the
  crate: `tests/differential/age` encrypts with each side and decrypts with the other, and
  feeds both thousands of broken files.

## Consequences

- Credentials stored by the reference are read by the port, and the other way round (checked by
  `tests/differential/hexcli`).
- More cryptographic code that is ours to keep right; it is small, and nothing in it chooses a
  secret but the operating system's random bytes (`std/sysrand`).
- age picks the scrypt work factor by timing scrypt on the machine, aiming at one second. The
  port's scrypt is slower than the crate's (about 1.8 times), so on the same machine it picks a
  factor one step lower more often. The file reads the same either way; see *Divergences*.
