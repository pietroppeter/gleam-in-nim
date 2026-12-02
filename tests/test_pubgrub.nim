# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: The pubgrub-rs contributors
#
# This Source Code Form is subject to the terms of the Mozilla Public License,
# v. 2.0. If a copy of the MPL was not distributed with this file, You can
# obtain one at https://mozilla.org/MPL/2.0/.
#
# Not a port of a Gleam file. Translated to Nim from the tests of the Rust
# crate pubgrub 0.3.0, tests/examples.rs and tests/tests.rs (the pubgrub-rs
# contributors, MPL-2.0). This file keeps the crate's licence (decision 0014).
#
# Where a test compares the text of the crate's `DefaultStringReporter`, which
# is not translated (the compiler writes its own report), it checks the
# derivation tree the report is written from instead. The crate's
# `SemanticVersion` is a tuple of three numbers here. Its property tests
# (tests/proptest.rs) are replaced by tests/differential/pubgrub.

import std/[unittest, options, sets]
import gleam_in_nim/version_ranges
import gleam_in_nim/pubgrub/solver
import gleam_in_nim/pubgrub/provider

type Sem = (int, int, int)

proc solution[P, V](r: ResolveResult[P, V, string]): seq[(P, V)] =
  check r.ok
  if r.ok: r.solution else: @[]

proc sorted[P, V](s: seq[(P, V)]): seq[(P, V)] =
  ## The crate compares the solution as a map, without its order.
  result = s
  for i in 1 ..< result.len:
    var j = i
    while j > 0 and result[j - 1][0] > result[j][0]:
      swap(result[j - 1], result[j])
      dec j

