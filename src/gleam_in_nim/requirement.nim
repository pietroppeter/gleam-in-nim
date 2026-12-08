## port-of: compiler-core/src/requirement.rs
## port-status: verified
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The Gleam contributors
#
# Ported to Nim from the Gleam compiler, v1.19.2:
#   compiler-core/src/requirement.rs
# https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/requirement.rs
#
# The `Deserialize` impls are procs over `toml_de.Value` (decision 0016): the
# derived one of `#[serde(untagged, remote = "Self", deny_unknown_fields)]` is
# `readUntagged`, the hand-written one is `readRequirement`.

## What a project asks of a dependency: a Hex version range, a path or a git
## repository.
import std/[json, options, strutils]
import toml, toml_de, io, rust_enum
import hexpm/version

type
  RequirementKind* = enum
    rkHex, rkPath, rkGit
  RequirementHex* = object of StructVariant
    version*: Range
  RequirementPath* = object of StructVariant
    path*: string
  RequirementGit* = object of StructVariant
    git*: string
    `ref`*: string
    path*: Option[string]
  Requirement* = object
    case kind*: RequirementKind
    of rkHex: vHex*: RequirementHex
    of rkPath: vPath*: RequirementPath
    of rkGit: vGit*: RequirementGit

proc hex*(T: typedesc[Requirement], range: string): Option[Requirement] =
  ## `Requirement::hex`; upstream the error is `Error::InvalidVersionFormat`,
  ## see `readRequirement`.
  let parsed = Range.new(range)
  if parsed.isOk: some(Requirement(kind: rkHex, vHex: RequirementHex(version: parsed.value)))
  else: none(Requirement)

proc path*(T: typedesc[Requirement], path: string): Requirement =
  Requirement(kind: rkPath, vPath: RequirementPath(path: path))

proc git*(T: typedesc[Requirement], url, `ref`: string): Requirement =
  Requirement(kind: rkGit, vGit: RequirementGit(git: url, `ref`: `ref`))

proc gitWithPath*(T: typedesc[Requirement], url, `ref`, path: string): Requirement =
  Requirement(kind: rkGit, vGit: RequirementGit(git: url, `ref`: `ref`, path: some(path)))

proc `==`*(a, b: Requirement): bool =
  ## `#[derive(PartialEq)]`
  if a.kind != b.kind: return false
  case a.kind
  of rkHex: a.vHex.version == b.vHex.version
  of rkPath: a.vPath.path == b.vPath.path
  of rkGit: a.vGit.git == b.vGit.git and a.vGit.`ref` == b.vGit.`ref` and
            a.vGit.path == b.vGit.path

proc toToml*(self: Requirement, rootPath: string): string =
  ## How a requirement is written in `manifest.toml`.
  case self.kind
  of rkHex: "{ version = \"" & $self.vHex.version & "\" }"
  of rkPath:
    "{ path = \"" & makeRelative(rootPath, self.vPath.path).replace('\\', '/') & "\" }"
  of rkGit:
    let url = self.vGit.git
    let r = self.vGit.`ref`
    if self.vGit.path.isSome:
      let path = self.vGit.path.get.replace('\\', '/')
      "{ git = \"" & url & "\", ref = \"" & r & "\", path = \"" & path & "\" }"
    else:
      "{ git = \"" & url & "\", ref = \"" & r & "\" }"

# Deserialization

proc deserialiseRange(v: Value): Range =
  let version = readStr(v)
  let parsed = Range.new(version)
  if not parsed.isOk:
    spanning(v):
      fail $parsed.error
  parsed.value

proc readUntagged(v: Value): Requirement =
  ## `#[derive(Deserialize)] #[serde(untagged, deny_unknown_fields)]`
  untagged(v, "Requirement"):
    attempt:
      var r = RequirementHex()
      let spec = StructSpec(expecting: "struct variant Requirement::Hex",
                            fields: @[field("version")], denyUnknownFields: true,
                            allNames: @["version"])
      discard readStruct(it, spec, proc (i: int, value: Value) =
        r.version = deserialiseRange(value))
      return Requirement(kind: rkHex, vHex: r)
    attempt:
      var r = RequirementPath()
      let spec = StructSpec(expecting: "struct variant Requirement::Path",
                            fields: @[field("path")], denyUnknownFields: true,
                            allNames: @["path"])
      discard readStruct(it, spec, proc (i: int, value: Value) =
        r.path = readStr(value, "a UTF-8 path string"))
      return Requirement(kind: rkPath, vPath: r)
    attempt:
      var r = RequirementGit()
      let spec = StructSpec(expecting: "struct variant Requirement::Git",
                            fields: @[field("git"), field("ref"), field("path", fkDefault)],
                            denyUnknownFields: true, allNames: @["git", "ref", "path"])
      discard readStruct(it, spec, proc (i: int, value: Value) =
        case i
        of 0: r.git = readStr(value)
        of 1: r.`ref` = readStr(value)
        else: r.path = some(readStr(value, "a UTF-8 path string")))
      return Requirement(kind: rkGit, vGit: r)

proc readRequirement*(v: Value): Requirement =
  ## `impl Deserialize for Requirement`: `RequirementVisitor` ("string or
  ## map"), then the check of a git dependency's path.
  spanning(v):
    case v.value.kind
    of dvString:
      let value = v.value.vString
      let parsed = Range.new(value)
      if not parsed.isOk:
        # `Error::InvalidVersionFormat`'s Display
        fail value & " is not a valid version. " & $parsed.error
      result = Requirement(kind: rkHex, vHex: RequirementHex(version: parsed.value))
    of dvTable, dvDatetime:
      result = readUntagged(v)
    of dvInteger, dvFloat, dvBoolean, dvArray:
      wrongType(v, "string or map")
    if result.kind == rkGit and result.vGit.path.isSome:
      let path = result.vGit.path.get
      if path.len == 0:
        fail "git dependency path must not be empty"
      let error = validateSafeRelativePath(path)
      if error.isSome: fail error.get

# Serialization (to JSON, as serde_json writes it)

proc toJson*(r: Requirement): JsonNode =
  case r.kind
  of rkHex: result = %*{"version": $r.vHex.version}
  of rkPath: result = %*{"path": r.vPath.path}
  of rkGit:
    result = %*{"git": r.vGit.git, "ref": r.vGit.`ref`}
    if r.vGit.path.isSome: result["path"] = %r.vGit.path.get
