## port-of: compiler-core/src/dep_tree.rs
## port-status: verified
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-core/src/dep_tree.rs.

## The order in which to compile a package's modules: each module after the
## modules it imports, or the cycle that makes such an order impossible.
##
## Upstream builds a `petgraph::Graph` and calls `petgraph::algo::toposort`
## (petgraph 0.8.3). The order that function returns, and the cycle it
## reports, depend on how petgraph walks the graph, so the small part of
## petgraph used here is ported with it: a node's edges are walked newest
## first (petgraph keeps them in a list it adds to at the front), and the
## incoming edges skip self-loops.

import std/[sets, tables]

type
  ErrorKind* = enum
    dteCycle

  Error* = object
    case kind*: ErrorKind
    of dteCycle: vCycle*: seq[string]

  Graph = object
    ## The part of `petgraph::Graph<(), ()>` the sort needs.
    outgoing: seq[seq[int]] ## per node, its edges' targets, oldest first
    incoming: seq[seq[int]] ## per node, its edges' sources, oldest first

func addNode(g: var Graph): int =
  g.outgoing.add @[]
  g.incoming.add @[]
  g.outgoing.high

func addEdge(g: var Graph, a, b: int) =
  g.outgoing[a].add b
  g.incoming[b].add a

iterator neighbors(g: Graph, a: int): int =
  ## Outgoing neighbours, the newest edge first.
  for i in countdown(g.outgoing[a].high, 0): yield g.outgoing[a][i]

iterator incomingNeighbors(g: Graph, a: int): int =
  ## `Reversed(g).neighbors(a)`: incoming neighbours, the newest edge first,
  ## without self-loops.
  for i in countdown(g.incoming[a].high, 0):
    if g.incoming[a][i] != a: yield g.incoming[a][i]

func toposort(g: Graph): tuple[ok: bool, order: seq[int], cycle: int] =
  ## `petgraph::algo::toposort`, based on Kosaraju's strongly connected
  ## components: on success the nodes with every edge's source before its
  ## target; on failure a node of a cycle.
  var discovered = initHashSet[int]()
  var finished = initHashSet[int]()
  var finishStack: seq[int]
  var stack: seq[int]
  for i in 0 ..< g.outgoing.len:
    if i in discovered: continue
    stack.add i
    while stack.len > 0:
      let nx = stack[^1]
      if not discovered.containsOrIncl(nx):
        # First time visiting `nx`: push neighbours, don't pop `nx`.
        for succ in g.neighbors(nx):
          if succ == nx:
            return (false, @[], nx) # self cycle
          if succ notin discovered:
            stack.add succ
      else:
        discard stack.pop()
        if not finished.containsOrIncl(nx):
          # Second time: all reachable nodes must have been finished.
          finishStack.add nx
  var order: seq[int]
  for i in countdown(finishStack.high, 0): order.add finishStack[i]

  discovered.clear()
  for i in order:
    stack = @[i]
    var cycle = false
    # `Dfs::next` over the reversed graph, until the stack is empty.
    while stack.len > 0:
      let node = stack.pop()
      if not discovered.containsOrIncl(node):
        for succ in g.incomingNeighbors(node):
          if succ notin discovered: stack.add succ
        if cycle:
          return (false, @[], node)
        cycle = true
  (true, order, -1)

func findCycle(origin, parent: int, g: Graph, path: var seq[int],
               seen: var HashSet[int]): bool =
  seen.incl parent
  for node in g.neighbors(parent):
    if node == origin:
      path.add node
      return true
    if node in seen:
      continue
    if findCycle(origin, node, g, path, seen):
      path.add node
      return true
  false

func importCycle(cycle: int, g: Graph, values: Table[int, string]): seq[string] =
  let origin = cycle
  var path: seq[int]
  var seen = initHashSet[int]()
  discard findCycle(origin, origin, g, path, seen)
  for index in path:
    result.add values[index]

func toposortDeps*(inputs: seq[(string, seq[string])]): tuple[ok: bool, order: seq[string], error: Error] =
  ## `toposort_deps`: the names in an order where every module comes after the
  ## modules it depends on (names that are not inputs are ignored), or the
  ## cycle, each module followed by the one that imports it.
  var graph: Graph
  var values = initTable[int, string]()
  var indexes = initTable[string, int]()
  for (value, _) in inputs:
    let index = graph.addNode()
    indexes[value] = index
    values[index] = value
  for (value, deps) in inputs:
    let fromIndex = indexes[value]
    for dep in deps:
      if dep in indexes:
        graph.addEdge(fromIndex, indexes[dep])
  let sorted = toposort(graph)
  if not sorted.ok:
    return (false, @[], Error(kind: dteCycle, vCycle: importCycle(sorted.cycle, graph, values)))
  var order: seq[string]
  for i in countdown(sorted.order.high, 0):
    order.add values[sorted.order[i]]
  (true, order, Error(kind: dteCycle))
