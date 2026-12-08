# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: The pubgrub-rs contributors
#
# This Source Code Form is subject to the terms of the Mozilla Public License,
# v. 2.0. If a copy of the MPL was not distributed with this file, You can
# obtain one at https://mozilla.org/MPL/2.0/.
#
# Not a port of a Gleam file. Translated to Nim from the Rust crate pubgrub
# 0.3.0, src/internal/small_map.rs (the pubgrub-rs contributors, MPL-2.0). This
# file keeps the crate's licence (decision 0017).
#
# The crate keeps up to two entries inline and moves to a hash map from the
# third. Here every shape is a sequence of pairs, and `flexible` says the map
# has moved: what matters is the order the entries are visited in, which the
# error messages show. Inline, a new entry goes last, except the third, which
# goes first (`Two` becomes a map holding the new key, then the old two); in
# the map, a new entry goes last and a removed one keeps the others' order.
# The map is the crate's `IndexMap` as patched for the oracle (decision 0012):
# the unpatched crate visits it in the order of a hash.

type
  SmallMap*[K, V] = object
    flexible: bool
    entries: seq[(K, V)]

func len*[K, V](self: SmallMap[K, V]): int = self.entries.len

func find[K, V](self: SmallMap[K, V], key: K): int =
  for i, (k, _) in self.entries:
    if k == key: return i
  -1

func get*[K, V](self: SmallMap[K, V], key: K, found: var bool): V =
  ## Rust's `get`: `found` says whether the key is there.
  let i = self.find(key)
  found = i >= 0
  if found: result = self.entries[i][1]

func hasKey*[K, V](self: SmallMap[K, V], key: K): bool = self.find(key) >= 0

func `[]`*[K, V](self: SmallMap[K, V], key: K): V =
  ## Rust's `get(..).unwrap()`.
  let i = self.find(key)
  doAssert i >= 0, "key not in SmallMap"
  self.entries[i][1]

proc remove*[K, V](self: var SmallMap[K, V], key: K) =
  let i = self.find(key)
  if i >= 0:
    self.entries.delete(i)

proc insert*[K, V](self: var SmallMap[K, V], key: K, value: V) =
  let i = self.find(key)
  if i >= 0:
    self.entries[i][1] = value
  elif not self.flexible and self.entries.len == 2:
    self.flexible = true
    self.entries.insert((key, value), 0)
  else:
    self.entries.add((key, value))

func splitOne*[K, V](self: SmallMap[K, V], key: K, found: var bool): (V, SmallMap[K, V]) =
  ## The value at `key`, and the map without it.
  let i = self.find(key)
  found = i >= 0
  if found:
    var rest = self
    rest.entries.delete(i)
    result = (self.entries[i][1], rest)

proc merge*[K, V](self: var SmallMap[K, V], other: openArray[(K, V)],
                  f: proc (a, b: V): V) =
  ## Merge `other` in: a key only in `other` is inserted, a key in both gets
  ## `f` of the two values. (The crate's `f` may also drop the key; its one
  ## caller never does.)
  for (key, val2) in other:
    let i = self.find(key)
    if i < 0:
      self.insert(key, val2)
    else:
      self.entries[i][1] = f(self.entries[i][1], val2)

iterator pairs*[K, V](self: SmallMap[K, V]): (K, V) =
  for entry in self.entries:
    yield entry

func toSeq*[K, V](self: SmallMap[K, V]): seq[(K, V)] = self.entries

func one*[K, V](key: K, value: V): SmallMap[K, V] =
  SmallMap[K, V](entries: @[(key, value)])

func two*[K, V](a: (K, V), b: (K, V)): SmallMap[K, V] =
  SmallMap[K, V](entries: @[a, b])
