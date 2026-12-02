---
title: Where upstream's answer depends on the order of a hash map, the port picks an order
status: proposed
date: 2026-12-02
---

## Context

The reference is the specification ([decision 0003](#0003-the-pinned-compiler-and-its-tests-are-the-specification)),
and a stage is done when its output is identical to the reference's, byte for byte
([decision 0004](#0004-outputs-are-compared-byte-for-byte-with-the-reference)). Both assume
that the reference gives one answer to one question.

Dependency resolution does not. Upstream keeps the requirements of a release in a Rust
`HashMap`, whose order changes from one run of the program to the next, and hands them to the
solver in that order. The order decides which conflict the solver meets first, so the same
`gleam` on the same input can print another error, and sometimes picks other versions (the
measurements are in the post *The resolver changes its mind*). Every one of those answers is a
correct one: the versions satisfy every requirement, the error names a real conflict. There is
no single text to be identical to.

## Decision

- Where upstream iterates a hash map and the order can reach the output, the port iterates in
  one stated order. For the requirements of a release, and of the root package, that order is
  the names of the packages, sorted byte by byte. For the list of package names that ends one of
  the resolver's messages, the same.
- Inside a ported solver, a map keeps the order of insertion (`OrderedTable`), so that nothing
  depends on how a hash table is laid out.
- The oracle for such a stage is upstream with the same choice made, and nothing else changed:
  `tests/differential/dependency/vendor.sh` makes that build from the crate, with the change
  written out in the script. The port must be identical to it, byte for byte. Upstream as it is
  stays in the test too, to measure how often the chosen answer is one upstream gives.
- Each such place is an entry in `docs/divergences.md`, worded as what it is: not a different
  answer, but one answer where upstream has several.

## Consequences

- The port is deterministic where upstream is not: the same project resolves to the same
  versions on every run. That is a difference a user could notice, and a pleasant one.
- "Identical to the reference" keeps a precise meaning for the resolver, at the price of an
  oracle that is upstream plus a small patch we must keep honest and small.
- Open: the sorted order is simple, but it is not always an order upstream can produce, because
  pubgrub's own hash map (seeded the same way on every run) reorders the requirements again. A
  port that reproduced that layout would always give an answer upstream can give. Whether that
  is worth the code is for the step that ports the solver, with the numbers of the post in hand.
