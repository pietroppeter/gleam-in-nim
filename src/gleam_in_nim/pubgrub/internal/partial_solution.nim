# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: The pubgrub-rs contributors
#
# This Source Code Form is subject to the terms of the Mozilla Public License,
# v. 2.0. If a copy of the MPL was not distributed with this file, You can
# obtain one at https://mozilla.org/MPL/2.0/.
#
# Not a port of a Gleam file. Translated to Nim from the Rust crate pubgrub
# 0.3.0, src/internal/partial_solution.rs (the pubgrub-rs contributors,
# MPL-2.0). This file keeps the crate's licence (decision 0014).
#
# The crate's `IndexMap`, `IndexSet` and `PriorityQueue` (from the crates
# indexmap and priority-queue) are written here with the few operations used,
# keeping the order they visit entries in. The crate's priority is a pair of
# the provider's priority and `Reverse` of the package id: here the provider's
# priority comes with `<` and `==`, and a lower package id wins a tie. Logging
# is left out.

## A Memory acts like a structured partial solution
## where terms are regrouped by package in a Map.

import std/[tables, options]
import ../../version_ranges
import ../term
import ../../rust_enum
import ./arena
import ./small_map
import ./incompatibility

type
  DecisionLevel* = distinct uint32

func `==`*(a, b: DecisionLevel): bool {.borrow.}
func `<`*(a, b: DecisionLevel): bool {.borrow.}
func `<=`*(a, b: DecisionLevel): bool {.borrow.}
func `$`*(a: DecisionLevel): string = "DecisionLevel(" & $uint32(a) & ")"
func increment(self: DecisionLevel): DecisionLevel = DecisionLevel(uint32(self) + 1)

# indexmap's IndexMap, with the operations the crate uses.

type
  IndexMap[K, V] = object
    entries: seq[(K, V)]
    index: Table[K, int]

func getIndex[K, V](self: IndexMap[K, V], key: K): int = self.index.getOrDefault(key, -1)

proc rebuildIndex[K, V](self: var IndexMap[K, V]) =
  self.index.clear()
  for i, (k, _) in self.entries:
    self.index[k] = i

proc swapIndices[K, V](self: var IndexMap[K, V], a, b: int) =
  swap(self.entries[a], self.entries[b])
  self.index[self.entries[a][0]] = a
  self.index[self.entries[b][0]] = b

# indexmap's IndexSet: `insert` adds at the end if absent, `pop` takes the last.

type
  IndexSet[T] = object
    items: seq[T]
    index: Table[T, int]

proc insert[T](self: var IndexSet[T], value: T) =
  if value notin self.index:
    self.index[value] = self.items.len
    self.items.add value

proc pop[T](self: var IndexSet[T], value: var T): bool =
  if self.items.len == 0: return false
  value = self.items.pop()
  self.index.del(value)
  true

# priority-queue's PriorityQueue: `push` adds or changes the priority of an
# item, `pop` takes the item with the highest priority.

type
  PriorityQueue[T, Pr] = object
    items: Table[T, Pr]

proc push[T, Pr](self: var PriorityQueue[T, Pr], item: T, priority: Pr) =
  self.items[item] = priority

func hasItem[T, Pr](self: PriorityQueue[T, Pr], item: T): bool = item in self.items

proc remove[T, Pr](self: var PriorityQueue[T, Pr], item: T) = self.items.del(item)

