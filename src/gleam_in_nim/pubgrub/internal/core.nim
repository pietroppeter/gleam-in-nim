# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: The pubgrub-rs contributors
#
# This Source Code Form is subject to the terms of the Mozilla Public License,
# v. 2.0. If a copy of the MPL was not distributed with this file, You can
# obtain one at https://mozilla.org/MPL/2.0/.
#
# Not a port of a Gleam file. Translated to Nim from the Rust crate pubgrub
# 0.3.0, src/internal/core.rs (the pubgrub-rs contributors, MPL-2.0). This
# file keeps the crate's licence (decision 0014).
#
# One change from the crate, the one the oracle makes too (decision 0012):
# `add_incompatibility_from_dependencies` takes the dependencies in the order
# of their names. The crate takes them in the order of the provider's map,
# which in the compiler is the order of a hash map with a random seed.

## Core model and functions
## to write a functional PubGrub algorithm.

import std/[tables, sets, options, algorithm, sequtils]
import ../../version_ranges
import ../term
import ../report
import ./arena
import ./incompatibility
import ./partial_solution

type
  State*[P, V, M, Pr] = object
    ## Current state of the PubGrub algorithm.
    rootPackage*: Id[P]
    rootVersion: V
    incompatibilities: Table[Id[P], seq[IncompId[P, V, M]]]
    contradictedIncompatibilities: Table[IncompId[P, V, M], DecisionLevel]
      ## As an optimization, store the ids of incompatibilities that are
      ## already contradicted.
      ##
      ## For each one keep track of the decision level when it was found to
      ## be contradicted. These will stay contradicted until we have
      ## backtracked beyond its associated decision level.
    mergedDependencies: Table[(Id[P], Id[P]), seq[IncompId[P, V, M]]]
      ## All incompatibilities expressing dependencies,
      ## with common dependents merged.
    partialSolution*: PartialSolution[P, V, M, Pr]
      ## Partial solution.
    incompatibilityStore*: Arena[Incompatibility[P, V, M]]
      ## The store is the reference storage for all incompatibilities.
    packageStore*: HashArena[P]
      ## The store is the reference storage for all packages.
    unitPropagationBuffer: seq[Id[P]]
      ## This is a stack of work to be done in `unit_propagation`.
      ## It can definitely be a local variable to that method, but
      ## this way we can reuse the same allocation for better performance.

proc mergeIncompatibility[P, V, M, Pr](self: var State[P, V, M, Pr], id0: IncompId[P, V, M])

proc init*[P, V, M, Pr](T: typedesc[State[P, V, M, Pr]], rootPackage: P, rootVersion: V): State[P, V, M, Pr] =
  ## Initialization of PubGrub state.
  var incompatibilityStore = initArena[Incompatibility[P, V, M]]()
  var packageStore = initHashArena[P]()
  let rootId = packageStore.alloc(rootPackage)
  let notRootId = incompatibilityStore.alloc(notRoot[P, V, M](rootId, rootVersion))
  var incompatibilities = initTable[Id[P], seq[IncompId[P, V, M]]]()
  incompatibilities[rootId] = @[notRootId]
  State[P, V, M, Pr](
    rootPackage: rootId,
    rootVersion: rootVersion,
    incompatibilities: incompatibilities,
    partialSolution: initPartialSolution[P, V, M, Pr](),
    incompatibilityStore: incompatibilityStore,
    packageStore: packageStore)

proc addIncompatibility*[P, V, M, Pr](self: var State[P, V, M, Pr], incompat: Incompatibility[P, V, M]) =
  ## Add an incompatibility to the state.
  let id = self.incompatibilityStore.alloc(incompat)
  self.mergeIncompatibility(id)

proc addIncompatibilityFromDependencies*[P, V, M, Pr](
    self: var State[P, V, M, Pr], package: Id[P], version: V,
    deps: openArray[(P, Ranges[V])]): IdRange[Incompatibility[P, V, M]] =
  ## Add an incompatibility to the state.
  var deps = @deps
  # The dependencies in the order of their names (decision 0012). `sort` is
  # stable, as Rust's `sort_by_key`.
  deps.sort(proc (a, b: (P, Ranges[V])): int = cmp($a[0], $b[0]))
  # Create incompatibilities and allocate them in the store.
  var incompats: seq[Incompatibility[P, V, M]]
  for (depP, depVs) in deps:
    let depPid = self.packageStore.alloc(depP)
    incompats.add fromDependency[P, V, M](package, singleton(version), (depPid, depVs))
  let newIncompatsIdRange = self.incompatibilityStore.allocIter(incompats)
  # Merge the newly created incompatibilities with the older ones.
  for id in newIncompatsIdRange.ids:
    self.mergeIncompatibility(id)
  newIncompatsIdRange

