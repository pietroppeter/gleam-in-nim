# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: The pubgrub-rs contributors
#
# This Source Code Form is subject to the terms of the Mozilla Public License,
# v. 2.0. If a copy of the MPL was not distributed with this file, You can
# obtain one at https://mozilla.org/MPL/2.0/.
#
# Not a port of a Gleam file. Translated to Nim from the Rust crate pubgrub
# 0.3.0, src/report.rs (the pubgrub-rs contributors, MPL-2.0). This file keeps
# the crate's licence (decision 0014).
#
# Only the derivation tree is here: its types, `packages`,
# `collapse_no_versions` and how an external incompatibility is written. The
# crate's `Reporter`, `ReportFormatter` and `DefaultStringReporter` are left
# out, because the compiler writes its own report (derivation_tree.rs).

import std/[sets, tables, options]
import ../version_ranges
import ./term
import ../rust_enum

type
  DerivationTreeKind* = enum
    dtExternal  ## External incompatibilities.
    dtDerived   ## Incompatibilities derived from two others.

  DerivationTree*[P, V, M] = object
    ## Derivation tree resulting in the impossibility to solve the
    ## dependencies of our root package.
    case kind*: DerivationTreeKind
    of dtExternal:
      vExternal*: External[P, V, M]
    of dtDerived:
      vDerived*: Derived[P, V, M]

  ExternalKind* = enum
    exNotRoot           ## Initial incompatibility aiming at picking the root package for the first decision.
    exNoVersions        ## There are no versions in the given set for this package.
    exFromDependencyOf  ## Incompatibility coming from the dependencies of a given package.
    exCustom            ## The package is unusable for reasons outside pubgrub.

  External*[P, V, M] = object
    ## Incompatibilities that are not derived from others,
    ## they have their own reason.
    case kind*: ExternalKind
    of exNotRoot:
      vNotRoot*: (P, V)
    of exNoVersions:
      vNoVersions*: (P, Ranges[V])
    of exFromDependencyOf:
      vFromDependencyOf*: (P, Ranges[V], P, Ranges[V])
    of exCustom:
      vCustom*: (P, Ranges[V], M)

  Derived*[P, V, M] = object
    ## Incompatibility derived from two others.
    terms*: OrderedTable[P, Term[V]]
      ## Terms of the incompatibility.
    sharedId*: Option[int]
      ## Indicate if the incompatibility is present multiple times
      ## in the derivation tree.
      ## If that is the case, the number is a unique id.
      ## This can be used to store the explanation of this incompatibility
      ## when it is reached a second time.
    cause1*: ref DerivationTree[P, V, M]
      ## First cause.
    cause2*: ref DerivationTree[P, V, M]
      ## Second cause.

func external*[P, V, M](e: External[P, V, M]): DerivationTree[P, V, M] =
  DerivationTree[P, V, M](kind: dtExternal, vExternal: e)

func derived*[P, V, M](d: Derived[P, V, M]): DerivationTree[P, V, M] =
  DerivationTree[P, V, M](kind: dtDerived, vDerived: d)

func notRoot*[P, V, M](p: P, v: V): External[P, V, M] =
  External[P, V, M](kind: exNotRoot, vNotRoot: (p, v))

func noVersions*[P, V, M](p: P, set: Ranges[V]): External[P, V, M] =
  External[P, V, M](kind: exNoVersions, vNoVersions: (p, set))

func fromDependencyOf*[P, V, M](p: P, setP: Ranges[V], dep: P, setDep: Ranges[V]): External[P, V, M] =
  External[P, V, M](kind: exFromDependencyOf, vFromDependencyOf: (p, setP, dep, setDep))

func custom*[P, V, M](p: P, set: Ranges[V], metadata: M): External[P, V, M] =
  External[P, V, M](kind: exCustom, vCustom: (p, set, metadata))

