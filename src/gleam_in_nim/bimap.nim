## A stand in for the `bimap` crate's `BiMap`, as far as the port uses it: a
## map from left values to right values, where upstream keeps both directions
## unique. Here it is a table; `removeByRight` in `typ/printer.nim` keeps the
## right side unique where upstream relies on it.
##
## It is its own type so that `rust_debug` prints it as `bimap` does, with
## `left <> right` for each entry.

import std/tables

type BiMap*[L, R] = object
  table*: Table[L, R]

func len*[L, R](self: BiMap[L, R]): int = self.table.len
func contains*[L, R](self: BiMap[L, R], key: L): bool = key in self.table
func `[]`*[L, R](self: BiMap[L, R], key: L): R = self.table[key]
proc `[]=`*[L, R](self: var BiMap[L, R], key: L, value: R) = self.table[key] = value
proc del*[L, R](self: var BiMap[L, R], key: L) = self.table.del key
iterator pairs*[L, R](self: BiMap[L, R]): (L, R) =
  for key, value in self.table.pairs:
    yield (key, value)
