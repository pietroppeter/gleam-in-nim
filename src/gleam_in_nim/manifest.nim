## port-of: compiler-core/src/manifest.rs
## port-status: verified
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The Gleam contributors
#
# Ported to Nim from the Gleam compiler, v1.19.2:
#   compiler-core/src/manifest.rs
# https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/manifest.rs
#
# The derived `Deserialize` impls are procs over `toml_de.Value` (decision
# 0016). `Base16Checksum`'s decoding is the crate base16 0.2.1's `decode`
# (MIT OR Apache-2.0, used here under Apache-2.0), with its error's Display.

## The lock file of a project, `manifest.toml`: the versions resolved for
## every package.
import std/[algorithm, json, options, strutils, tables, unicode]
import toml, toml_de, config, requirement, rust_debug, rust_enum, io
import hexpm/version

type
  Base16Checksum* = object
    bytes*: seq[uint8]

  ManifestPackageSourceKind* = enum
    mpsHex, mpsGit, mpsLocal
  ManifestPackageSourceHex* = object of StructVariant
    outerChecksum*: Base16Checksum
  ManifestPackageSourceGit* = object of StructVariant
    repo*: string
    commit*: string
    path*: Option[string]
  ManifestPackageSourceLocal* = object of StructVariant
    path*: string
  ManifestPackageSource* = object
    case kind*: ManifestPackageSourceKind
    of mpsHex: vHex*: ManifestPackageSourceHex
    of mpsGit: vGit*: ManifestPackageSourceGit
    of mpsLocal: vLocal*: ManifestPackageSourceLocal

  ManifestPackage* = object
    name*: string
    version*: Version
    buildTools*: seq[string]
    otpApp*: Option[string]
    requirements*: seq[string]
    source*: ManifestPackageSource

  Manifest* = object
    requirements*: OrderedTable[string, Requirement]
    packages*: seq[ManifestPackage]

# --- base16 0.2.1 -------------------------------------------------------------

func applicationName*(self: ManifestPackage): string =
  ## The name of the OTP application: `otp_app` when the package sets it.
  if self.otpApp.isSome: self.otpApp.get else: self.name

func decodeByte(c: char): int =
  case c
  of '0' .. '9': ord(c) - ord('0')
  of 'a' .. 'f': ord(c) - ord('a') + 10
  of 'A' .. 'F': ord(c) - ord('A') + 10
  else: -1

func base16Decode(src: string, error: var string): seq[uint8] =
  ## `base16::decode`; `error` is the Display of its `DecodeError`.
  if (src.len and 1) != 0:
    error = "Base16 data cannot have length " & $src.len & " (must be even)"
    return
  var i = 0
  while i < src.len:
    let r0 = decodeByte(src[i])
    let r1 = decodeByte(src[i + 1])
    if r0 < 0 or r1 < 0:
      let index = if r0 < 0: i else: i + 1
      # `byte as char`: a byte is a code point below 256
      error = "Invalid byte `b" & rustChar(Rune(ord(src[index]))) & "`, at index " & $index & "."
      return
    result.add uint8(r0 shl 4 or r1)
    i += 2

func encodeUpper*(bytes: seq[uint8]): string =
  const digits = "0123456789ABCDEF"
  for b in bytes:
    result.add digits[int(b shr 4)]
    result.add digits[int(b and 15)]

proc readBase16Checksum(v: Value): Base16Checksum =
  ## `Base16ChecksumVisitor`: "a base 16 checksum".
  let value = readStr(v, "a base 16 checksum")
  var error = ""
  result = Base16Checksum(bytes: base16Decode(value, error))
  if error.len > 0:
    spanning(v):
      fail error

proc readStrings(v: Value): seq[string] =
  readSeq(v, item):
    result.add readStr(item)

# --- ManifestPackageSource: #[serde(tag = "source")] -------------------------

const sourceVariants = [@["hex"], @["git"], @["local"]]

proc readSource(rest: seq[(Spanned[string], Value)]): ManifestPackageSource =
  let (variant, content) = flatTaggedContent(rest, "source", sourceVariants,
                                             variantNames(sourceVariants))
  case variant
  of 0:
    var hex = ManifestPackageSourceHex()
    discard readStruct(content, StructSpec(
      expecting: "struct variant ManifestPackageSource::Hex",
      fields: @[field("outer_checksum")]), proc (i: int, value: Value) =
        hex.outerChecksum = readBase16Checksum(value))
    ManifestPackageSource(kind: mpsHex, vHex: hex)
  of 1:
    var git = ManifestPackageSourceGit()
    discard readStruct(content, StructSpec(
      expecting: "struct variant ManifestPackageSource::Git",
      fields: @[field("repo"), field("commit"), field("path", fkDefault)]),
      proc (i: int, value: Value) =
        case i
        of 0: git.repo = readStr(value)
        of 1: git.commit = readStr(value)
        else: git.path = readOptionalPackageScopedPath(value))
    ManifestPackageSource(kind: mpsGit, vGit: git)
  else:
    var local = ManifestPackageSourceLocal()
    discard readStruct(content, StructSpec(
      expecting: "struct variant ManifestPackageSource::Local",
      fields: @[field("path")]), proc (i: int, value: Value) =
        local.path = readStr(value, "a UTF-8 path string"))
    ManifestPackageSource(kind: mpsLocal, vLocal: local)

