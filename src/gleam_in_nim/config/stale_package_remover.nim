## port-of: compiler-core/src/config/stale_package_remover.rs
## port-status: draft
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The Gleam contributors
#
# Ported to Nim from the Gleam compiler, v1.19.2:
#   compiler-core/src/config/stale_package_remover.rs
#   compiler-core/src/config.rs (`PackageConfig::locked`)
# https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/config/stale_package_remover.rs
#
# `PackageConfig::locked` lives here, not in config.nim: it needs the
# manifest, and manifest.nim imports config.nim.

## Which versions of a manifest are kept when the dependencies are resolved
## again: the packages whose requirement did not change, and their
## dependencies.
import std/[options, sets, tables]
import ../[config, manifest, requirement]
import ../hexpm/version

type
  StalePackageRemover = object
    fresh: HashSet[string]
    locked: Table[string, seq[string]]

proc recordTreeFresh(self: var StalePackageRemover, name: string) =
  self.fresh.incl name
  if name notin self.locked:
    # not in the manifest: an optional dependency that was not included (or
    # a manifest someone broke by hand)
    return
  for package in self.locked[name]:
    self.recordTreeFresh(package)

proc freshAndLocked*(requirements: OrderedTable[string, Requirement],
                     manifest: Manifest): OrderedTable[string, Version] =
  ## The packages of `manifest` to keep at their version. Upstream a
  ## `HashMap`; here in the order of the manifest's packages.
  var self = StalePackageRemover()
  for p in manifest.packages: self.locked[p.name] = p.requirements
  for name, requirement in requirements:
    if name notin manifest.requirements or manifest.requirements[name] != requirement:
      continue # this package changed: not fresh
    self.recordTreeFresh(name)
  result = initOrderedTable[string, Version]()
  for package in manifest.packages:
    let new = package.name in requirements and package.name notin manifest.requirements
    let fresh = package.name in self.fresh
    if not new and fresh:
      result[package.name] = package.version

proc locked*(self: PackageConfig, manifest: Option[Manifest]): OrderedTable[string, Version] =
  ## `PackageConfig::locked`: the versions of the manifest that still hold.
  ## Raises `DuplicateDependency`, as `allDirectDependencies` does.
  if manifest.isNone: return initOrderedTable[string, Version]()
  freshAndLocked(self.allDirectDependencies(), manifest.get)
