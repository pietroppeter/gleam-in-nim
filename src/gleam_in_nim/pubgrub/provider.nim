# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: The pubgrub-rs contributors
#
# This Source Code Form is subject to the terms of the Mozilla Public License,
# v. 2.0. If a copy of the MPL was not distributed with this file, You can
# obtain one at https://mozilla.org/MPL/2.0/.
#
# Not a port of a Gleam file. Translated to Nim from the Rust crate pubgrub
# 0.3.0, src/provider.rs (the pubgrub-rs contributors, MPL-2.0). This file
# keeps the crate's licence (decision 0017).
#
# The compiler has its own provider; this one is what the crate's tests and
# the differential test of this translation use. Its priority, the crate's
# `(u32, Reverse<usize>)`, is `(conflicts, -versions)` here.

import std/[tables, options, algorithm]
import ../version_ranges
import ./solver

type
  OfflineDependencyProvider*[P, V] = object
    ## A basic implementation of [DependencyProvider].
    dependencies: OrderedTable[P, OrderedTable[V, seq[(P, Ranges[V])]]]
      ## The crate's `BTreeMap` of versions is kept sorted by `addDependencies`.

  OfflinePriority* = (uint32, int)

proc addDependencies*[P, V](self: var OfflineDependencyProvider[P, V], package: P, version: V,
                            dependencies: openArray[(P, Ranges[V])]) =
  ## Registers the dependencies of a package and version pair.
  ## Dependencies must be added with a single call to
  ## [add_dependencies](OfflineDependencyProvider::add_dependencies).
  ## All subsequent calls to
  ## [add_dependencies](OfflineDependencyProvider::add_dependencies) for a
  ## given package version pair will replace the dependencies by the new ones.
  ##
  ## The API does not allow to add dependencies one at a time to uphold an
  ## assumption that [OfflineDependencyProvider.get_dependencies(p, v)]
  ## provides all dependencies of a given package (p) and version (v) pair.
  # The crate collects the dependencies into a map: a later entry for the
  # same package replaces the value and keeps the place.
  var packageDeps: seq[(P, Ranges[V])]
  for (p, vs) in dependencies:
    var replaced = false
    for entry in packageDeps.mitems:
      if entry[0] == p:
        entry[1] = vs
        replaced = true
    if not replaced: packageDeps.add((p, vs))
  var versions = self.dependencies.getOrDefault(package)
  versions[version] = packageDeps
  versions.sort(proc (a, b: (V, seq[(P, Ranges[V])])): int = cmp(a[0], b[0]))
  self.dependencies[package] = versions

proc packages*[P, V](self: OfflineDependencyProvider[P, V]): seq[P] =
  ## Lists packages that have been saved.
  for p in tables.keys(self.dependencies): result.add p

proc versions*[P, V](self: OfflineDependencyProvider[P, V], package: P): Option[seq[V]] =
  ## Lists versions of saved packages in sorted order.
  ## Returns [None] if no information is available regarding that package.
  if package notin self.dependencies: return none(seq[V])
  var vs: seq[V]
  for v in tables.keys(self.dependencies[package]): vs.add v
  some(vs)

proc chooseVersion*[P, V](self: OfflineDependencyProvider[P, V], package: P,
                          range: Ranges[V]): Option[V] =
  if package notin self.dependencies: return none(V)
  var vs: seq[V]
  for v in tables.keys(self.dependencies[package]): vs.add v
  for i in countdown(vs.high, 0):
    if range.contains(vs[i]): return some(vs[i])
  none(V)

proc prioritize*[P, V](self: OfflineDependencyProvider[P, V], package: P, range: Ranges[V],
                       packageStatistics: PackageResolutionStatistics): OfflinePriority =
  var versionCount = 0
  if package in self.dependencies:
    for v in tables.keys(self.dependencies[package]):
      if range.contains(v): inc versionCount
  if versionCount == 0:
    return (high(uint32), 0)
  (packageStatistics.conflictCount, -versionCount)

proc getDependencies*[P, V](self: OfflineDependencyProvider[P, V], package: P,
                            version: V): Dependencies[P, V, string] =
  if package in self.dependencies and version in self.dependencies[package]:
    available[P, V, string](self.dependencies[package][version])
  else:
    unavailable[P, V, string]("its dependencies could not be determined")

proc resolve*[P, V](provider: OfflineDependencyProvider[P, V], package: P,
                    version: V): ResolveResult[P, V, string] =
  ## `resolve` with this provider.
  resolve[P, V, string, OfflinePriority, OfflineDependencyProvider[P, V]](provider, package, version)