type
  AssignmentsIntersectionKind = enum
    aiDecision
    aiDerivations

  AssignmentsIntersectionDecision[V] = object of StructVariant
    decisionLevel: uint32
    version: V
    term: Term[V]
      ## The version, but as positive singleton term.

  AssignmentsIntersection[V] = object
    case kind: AssignmentsIntersectionKind
    of aiDecision:
      vDecision: AssignmentsIntersectionDecision[V]
        ## A decision on package for version has been made at the given level.
    of aiDerivations:
      vDerivations: Term[V]
        ## The intersection of all terms of the package so far.

  DatedDerivation[P, V, M] = object
    globalIndex: uint32
    decisionLevel: DecisionLevel
    cause: IncompId[P, V, M]
    accumulatedIntersection: Term[V]

  PackageAssignments[P, V, M] = object
    ## Package assignments contain the potential decision and derivations
    ## that have already been made for a given package,
    ## as well as the intersection of terms by all of these.
    ##
    ## Even if we follow the logic of the solver,
    ## the order of assignments is very important.
    assignmentsIntersection: AssignmentsIntersection[V]
      ## Either a decision with the version, or the intersection of terms.
    datedDerivations: seq[DatedDerivation[P, V, M]]
      ## Store the derivations, sorted by global index.
    smallestDecisionLevel: DecisionLevel
      ## Smallest [`DecisionLevel`] in `dated_derivations`.
    highestDecisionLevel: DecisionLevel
      ## Highest [`DecisionLevel`] in `dated_derivations`.

  SatisfierSearchKind* = enum
    ssDifferentDecisionLevels
    ssSameDecisionLevels

  SatisfierSearch*[P, V, M] = object
    case kind*: SatisfierSearchKind
    of ssDifferentDecisionLevels:
      previousSatisfierLevel*: DecisionLevel
    of ssSameDecisionLevels:
      satisfierCause*: IncompId[P, V, M]

  QueuePriority[Pr] = tuple[priority: Pr, id: int]

  PartialSolution*[P, V, M, Pr] = object
    ## The partial solution contains all package assignments,
    ## organized by package and historically ordered.
    nextGlobalIndex: uint32
      ## The number of [`DatedDerivation`]s and [`Decision`]s added to the
      ## partial solution.
    currentDecisionLevel: DecisionLevel
      ## The number of [`Decision`]s added to the partial solution.
    packageAssignments: IndexMap[Id[P], PackageAssignments[P, V, M]]
      ## Store for all known package decisions and package derivations.
      ##
      ## "assignment" refers to both packages with decisions and package with
      ## only derivations and no decision yet. We combine this in a single
      ## index map, where different sections (of indexes) contain package
      ## with different level of information, and make a decision moves a
      ## package from the derivations sections to the decisions section.
      ##
      ## `[..current_decision_level]`: Packages that have had a decision
      ## made, sorted by the `decision_level`. The section is can be seen as
      ## the partial solution, it contains a mapping from package name to
      ## decided version. The sorting makes it very efficient to extract the
      ## solution, and to backtrack to a particular decision level. The
      ## `AssignmentsIntersection` is always a `Decision`.
      ##
      ## `[prioritize_decision_level..]`: Packages that are dependencies of
      ## some other package, but have not yet been decided. The
      ## `AssignmentsIntersection` is always a `Derivations`, the derivations
      ## store the obligations from the decided packages. This section has
      ## arbitrary order.
    prioritizedPotentialPackages: PriorityQueue[Id[P], QueuePriority[Pr]]
      ## Prioritized list of packages that are not yet decided and need to be.
      ## Priorities are computed by the dependency provider.
    outdatedPriorities: IndexSet[Id[P]]
      ## Packages whose derivations changed since the last time
      ## `pick_highest_priority_pkg` was called, so their priority must be
      ## updated.
    hasEverBacktracked: bool
      ## Whether we have never backtracked, to enable fast path optimizations.

func better[Pr](a, b: QueuePriority[Pr]): bool =
  ## Whether priority `a` is higher than `b`: the provider's priority first,
  ## then the lower package id (`Reverse`).
  if a.priority == b.priority: a.id < b.id
  else: b.priority < a.priority

proc popHighest[P, Pr](self: var PriorityQueue[Id[P], QueuePriority[Pr]], item: var Id[P]): bool =
  var first = true
  var best: QueuePriority[Pr]
  for k, pr in tables.pairs(self.items):
    if first or better(pr, best):
      item = k
      best = pr
      first = false
  if first: return false
  self.items.del(item)
  true

