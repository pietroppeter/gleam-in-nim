# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: The pubgrub-rs contributors
#
# This Source Code Form is subject to the terms of the Mozilla Public License,
# v. 2.0. If a copy of the MPL was not distributed with this file, You can
# obtain one at https://mozilla.org/MPL/2.0/.
#
# Not a port of a Gleam file. Translated to Nim from the Rust crate pubgrub
# 0.3.0, src/internal/arena.rs (the pubgrub-rs contributors, MPL-2.0). This
# file keeps the crate's licence (decision 0014).

import std/[hashes, tables]

type
  Id*[T] = object
    ## The index of a value allocated in an arena that holds `T`s.
    ##
    ## The type parameter `T` only tells apart the ids of different arenas
    ## (Rust's `PhantomData`); it is not stored.
    raw: uint32

  IdRange*[T] = object
    ## Rust's `Range<Id<T>>`: the ids from `start` to `stop`, `stop` left out.
    start*, stop*: Id[T]

  Arena*[T] = object
    ## An arena: values are pushed and never removed, and an `Id` finds them
    ## again. The crate uses it for incompatibilities.
    data: seq[T]

  HashArena*[T] = object
    ## An arena that gives one id to equal values: the crate's package store,
    ## an `IndexSet`.
    data: seq[T]
    index: Table[T, int]

func `==`*[T](a, b: Id[T]): bool = a.raw == b.raw
func hash*[T](id: Id[T]): Hash = hash(id.raw)
func intoRaw*[T](id: Id[T]): int = int(id.raw)
func idFrom[T](n: uint32): Id[T] = Id[T](raw: n)
func `$`*[T](id: Id[T]): string = "Id(" & $id.raw & ")"

iterator ids*[T](r: IdRange[T]): Id[T] =
  ## Rust's `Id::range_to_iter`. (Named, not `items`: a `for` loop in a
  ## generic proc looks `items` up where the proc is instantiated.)
  var n = r.start.raw
  while n < r.stop.raw:
    yield idFrom[T](n)
    inc n

func initArena*[T](): Arena[T] = Arena[T](data: @[])

proc alloc*[T](self: var Arena[T], value: sink T): Id[T] =
  let raw = self.data.len
  self.data.add value
  idFrom[T](uint32(raw))

proc allocIter*[T](self: var Arena[T], values: openArray[T]): IdRange[T] =
  let start = idFrom[T](uint32(self.data.len))
  for v in values:
    discard self.alloc(v)
  let stop = idFrom[T](uint32(self.data.len))
  IdRange[T](start: start, stop: stop)

func `[]`*[T](self: Arena[T], id: Id[T]): lent T = self.data[int(id.raw)]

func initHashArena*[T](): HashArena[T] =
  HashArena[T](data: @[], index: initTable[T, int]())

proc alloc*[T](self: var HashArena[T], value: T): Id[T] =
  ## The id of `value`, allocating it if it is new (`IndexSet::insert_full`).
  let found = self.index.getOrDefault(value, -1)
  if found >= 0:
    return idFrom[T](uint32(found))
  let raw = self.data.len
  self.data.add value
  self.index[value] = raw
  idFrom[T](uint32(raw))

func `[]`*[T](self: HashArena[T], id: Id[T]): lent T = self.data[int(id.raw)]
