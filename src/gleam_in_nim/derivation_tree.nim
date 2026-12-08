## port-of: compiler-core/src/derivation_tree.rs
## port-status: draft
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2025 The Gleam contributors
#
# Ported to Nim from the Gleam compiler, v1.19.2:
#   compiler-core/src/derivation_tree.rs
# https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/derivation_tree.rs
#
# petgraph's `StableGraph` is a small graph here (`DependencyGraph`) with the
# operations the printer uses: nodes are numbered in the order they are added
# (petgraph's `NodeIndex`), and an edge from one node to another is kept once,
# as `update_edge` does. `all_simple_paths` is a depth-first search: the
# printer sorts the paths, so the order the search finds them in is not seen.
#
# The fallback message lists the conflicting packages from an `imbl::HashSet`,
# in an order that changes from run to run; here they are sorted by name
# (docs/divergences.md).

## Turning the tree of reasons pubgrub gives when it finds no solution into a
## message a person can act on.
import std/[algorithm, options, sequtils, sets, strutils, tables]
import ./dependency
import ./version_ranges
import ./error/wrap

type
  NodeIndex = int
  PresenceRanges = Ranges[Presence]

  Edge = object
    source, target: NodeIndex
    weight: (PresenceRanges, PresenceRanges)

  DependencyGraph = object
    nodeWeights: seq[string]
    edges: seq[Edge]

  Tree = DerivationTree[string, Presence, string]

  DerivationTreePrinter* = object
    ## Makes a best effort at turning a derivation tree into a nice readable
    ## error message.
    derivationTree: Tree
    rootPackageName: string
      ## The name of the root package for which we're trying to add new
      ## dependencies. This is the starting point we use to find and report
      ## dependency conflicts!
    dependencies: DependencyGraph
      ## The graph of dependencies built from the derivation tree. The nodes
      ## are packages and the arcs connecting them represent a dependency:
      ##
      ##     wibble ---- (range1, range2) ---> wobble
      ##
      ## Means "package wibble with version `range1` requires package wobble
      ## with version `range2`".
    nodes: Table[string, NodeIndex]
      ## A map going from package name to its index in the dependencies graph.

# --- The graph --------------------------------------------------------------------

func addNode(graph: var DependencyGraph, weight: string): NodeIndex =
  graph.nodeWeights.add weight
  graph.nodeWeights.len - 1

func findEdge(graph: DependencyGraph, a, b: NodeIndex): Option[int] =
  for i, edge in graph.edges:
    if edge.source == a and edge.target == b: return some(i)
  none(int)

func updateEdge(graph: var DependencyGraph, a, b: NodeIndex, weight: (PresenceRanges, PresenceRanges)) =
  let found = graph.findEdge(a, b)
  if found.isSome: graph.edges[found.get].weight = weight
  else: graph.edges.add Edge(source: a, target: b, weight: weight)

func incomingCount(graph: DependencyGraph, node: NodeIndex): int =
  for edge in graph.edges:
    if edge.target == node: inc result

func outgoing(graph: DependencyGraph, node: NodeIndex): seq[NodeIndex] =
  for edge in graph.edges:
    if edge.source == node: result.add edge.target

func cmpPath(a, b: seq[NodeIndex]): int =
  ## The order of Rust's `Vec<NodeIndex>`: element by element, then length.
  for i in 0 ..< min(a.len, b.len):
    if a[i] != b[i]: return cmp(a[i], b[i])
  cmp(a.len, b.len)

func allSimplePaths(graph: DependencyGraph, source, target: NodeIndex): seq[seq[NodeIndex]] =
  ## petgraph's `all_simple_paths(graph, from, to, 0, None)`: every path from
  ## `source` to `target` that visits no node twice. A path never ends where
  ## it starts.
  var visited = @[source]
  proc visit(graph: DependencyGraph, node: NodeIndex, visited: var seq[NodeIndex],
             paths: var seq[seq[NodeIndex]]) =
    for child in graph.outgoing(node):
      if child in visited: continue
      if child == target:
        paths.add visited & @[target]
      else:
        visited.add child
        visit(graph, child, visited, paths)
        discard visited.pop()
  visit(graph, source, visited, result)

