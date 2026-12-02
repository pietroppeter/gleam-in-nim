# SPDX-License-Identifier: MPL-2.0
# SPDX-FileCopyrightText: The pubgrub-rs contributors
#
# This Source Code Form is subject to the terms of the Mozilla Public License,
# v. 2.0. If a copy of the MPL was not distributed with this file, You can
# obtain one at https://mozilla.org/MPL/2.0/.
#
# Not a port of a Gleam file. Translated to Nim from the Rust crate pubgrub
# 0.3.0, src/term.rs (the pubgrub-rs contributors, MPL-2.0), which the
# reference compiler uses to resolve dependencies. This file keeps the crate's
# licence (decision 0014). The version set is always `Ranges[V]`, the only one
# the compiler uses, where the crate is generic over a `VersionSet` trait.

## A term is the fundamental unit of operation of the PubGrub algorithm.
## It is a positive or negative expression regarding a set of versions.

import ../version_ranges

type
  TermKind* = enum
    tkPositive
    tkNegative

  Term*[V] = object
    ## A positive or negative expression regarding a set of versions.
    ##
    ## `Positive(r)` and `Negative(r.complement())` are not equivalent:
    ## a positive term says "the package is selected, at a version in r",
    ## a negative one "the package is not selected at a version in r", which
    ## is also true when the package is not selected at all.
    case kind*: TermKind
    of tkPositive:
      vPositive*: Ranges[V]
    of tkNegative:
      vNegative*: Ranges[V]

  Relation* = enum
    ## Describe a relation between a set of terms S and another term t.
    rSatisfied     ## S satisfies t if S implies t.
    rContradicted  ## S contradicts t if S implies not t.
    rInconclusive  ## Neither satisfied nor contradicted.

func positive*[V](set: Ranges[V]): Term[V] = Term[V](kind: tkPositive, vPositive: set)
func negative*[V](set: Ranges[V]): Term[V] = Term[V](kind: tkNegative, vNegative: set)

func `==`*[V](a, b: Term[V]): bool =
  if a.kind != b.kind: return false
  case a.kind
  of tkPositive: a.vPositive == b.vPositive
  of tkNegative: a.vNegative == b.vNegative

# Base methods.

func anyTerm*[V](): Term[V] =
  ## A term that is always true (Rust's `Term::any`).
  negative(empty[V]())

func emptyTerm*[V](): Term[V] =
  ## A term that is never true (Rust's `Term::empty`).
  positive(empty[V]())

func exact*[V](version: V): Term[V] =
  ## A positive term containing exactly that version.
  positive(singleton(version))

func isPositive*[V](self: Term[V]): bool =
  ## Simply check if a term is positive.
  self.kind == tkPositive

func negate*[V](self: Term[V]): Term[V] =
  ## Negate a term. Evaluation of a negated term always returns the opposite
  ## of the evaluation of the original one.
  case self.kind
  of tkPositive: negative(self.vPositive)
  of tkNegative: positive(self.vNegative)

func contains*[V](self: Term[V], v: V): bool =
  ## Evaluate a term regarding a given choice of version.
  case self.kind
  of tkPositive: self.vPositive.contains(v)
  of tkNegative: not self.vNegative.contains(v)

func unwrapPositive*[V](self: Term[V]): Ranges[V] =
  ## Unwrap the set contained in a positive term. Panics if used on a
  ## negative set.
  case self.kind
  of tkPositive: self.vPositive
  of tkNegative: raiseAssert "Negative term cannot unwrap positive set"

func unwrapNegative*[V](self: Term[V]): Ranges[V] =
  ## Unwrap the set contained in a negative term. Panics if used on a
  ## positive set.
  case self.kind
  of tkNegative: self.vNegative
  of tkPositive: raiseAssert "Positive term cannot unwrap negative set"

# Set operations with terms.

func intersection*[V](self, other: Term[V]): Term[V] =
  ## Compute the intersection of two terms.
  ##
  ## The intersection is negative (unselected package is allowed)
  ## if all terms are negative.
  if self.kind == tkPositive and other.kind == tkPositive:
    positive(self.vPositive.intersection(other.vPositive))
  elif self.kind == tkPositive:
    positive(other.vNegative.complement().intersection(self.vPositive))
  elif other.kind == tkPositive:
    positive(self.vNegative.complement().intersection(other.vPositive))
  else:
    negative(self.vNegative.union(other.vNegative))

func isDisjoint*[V](self, other: Term[V]): bool =
  ## Check whether two terms are mutually exclusive.
  ##
  ## An optimization for the native implementation of checking whether the
  ## intersection of two sets is empty.
  if self.kind == tkPositive and other.kind == tkPositive:
    self.vPositive.isDisjoint(other.vPositive)
  elif self.kind == tkNegative and other.kind == tkNegative:
    false
  elif self.kind == tkPositive:
    self.vPositive.subsetOf(other.vNegative)
  else:
    other.vPositive.subsetOf(self.vNegative)

func union*[V](self, other: Term[V]): Term[V] =
  ## Compute the union of two terms.
  ## If at least one term is negative, the union is also negative
  ## (unselected package is allowed).
  if self.kind == tkPositive and other.kind == tkPositive:
    positive(self.vPositive.union(other.vPositive))
  elif self.kind == tkPositive:
    negative(self.vPositive.complement().intersection(other.vNegative))
  elif other.kind == tkPositive:
    negative(other.vPositive.complement().intersection(self.vNegative))
  else:
    negative(self.vNegative.intersection(other.vNegative))

func subsetOf*[V](self, other: Term[V]): bool =
  ## Indicate if this term is a subset of another term.
  ## Just like for sets, we say that t1 is a subset of t2
  ## if and only if t1 ∩ t2 = t1.
  if self.kind == tkPositive and other.kind == tkPositive:
    self.vPositive.subsetOf(other.vPositive)
  elif self.kind == tkPositive:
    self.vPositive.isDisjoint(other.vNegative)
  elif other.kind == tkPositive:
    false
  else:
    other.vNegative.subsetOf(self.vNegative)

# Relations with terms.

func satisfiedBy*[V](self, termsIntersection: Term[V]): bool =
  ## Check if a set of terms satisfies this term (in the crate, only for its
  ## tests).
  termsIntersection.subsetOf(self)

func contradictedBy*[V](self, termsIntersection: Term[V]): bool =
  ## Check if a set of terms contradicts this term (in the crate, only for its
  ## tests).
  termsIntersection.intersection(self) == emptyTerm[V]()

func relationWith*[V](self, otherTermsIntersection: Term[V]): Relation =
  ## Check if a set of terms satisfies or contradicts a given term.
  ## Otherwise the relation is inconclusive.
  if otherTermsIntersection.subsetOf(self):
    rSatisfied
  elif self.isDisjoint(otherTermsIntersection):
    rContradicted
  else:
    rInconclusive

func `$`*[V](self: Term[V]): string =
  case self.kind
  of tkPositive: $self.vPositive
  of tkNegative: "Not ( " & $self.vNegative & " )"
