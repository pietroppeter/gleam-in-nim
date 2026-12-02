# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: The pubgrub-rs contributors
#
# This Source Code Form is subject to the terms of the Mozilla Public License,
# v. 2.0. If a copy of the MPL was not distributed with this file, You can
# obtain one at https://mozilla.org/MPL/2.0/.
#
# Not a port of a Gleam file. Translated to Nim from the Rust crate pubgrub
# 0.3.0, src/solver.rs and src/error.rs (the pubgrub-rs contributors,
# MPL-2.0). This file keeps the crate's licence (decision 0014).
#
# The crate's `DependencyProvider` trait is a set of procs the provider type
# has (`prioritize`, `chooseVersion`, `getDependencies`), found when
# `resolve` is instantiated. Where the crate's provider returns an error, here
# it raises one, and `resolve` turns it into the same `PubGrubError`. The
# provider's priority type needs `<` and `==`; Rust's `Reverse(x)` is written
# as a value that orders the other way (for a count, its negation).
# `should_cancel` and logging are left out: the compiler uses neither.

## PubGrub version solving algorithm.

import std/[tables, options]
import ../version_ranges
import ./term
import ./report
import ./internal/arena
import ./internal/incompatibility
import ./internal/partial_solution
import ./internal/core

export report, term

type
  PackageResolutionStatistics* = object
    ## Statistics on how often a package conflicted with other packages.
    unitPropagationAffected: uint32
    unitPropagationCulprit: uint32
    dependenciesAffected: uint32
    dependenciesCulprit: uint32

  DependenciesKind* = enum
    dUnavailable  ## Package dependencies are unavailable with the reason why they are missing.
    dAvailable    ## Container for all available package versions.

  Dependencies*[P, V, M] = object
    ## An enum used by [DependencyProvider] that holds information about package dependencies.
    ## For each [Package] there is a set of versions allowed as a dependency.
    case kind*: DependenciesKind
    of dUnavailable:
      vUnavailable*: M
    of dAvailable:
      vAvailable*: seq[(P, Ranges[V])]
        ## The crate's `DependencyConstraints`, a map: one entry per package.

  PubGrubErrorKind* = enum
    peNoSolution
    peErrorRetrievingDependencies
    peErrorChoosingVersion

  PubGrubError*[P, V, M] = object
    ## Errors that may occur while solving dependencies.
    case kind*: PubGrubErrorKind
    of peNoSolution:
      ## There is no solution for this set of dependencies.
      vNoSolution*: DerivationTree[P, V, M]
    of peErrorRetrievingDependencies:
      ## Error arising when the implementer of [DependencyProvider] returned
      ## an error in the method `get_dependencies`.
      package*: P
      version*: V
      source*: ref CatchableError
    of peErrorChoosingVersion:
      ## Error arising when the implementer of [DependencyProvider] returned
      ## an error in the method `choose_version`.
      choosingPackage*: P
      choosingSource*: ref CatchableError

  ResolveResult*[P, V, M] = object
    ## Rust's `Result<SelectedDependencies, PubGrubError>`.
    case ok*: bool
    of true:
      solution*: seq[(P, V)]
        ## Every package of the solution with its version, in the order the
        ## decisions were made.
    of false:
      error*: PubGrubError[P, V, M]

func conflictCount*(self: PackageResolutionStatistics): uint32 =
  ## The number of conflicts this package was involved in.
  ##
  ## Processing packages with a high conflict count earlier usually speeds up
  ## resolution.
  ##
  ## Whenever a package is part of the root cause incompatibility of a
  ## conflict, we increase its count by one. Since the structure of the
  ## incompatibilities may change, this count too may change in the future
  ## as pubgrub learns more.
  self.unitPropagationAffected + self.unitPropagationCulprit +
    self.dependenciesAffected + self.dependenciesCulprit

func available*[P, V, M](deps: seq[(P, Ranges[V])]): Dependencies[P, V, M] =
  Dependencies[P, V, M](kind: dAvailable, vAvailable: deps)

func unavailable*[P, V, M](reason: M): Dependencies[P, V, M] =
  Dependencies[P, V, M](kind: dUnavailable, vUnavailable: reason)