func packages*[P, V, M](self: DerivationTree[P, V, M]): HashSet[P] =
  ## Get all packages referred to in the derivation tree.
  result = initHashSet[P]()
  case self.kind
  of dtExternal:
    let external = self.vExternal
    case external.kind
    of exFromDependencyOf:
      result.incl external.vFromDependencyOf[0]
      result.incl external.vFromDependencyOf[2]
    of exNoVersions: result.incl external.vNoVersions[0]
    of exNotRoot: result.incl external.vNotRoot[0]
    of exCustom: result.incl external.vCustom[0]
  of dtDerived:
    for p in tables.keys(self.vDerived.terms):
      result.incl p
    result.incl self.vDerived.cause1[].packages()
    result.incl self.vDerived.cause2[].packages()

func mergeNoVersions[P, V, M](self: DerivationTree[P, V, M], package: P,
                              set: Ranges[V]): Option[DerivationTree[P, V, M]] =
  case self.kind
  of dtDerived:
    # TODO: take care of the Derived case.
    # Once done, we can remove the Option.
    some(self)
  of dtExternal:
    let external = self.vExternal
    case external.kind
    of exNotRoot:
      raiseAssert "How did we end up with a NoVersions merged with a NotRoot?"
    # Cannot be merged because the reason may not match
    of exNoVersions:
      none(DerivationTree[P, V, M])
    of exFromDependencyOf:
      let (p1, r1, p2, r2) = external.vFromDependencyOf
      if p1 == package:
        some(external(fromDependencyOf[P, V, M](p1, r1.union(set), p2, r2)))
      else:
        some(external(fromDependencyOf[P, V, M](p1, r1, p2, r2.union(set))))
    # Cannot be merged because the reason may not match.
    of exCustom:
      none(DerivationTree[P, V, M])

func isNoVersions[P, V, M](tree: DerivationTree[P, V, M]): bool =
  tree.kind == dtExternal and tree.vExternal.kind == exNoVersions

proc collapseNoVersions*[P, V, M](self: var DerivationTree[P, V, M]) =
  ## Merge the `NoVersions` external incompatibilities with the other one they
  ## are matched with in a derived incompatibility.
  ##
  ## This cleans up quite nicely the generated report. You might want to do
  ## this if you know that the `DependencyProvider` was not run in some kind
  ## of offline mode that may not have access to all versions existing.
  ##
  ## The crate mutates the causes through `Arc::make_mut`, which copies a
  ## cause that is shared. Here a cause is copied, changed, and put back in a
  ## new `ref`, so a shared cause is never changed for its other parent.
  case self.kind
  of dtExternal: discard
  of dtDerived:
    var cause1 = self.vDerived.cause1[]
    var cause2 = self.vDerived.cause2[]
    if cause1.isNoVersions:
      let (p, r) = cause1.vExternal.vNoVersions
      cause2.collapseNoVersions()
      self.vDerived.cause2 = box(cause2)
      let merged = cause2.mergeNoVersions(p, r)
      if merged.isSome: self = merged.get
    elif cause2.isNoVersions:
      let (p, r) = cause2.vExternal.vNoVersions
      cause1.collapseNoVersions()
      self.vDerived.cause1 = box(cause1)
      let merged = cause1.mergeNoVersions(p, r)
      if merged.isSome: self = merged.get
    else:
      cause1.collapseNoVersions()
      cause2.collapseNoVersions()
      self.vDerived.cause1 = box(cause1)
      self.vDerived.cause2 = box(cause2)

func `$`*[P, V, M](self: External[P, V, M]): string =
  case self.kind
  of exNotRoot:
    let (package, version) = self.vNotRoot
    "we are solving dependencies of " & $package & " " & $version
  of exNoVersions:
    let (package, set) = self.vNoVersions
    if set == full[V]():
      "there is no available version for " & $package
    else:
      "there is no version of " & $package & " in " & $set
  of exCustom:
    let (package, set, metadata) = self.vCustom
    if set == full[V]():
      "dependencies of " & $package & " are unavailable " & $metadata
    else:
      "dependencies of " & $package & " at version " & $set & " are unavailable " & $metadata
  of exFromDependencyOf:
    let (p, setP, dep, setDep) = self.vFromDependencyOf
    if setP == full[V]() and setDep == full[V]():
      $p & " depends on " & $dep
    elif setP == full[V]():
      $p & " depends on " & $dep & " " & $setDep
    elif setDep == full[V]():
      $p & " " & $setP & " depends on " & $dep
    else:
      $p & " " & $setP & " depends on " & $dep & " " & $setDep