suite "pubgrub: tests/examples.rs":
  test "no_conflict":
    var dp: OfflineDependencyProvider[string, Sem]
    dp.addDependencies("root", (1, 0, 0), [("foo", between((1, 0, 0), (2, 0, 0)))])
    dp.addDependencies("foo", (1, 0, 0), [("bar", between((1, 0, 0), (2, 0, 0)))])
    dp.addDependencies("bar", (1, 0, 0), newSeq[(string, Ranges[Sem])]())
    dp.addDependencies("bar", (2, 0, 0), newSeq[(string, Ranges[Sem])]())
    check dp.resolve("root", (1, 0, 0)).solution.sorted ==
      @[("bar", (1, 0, 0)), ("foo", (1, 0, 0)), ("root", (1, 0, 0))]

  test "avoiding_conflict_during_decision_making":
    var dp: OfflineDependencyProvider[string, Sem]
    dp.addDependencies("root", (1, 0, 0), [
      ("foo", between((1, 0, 0), (2, 0, 0))),
      ("bar", between((1, 0, 0), (2, 0, 0)))])
    dp.addDependencies("foo", (1, 1, 0), [("bar", between((2, 0, 0), (3, 0, 0)))])
    dp.addDependencies("foo", (1, 0, 0), newSeq[(string, Ranges[Sem])]())
    dp.addDependencies("bar", (1, 0, 0), newSeq[(string, Ranges[Sem])]())
    dp.addDependencies("bar", (1, 1, 0), newSeq[(string, Ranges[Sem])]())
    dp.addDependencies("bar", (2, 0, 0), newSeq[(string, Ranges[Sem])]())
    check dp.resolve("root", (1, 0, 0)).solution.sorted ==
      @[("bar", (1, 1, 0)), ("foo", (1, 0, 0)), ("root", (1, 0, 0))]

  test "conflict_resolution":
    var dp: OfflineDependencyProvider[string, Sem]
    dp.addDependencies("root", (1, 0, 0), [("foo", higherThan((1, 0, 0)))])
    dp.addDependencies("foo", (2, 0, 0), [("bar", between((1, 0, 0), (2, 0, 0)))])
    dp.addDependencies("foo", (1, 0, 0), newSeq[(string, Ranges[Sem])]())
    dp.addDependencies("bar", (1, 0, 0), [("foo", between((1, 0, 0), (2, 0, 0)))])
    check dp.resolve("root", (1, 0, 0)).solution.sorted ==
      @[("foo", (1, 0, 0)), ("root", (1, 0, 0))]

  test "conflict_with_partial_satisfier":
    var dp: OfflineDependencyProvider[string, Sem]
    # root 1.0.0 depends on foo ^1.0.0 and target ^2.0.0
    dp.addDependencies("root", (1, 0, 0), [
      ("foo", between((1, 0, 0), (2, 0, 0))),
      ("target", between((2, 0, 0), (3, 0, 0)))])
    # foo 1.1.0 depends on left ^1.0.0 and right ^1.0.0
    dp.addDependencies("foo", (1, 1, 0), [
      ("left", between((1, 0, 0), (2, 0, 0))),
      ("right", between((1, 0, 0), (2, 0, 0)))])
    dp.addDependencies("foo", (1, 0, 0), newSeq[(string, Ranges[Sem])]())
    # left 1.0.0 depends on shared >=1.0.0
    dp.addDependencies("left", (1, 0, 0), [("shared", higherThan((1, 0, 0)))])
    # right 1.0.0 depends on shared <2.0.0
    dp.addDependencies("right", (1, 0, 0), [("shared", strictlyLowerThan((2, 0, 0)))])
    dp.addDependencies("shared", (2, 0, 0), newSeq[(string, Ranges[Sem])]())
    # shared 1.0.0 depends on target ^1.0.0
    dp.addDependencies("shared", (1, 0, 0), [("target", between((1, 0, 0), (2, 0, 0)))])
    dp.addDependencies("target", (2, 0, 0), newSeq[(string, Ranges[Sem])]())
    dp.addDependencies("target", (1, 0, 0), newSeq[(string, Ranges[Sem])]())
    check dp.resolve("root", (1, 0, 0)).solution.sorted ==
      @[("foo", (1, 0, 0)), ("root", (1, 0, 0)), ("target", (2, 0, 0))]

  test "double_choices":
    var dp: OfflineDependencyProvider[string, uint32]
    dp.addDependencies("a", 0'u32, [("b", full[uint32]()), ("c", full[uint32]())])
    dp.addDependencies("b", 0'u32, [("d", singleton(0'u32))])
    dp.addDependencies("b", 1'u32, [("d", singleton(1'u32))])
    dp.addDependencies("c", 0'u32, newSeq[(string, Ranges[uint32])]())
    dp.addDependencies("c", 1'u32, [("d", singleton(2'u32))])
    dp.addDependencies("d", 0'u32, newSeq[(string, Ranges[uint32])]())
    check dp.resolve("a", 0'u32).solution.sorted ==
      @[("a", 0'u32), ("b", 0'u32), ("c", 0'u32), ("d", 0'u32)]

  test "confusing_with_lots_of_holes":
    var dp: OfflineDependencyProvider[string, uint32]
    # root depends on foo...
    dp.addDependencies("root", 1'u32, [("foo", full[uint32]()), ("baz", full[uint32]())])
    for i in 1 ..< 6:
      # foo depends on bar...
      dp.addDependencies("foo", uint32(i), [("bar", full[uint32]())])
    # This package is part of the dependency tree, but it's not part of the
    # conflict.
    dp.addDependencies("baz", 1'u32, newSeq[(string, Ranges[uint32])]())
    let r = dp.resolve("root", 1'u32)
    check not r.ok
    check r.error.kind == peNoSolution
    var tree = r.error.vNoSolution
    # The crate checks the report: "Because there is no available version for
    # bar and foo 1 | 2 | 3 | 4 | 5 depends on bar, foo 1 | 2 | 3 | 4 | 5 is
    # forbidden. And because there is no version of foo in <1 | >1, <2 | >2,
    # <3 | >3, <4 | >4, <5 | >5 and root 1 depends on foo, root 1 is
    # forbidden." Here, the tree it is written from, as the crate builds it
    # (printed by tests/differential/pubgrub's Rust driver).
    check tree.kind == dtDerived
    let fooAny = tree.vDerived.cause1[]
    check fooAny.kind == dtDerived
    check $fooAny.vDerived.cause1[].vExternal ==
      "there is no version of foo in <1 | >1, <2 | >2, <3 | >3, <4 | >4, <5 | >5"
    let fooSome = fooAny.vDerived.cause2[]
    check fooSome.kind == dtDerived
    check $fooSome.vDerived.cause1[].vExternal == "there is no available version for bar"
    check $fooSome.vDerived.cause2[].vExternal == "foo 1 | 2 | 3 | 4 | 5 depends on bar"
    check $tree.vDerived.cause2[].vExternal == "root 1 depends on foo"
    tree.collapseNoVersions()
    # The crate: "Because foo depends on bar and root 1 depends on foo, root 1
    # is forbidden."
    check tree.kind == dtDerived
    check $tree.vDerived.cause1[].vExternal == "foo depends on bar"
    check $tree.vDerived.cause2[].vExternal == "root 1 depends on foo"
    check tree.packages == toHashSet(["root", "foo", "bar"])

suite "pubgrub: tests/tests.rs":
  test "same_result_on_repeated_runs":
    var dp: OfflineDependencyProvider[string, uint32]
    dp.addDependencies("c", 0'u32, newSeq[(string, Ranges[uint32])]())
    dp.addDependencies("c", 2'u32, newSeq[(string, Ranges[uint32])]())
    dp.addDependencies("b", 0'u32, newSeq[(string, Ranges[uint32])]())
    dp.addDependencies("b", 1'u32, [("c", between(0'u32, 1'u32))])
    dp.addDependencies("a", 0'u32, [("b", full[uint32]()), ("c", full[uint32]())])
    let one = dp.resolve("a", 0'u32)
    for _ in 0 ..< 10:
      let other = dp.resolve("a", 0'u32)
      check one.ok and other.ok
      if one.ok and other.ok:
        check one.solution.sorted == other.solution.sorted

  test "should_always_find_a_satisfier":
    var dp: OfflineDependencyProvider[string, uint32]
    dp.addDependencies("a", 0'u32, [("b", empty[uint32]())])
    let r1 = dp.resolve("a", 0'u32)
    check not r1.ok and r1.error.kind == peNoSolution
    dp.addDependencies("c", 0'u32, [("a", full[uint32]())])
    let r2 = dp.resolve("c", 0'u32)
    check not r2.ok and r2.error.kind == peNoSolution

  test "depend_on_self":
    var dp: OfflineDependencyProvider[string, uint32]
    dp.addDependencies("a", 0'u32, [("a", full[uint32]())])
    check dp.resolve("a", 0'u32).ok
    dp.addDependencies("a", 66'u32, [("a", singleton(111'u32))])
    check not dp.resolve("a", 66'u32).ok
