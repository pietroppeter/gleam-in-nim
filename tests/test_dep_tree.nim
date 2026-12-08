## port-of: compiler-core/src/dep_tree.rs
## port-status: verified
##
## Upstream's tests of `toposort_deps`, at the bottom of dep_tree.rs.

import std/unittest
import ../src/gleam_in_nim/dep_tree

proc cycle(inputs: seq[(string, seq[string])]): seq[string] =
  try:
    discard toposortDeps(inputs)
    doAssert false, "expected a cycle"
  except DepTreeFailure as failure:
    result = failure.error.vCycle

suite "dep_tree":
  test "toposort_deps_test":
    # All deps are nodes
    check toposortDeps(@[("a", @["b"]), ("c", @[]), ("b", @["c"])]) == @["c", "b", "a"]
    # No deps
    check toposortDeps(@[("no-deps-1", @[]), ("no-deps-2", newSeq[string]())]) ==
      @["no-deps-1", "no-deps-2"]
    # Some deps are not nodes (and thus are ignored)
    check toposortDeps(@[("a", @["b", "z"]), ("b", @["x"])]) == @["b", "a"]

  test "cycle_detection":
    check cycle(@[("a", @["a"])]) == @["a"]
    check cycle(@[("a", @["b"]), ("b", @["c"]), ("c", @["a"])]) == @["c", "b", "a"]
    check cycle(@[
      ("a", @["b"]), ("b", @["c"]), ("c", @["d"]), ("d", @["e"]), ("e", @["b"]), ("a", @["f"])
    ]) == @["e", "d", "c", "b"]
