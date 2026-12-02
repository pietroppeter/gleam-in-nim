# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: The pubgrub-rs contributors
#
# This Source Code Form is subject to the terms of the Mozilla Public License,
# v. 2.0. If a copy of the MPL was not distributed with this file, You can
# obtain one at https://mozilla.org/MPL/2.0/.
#
# Not a port of a Gleam file. Translated to Nim from the Rust crate pubgrub
# 0.3.0, src/internal/incompatibility.rs (the pubgrub-rs contributors,
# MPL-2.0). This file keeps the crate's licence (decision 0014).

## An incompatibility is a set of terms for different packages
## that should never be satisfied all together.

import std/[tables, sets, options]
import ../../version_ranges
import ../term
import ../report
import ./arena
import ./small_map

type
  PackageId*[P] = Id[P]

  KindKind = enum
    kNotRoot
    kNoVersions
    kFromDependencyOf
    kDerivedFrom
    kCustom

  IncompKind[P, V, M] = object
    ## The reason for the incompatibility.
    case kind: KindKind
    of kNotRoot:
      ## Initial incompatibility aiming at picking the root package for the
      ## first decision.
      vNotRoot: (Id[P], V)
    of kNoVersions:
      ## There are no versions in the given range for this package.
      vNoVersions: (Id[P], Ranges[V])
    of kFromDependencyOf:
      ## Incompatibility coming from the dependencies of a given package.
      vFromDependencyOf: (Id[P], Ranges[V], Id[P], Ranges[V])
    of kDerivedFrom:
      ## Derived from two causes. Stores cause ids.
      vDerivedFrom: (Id[Incompatibility[P, V, M]], Id[Incompatibility[P, V, M]])
    of kCustom:
      ## The package is unavailable for reasons outside pubgrub.
      vCustom: (Id[P], Ranges[V], M)

  Incompatibility*[P, V, M] = object
    ## An incompatibility is a set of terms for different packages
    ## that should never be satisfied all together.
    ## An incompatibility usually originates from a package dependency.
    ## For example, if package A at version 1 depends on package B
    ## at version 2, you can never have both terms `A = 1`
    ## and `not B = 2` satisfied at the same time in a partial solution.
    ## This would mean that we found a solution with package A at version 1
    ## but not with package B at version 2.
    ## Yet A at version 1 depends on B at version 2 so this is not possible.
    ## Therefore, the set `{ A = 1, not B = 2 }` is an incompatibility,
    ## defined from dependencies of A at version 1.
    ##
    ## Incompatibilities can also be derived from two other incompatibilities
    ## during conflict resolution. More about all this in
    ## [PubGrub documentation](https://github.com/dart-lang/pub/blob/master/doc/solver.md#incompatibility).
    packageTerms: SmallMap[Id[P], Term[V]]
    kind: IncompKind[P, V, M]

  IncompId*[P, V, M] = Id[Incompatibility[P, V, M]]
    ## The id of an incompatibility in the store.

  IncompRelationKind* = enum
    irSatisfied
      ## We say that a set of terms S satisfies an incompatibility I
      ## if S satisfies every term in I.
    irContradicted
      ## We say that S contradicts I
      ## if S contradicts at least one term in I.
    irAlmostSatisfied
      ## If S satisfies all but one of I's terms and is inconclusive for the
      ## remaining term, we say S "almost satisfies" I and we call the
      ## remaining term the "unsatisfied term".
    irInconclusive
      ## Otherwise, we say that their relation is inconclusive.

  IncompRelation*[P] = object
    ## A Relation describes how a set of terms can be compared to an
    ## incompatibility. Typically, the set of terms comes from the partial
    ## solution. The package is that of `Contradicted` and `AlmostSatisfied`.
    kind*: IncompRelationKind
    package*: Id[P]

func notRoot*[P, V, M](package: Id[P], version: V): Incompatibility[P, V, M] =
  ## Create the initial "not Root" incompatibility.
  Incompatibility[P, V, M](
    packageTerms: one(package, negative(singleton(version))),
    kind: IncompKind[P, V, M](kind: kNotRoot, vNotRoot: (package, version)))

func noVersions*[P, V, M](package: Id[P], term: Term[V]): Incompatibility[P, V, M] =
  ## Create an incompatibility to remember that a given set does not contain
  ## any version.
  let set = case term.kind
    of tkPositive: term.vPositive
    of tkNegative: raiseAssert "No version should have a positive term"
  Incompatibility[P, V, M](
    packageTerms: one(package, term),
    kind: IncompKind[P, V, M](kind: kNoVersions, vNoVersions: (package, set)))