proc resolve*[P, V, M, Pr, DP](dependencyProvider: DP, package: P, version: V): ResolveResult[P, V, M] =
  ## Main function of the library.
  ## Finds a set of packages satisfying dependency bounds for a given package + version pair.
  var state = State[P, V, M, Pr].init(package, version)
  var conflictTracker = initTable[Id[P], PackageResolutionStatistics]()
  var addedDependencies = initTable[Id[P], seq[V]]()
  var next = state.rootPackage
  var satisfierCauses: seq[(Id[P], IncompId[P, V, M])]
  while true:
    var noSolution: DerivationTree[P, V, M]
    if not state.unitPropagation(next, satisfierCauses, noSolution):
      return ResolveResult[P, V, M](ok: false,
        error: PubGrubError[P, V, M](kind: peNoSolution, vNoSolution: noSolution))
    for (affected, incompat) in satisfierCauses:
      conflictTracker.mgetOrPut(affected, PackageResolutionStatistics()).unitPropagationAffected += 1
      for (conflictPackage, _) in state.incompatibilityStore[incompat].terms:
        if conflictPackage == affected:
          continue
        conflictTracker.mgetOrPut(conflictPackage, PackageResolutionStatistics()).unitPropagationCulprit += 1

    var highestPriorityPkg: Id[P]
    var termIntersection: Ranges[V]
    let packageStore = addr state.packageStore
    let tracker = addr conflictTracker
    let prioritizer = proc (p: Id[P], r: Ranges[V]): Pr =
      dependencyProvider.prioritize(packageStore[][p], r,
                                    tracker[].mgetOrPut(p, PackageResolutionStatistics()))
    if not state.partialSolution.pickHighestPriorityPkg(prioritizer, highestPriorityPkg, termIntersection):
      var solution: seq[(P, V)]
      for (p, v) in state.partialSolution.extractSolution():
        solution.add((state.packageStore[p], v))
      return ResolveResult[P, V, M](ok: true, solution: solution)
    next = highestPriorityPkg

    var decision: Option[V]
    try:
      decision = dependencyProvider.chooseVersion(state.packageStore[next], termIntersection)
    except CatchableError as err:
      return ResolveResult[P, V, M](ok: false, error: PubGrubError[P, V, M](
        kind: peErrorChoosingVersion, choosingPackage: state.packageStore[next], choosingSource: err))

    # Pick the next compatible version.
    if decision.isNone:
      let inc = noVersions[P, V, M](next, positive(termIntersection))
      state.addIncompatibility(inc)
      continue
    let v = decision.get

    if not termIntersection.contains(v):
      raiseAssert "`choose_version` picked an incompatible version for package " &
        $state.packageStore[next] & ", " & $v & " is not in " & $termIntersection

    var seen = addedDependencies.mgetOrPut(next, @[])
    let isNewDependency = v notin seen
    if isNewDependency:
      addedDependencies[next].add v
      # Retrieve that package dependencies.
      let p = next
      var dependencies: Dependencies[P, V, M]
      try:
        dependencies = dependencyProvider.getDependencies(state.packageStore[p], v)
      except CatchableError as err:
        return ResolveResult[P, V, M](ok: false, error: PubGrubError[P, V, M](
          kind: peErrorRetrievingDependencies, package: state.packageStore[p], version: v, source: err))

      case dependencies.kind
      of dUnavailable:
        state.addIncompatibility(customVersion[P, V, M](p, v, dependencies.vUnavailable))
        continue
      of dAvailable:
        # Add that package and version if the dependencies are not
        # problematic.
        let conflict = state.addPackageVersionDependencies(p, v, dependencies.vAvailable)
        if conflict.isSome:
          conflictTracker.mgetOrPut(p, PackageResolutionStatistics()).dependenciesAffected += 1
          for (incompatPackage, _) in state.incompatibilityStore[conflict.get].terms:
            if incompatPackage == p:
              continue
            conflictTracker.mgetOrPut(incompatPackage, PackageResolutionStatistics()).dependenciesCulprit += 1
    else:
      # `dep_incompats` are already in `incompatibilities` so we know there
      # are not satisfied otherwise we would not have been able to pick
      # `next` package. We can add the decision without checking
      # dependencies.
      state.partialSolution.addDecision(next, v)