# --- ManifestPackage, with #[serde(flatten)] source ---------------------------

proc readManifestPackage*(v: Value): ManifestPackage =
  var package = ManifestPackage()
  var rest: seq[(Spanned[string], Value)]
  let spec = StructSpec(expecting: "struct ManifestPackage", fields: @[
    field("name"), field("version"), field("build_tools"), field("otp_app", fkDefault),
    field("requirements")])
  discard readFlattenedStruct(v, spec, proc (i: int, value: Value) =
    case i
    of 0: package.name = readPackageName(value)
    of 1: package.version = readVersion(value)
    of 2: package.buildTools = readStrings(value)
    of 3: package.otpApp = readOptionalPackageName(value)
    else: package.requirements = readStrings(value), rest)
  spanning(v):
    package.source = readSource(rest)
  package

proc readManifest*(v: Value): Manifest =
  var manifest = Manifest()
  discard readStruct(v, StructSpec(expecting: "struct Manifest",
                                   fields: @[field("requirements"), field("packages")]),
    proc (i: int, value: Value) =
      if i == 0:
        manifest.requirements = readMapWithPackageNameKeys(value, readRequirement)
      else:
        readSeq(value, item):
          manifest.packages.add readManifestPackage(item))
  manifest

proc parseManifest*(input: string): FromStrResult[Manifest] =
  ## `toml::from_str::<Manifest>`
  fromStr(input, readManifest)

# --- order: #[derive(Ord)] -------------------------------------------------

proc cmp(a, b: seq[string]): int =
  for i in 0 ..< min(a.len, b.len):
    let c = cmp(a[i], b[i])
    if c != 0: return c
  cmp(a.len, b.len)

proc cmp(a, b: Option[string]): int =
  if a.isNone: (if b.isNone: 0 else: -1)
  elif b.isNone: 1
  else: cmp(a.get, b.get)

proc cmp(a, b: seq[uint8]): int =
  for i in 0 ..< min(a.len, b.len):
    let c = cmp(a[i], b[i])
    if c != 0: return c
  cmp(a.len, b.len)

proc cmp(a, b: ManifestPackageSource): int =
  result = cmp(ord(a.kind), ord(b.kind))
  if result != 0: return
  case a.kind
  of mpsHex: result = cmp(a.vHex.outerChecksum.bytes, b.vHex.outerChecksum.bytes)
  of mpsGit:
    result = cmp(a.vGit.repo, b.vGit.repo)
    if result == 0: result = cmp(a.vGit.commit, b.vGit.commit)
    if result == 0: result = cmp(a.vGit.path, b.vGit.path)
  of mpsLocal: result = cmp(a.vLocal.path, b.vLocal.path)

proc cmp*(a, b: ManifestPackage): int =
  result = cmp(a.name, b.name)
  if result == 0: result = cmp(a.version, b.version)
  if result == 0: result = cmp(a.buildTools, b.buildTools)
  if result == 0: result = cmp(a.otpApp, b.otpApp)
  if result == 0: result = cmp(a.requirements, b.requirements)
  if result == 0: result = cmp(a.source, b.source)

# --- to JSON, as serde_json writes the Serialize impls -----------------------

proc toJson*(p: ManifestPackage): JsonNode =
  ## The derived `Serialize`, with `sorted_vec` and the flattened source.
  result = %*{"name": p.name, "version": $p.version, "build_tools": p.buildTools,
              "otp_app": (if p.otpApp.isSome: %p.otpApp.get else: newJNull()),
              "requirements": p.requirements.sorted()}
  case p.source.kind
  of mpsHex:
    result["source"] = %"hex"
    result["outer_checksum"] = %encodeUpper(p.source.vHex.outerChecksum.bytes)
  of mpsGit:
    result["source"] = %"git"
    result["repo"] = %p.source.vGit.repo
    result["commit"] = %p.source.vGit.commit
    if p.source.vGit.path.isSome: result["path"] = %p.source.vGit.path.get
  of mpsLocal:
    result["source"] = %"local"
    result["path"] = %p.source.vLocal.path

proc toJson*(m: Manifest): JsonNode =
  ## The derived `Serialize`, with `ordered_map` and `sorted_vec`.
  var requirements = newJObject()
  var names: seq[string]
  for name in m.requirements.keys: names.add name
  for name in names.sorted(): requirements[name] = m.requirements[name].toJson
  var packages = newJArray()
  for p in m.packages.sorted(cmp): packages.add p.toJson
  %*{"requirements": requirements, "packages": packages}

# --- writing manifest.toml ------------------------------------------------------

func base16EncodedString*(self: Base16Checksum): string = encodeUpper(self.bytes)

func isHex*(self: ManifestPackage): bool = self.source.kind == mpsHex
func isLocal*(self: ManifestPackage): bool = self.source.kind == mpsLocal
func isGit*(self: ManifestPackage): bool = self.source.kind == mpsGit