proc addPackageVersionDependencies*[P, V, M, Pr](
    self: var State[P, V, M, Pr], package: Id[P], version: V,
    dependencies: openArray[(P, Ranges[V])]): Option[IncompId[P, V, M]] =
  ## Add the dependencies for the current version of the current package as
  ## incompatibilities.
  let depIncompats = self.addIncompatibilityFromDependencies(package, version, dependencies)
  self.partialSolution.addPackageVersionIncompatibilities(
    package, version, depIncompats, self.incompatibilityStore)

proc backtrack[P, V, M, Pr](self: var State[P, V, M, Pr], incompat: IncompId[P, V, M],
                            incompatChanged: bool, decisionLevel: DecisionLevel) =
  ## Backtracking.
  self.partialSolution.backtrack(decisionLevel)
  # Remove contradicted incompatibilities that depend on decisions we just
  # backtracked away.
  var dropped: seq[IncompId[P, V, M]]
  for id, dl in tables.pairs(self.contradictedIncompatibilities):
    if not (dl <= decisionLevel): dropped.add id
  for id in dropped:
    self.contradictedIncompatibilities.del(id)
  if incompatChanged:
    self.mergeIncompatibility(incompat)

proc mergeIncompatibility[P, V, M, Pr](self: var State[P, V, M, Pr], id0: IncompId[P, V, M]) =
  ## Add this incompatibility into the set of all incompatibilities.
  ##
  ## PubGrub collapses identical dependencies from adjacent package versions
  ## into individual incompatibilities.
  ## This substantially reduces the total number of incompatibilities
  ## and makes it much easier for PubGrub to reason about multiple versions
  ## of packages at once.
  ##
  ## For example, rather than representing
  ## foo 1.0.0 depends on bar ^1.0.0 and
  ## foo 1.1.0 depends on bar ^1.0.0
  ## as two separate incompatibilities,
  ## they are collapsed together into the single incompatibility {foo
  ## ^1.0.0, not bar ^1.0.0} (provided that no other version of foo exists
  ## between 1.0.0 and 2.0.0). We could collapse them into { foo (1.0.0 ∪
  ## 1.1.0), not bar ^1.0.0 } without having to check the existence of
  ## other versions though.
  var id = id0
  let deps = self.incompatibilityStore[id].asDependency()
  if deps.isSome:
    let key = deps.get
    var depsLookup = self.mergedDependencies.getOrDefault(key)
    var found = -1
    var merged: Incompatibility[P, V, M]
    for i, past in depsLookup:
      let m = self.incompatibilityStore[id].mergeDependents(self.incompatibilityStore[past])
      if m.isSome:
        found = i
        merged = m.get
        break
    if found >= 0:
      let past = depsLookup[found]
      let new = self.incompatibilityStore.alloc(merged)
      for (pkg, _) in self.incompatibilityStore[new].terms:
        var list = self.incompatibilities.getOrDefault(pkg)
        list.keepItIf(it != past)
        self.incompatibilities[pkg] = list
      depsLookup[found] = new
      id = new
    else:
      depsLookup.add id
    self.mergedDependencies[key] = depsLookup
  for (pkg, term) in self.incompatibilityStore[id].terms:
    doAssert term != anyTerm[V]()
    self.incompatibilities.mgetOrPut(pkg, @[]).add id

proc conflictResolution[P, V, M, Pr](self: var State[P, V, M, Pr], incompatibility: IncompId[P, V, M],
                                     satisfierCauses: var seq[(Id[P], IncompId[P, V, M])],
                                     terminal: var IncompId[P, V, M]): Option[(Id[P], IncompId[P, V, M])] =
  ## Return the root cause or the terminal incompatibility. CF
  ## <https://github.com/dart-lang/pub/blob/master/doc/solver.md#unit-propagation>
  ##
  ## When we found a conflict, we want to learn as much as possible from it,
  ## to avoid making (or keeping) decisions that will be rejected by the same
  ## reason. However, we are only interested in learning from it if we can
  ## backjump to before a decision, otherwise we are just going to repeat the
  ## same decision. `none` here means the terminal incompatibility, in
  ## `terminal`.
  var currentIncompatId = incompatibility
  var currentIncompatChanged = false
  while true:
    if self.incompatibilityStore[currentIncompatId].isTerminal(self.rootPackage, self.rootVersion):
      terminal = currentIncompatId
      return none((Id[P], IncompId[P, V, M]))
    let (package, satisfierSearchResult) = self.partialSolution.satisfierSearch(
      self.incompatibilityStore[currentIncompatId], self.incompatibilityStore)
    case satisfierSearchResult.kind
    of ssDifferentDecisionLevels:
      self.backtrack(currentIncompatId, currentIncompatChanged,
                     satisfierSearchResult.previousSatisfierLevel)
      satisfierCauses.add((package, currentIncompatId))
      return some((package, currentIncompatId))
    of ssSameDecisionLevels:
      let priorCause = priorCause(currentIncompatId, satisfierSearchResult.satisfierCause,
                                  package, self.incompatibilityStore)
      currentIncompatId = self.incompatibilityStore.alloc(priorCause)
      satisfierCauses.add((package, currentIncompatId))
      currentIncompatChanged = true