func customTerm*[P, V, M](package: Id[P], term: Term[V], metadata: M): Incompatibility[P, V, M] =
  ## Create an incompatibility for a reason outside pubgrub.
  let set = case term.kind
    of tkPositive: term.vPositive
    of tkNegative: raiseAssert "No version should have a positive term"
  Incompatibility[P, V, M](
    packageTerms: one(package, term),
    kind: IncompKind[P, V, M](kind: kCustom, vCustom: (package, set, metadata)))

func customVersion*[P, V, M](package: Id[P], version: V, metadata: M): Incompatibility[P, V, M] =
  ## Create an incompatibility for a reason outside pubgrub.
  let set = singleton(version)
  let term = positive(set)
  Incompatibility[P, V, M](
    packageTerms: one(package, term),
    kind: IncompKind[P, V, M](kind: kCustom, vCustom: (package, set, metadata)))

func fromDependency*[P, V, M](package: Id[P], versions: Ranges[V],
                              dep: (Id[P], Ranges[V])): Incompatibility[P, V, M] =
  ## Build an incompatibility from a given dependency.
  let (p2, set2) = dep
  Incompatibility[P, V, M](
    packageTerms:
      if set2 == empty[V]():
        one(package, positive(versions))
      else:
        two((package, positive(versions)), (p2, negative(set2))),
    kind: IncompKind[P, V, M](kind: kFromDependencyOf,
                              vFromDependencyOf: (package, versions, p2, set2)))

func asDependency*[P, V, M](self: Incompatibility[P, V, M]): Option[(Id[P], Id[P])] =
  case self.kind.kind
  of kFromDependencyOf:
    some((self.kind.vFromDependencyOf[0], self.kind.vFromDependencyOf[2]))
  else:
    none((Id[P], Id[P]))

func get*[P, V, M](self: Incompatibility[P, V, M], package: Id[P]): Option[Term[V]] =
  ## Get the term related to a given package (if it exists).
  var found = false
  let term = self.packageTerms.get(package, found)
  if found: some(term) else: none(Term[V])

func mergeDependents*[P, V, M](self, other: Incompatibility[P, V, M]): Option[Incompatibility[P, V, M]] =
  ## Merge dependant versions with the same dependency.
  ##
  ## When multiple versions of a package depend on the same range of another
  ## package, we can merge the two into a single incompatibility.
  ## For example, if a@1 depends on b and a@2 depends on b, we can say instead
  ## a@1||2 depends on b.
  ##
  ## It is a special case of prior cause computation where the unified package
  ## is the common dependant in the two incompatibilities expressing
  ## dependencies.
  let selfPkgs = self.asDependency()
  if selfPkgs.isNone: return
  let otherPkgs = other.asDependency()
  if otherPkgs.isNone: return
  if selfPkgs.get != otherPkgs.get:
    return
  let (p1, p2) = selfPkgs.get
  let depTerm = self.get(p2)
  # The dependency range for p2 must be the same in both case
  # to be able to merge multiple p1 ranges.
  if depTerm != other.get(p2):
    return
  some(fromDependency[P, V, M](
    p1,
    self.get(p1).get.unwrapPositive().union(other.get(p1).get.unwrapPositive()),
    (p2, if depTerm.isNone: empty[V]() else: depTerm.get.unwrapNegative())))

proc priorCause*[P, V, M](incompat, satisfierCause: IncompId[P, V, M], package: Id[P],
                          incompatibilityStore: Arena[Incompatibility[P, V, M]]): Incompatibility[P, V, M] =
  ## Prior cause of two incompatibilities using the rule of resolution.
  let kind = IncompKind[P, V, M](kind: kDerivedFrom,
                                 vDerivedFrom: (incompat, satisfierCause))
  var found = false
  var (t1, packageTerms) = incompatibilityStore[incompat].packageTerms.splitOne(package, found)
  doAssert found
  let satisfierCauseTerms = incompatibilityStore[satisfierCause].packageTerms
  var others: seq[(Id[P], Term[V])]
  for (p, t) in small_map.pairs(satisfierCauseTerms):
    if p != package: others.add((p, t))
  packageTerms.merge(others, proc (a, b: Term[V]): Term[V] = a.intersection(b))
  let term = t1.union(satisfierCauseTerms[package])
  if term != anyTerm[V]():
    packageTerms.insert(package, term)
  Incompatibility[P, V, M](packageTerms: packageTerms, kind: kind)

func isTerminal*[P, V, M](self: Incompatibility[P, V, M], rootPackage: Id[P], rootVersion: V): bool =
  ## Check if an incompatibility should mark the end of the algorithm
  ## because it satisfies the root package.
  if self.packageTerms.len == 0:
    true
  elif self.packageTerms.len > 1:
    false
  else:
    let (package, term) = self.packageTerms.toSeq[0]
    package == rootPackage and term.contains(rootVersion)