const manifestHeader = """# Do not manually edit this file, it is managed by Gleam.
#
# This file locks the dependency versions used, to make your build
# deterministic and to prevent unexpected versions from being included
# in your application.
#
# You should check this file into your source control repository.

"""

proc quotedList(items: openArray[string]): string =
  for i, item in items:
    if i != 0: result.add ", "
    result.add '"'
    result.add item
    result.add '"'

proc toToml*(self: Manifest, rootPath: string): string =
  ## `Manifest::to_toml`: written by hand, one line per package, so that
  ## merge conflicts stay small.
  var buffer = manifestHeader
  buffer.add "packages = [\n"
  let packages = self.packages.sorted(proc (a, b: ManifestPackage): int = cmp(a.name, b.name))
  for p in packages:
    buffer.add "  { name = \""
    buffer.add p.name
    buffer.add "\", version = \""
    buffer.add $p.version
    buffer.add "\", build_tools = ["
    buffer.add quotedList(p.buildTools)
    buffer.add "], requirements = ["
    buffer.add quotedList(p.requirements.sorted())
    buffer.add ']'
    if p.otpApp.isSome:
      buffer.add ", otp_app = \""
      buffer.add p.otpApp.get
      buffer.add '"'
    case p.source.kind
    of mpsHex:
      buffer.add ", source = \"hex\", outer_checksum = \""
      buffer.add p.source.vHex.outerChecksum.base16EncodedString
      buffer.add '"'
    of mpsGit:
      buffer.add ", source = \"git\", repo = \""
      buffer.add p.source.vGit.repo
      buffer.add "\", commit = \""
      buffer.add p.source.vGit.commit
      buffer.add '"'
      if p.source.vGit.path.isSome:
        buffer.add ", path = \""
        buffer.add p.source.vGit.path.get.replace('\\', '/')
        buffer.add '"'
    of mpsLocal:
      buffer.add ", source = \"local\", path = \""
      buffer.add makeRelative(rootPath, p.source.vLocal.path).replace('\\', '/')
      buffer.add '"'
    buffer.add " },\n"
  buffer.add "]\n\n"
  buffer.add "[requirements]\n"
  var names: seq[string]
  for name in self.requirements.keys: names.add name
  for name in names.sorted():
    buffer.add name
    buffer.add " = "
    buffer.add self.requirements[name].toToml(rootPath)
    buffer.add '\n'
  buffer

# --- what changed between two manifests ----------------------------------------

type
  Changed* = object
    name*: string
    old*: Version
    new*: Version

  ChangedGit* = object
    name*: string
    oldHash*: string
    newHash*: string

  PackageChanges* = object
    added*: seq[(string, Version)]
    changed*: seq[Changed]
    ## A git dependency can move to a newer commit without changing the
    ## version in its `gleam.toml`: such a change is recorded here.
    changedGit*: seq[ChangedGit]
    removed*: seq[string]

  Resolved* = object
    manifest*: Manifest
    packageChanges*: PackageChanges
    requirementsChanged*: bool

proc `==`*(a, b: Changed): bool =
  a.name == b.name and a.old == b.old and a.new == b.new

proc anyChanges*(self: PackageChanges): bool =
  self.added.len > 0 or self.changed.len > 0 or self.changedGit.len > 0 or
    self.removed.len > 0

proc anyChanges*(self: Resolved): bool =
  self.requirementsChanged or self.packageChanges.anyChanges

proc allAdded*(T: typedesc[Resolved], manifest: Manifest): Resolved =
  var added: seq[(string, Version)]
  for p in manifest.packages: added.add (p.name, p.version)
  Resolved(manifest: manifest, requirementsChanged: true,
           packageChanges: PackageChanges(added: added))

proc noChange*(T: typedesc[Resolved], manifest: Manifest): Resolved =
  Resolved(manifest: manifest, requirementsChanged: false)

proc betweenManifests*(T: typedesc[PackageChanges], old, new: Manifest): PackageChanges =
  ## The packages added, changed and removed from `old` to `new`. Upstream
  ## the removed ones come out of a `HashMap`, in no set order; here they
  ## come in the order of `old`.
  var remaining = initOrderedTable[string, ManifestPackage]()
  for p in old.packages: remaining[p.name] = p
  for n in new.packages:
    if n.name notin remaining:
      result.added.add (n.name, n.version)
      continue
    let o = remaining[n.name]
    remaining.del n.name
    if n.source.kind != o.source.kind:
      # a package whose kind of source changed has nothing to do with the old one
      result.removed.add o.name
      result.added.add (n.name, n.version)
    elif o.version == n.version:
      if o.source.kind == mpsGit and n.source.kind == mpsGit and
          (o.source.vGit.commit != n.source.vGit.commit or
           o.source.vGit.path != n.source.vGit.path):
        result.changedGit.add ChangedGit(name: n.name, oldHash: o.source.vGit.commit,
                                         newHash: n.source.vGit.commit)
    else:
      result.changed.add Changed(name: n.name, old: o.version, new: n.version)
  for name in remaining.keys: result.removed.add name
