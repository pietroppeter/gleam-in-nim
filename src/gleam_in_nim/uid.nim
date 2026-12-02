## port-of: compiler-core/src/uid.rs
## port-status: verified
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2022 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/uid.rs.

## A generator of unique ids. Upstream it is an `Arc<AtomicU64>`, shared by
## its clones, so that one counter serves a whole compilation even across
## threads. Here it is a `ref` to the counter: a copy of the generator shares
## it too. The port is single threaded, so the counter is a plain integer.

type UniqueIdGenerator* = object
  ## A generator of unique ids. Only one should be used per compilation run to
  ## ensure ids do not get reused.
  id: ref uint64

proc newUniqueIdGenerator*(): UniqueIdGenerator =
  ## Upstream `UniqueIdGenerator::new`.
  UniqueIdGenerator(id: new uint64)

proc next*(self: UniqueIdGenerator): uint64 =
  result = self.id[]
  self.id[] += 1