iterator items*[P, V, M](self: Incompatibility[P, V, M]): (Id[P], Term[V]) =
  ## Iterate over packages.
  for entry in small_map.pairs(self.packageTerms):
    yield entry

func terms*[P, V, M](self: Incompatibility[P, V, M]): seq[(Id[P], Term[V])] =
  self.packageTerms.toSeq

func causes*[P, V, M](self: Incompatibility[P, V, M]): Option[(IncompId[P, V, M], IncompId[P, V, M])] =
  ## Retrieve parent causes if of type DerivedFrom.
  case self.kind.kind
  of kDerivedFrom:
    some(self.kind.vDerivedFrom)
  else:
    none((IncompId[P, V, M], IncompId[P, V, M]))

func buildDerivationTree*[P, V, M](selfId: IncompId[P, V, M],
                                   sharedIds: HashSet[IncompId[P, V, M]],
                                   store: Arena[Incompatibility[P, V, M]],
                                   packageStore: HashArena[P],
                                   precomputed: Table[IncompId[P, V, M], ref DerivationTree[P, V, M]]): DerivationTree[P, V, M] =
  ## Build a derivation tree for error reporting.
  let kind = store[selfId].kind
  case kind.kind
  of kDerivedFrom:
    let (id1, id2) = kind.vDerivedFrom
    var terms = initOrderedTable[P, Term[V]]()
    for (a, b) in small_map.pairs(store[selfId].packageTerms):
      terms[packageStore[a]] = b
    doAssert id1 in precomputed and id2 in precomputed, "Non-topological calls building tree"
    derived(Derived[P, V, M](
      terms: terms,
      sharedId: (if selfId in sharedIds: some(selfId.intoRaw) else: none(int)),
      cause1: precomputed[id1],
      cause2: precomputed[id2]))
  of kNotRoot:
    let (package, version) = kind.vNotRoot
    external(notRoot[P, V, M](packageStore[package], version))
  of kNoVersions:
    let (package, set) = kind.vNoVersions
    external(noVersions[P, V, M](packageStore[package], set))
  of kFromDependencyOf:
    let (package, set, depPackage, depSet) = kind.vFromDependencyOf
    external(fromDependencyOf[P, V, M](packageStore[package], set, packageStore[depPackage], depSet))
  of kCustom:
    let (package, set, metadata) = kind.vCustom
    external(custom[P, V, M](packageStore[package], set, metadata))

proc relation*[P, V, M](self: Incompatibility[P, V, M],
                        terms: proc (p: Id[P]): Option[Term[V]]): IncompRelation[P] =
  ## CF definition of Relation enum.
  result = IncompRelation[P](kind: irSatisfied)
  for (package, incompatTerm) in small_map.pairs(self.packageTerms):
    let term = terms(package)
    let rel = if term.isNone: rInconclusive else: incompatTerm.relationWith(term.get)
    case rel
    of rSatisfied: discard
    of rContradicted:
      return IncompRelation[P](kind: irContradicted, package: package)
    of rInconclusive:
      # If a package is not present, the intersection is the same as [Term::any].
      # According to the rules of satisfactions, the relation would be inconclusive.
      # It could also be satisfied if the incompatibility term was also [Term::any],
      # but we systematically remove those from incompatibilities
      # so we're safe on that front.
      if result.kind == irSatisfied:
        result = IncompRelation[P](kind: irAlmostSatisfied, package: package)
      else:
        return IncompRelation[P](kind: irInconclusive)

func display*[P, V, M](self: Incompatibility[P, V, M], packageStore: HashArena[P]): string =
  let terms = self.packageTerms.toSeq
  if terms.len == 0:
    "version solving failed"
  elif terms.len == 1 and terms[0][1].kind == tkPositive:
    $packageStore[terms[0][0]] & " " & $terms[0][1].vPositive & " is forbidden"
  elif terms.len == 1:
    $packageStore[terms[0][0]] & " " & $terms[0][1].vNegative & " is mandatory"
  elif terms.len == 2 and terms[0][1].kind != terms[1][1].kind:
    let (pos, neg) = if terms[0][1].kind == tkPositive: (terms[0], terms[1]) else: (terms[1], terms[0])
    $fromDependencyOf[P, V, M](packageStore[pos[0]], pos[1].vPositive,
                               packageStore[neg[0]], neg[1].vNegative)
  else:
    var parts: seq[string]
    for (p, t) in terms:
      parts.add $packageStore[p] & " " & $t
    var joined = ""
    for i, part in parts:
      if i > 0: joined.add ", "
      joined.add part
    joined & " are incompatible"
