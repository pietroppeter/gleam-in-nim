## A stand in for the `bimap` crate's `BiMap`, as far as the port uses it: a
## map from left values to right values, where both directions are unique.
## `[]=` is upstream's `insert`: it first removes any pair with the same left
## or the same right value. `removeByRight` is upstream's `remove_by_right`;
## the index of right values makes it a lookup, not a scan of every pair
## (side quest *Where the time goes, part three*).
##
## It is its own type so that `rust_debug` prints it as `bimap` does, with
## `left <> right` for each entry.

import std/tables

type BiMap*[L, R] = object
  table*: Table[L, R]
  right: Table[R, L]

func len*[L, R](self: BiMap[L, R]): int = self.table.len
func contains*[L, R](self: BiMap[L, R], key: L): bool = key in self.table
func `[]`*[L, R](self: BiMap[L, R], key: L): R = self.table[key]
proc del*[L, R](self: var BiMap[L, R], key: L) =
  if key in self.table:
    self.right.del self.table[key]
    self.table.del key
proc removeByRight*[L, R](self: var BiMap[L, R], value: R) =
  if value in self.right:
    self.table.del self.right[value]
    self.right.del value
proc `[]=`*[L, R](self: var BiMap[L, R], key: L, value: R) =
  self.del key
  self.removeByRight value
  self.table[key] = value
  self.right[value] = key
iterator pairs*[L, R](self: BiMap[L, R]): (L, R) =
  for key, value in self.table.pairs:
    yield (key, value)