func term[V](self: AssignmentsIntersection[V]): Term[V] =
  ## Returns the term intersection of all assignments (decision included).
  case self.kind
  of aiDecision: self.vDecision.term
  of aiDerivations: self.vDerivations

func potentialPackageFilter[V](self: AssignmentsIntersection[V], set: var Ranges[V]): bool =
  ## A package is a potential pick if there isn't an already
  ## selected version (no "decision")
  ## and if it contains at least one positive derivation term
  ## in the partial solution.
  case self.kind
  of aiDecision: false
  of aiDerivations:
    if self.vDerivations.isPositive():
      set = self.vDerivations.unwrapPositive()
      true
    else:
      false

func initPartialSolution*[P, V, M, Pr](): PartialSolution[P, V, M, Pr] =
  ## Initialize an empty PartialSolution.
  PartialSolution[P, V, M, Pr](currentDecisionLevel: DecisionLevel(0))

func currentDecisionLevel*[P, V, M, Pr](self: PartialSolution[P, V, M, Pr]): DecisionLevel =
  self.currentDecisionLevel

proc addDecision*[P, V, M, Pr](self: var PartialSolution[P, V, M, Pr], package: Id[P], version: V) =
  ## Add a decision.
  let oldIdx = self.packageAssignments.getIndex(package)
  doAssert oldIdx >= 0, "Derivations must already exist"
  doAssert self.packageAssignments.entries[oldIdx][1].assignmentsIntersection.kind == aiDerivations,
    "Already existing decision"
  let newIdx = int(uint32(self.currentDecisionLevel))
  self.currentDecisionLevel = self.currentDecisionLevel.increment()
  self.packageAssignments.entries[oldIdx][1].highestDecisionLevel = self.currentDecisionLevel
  self.packageAssignments.entries[oldIdx][1].assignmentsIntersection =
    AssignmentsIntersection[V](kind: aiDecision, vDecision: AssignmentsIntersectionDecision[V](
      decisionLevel: self.nextGlobalIndex, version: version, term: exact(version)))
  # Maintain that the beginning of the `package_assignments` Have all decisions in sorted order.
  if newIdx != oldIdx:
    self.packageAssignments.swapIndices(newIdx, oldIdx)
  self.nextGlobalIndex += 1

proc addDerivation*[P, V, M, Pr](self: var PartialSolution[P, V, M, Pr], package: Id[P],
                                 cause: IncompId[P, V, M], store: Arena[Incompatibility[P, V, M]]) =
  ## Add a derivation.
  var datedDerivation = DatedDerivation[P, V, M](
    globalIndex: self.nextGlobalIndex,
    decisionLevel: self.currentDecisionLevel,
    cause: cause,
    accumulatedIntersection: store[cause].get(package).get.negate())
  self.nextGlobalIndex += 1
  let idx = self.packageAssignments.getIndex(package)
  if idx >= 0:
    template pa: untyped = self.packageAssignments.entries[idx][1]
    pa.highestDecisionLevel = self.currentDecisionLevel
    case pa.assignmentsIntersection.kind
    of aiDecision:
      raiseAssert "add_derivation should not be called after a decision"
    of aiDerivations:
      let t = pa.assignmentsIntersection.vDerivations.intersection(datedDerivation.accumulatedIntersection)
      pa.assignmentsIntersection.vDerivations = t
      datedDerivation.accumulatedIntersection = t
      if t.isPositive():
        self.outdatedPriorities.insert(package)
    pa.datedDerivations.add datedDerivation
  else:
    let term = datedDerivation.accumulatedIntersection
    if term.isPositive():
      self.outdatedPriorities.insert(package)
    self.packageAssignments.index[package] = self.packageAssignments.entries.len
    self.packageAssignments.entries.add((package, PackageAssignments[P, V, M](
      smallestDecisionLevel: self.currentDecisionLevel,
      highestDecisionLevel: self.currentDecisionLevel,
      datedDerivations: @[datedDerivation],
      assignmentsIntersection: AssignmentsIntersection[V](kind: aiDerivations, vDerivations: term))))

