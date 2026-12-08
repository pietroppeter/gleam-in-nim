## port-of: compiler-core/src/dep_tree.rs
## port-status: verified
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/dep_tree.rs.
#
# `toposort` and the depth first search it runs are ported from petgraph 0.8.3
# (src/algo/mod.rs, src/visit/dfsvisit.rs), MIT OR Apache-2.0, by bluss and
# the petgraph contributors.

## Sorting names by their dependencies: upstream uses it for type aliases (and
## the build tool for modules). A cycle is an error that names the cycle.
##
## petgraph's `Graph` visits the neighbours of a node newest edge first, and
## which cycle is reported, and in which order, depends on it: the graph here
## is two lists of edges per node, and every walk goes through them backwards.

import std/[sets, tables]

type
  DepTreeErrorKind* = enum
    dtCycle

  DepTreeError* = object
    case kind*: DepTreeErrorKind
    of dtCycle: vCycle*: seq[string]

  DepTreeFailure* = object of CatchableError
    ## Upstream's `Err(dep_tree::Error)`.
    error*: DepTreeError

  Graph = object
    outgoing: seq[seq[int]] ## The targets of each node's edges, oldest first.
    incoming: seq[seq[int]] ## The sources of each node's incoming edges, oldest first.

proc addNode(graph: var Graph): int =
  graph.outgoing.add @[]
  graph.incoming.add @[]
  graph.outgoing.high

proc addEdge(graph: var Graph, a, b: int) =
  graph.outgoing[a].add b
  graph.incoming[b].add a

proc toposort(graph: Graph): (bool, seq[int], int) =
  ## petgraph's `toposort`: `(true, order, _)`, or `(false, _, node)` with a
  ## node of a cycle.
  var discovered = newSeq[bool](graph.outgoing.len)
  var finished = newSeq[bool](graph.outgoing.len)
  var finishStack: seq[int]
  var stack: seq[int]
  for i in 0 ..< graph.outgoing.len:
    if discovered[i]:
      continue
    stack.add i
    while stack.len > 0:
      let nx = stack[^1]
      if not discovered[nx]:
        discovered[nx] = true
        # First time visiting `nx`: Push neighbors, don't pop `nx`
        for k in countdown(graph.outgoing[nx].high, 0):
          let succ = graph.outgoing[nx][k]
          if succ == nx:
            # self cycle
            return (false, @[], nx)
          if not discovered[succ]:
            stack.add succ
      else:
        discard stack.pop()
        if not finished[nx]:
          finished[nx] = true
          # Second time: All reachable nodes must have been finished
          finishStack.add nx
  var reversed: seq[int]
  for k in countdown(finishStack.high, 0):
    reversed.add finishStack[k]
  finishStack = reversed

  # Walk the reversed graph from each node in order: a node that reaches
  # another one not yet visited is in a cycle with it.
  for i in 0 ..< discovered.len:
    discovered[i] = false
  for i in finishStack:
    stack.setLen 0
    stack.add i
    var cycle = false
    while stack.len > 0:
      let node = stack.pop()
      if discovered[node]:
        continue
      discovered[node] = true
      for k in countdown(graph.incoming[node].high, 0):
        let succ = graph.incoming[node][k]
        if not discovered[succ]:
          stack.add succ
      if cycle:
        return (false, @[], node)
      cycle = true
  (true, finishStack, 0)

proc findCycle(
    origin, parent: int, graph: Graph, path: var seq[int], seen: var HashSet[int]
): bool =
  seen.incl parent
  for k in countdown(graph.outgoing[parent].high, 0):
    let node = graph.outgoing[parent][k]
    if node == origin:
      path.add node
      return true
    if node in seen:
      continue
    if findCycle(origin, node, graph, path, seen):
      path.add node
      return true
  false

proc importCycle(origin: int, graph: Graph, values: var Table[int, string]): seq[string] =
  var path: seq[int]
  var seen: HashSet[int]
  discard findCycle(origin, origin, graph, path, seen)
  for index in path:
    var value: string
    doAssert values.pop(index, value), "dep_tree::import_cycle(): cannot find values for index"
    result.add value

proc toposortDeps*(inputs: seq[(string, seq[string])]): seq[string] =
  ## Raises `DepTreeFailure` on a cycle.
  var graph: Graph
  var values = initTable[int, string]()
  var indexes = initTable[string, int]()

  for (value, deps) in inputs:
    let index = graph.addNode()
    indexes[value] = index
    values[index] = value

  for (value, deps) in inputs:
    doAssert value in indexes, "Finding index for value"
    let fromIndex = indexes[value]
    for dep in deps:
      if dep in indexes:
        graph.addEdge(fromIndex, indexes[dep])

  let (ok, sorted, cycleNode) = toposort(graph)
  if not ok:
    var failure = newException(DepTreeFailure, "dependency cycle")
    failure.error = DepTreeError(kind: dtCycle, vCycle: importCycle(cycleNode, graph, values))
    raise failure

  for k in countdown(sorted.high, 0):
    var value: string
    doAssert values.pop(sorted[k], value), "Finding value for index"
    result.add value