# --- Building and simplifying -------------------------------------------------------

proc buildDependenciesGraph(derivationTree: Tree, graph: var DependencyGraph,
                            nodes: var Table[string, NodeIndex]) =
  case derivationTree.kind
  of dtExternal:
    let external = derivationTree.vExternal
    if external.kind != exFromDependencyOf: return
    let (one, rangeOne, other, rangeOther) = external.vFromDependencyOf
    let oneIndex =
      if one in nodes: nodes[one]
      else:
        let index = graph.addNode(one)
        nodes[one] = index
        index
    let otherIndex =
      if other in nodes: nodes[other]
      else:
        let index = graph.addNode(other)
        nodes[other] = index
        index
    let found = graph.findEdge(oneIndex, otherIndex)
    let edgeWeight =
      if found.isSome:
        let (oldRangeOne, oldRangeOther) = graph.edges[found.get].weight
        (rangeOne.union(oldRangeOne), rangeOther.union(oldRangeOther))
      else:
        (rangeOne, rangeOther)
    graph.updateEdge(oneIndex, otherIndex, edgeWeight)
  of dtDerived:
    buildDependenciesGraph(derivationTree.vDerived.cause1[], graph, nodes)
    buildDependenciesGraph(derivationTree.vDerived.cause2[], graph, nodes)

proc simplifyDerivationTreeOuter(derivationTree: var Tree) =
  if derivationTree.kind != dtDerived: return
  let cause1 = derivationTree.vDerived.cause1[]
  let cause2 = derivationTree.vDerived.cause2[]
  if cause1.kind == dtExternal and cause1.vExternal.kind == exFromDependencyOf and
     cause2.kind == dtExternal and cause2.vExternal.kind == exFromDependencyOf:
    let (package, packageRange, requiredPackage, requiredPackageRange) = cause1.vExternal.vFromDependencyOf
    let (maybePackage, otherPackageRange, maybeRequiredPackage, otherRequiredPackageRange) =
      cause2.vExternal.vFromDependencyOf
    if package == maybePackage and requiredPackage == maybeRequiredPackage:
      derivationTree = external(fromDependencyOf[string, Presence, string](
        package, packageRange.union(otherPackageRange),
        requiredPackage, requiredPackageRange.union(otherRequiredPackageRange)))

proc simplifyDerivationTree(derivationTree: var Tree) =
  ## This function collapses adjacent levels of a derivation tree that are all
  ## relative to the same dependency.
  ##
  ## By default a derivation tree might have many nodes for a specific
  ## package, each node referring to a specific version range. For example:
  ##
  ##   - package_wibble `>= 1.0.0 and < 1.1.0` requires package_wobble `>= 1.1.0`
  ##   - package_wibble `>= 1.1.0 and < 1.2.0` requires package_wobble `>= 1.2.0`
  ##   - package_wibble `1.1.0` requires package_wobble `>= 1.1.0`
  ##
  ## This level of fine-grained detail would be quite overwhelming in the vast
  ## majority of cases so we're fine with collapsing all these details into a
  ## single node taking the union of all the ranges that are there:
  ##
  ##   - package_wibble `>= 1.0.0 and < 1.2.0` requires package_wobble `>= 1.1.0`
  ##
  ## The crate changes the causes through `Arc::make_mut`, which copies a
  ## shared cause: here each cause is copied, changed and put in a new `ref`.
  if derivationTree.kind != dtDerived: return
  var cause1 = derivationTree.vDerived.cause1[]
  var cause2 = derivationTree.vDerived.cause2[]
  simplifyDerivationTree(cause1)
  simplifyDerivationTree(cause2)
  derivationTree.vDerived.cause1 = new Tree
  derivationTree.vDerived.cause1[] = cause1
  derivationTree.vDerived.cause2 = new Tree
  derivationTree.vDerived.cause2[] = cause2
  simplifyDerivationTreeOuter(derivationTree)