proc pickHighestPriorityPkg*[P, V, M, Pr](self: var PartialSolution[P, V, M, Pr],
                                          prioritizer: proc (p: Id[P], r: Ranges[V]): Pr,
                                          package: var Id[P], set: var Ranges[V]): bool =
  ## The package with the highest priority that has no decision yet, and its
  ## allowed versions; false when every package is decided.
  var p: Id[P]
  while self.outdatedPriorities.pop(p):
    let idx = self.packageAssignments.getIndex(p)
    if idx < 0: continue
    var r: Ranges[V]
    if not self.packageAssignments.entries[idx][1].assignmentsIntersection.potentialPackageFilter(r):
      continue
    let priority = prioritizer(p, r)
    self.prioritizedPotentialPackages.push(p, (priority: priority, id: p.intoRaw))
  while self.prioritizedPotentialPackages.popHighest(p):
    let idx = self.packageAssignments.getIndex(p)
    if idx < 0: continue
    var r: Ranges[V]
    if self.packageAssignments.entries[idx][1].assignmentsIntersection.potentialPackageFilter(r):
      package = p
      set = r
      return true
  false

func extractSolution*[P, V, M, Pr](self: PartialSolution[P, V, M, Pr]): seq[(Id[P], V)] =
  ## If a partial solution has, for every positive derivation,
  ## a corresponding decision that satisfies that assignment,
  ## it's a total solution and version solving has succeeded.
  for i in 0 ..< int(uint32(self.currentDecisionLevel)):
    let (p, pa) = self.packageAssignments.entries[i]
    case pa.assignmentsIntersection.kind
    of aiDecision: result.add((p, pa.assignmentsIntersection.vDecision.version))
    of aiDerivations:
      raiseAssert "Derivations in the Decision part. Decision level " & $uint32(self.currentDecisionLevel)

proc backtrack*[P, V, M, Pr](self: var PartialSolution[P, V, M, Pr], decisionLevel: DecisionLevel) =
  ## Backtrack the partial solution to a given decision level.
  self.currentDecisionLevel = decisionLevel
  var kept: seq[(Id[P], PackageAssignments[P, V, M])]
  for (p, pa0) in self.packageAssignments.entries:
    var pa = pa0
    var dummy: Ranges[V]
    if decisionLevel < pa.smallestDecisionLevel:
      # Remove all entries that have a smallest decision level higher than
      # the backtrack target.
      continue
    elif pa.highestDecisionLevel <= decisionLevel:
      # Do not change entries older than the backtrack decision level target.
      if pa.assignmentsIntersection.potentialPackageFilter(dummy) and
          not self.prioritizedPotentialPackages.hasItem(p):
        self.outdatedPriorities.insert(p)
      kept.add((p, pa))
    else:
      # smallest_decision_level <= decision_level < highest_decision_level
      #
      # Since decision_level < highest_decision_level,
      # We can be certain that there will be no decision in this package
      # assignments after backtracking, because such decision would have
      # been the last assignment and it would have the "highest_decision_level".

      # Truncate the history.
      while pa.datedDerivations.len > 0 and
          decisionLevel < pa.datedDerivations[^1].decisionLevel:
        discard pa.datedDerivations.pop()
      doAssert pa.datedDerivations.len > 0
      let last = pa.datedDerivations[^1]
      # Update highest_decision_level.
      pa.highestDecisionLevel = last.decisionLevel
      # Reset the assignments intersection.
      pa.assignmentsIntersection = AssignmentsIntersection[V](
        kind: aiDerivations, vDerivations: last.accumulatedIntersection)
      self.prioritizedPotentialPackages.remove(p)
      if pa.assignmentsIntersection.term.isPositive():
        self.outdatedPriorities.insert(p)
      kept.add((p, pa))
  self.packageAssignments.entries = kept
  self.packageAssignments.rebuildIndex()
  # Throw away all stored priority levels, And mark that they all need to be
  # recomputed.
  self.hasEverBacktracked = true

