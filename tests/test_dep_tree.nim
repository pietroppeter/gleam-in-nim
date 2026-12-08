## port-part-of: compiler-core/src/dep_tree.rs
## (its tests)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/dep_tree.rs.
import std/unittest
import ../src/gleam_in_nim/dep_tree

func ok(order: seq[string]): auto = (true, order)

suite "dep_tree.rs":
  test "toposort_deps_test":
    # All deps are nodes
    let r1 = toposortDeps(@[("a", @["b"]), ("c", newSeq[string]()), ("b", @["c"])])
    check (r1.ok, r1.order) == ok(@["c", "b", "a"])
    # No deps
    let r2 = toposortDeps(@[("no-deps-1", newSeq[string]()), ("no-deps-2", newSeq[string]())])
    check (r2.ok, r2.order) == ok(@["no-deps-1", "no-deps-2"])
    # Some deps are not nodes (and thus are ignored)
    let r3 = toposortDeps(@[("a", @["b", "z"]), ("b", @["x"])])
    check (r3.ok, r3.order) == ok(@["b", "a"])

  test "cycle_detection":
    # a ---+
    # ^    |
    # |    v
    # +----+
    let r1 = toposortDeps(@[("a", @["a"])])
    check not r1.ok
    check r1.error.vCycle == @["a"]
    # a -> b -> c
    # ^         v
    # |         |
    # +---------+
    let r2 = toposortDeps(@[("a", @["b"]), ("b", @["c"]), ("c", @["a"])])
    check not r2.ok
    check r2.error.vCycle == @["c", "b", "a"]
    # a -> b <- e
    # |    |    ^
    # v    v    |
    # f    c -> d
    let r3 = toposortDeps(@[("a", @["b"]), ("b", @["c"]), ("c", @["d"]),
                            ("d", @["e"]), ("e", @["b"]), ("a", @["f"])])
    check not r3.ok
    check r3.error.vCycle == @["e", "d", "c", "b"]