proc collectConflictingPackages(derivationTree: Tree, conflictingPackages: var HashSet[string]) =
  case derivationTree.kind
  of dtExternal:
    let external = derivationTree.vExternal
    case external.kind
    of exNotRoot: conflictingPackages.incl external.vNotRoot[0]
    of exNoVersions: conflictingPackages.incl external.vNoVersions[0]
    of exCustom: conflictingPackages.incl external.vCustom[0]
    of exFromDependencyOf:
      conflictingPackages.incl external.vFromDependencyOf[0]
      conflictingPackages.incl external.vFromDependencyOf[2]
  of dtDerived:
    collectConflictingPackages(derivationTree.vDerived.cause1[], conflictingPackages)
    collectConflictingPackages(derivationTree.vDerived.cause2[], conflictingPackages)

# --- Ranges in words -----------------------------------------------------------------

func withoutAbsent(segment: Interval[Presence]): Option[Interval[Version]] =
  ## Lower one segment of a resolver range back to the versions it talks
  ## about.
  ##
  ## `Absent` is how optional requirements are modelled internally, so it
  ## carries no version a reader could act on. A segment that is only absence
  ## is dropped entirely, and absence as a lower end is just no lower bound at
  ## all.
  let (lower, upper) = segment
  var upperVersion: Bound[Version]
  case upper.kind
  of bkIncluded:
    if upper.vIncluded.kind == pAbsent: return none(Interval[Version])
    upperVersion = included(upper.vIncluded.vPresent)
  of bkExcluded:
    if upper.vExcluded.kind == pAbsent: return none(Interval[Version])
    upperVersion = excluded(upper.vExcluded.vPresent)
  of bkUnbounded:
    upperVersion = unbounded[Version]()
  let lowerVersion =
    case lower.kind
    of bkIncluded:
      if lower.vIncluded.kind == pAbsent: unbounded[Version]() else: included(lower.vIncluded.vPresent)
    of bkExcluded:
      if lower.vExcluded.kind == pAbsent: unbounded[Version]() else: excluded(lower.vExcluded.vPresent)
    of bkUnbounded: unbounded[Version]()
  some((start: lowerVersion, stop: upperVersion))

func prettyRange(range: PresenceRanges): string =
  var parts: seq[string]
  for segment in range:
    let lowered = withoutAbsent(segment)
    if lowered.isNone: continue
    let (lower, upper) = lowered.get
    parts.add:
      case lower.kind
      of bkIncluded:
        case upper.kind
        of bkIncluded:
          if lower.vIncluded == upper.vIncluded: $lower.vIncluded
          else: ">= " & $lower.vIncluded & " and <= " & $upper.vIncluded
        of bkExcluded: ">= " & $lower.vIncluded & " and < " & $upper.vExcluded
        of bkUnbounded: ">= " & $lower.vIncluded
      of bkExcluded:
        case upper.kind
        of bkIncluded: "> " & $lower.vExcluded & " and <= " & $upper.vIncluded
        of bkExcluded: "> " & $lower.vExcluded & " and < " & $upper.vExcluded
        of bkUnbounded: "> " & $lower.vExcluded
      of bkUnbounded:
        case upper.kind
        of bkIncluded: "<= " & $upper.vIncluded
        of bkExcluded: "< " & $upper.vExcluded
        of bkUnbounded: ""
  parts.join(" or ")

func isSingleVersion(range: PresenceRanges): bool =
  ## The range needs to have exactly one segment that includes exactly one
  ## version number. (Upstream notes that `Ranges::as_singleton` would call
  ## `> 11.0.0 and <= 12.0.0` a single version, so it does not use it.)
  var segments: seq[Interval[Version]]
  for segment in range:
    let lowered = withoutAbsent(segment)
    if lowered.isSome: segments.add lowered.get
  if segments.len == 1 and segments[0].start.kind == bkIncluded and
     segments[0].stop.kind == bkIncluded:
    segments[0].start.vIncluded == segments[0].stop.vIncluded
  else:
    false

# --- The printer ----------------------------------------------------------------------

proc newDerivationTreePrinter*(rootPackageName: string, failure: ResolutionFailure): DerivationTreePrinter =
  var derivationTree = failure
  # We start by trying to simplify the derivation tree as much as possible.
  derivationTree.collapseNoVersions()
  simplifyDerivationTree(derivationTree)

  var dependencies: DependencyGraph
  var nodes: Table[string, NodeIndex]
  buildDependenciesGraph(derivationTree, dependencies, nodes)
  DerivationTreePrinter(rootPackageName: rootPackageName, derivationTree: derivationTree,
                        dependencies: dependencies, nodes: nodes)