func termIntersectionForPackage*[P, V, M, Pr](self: PartialSolution[P, V, M, Pr],
                                              package: Id[P]): Option[Term[V]] =
  ## Retrieve intersection of terms related to package.
  let idx = self.packageAssignments.getIndex(package)
  if idx < 0: none(Term[V])
  else: some(self.packageAssignments.entries[idx][1].assignmentsIntersection.term)

proc addPackageVersionIncompatibilities*[P, V, M, Pr](
    self: var PartialSolution[P, V, M, Pr], package: Id[P], version: V,
    newIncompatibilities: IdRange[Incompatibility[P, V, M]],
    store: Arena[Incompatibility[P, V, M]]): Option[IncompId[P, V, M]] =
  ## Add a package version as decision if none of its dependencies conflicts
  ## with the partial solution.
  ##
  ## If the resolution never backtracked before, a fast path adds the package
  ## version directly without checking dependencies.
  ##
  ## Otherwise, if there is a conflict, returns the conflicting
  ## incompatibility.
  if not self.hasEverBacktracked:
    # Fast path: Nothing has yet gone wrong during this resolution. This call
    # is unlikely to be the first problem.
    self.addDecision(package, version)
    return none(IncompId[P, V, M])
  # Check if any of the dependencies preclude deciding on this crate version.
  let packageTerm = exact(version)
  let partial = self
  let lookup = proc (p: Id[P]): Option[Term[V]] =
    if p == package: some(packageTerm)
    else: partial.termIntersectionForPackage(p)
  for incompat in newIncompatibilities.ids:
    if store[incompat].relation(lookup).kind == irSatisfied:
      return some(incompat)
  self.addDecision(package, version)
  none(IncompId[P, V, M])

proc relation*[P, V, M, Pr](self: PartialSolution[P, V, M, Pr],
                            incompat: Incompatibility[P, V, M]): IncompRelation[P] =
  ## Check if the terms in the partial solution satisfy the incompatibility.
  let partial = self
  incompat.relation(proc (p: Id[P]): Option[Term[V]] = partial.termIntersectionForPackage(p))

type
  Satisfier[P, V, M] = tuple[cause: Option[IncompId[P, V, M]], globalIndex: uint32,
                              decisionLevel: DecisionLevel]

func satisfier[P, V, M](self: PackageAssignments[P, V, M], package: Id[P],
                        startTerm: Term[V]): Satisfier[P, V, M] =
  ## Returns the first satisfier of `start_term` (the cause, its global index
  ## and its decision level).
  # Rust's `partition_point`: the first derivation whose accumulated
  # intersection is disjoint from the start term.
  var lo = 0
  var hi = self.datedDerivations.len
  while lo < hi:
    let mid = lo + (hi - lo) div 2
    if not self.datedDerivations[mid].accumulatedIntersection.isDisjoint(startTerm):
      lo = mid + 1
    else:
      hi = mid
  if lo < self.datedDerivations.len:
    let dd = self.datedDerivations[lo]
    return (some(dd.cause), dd.globalIndex, dd.decisionLevel)
  # If it wasn't found in the derivations,
  # it must be the decision which is last (if called in the right context).
  case self.assignmentsIntersection.kind
  of aiDecision:
    (none(IncompId[P, V, M]), self.assignmentsIntersection.vDecision.decisionLevel,
     self.highestDecisionLevel)
  of aiDerivations:
    raiseAssert "while processing package " & $package &
      ": accum_term = " & $self.assignmentsIntersection.vDerivations &
      " has overlap with incompat_term = " & $startTerm &
      ", which means the last assignment should have been a decision, " &
      "but instead it was a derivation. This shouldn't be possible! " &
      "(Maybe your Version ordering is broken?)"

func lastMaxByGlobalIndex[P, V, M](satisfied: SmallMap[Id[P], Satisfier[P, V, M]]):
    (Id[P], Satisfier[P, V, M]) =
  ## Rust's `max_by_key`, which keeps the last of equal maxima.
  var first = true
  for (p, s) in small_map.pairs(satisfied):
    if first or result[1].globalIndex <= s.globalIndex:
      result = (p, s)
      first = false

