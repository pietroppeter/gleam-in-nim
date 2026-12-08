## port-part-of: hexpm/src/lib.rs
## (the types of a package and its releases, as the resolver reads them; the
## API client, the protobuf decoding and the security advisories are not ported)
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The Gleam contributors
#
# Ported to Nim from the Gleam compiler, v1.19.2:
#   hexpm/src/lib.rs
# https://github.com/gleam-lang/gleam/blob/v1.19.2/hexpm/src/lib.rs
#
# `Release<Meta>` is used by the resolver only as `Release<()>`, so the
# parameter is dropped. `HashMap<String, Dependency>` is a `Table`: the
# resolver never depends on its order (pubgrub sorts requirements by name,
# decision 0012).

## What Hex says about a package: its releases, and what each one requires.
import std/[options, tables]
import hexpm/version

export version

type
  RetirementReason* = enum
    rrOther, rrInvalid, rrSecurity, rrDeprecated, rrRenamed

  RetirementStatus* = object
    reason*: RetirementReason
    message*: string

  Dependency* = object
    requirement*: Range
      ## Version requirement of dependency
    optional*: bool
      ## If true the package is optional and does not need to be resolved
      ## unless another package has specified it as a non-optional dependency.
    app*: Option[string]
      ## If set is the OTP application name of the dependency, if not set the
      ## application name is the same as the package name
    repository*: Option[string]
      ## If set, the repository where the dependency is located

  Release* = object
    version*: Version
      ## Release version
    requirements*: Table[string, Dependency]
      ## All dependencies of the release
    retirementStatus*: Option[RetirementStatus]
      ## If set the release is retired, a retired release should only be
      ## resolved if it has already been locked in a project
    outerChecksum*: seq[uint8]
      ## sha256 checksum of outer package tarball

  Package* = object
    name*: string
      ## Name of package
    repository*: string
      ## Name of repository
    releases*: seq[Release]
      ## All releases of the package

func isRetired*(self: Release): bool =
  self.retirementStatus.isSome

func toStr*(self: RetirementReason): string =
  case self
  of rrOther: "other"
  of rrInvalid: "invalid"
  of rrSecurity: "security"
  of rrDeprecated: "deprecated"
  of rrRenamed: "renamed"