proc explanationForMissingVersion(self: DerivationTreePrinter): Option[string] =
  ## This catches the case in which we try adding a dependency's version that
  ## doesn't exist. That produces a very simple decision tree with just two
  ## nodes and can have an ad hoc explanation, telling the user the version
  ## they tried adding doesn't exist!
  let tree = self.derivationTree
  if tree.kind == dtExternal and tree.vExternal.kind == exFromDependencyOf:
    let (base, _, package, packageRanges) = tree.vExternal.vFromDependencyOf
    if base == self.rootPackageName:
      let prettyRange = prettyRange(packageRanges)
      return some:
        if isSingleVersion(packageRanges):
          "The package `" & package & "` doesn't have a version " & prettyRange & "."
        else:
          "The package `" & package & "` has no versions in the range " & prettyRange & "."
  none(string)

func rangesBetween(self: DerivationTreePrinter, one, other: NodeIndex): Option[(PresenceRanges, PresenceRanges)] =
  let edge = self.dependencies.findEdge(one, other)
  if edge.isNone: none((PresenceRanges, PresenceRanges))
  else: some(self.dependencies.edges[edge.get].weight)

proc prettyPath(self: DerivationTreePrinter, path: seq[NodeIndex]): string =
  doAssert path.len >= 2, "path with less than two nodes"
  let (you, dependee) = (path[0], path[1])
  let dependeeName = self.dependencies.nodeWeights[dependee]
  let (_, dependeeRange) = self.rangesBetween(you, dependee).get
  result = "  - You require " & dependeeName & " " & prettyRange(dependeeRange)
  var previous = dependee
  for next in path[2 .. ^1]:
    let previousName = self.dependencies.nodeWeights[previous]
    let nextName = self.dependencies.nodeWeights[next]
    let (_, nextRange) = self.rangesBetween(previous, next).get
    result.add "\n    - " & previousName & " requires " & nextName & " " & prettyRange(nextRange)
    previous = next

func findUnresolvableNodes(self: DerivationTreePrinter): seq[NodeIndex] =
  for node in 0 ..< self.dependencies.nodeWeights.len:
    if self.dependencies.incomingCount(node) > 1:
      result.add node

proc explanationForComplexFailure(self: DerivationTreePrinter): Option[string] =
  ## Tries and print a pretty explanation for the given resolution tree. If for
  ## some reason our heuristic to produce a nice error message fails we return
  ## `None` so we can still produce a good enough error message!
  if self.rootPackageName notin self.nodes: return none(string)
  let rootPackageIndex = self.nodes[self.rootPackageName]
  let unresolvableNodes = self.findUnresolvableNodes()
  if unresolvableNodes.len == 0: return none(string)

  var unresolvable: seq[string]
  for unresolvableNode in unresolvableNodes:
    let paths = allSimplePaths(self.dependencies, rootPackageIndex, unresolvableNode)
    let package = self.dependencies.nodeWeights[unresolvableNode]
    let heading = "There's no compatible version of `" & package & "`:"
    var explanations: seq[string]
    for path in paths.sorted(cmpPath):
      explanations.add self.prettyPath(path)
    unresolvable.add heading & "\n" & explanations.join("\n")
  some(unresolvable.join("\n\n"))

proc fallbackExplanation(self: DerivationTreePrinter): string =
  ## A good enough explanation in case we're not able to produce anything
  ## nicer.
  var conflictingPackages: HashSet[string]
  collectConflictingPackages(self.derivationTree, conflictingPackages)
  var lines: seq[string]
  for package in conflictingPackages.toSeq.sorted:
    lines.add "- " & package
  wrap("Unable to find compatible versions for the version constraints in your " &
    "gleam.toml. The conflicting packages are:\n\n" & lines.join("\n") & "\n")

proc print*(self: DerivationTreePrinter): string =
  let missing = self.explanationForMissingVersion()
  if missing.isSome: return missing.get
  let complex = self.explanationForComplexFailure()
  if complex.isSome: return complex.get
  self.fallbackExplanation()
