---
title: gcc builds without identical code folding; timing builds use link time optimisation
status: accepted
date: 2026-12-09
---

## Context

The benchmark of the performance phase (the post *The benchmark and the plan*) tried a build
with link time optimisation (`-d:lto`, gcc's `-flto`): it crashed on its first bit array
pattern, in a copy of a `BitArraySize`. The step *perf-lto* (the post *Link time
optimisation, and a gcc bug*) found why. gcc's identical code folding (`-fipa-icf`, on at
`-O2` and above) merged `options.some` for `BitArraySize[Unit]` (in `parse.nim`'s C) with
`options.some` for `BitArraySegmentTruncation` (in `ast.nim`'s C). Both copy a 72-byte struct,
so the two functions look the same; but gcc then copies the merged struct field by field and
skips the padding of `BitArraySegmentTruncation`, and seven of those padding bytes are, in a
`BitArraySize`, the upper bytes of a string's pointer. Without link time optimisation the two
functions live in different object files and are never compared.

This is the bug class of gcc's PR 113359 ("ICF&SRA: Make ICF and SRA agree on padding", fixed
for gcc 14, with `-fno-strict-aliasing`, which Nim always passes). gcc 14.2 still crashes on
the port, so the fix does not cover this case. Nothing in the port or in Nim's C is undefined
behaviour: copying a struct must copy every byte a reader of that type can see.

Turning the folding off (`-fno-ipa-icf`) removes the crash; the corpus then compiles
identically to the reference on both targets. It costs nothing measurable: a `gleam_stdlib`
compile does 0.02% more instructions. Link time optimisation saves about a ninth of the
instructions of that compile and a few percent of the benchmark's time, and makes an
incremental build relink the whole program (about two minutes here).

## Decision

1. `nim.cfg` passes `-fno-ipa-icf` to gcc, compiling and linking, for every build: the same
   merge could happen inside one C file, where there is no crash to tell us.
2. The benchmark's build of the port (`tools/bench.sh` with no variant) is `-d:release -d:lto`,
   the build a release of the port would ship. Everyday builds and the tools' instructions keep
   `-d:release`, for the faster rebuilds.

## Consequences

- `-d:lto` is safe to use; a performance step that compares with an entry of `perf.json`
  before this record compares with a build without link time optimisation, and says so.
- If a later gcc folds identical code correctly, the flag can go, in a record that supersedes
  this one, after a `-d:lto` build of that gcc compiles the corpus identically without it.
- Whether to report the case to gcc is Pietro's call; the post has the reproduction.
