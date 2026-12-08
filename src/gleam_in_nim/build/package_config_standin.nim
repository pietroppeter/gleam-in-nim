## port-part-of: compiler-core/src/config.rs
## (a stand-in: the fields of `PackageConfig` that the package compiler reads)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-core/src/config.rs.

## A stand-in for `PackageConfig`, until the port of config.rs lands (the
## thread that reads `gleam.toml` owns it, step io-config-metadata). The names
## are upstream's, so the swap is an import. It reads the fields the package
## compiler and its tests use, and ignores the others, as serde does with
## unknown keys; it does not check what upstream's deserialisers check.

import std/[options, tables]
import ../[build, requirement, toml_de, manifest, config]
import ../hexpm/version
import ../version_ranges

type
  ErlangConfig* = object
    applicationStartModule*: Option[string]
    applicationStartArgument*: Option[string]
    extraApplications*: seq[string]

  JavaScriptConfig* = object
    typescriptDeclarations*: bool
    sourceMaps*: bool

  PackageConfig* = object
    name*: string
    version*: Version
    gleamVersion*: Option[string]
    description*: string
    dependencies*: OrderedTable[string, Requirement]
    devDependencies*: OrderedTable[string, Requirement]
    erlang*: ErlangConfig
    javascript*: JavaScriptConfig
    target*: Target
    internalModules*: Option[seq[string]]

proc readStrings(v: Value): seq[string] =
  readSeq(v, item):
    result.add readStr(item)

proc readTarget(v: Value): Target =
  case readStr(v)
  of "erlang": tgErlang
  of "javascript": tgJavaScript
  else: fail "unknown target"

proc readErlang(v: Value): ErlangConfig =
  var c = ErlangConfig()
  discard readStruct(v, StructSpec(expecting: "struct ErlangConfig", fields: @[
      field("application_start_module", fkDefault),
      field("application_start_argument", fkDefault),
      field("extra_applications", fkDefault)]),
    proc (i: int, value: Value) =
      case i
      of 0: c.applicationStartModule = some(readStr(value))
      of 1: c.applicationStartArgument = some(readStr(value))
      else: c.extraApplications = readStrings(value))
  c

proc readJavaScript(v: Value): JavaScriptConfig =
  var c = JavaScriptConfig()
  discard readStruct(v, StructSpec(expecting: "struct JavaScriptConfig", fields: @[
      field("typescript_declarations", fkDefault), field("source_maps", fkDefault)]),
    proc (i: int, value: Value) =
      case i
      of 0: c.typescriptDeclarations = readBool(value)
      else: c.sourceMaps = readBool(value))
  c

proc readPackageConfig*(v: Value): PackageConfig =
  var c = PackageConfig(version: Version(major: 0, minor: 1, patch: 0), target: tgErlang)
  discard readStruct(v, StructSpec(expecting: "struct PackageConfig", fields: @[
      field("name"), field("version", fkDefault), field("gleam", fkDefault),
      field("description", fkDefault), field("dependencies", fkDefault),
      field("dev_dependencies", fkDefault, ["dev-dependencies"]),
      field("erlang", fkDefault), field("javascript", fkDefault),
      field("target", fkDefault), field("internal_modules", fkDefault)]),
    proc (i: int, value: Value) =
      case i
      of 0: c.name = readPackageName(value)
      of 1: c.version = readVersion(value)
      of 2: c.gleamVersion = some(readStr(value))
      of 3: c.description = readStr(value)
      of 4: c.dependencies = readMapWithPackageNameKeys(value, readRequirement)
      of 5: c.devDependencies = readMapWithPackageNameKeys(value, readRequirement)
      of 6: c.erlang = readErlang(value)
      of 7: c.javascript = readJavaScript(value)
      of 8: c.target = readTarget(value)
      else: c.internalModules = some(readStrings(value)))
  c

proc parsePackageConfig*(input: string): FromStrResult[PackageConfig] =
  ## `toml::from_str::<PackageConfig>`
  fromStr(input, readPackageConfig)

proc dependenciesFor*(self: PackageConfig, mode: Mode): OrderedTable[string, Requirement] =
  ## Upstream returns a `Result`: an error when a package is both a dependency
  ## and a dev dependency, which the stand-in does not check.
  result = self.dependencies
  if mode.includesDevDependencies:
    for name, requirement in self.devDependencies:
      result[name] = requirement

proc checkGleamCompatibility*(self: PackageConfig) =
  ## Upstream checks the `gleam` version requirement against the compiler's
  ## version (1.19.2, without pre-release or build metadata). A package that
  ## requires another version would be `Error::IncompatibleCompilerVersion`,
  ## which the port does not have yet: it stops on an assertion instead.
  if self.gleamVersion.isSome:
    let range = Range.new(self.gleamVersion.get)
    doAssert range.isOk, "gleam version requirement: " & self.gleamVersion.get
    let compilerVersion = Version(major: 1, minor: 19, patch: 2)
    doAssert range.value.toPubgrub.contains(compilerVersion),
      "unported: Error::IncompatibleCompilerVersion (" & self.gleamVersion.get & ")"