func findSatisfier[P, V, M](incompat: Incompatibility[P, V, M],
                            packageAssignments: IndexMap[Id[P], PackageAssignments[P, V, M]]):
    SmallMap[Id[P], Satisfier[P, V, M]] =
  ## A satisfier is the earliest assignment in partial solution such that the
  ## incompatibility is satisfied by the partial solution up to and including
  ## that assignment.
  ##
  ## Returns a map indicating for each package term, when that was first
  ## satisfied in history. If we effectively found a satisfier, the returned
  ## map must be the same size that incompat.
  ##
  ## Question: This is possible since we added a "global_index" to every
  ## dated_derivation. It would be nice if we could get rid of it, but I
  ## don't know if then it will be possible to return a coherent previous
  ## satisfier level.
  for (package, incompatTerm) in incompat.terms:
    let idx = packageAssignments.getIndex(package)
    doAssert idx >= 0, "Must exist"
    let pa = packageAssignments.entries[idx][1]
    result.insert(package, pa.satisfier(package, incompatTerm.negate()))

func findPreviousSatisfier[P, V, M](incompat: Incompatibility[P, V, M], satisfierPackage: Id[P],
                                    satisfiedMap0: SmallMap[Id[P], Satisfier[P, V, M]],
                                    packageAssignments: IndexMap[Id[P], PackageAssignments[P, V, M]],
                                    store: Arena[Incompatibility[P, V, M]]): DecisionLevel =
  ## Earliest assignment in the partial solution before satisfier
  ## such that incompatibility is satisfied by the partial solution up to
  ## and including that assignment plus satisfier.
  var satisfiedMap = satisfiedMap0
  # First, let's retrieve the previous derivations and the initial accum_term.
  let satisfierPa = packageAssignments.entries[packageAssignments.getIndex(satisfierPackage)][1]
  let (satisfierCause, _, _) = satisfiedMap[satisfierPackage]
  let accumTerm =
    if satisfierCause.isSome:
      store[satisfierCause.get].get(satisfierPackage).get.negate()
    else:
      case satisfierPa.assignmentsIntersection.kind
      of aiDerivations: raiseAssert "must be a decision"
      of aiDecision: satisfierPa.assignmentsIntersection.vDecision.term
  let incompatTerm = incompat.get(satisfierPackage)
  doAssert incompatTerm.isSome, "satisfier package not in incompat"
  satisfiedMap.insert(satisfierPackage,
    satisfierPa.satisfier(satisfierPackage, accumTerm.intersection(incompatTerm.get.negate())))
  # Finally, let's identify the decision level of that previous satisfier.
  let (_, s) = lastMaxByGlobalIndex(satisfiedMap)
  let decisionLevel = s.decisionLevel
  if decisionLevel < DecisionLevel(1): DecisionLevel(1) else: decisionLevel

func satisfierSearch*[P, V, M, Pr](self: PartialSolution[P, V, M, Pr],
                                   incompat: Incompatibility[P, V, M],
                                   store: Arena[Incompatibility[P, V, M]]):
    (Id[P], SatisfierSearch[P, V, M]) =
  ## Figure out if the satisfier and previous satisfier are of different
  ## decision levels.
  let satisfiedMap = findSatisfier(incompat, self.packageAssignments)
  let (satisfierPackage, s) = lastMaxByGlobalIndex(satisfiedMap)
  let previousSatisfierLevel = findPreviousSatisfier(
    incompat, satisfierPackage, satisfiedMap, self.packageAssignments, store)
  let searchResult =
    if s.decisionLevel <= previousSatisfierLevel:
      SatisfierSearch[P, V, M](kind: ssSameDecisionLevels, satisfierCause: s.cause.get)
    else:
      SatisfierSearch[P, V, M](kind: ssDifferentDecisionLevels,
                               previousSatisfierLevel: previousSatisfierLevel)
  (satisfierPackage, searchResult)