proc buildDerivationTree*[P, V, M, Pr](self: State[P, V, M, Pr], incompat: IncompId[P, V, M]): DerivationTree[P, V, M] =
  var allIds = initHashSet[IncompId[P, V, M]]()
  var sharedIds = initHashSet[IncompId[P, V, M]]()
  var allIdsList: seq[IncompId[P, V, M]]
    # The ids of `allIds`, to sort them (iterating a HashSet of ids does not
    # compile here).
  var stack = @[incompat]
  while stack.len > 0:
    let i = stack.pop()
    let causes = self.incompatibilityStore[i].causes()
    if causes.isSome:
      if i in allIds:
        sharedIds.incl i
      else:
        stack.add causes.get[0]
        stack.add causes.get[1]
    if not allIds.containsOrIncl(i):
      allIdsList.add i
  # To avoid recursion we need to generate trees in topological order.
  # That is to say we need to ensure that the causes are processed before
  # the incompatibility they effect. It happens to be that sorting by their
  # ID maintains this property.
  var sortedIds = allIdsList
  sortedIds.sort(proc (a, b: IncompId[P, V, M]): int = cmp(a.intoRaw, b.intoRaw))
  var precomputed = initTable[IncompId[P, V, M], ref DerivationTree[P, V, M]]()
  for id in sortedIds:
    let tree = buildDerivationTree(id, sharedIds, self.incompatibilityStore,
                                   self.packageStore, precomputed)
    let boxed = new DerivationTree[P, V, M]
    boxed[] = tree
    precomputed[id] = boxed
  # Now the user can refer to the entire tree from its root.
  precomputed[incompat][]

proc unitPropagation*[P, V, M, Pr](self: var State[P, V, M, Pr], package: Id[P],
                                   satisfierCauses: var seq[(Id[P], IncompId[P, V, M])],
                                   noSolution: var DerivationTree[P, V, M]): bool =
  ## Unit propagation is the core mechanism of the solving algorithm.
  ## CF <https://github.com/dart-lang/pub/blob/master/doc/solver.md#unit-propagation>
  ##
  ## For each package with a satisfied incompatibility, returns the package
  ## and the root cause incompatibility, in `satisfierCauses`. Returns false
  ## when there is no solution, with the derivation tree in `noSolution`.
  satisfierCauses.setLen(0)
  self.unitPropagationBuffer.setLen(0)
  self.unitPropagationBuffer.add package
  while self.unitPropagationBuffer.len > 0:
    let currentPackage = self.unitPropagationBuffer.pop()
    # Iterate over incompatibilities in reverse order
    # to evaluate first the newest incompatibilities.
    var conflictId = none(IncompId[P, V, M])
    let list = self.incompatibilities[currentPackage]
    for k in countdown(list.high, 0):
      let incompatId = list[k]
      if incompatId in self.contradictedIncompatibilities:
        continue
      let currentIncompat = self.incompatibilityStore[incompatId]
      let rel = self.partialSolution.relation(currentIncompat)
      case rel.kind
      # If the partial solution satisfies the incompatibility
      # we must perform conflict resolution.
      of irSatisfied:
        conflictId = some(incompatId)
        break
      of irAlmostSatisfied:
        let packageAlmost = rel.package
        # Add `package_almost` to the `unit_propagation_buffer` set.
        # Putting items in `unit_propagation_buffer` more than once waste
        # cycles, but so does allocating a hash map and hashing each item.
        # In practice `unit_propagation_buffer` is small enough that we can
        # just do a linear scan.
        if packageAlmost notin self.unitPropagationBuffer:
          self.unitPropagationBuffer.add packageAlmost
        # Add (not term) to the partial solution with incompat as cause.
        self.partialSolution.addDerivation(packageAlmost, incompatId, self.incompatibilityStore)
        # With the partial solution updated, the incompatibility is now
        # contradicted.
        self.contradictedIncompatibilities[incompatId] = self.partialSolution.currentDecisionLevel
      of irContradicted:
        self.contradictedIncompatibilities[incompatId] = self.partialSolution.currentDecisionLevel
      of irInconclusive:
        discard
    if conflictId.isSome:
      var terminal: IncompId[P, V, M]
      let resolved = self.conflictResolution(conflictId.get, satisfierCauses, terminal)
      if resolved.isNone:
        noSolution = self.buildDerivationTree(terminal)
        return false
      let (packageAlmost, rootCause) = resolved.get
      # Conflict resolution backtracked the partial solution and found a
      # root cause: restart unit propagation from the conflicting package.
      self.unitPropagationBuffer.setLen(0)
      self.unitPropagationBuffer.add packageAlmost
      # Add to the partial solution with incompat as cause.
      self.partialSolution.addDerivation(packageAlmost, rootCause, self.incompatibilityStore)
      # After conflict resolution and the partial solution update,
      # the root cause incompatibility is now contradicted.
      self.contradictedIncompatibilities[rootCause] = self.partialSolution.currentDecisionLevel
  # If there are no more changed packages, unit propagation is done.
  true
