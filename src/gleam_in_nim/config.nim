## port-part-of: compiler-core/src/config.rs
## (the types and their reading from TOML; `locked`, the stale package remover and the writing are not ported yet)
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The Gleam contributors
#
# Ported to Nim from the Gleam compiler, v1.19.2:
#   compiler-core/src/config.rs
# https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/config.rs
#
# The `Deserialize` impls and `deserialize_with` functions are procs over
# `toml_de.Value` (decision 0016). The regexes are small loops. A `HashMap`
# of dependencies is an `OrderedTable` in the order of the document. A
# `Utf8PathBuf` is a string. `http::Uri` is `Uri` of `http_uri.nim` and
# `globset::Glob` is `Glob` of `globset.nim`, ports of those crates.

## A package's configuration, `gleam.toml`.
import std/[algorithm, json, options, strutils, tables]
import toml, toml_de, io, rust_debug, rust_enum, build, requirement, spdx, http_uri, globset
import hexpm/version
import error/[type_errors, wrap]

export toml.`$`  # so that `$parsed.error` shows the error as toml displays it

func isValidPackageName*(name: string): bool =
  ## `^[a-z][a-z0-9_]*$`
  if name.len == 0 or name[0] notin {'a' .. 'z'}: return false
  for c in name:
    if c notin {'a' .. 'z', '0' .. '9', '_'}: return false
  true

func isValidLicenseRef*(licence: string): bool =
  ## `^LicenseRef-[A-Za-z0-9\.-]+$`
  const prefix = "LicenseRef-"
  if licence.len <= prefix.len or licence[0 ..< prefix.len] != prefix: return false
  for c in licence[prefix.len .. ^1]:
    if c notin {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '.', '-'}: return false
  true

# mod package_name

proc readPackageName*(v: Value): string =
  ## `package_name::deserialize`: `NameVisitor`, "a package name".
  let value = readStr(v, "a package name")
  if isValidPackageName(value): return value
  spanning(v):
    fail "Package names may only contain lowercase letters, numbers, and underscores"

proc readOptionalPackageName*(v: Value): Option[string] =
  ## `package_name::optional_deserialize`: toml has no null, so `visit_some`.
  some(readPackageName(v))

# mod package_scoped_path

proc readPackageScopedPath*(v: Value): string =
  ## `package_scoped_path::deserialize`
  result = readStr(v, "a UTF-8 path string")
  let error = validateSafeRelativePath(result)
  if error.isSome:
    spanning(v):
      fail error.get

proc readOptionalPackageScopedPath*(v: Value): Option[string] =
  ## `package_scoped_path::optional_deserialize`
  some(readPackageScopedPath(v))

# mod map_with_package_name_keys

proc readMapWithPackageNameKeys*[V](v: Value, read: proc (v: Value): V): OrderedTable[string, V] =
  ## `map_with_package_name_keys::deserialize`: `DependenciesVisitor`, "a map
  ## with valid package name keys". Upstream a `HashMap`; here a table in the
  ## order of the document, which nothing upstream depends on.
  result = initOrderedTable[string, V]()
  spanning(v):
    case v.value.kind
    of dvTable:
      for key, element in v.value.vTable:
        if not isValidPackageName(key.value):
          invalidValue("string " & rustString(key.value),
            "a package name containing only lowercase letter, numbers, and underscores")
        let item = Value(value: element.value, span: element.span, content: v.content)
        entry(key, item):
          result[key.value] = read(item)
    of dvDatetime:
      # `DatetimeDeserializer`: its one key is not a package name
      invalidValue("string " & rustString("$__toml_private_datetime"),
        "a package name containing only lowercase letter, numbers, and underscores")
    of dvString, dvInteger, dvFloat, dvBoolean, dvArray:
      invalidType(v.unexpected, "a map with valid package name keys")

# --- versions -------------------------------------------------------------------

proc readVersion*(v: Value): Version =
  ## hexpm's `VersionVisitor`: "a Hex version string".
  let value = readStr(v, "a Hex version string")
  let parsed = Version.parse(value)
  if not parsed.isOk:
    spanning(v):
      fail $parsed.error
  parsed.value

func defaultVersion(): Version = Version.new(0, 1, 0)

type GleamVersion* = object
  ## The range of compiler versions a package works with.
  range*: Range

proc deserialiseGleamVersion(v: Value): GleamVersion =
  let rangeString = readStr(v)
  let hex = Range.new(rangeString)
  if not hex.isOk:
    spanning(v):
      fail $hex.error
  GleamVersion(range: hex.value)

# --- SpdxLicense ----------------------------------------------------------------

type SpdxLicense* = object
  licence*: string

proc readSpdxLicense(v: Value): SpdxLicense =
  ## `SpdxLicenseVisitor`: "a SPDX License ID".
  let value = readStr(v, "a SPDX License ID")
  if licenseId(value) or isValidLicenseRef(value):
    return SpdxLicense(licence: value)
  let suggestion = block:
    let found = didYouMean(value, @Licenses)
    if found.isSome: "\n\nHint: " & found.get else: ""
  spanning(v):
    fail wrap("This is not a valid SPDX licence identifier or custom licence reference.\n\n" &
      "Custom licence references must start with `LicenseRef-` and contain only " &
      "alphabetical characters, numbers, dashes, and dots." & suggestion)

# --- the types --------------------------------------------------------------------

type
  DocsPage* = object
    title*: string
    path*: string
    source*: string

  Docs* = object
    pages*: seq[DocsPage]

  Link* = object
    title*: string
    href*: Uri

  RepositoryKind* = enum
    rpGitHub, rpGitLab, rpBitBucket, rpCodeberg, rpGitea, rpForgejo, rpSourceHut, rpTangled,
    rpCustom
  RepositoryHosted* = object of StructVariant
    ## The fields of every variant but `Custom`; `host` only for Gitea and Forgejo.
    user*: string
    repo*: string
    path*: Option[string]
    tagPrefix*: Option[string]
    host*: Uri
  RepositoryCustom* = object of StructVariant
    url*: string
    tagPrefix*: Option[string]
  Repository* = object
    case kind*: RepositoryKind
    of rpGitHub, rpGitLab, rpBitBucket, rpCodeberg, rpGitea, rpForgejo, rpSourceHut, rpTangled:
      vHosted*: RepositoryHosted
    of rpCustom: vCustom*: RepositoryCustom

  ErlangConfig* = object
    applicationStartModule*: Option[string]
    applicationStartArgument*: Option[string]
    extraApplications*: seq[string]

  DenoFlagKind* = enum
    dfAllowAll, dfAllow
  DenoFlag* = object
    case kind*: DenoFlagKind
    of dfAllowAll: discard
    of dfAllow: vAllow*: seq[string]

  DenoConfig* = object
    allowEnv*: DenoFlag
    allowSys*: bool
    allowHrtime*: bool
    allowNet*: DenoFlag
    allowFfi*: bool
    allowRead*: DenoFlag
    allowRun*: DenoFlag
    allowWrite*: DenoFlag
    allowAll*: bool
    unstable*: bool
    location*: Option[Uri]

  JavaScriptConfig* = object
    typescriptDeclarations*: bool
    sourceMaps*: bool
    runtime*: Runtime
    deno*: DenoConfig

  PackageConfig* = object
    name*: string
    version*: Version
    gleamVersion*: Option[GleamVersion]
    licences*: seq[SpdxLicense]
    description*: string
    documentation*: Docs
    dependencies*: OrderedTable[string, Requirement]
    devDependencies*: OrderedTable[string, Requirement]
    repository*: Option[Repository]
    links*: seq[Link]
    erlang*: ErlangConfig
    javascript*: JavaScriptConfig
    target*: Target
    internalModules*: Option[seq[Glob]]

func defaultDenoFlag*(): DenoFlag = DenoFlag(kind: dfAllow)

func defaultPackageConfig*(): PackageConfig =
  ## `impl Default for PackageConfig`
  PackageConfig(name: "", version: defaultVersion(), target: tgErlang,
    javascript: JavaScriptConfig(runtime: rtNodeJs, deno: DenoConfig(
      allowEnv: defaultDenoFlag(), allowNet: defaultDenoFlag(), allowRead: defaultDenoFlag(),
      allowRun: defaultDenoFlag(), allowWrite: defaultDenoFlag())))

# --- readers ----------------------------------------------------------------------

proc readStrings(v: Value): seq[string] =
  readSeq(v, item):
    result.add readStr(item)

proc readUri(v: Value): Uri =
  ## `uri_serde::deserialize`
  let s = readStr(v)
  let parsed = parseUri(s)
  spanning(v):
    if not parsed.isOk: fail $parsed.error
    if parsed.value.scheme.isNone or parsed.value.host.isNone: fail "uri without scheme"
  parsed.value

proc readUriDefaultHttps(v: Value): Uri =
  ## `uri_serde_default_https::deserialize`
  let s = readStr(v)
  let parsed = parseUri(s)
  spanning(v):
    if not parsed.isOk: fail $parsed.error
    if parsed.value.host.isNone: fail "uri without host"
    if parsed.value.scheme.isNone:
      let again = parseUri("https://" & s)
      if not again.isOk: fail $again.error
      return again.value
  parsed.value

proc readGlob(v: Value): Glob =
  ## globset's `GlobVisitor`: "a glob pattern".
  let s = readStr(v, "a glob pattern")
  let parsed = newGlob(s)
  if not parsed.isOk:
    spanning(v):
      fail $parsed.error
  parsed.value

proc readDenoFlag(v: Value): DenoFlag =
  ## `bool_or_seq_string_to_deno_flag`: "bool or list of strings". A list
  ## that is not all strings is an empty one (`unwrap_or_default`).
  case v.value.kind
  of dvBoolean:
    if v.value.vBoolean: DenoFlag(kind: dfAllowAll) else: defaultDenoFlag()
  of dvArray:
    var allow: seq[string]
    for item in v.value.vArray.items:
      if item.value.kind != dvString: return defaultDenoFlag()
      allow.add item.value.vString
    DenoFlag(kind: dfAllow, vAllow: allow)
  of dvString, dvInteger, dvFloat, dvDatetime, dvTable:
    wrongType(v, "bool or list of strings")

proc readDocsPage(v: Value): DocsPage =
  var page = DocsPage()
  discard readStruct(v, StructSpec(expecting: "struct DocsPage",
    fields: @[field("title"), field("path"), field("source")]), proc (i: int, value: Value) =
      case i
      of 0: page.title = readStr(value)
      of 1: page.path = readPackageScopedPath(value)
      else: page.source = readPackageScopedPath(value))
  page

proc readDocs(v: Value): Docs =
  var docs = Docs()
  discard readStruct(v, StructSpec(expecting: "struct Docs",
    fields: @[field("pages", fkDefault)]), proc (i: int, value: Value) =
      readSeq(value, item):
        docs.pages.add readDocsPage(item))
  docs

proc readLink(v: Value): Link =
  var link = Link()
  discard readStruct(v, StructSpec(expecting: "struct Link",
    fields: @[field("title"), field("href")]), proc (i: int, value: Value) =
      if i == 0: link.title = readStr(value) else: link.href = readUri(value))
  link

const repositoryVariants = [@["github"], @["gitlab"], @["bitbucket"], @["codeberg"],
  @["gitea"], @["forgejo"], @["sourcehut"], @["tangled"], @["custom"]]
const repositoryVariantNames = ["GitHub", "GitLab", "BitBucket", "Codeberg", "Gitea", "Forgejo",
  "SourceHut", "Tangled", "Custom"]

proc readRepository(v: Value): Repository =
  ## `#[serde(tag = "type")]`
  var names: seq[string]
  for n in repositoryVariants: names.add n
  let (variant, content) = taggedContent(v, "type", "internally tagged enum Repository",
                                         repositoryVariants, names)
  let kind = RepositoryKind(variant)
  let expecting = "struct variant Repository::" & repositoryVariantNames[variant]
  if kind == rpCustom:
    var custom = RepositoryCustom()
    discard readStruct(content, StructSpec(expecting: expecting, fields: @[
      field("url"), field("tag_prefix", fkOption, ["tag-prefix"])]), proc (i: int, value: Value) =
        if i == 0: custom.url = readStr(value)
        else: custom.tagPrefix = some(readStr(value)))
    return Repository(kind: rpCustom, vCustom: custom)
  var hosted = RepositoryHosted()
  var fields = @[field("user"), field("repo"), field("path", fkOption),
                 field("tag_prefix", fkOption, ["tag-prefix"])]
  if kind in {rpGitea, rpForgejo}: fields.add field("host")
  discard readStruct(content, StructSpec(expecting: expecting, fields: fields),
    proc (i: int, value: Value) =
      case i
      of 0: hosted.user = readStr(value)
      of 1: hosted.repo = readStr(value)
      of 2: hosted.path = some(readStr(value))
      of 3: hosted.tagPrefix = some(readStr(value))
      else: hosted.host = readUriDefaultHttps(value))
  case kind
  of rpGitHub: Repository(kind: rpGitHub, vHosted: hosted)
  of rpGitLab: Repository(kind: rpGitLab, vHosted: hosted)
  of rpBitBucket: Repository(kind: rpBitBucket, vHosted: hosted)
  of rpCodeberg: Repository(kind: rpCodeberg, vHosted: hosted)
  of rpGitea: Repository(kind: rpGitea, vHosted: hosted)
  of rpForgejo: Repository(kind: rpForgejo, vHosted: hosted)
  of rpSourceHut: Repository(kind: rpSourceHut, vHosted: hosted)
  of rpTangled: Repository(kind: rpTangled, vHosted: hosted)
  of rpCustom: raiseAssert "handled above"

proc readErlangConfig(v: Value): ErlangConfig =
  var erlang = ErlangConfig()
  discard readStruct(v, StructSpec(expecting: "struct ErlangConfig", fields: @[
    field("application_start_module", fkDefault), field("application_start_argument", fkDefault),
    field("extra_applications", fkDefault)]), proc (i: int, value: Value) =
      case i
      of 0: erlang.applicationStartModule = some(readStr(value))
      of 1: erlang.applicationStartArgument = some(readStr(value))
      else: erlang.extraApplications = readStrings(value))
  erlang

proc readDenoConfig(v: Value): DenoConfig =
  var deno = defaultPackageConfig().javascript.deno
  discard readStruct(v, StructSpec(expecting: "struct DenoConfig", fields: @[
    field("allow_env", fkDefault), field("allow_sys", fkDefault), field("allow_hrtime", fkDefault),
    field("allow_net", fkDefault), field("allow_ffi", fkDefault), field("allow_read", fkDefault),
    field("allow_run", fkDefault), field("allow_write", fkDefault), field("allow_all", fkDefault),
    field("unstable", fkDefault), field("location", fkDefault)]), proc (i: int, value: Value) =
      case i
      of 0: deno.allowEnv = readDenoFlag(value)
      of 1: deno.allowSys = readBool(value)
      of 2: deno.allowHrtime = readBool(value)
      of 3: deno.allowNet = readDenoFlag(value)
      of 4: deno.allowFfi = readBool(value)
      of 5: deno.allowRead = readDenoFlag(value)
      of 6: deno.allowRun = readDenoFlag(value)
      of 7: deno.allowWrite = readDenoFlag(value)
      of 8: deno.allowAll = readBool(value)
      of 9: deno.unstable = readBool(value)
      else: deno.location = some(readUri(value)))
  deno

const runtimeVariants = [@["nodejs", "node"], @["deno"], @["bun"]]
const targetVariants = [@["erlang", "erl"], @["javascript", "js"]]
  ## The name of each variant first (`rename_all = "lowercase"`), then its aliases.

proc readJavaScriptConfig(v: Value): JavaScriptConfig =
  var js = defaultPackageConfig().javascript
  discard readStruct(v, StructSpec(expecting: "struct JavaScriptConfig", fields: @[
    field("typescript_declarations", fkDefault), field("source_maps", fkDefault),
    field("runtime", fkDefault), field("deno", fkDefault)]), proc (i: int, value: Value) =
      case i
      of 0: js.typescriptDeclarations = readBool(value)
      of 1: js.sourceMaps = readBool(value)
      of 2: js.runtime = Runtime(unitEnum(value, runtimeVariants, variantNames(runtimeVariants)))
      else: js.deno = readDenoConfig(value))
  js

proc readPackageConfig*(v: Value): PackageConfig =
  ## The derived `Deserialize` of `PackageConfig`.
  var config = defaultPackageConfig()
  discard readStruct(v, StructSpec(expecting: "struct PackageConfig", fields: @[
    field("name"), field("version", fkDefault), field("gleam", fkDefault),
    field("licences", fkDefault, ["licenses"]), field("description", fkDefault),
    field("documentation", fkDefault, ["docs"]), field("dependencies", fkDefault),
    field("dev_dependencies", fkDefault, ["dev-dependencies"]), field("repository", fkDefault),
    field("links", fkDefault), field("erlang", fkDefault), field("javascript", fkDefault),
    field("target", fkDefault), field("internal_modules", fkDefault)]),
    proc (i: int, value: Value) =
      case i
      of 0: config.name = readPackageName(value)
      of 1: config.version = readVersion(value)
      of 2: config.gleamVersion = some(deserialiseGleamVersion(value))
      of 3:
        readSeq(value, item):
          config.licences.add readSpdxLicense(item)
      of 4: config.description = readStr(value)
      of 5: config.documentation = readDocs(value)
      of 6: config.dependencies = readMapWithPackageNameKeys(value, readRequirement)
      of 7: config.devDependencies = readMapWithPackageNameKeys(value, readRequirement)
      of 8: config.repository = some(readRepository(value))
      of 9:
        readSeq(value, item):
          config.links.add readLink(item)
      of 10: config.erlang = readErlangConfig(value)
      of 11: config.javascript = readJavaScriptConfig(value)
      of 12: config.target = Target(unitEnum(value, targetVariants, variantNames(targetVariants)))
      else:
        var globs: seq[Glob]
        readSeq(value, item):
          globs.add readGlob(item)
        config.internalModules = some(globs))
  config

proc parsePackageConfig*(input: string): FromStrResult[PackageConfig] =
  ## `toml::from_str::<PackageConfig>`
  fromStr(input, readPackageConfig)

# --- what the build asks of a config ------------------------------------------------

type DuplicateDependency* = object of CatchableError
  ## `Error::DuplicateDependency(name)`
  packageName*: string

proc allDirectDependencies*(self: PackageConfig): OrderedTable[string, Requirement] =
  ## All the dependencies listed in the configuration, both in `dependencies`
  ## and `dev_dependencies`. Raises `DuplicateDependency`.
  result = initOrderedTable[string, Requirement]()
  for name, requirement in self.dependencies:
    result[name] = requirement
  for name, requirement in self.devDependencies:
    if name in result:
      raise (ref DuplicateDependency)(msg: name, packageName: name)
    result[name] = requirement

proc dependenciesFor*(self: PackageConfig, mode: Mode): OrderedTable[string, Requirement] =
  case mode
  of mdDev, mdLsp: self.allDirectDependencies()
  of mdProd: self.dependencies

proc isInternalModule*(self: PackageConfig, module: string): bool =
  ## Whether the module is hidden in the docs: `internal_modules`, or
  ## `<package>/internal` and what is under it.
  if self.internalModules.isSome:
    for glob in self.internalModules.get:
      if glob.isMatch(module): return true
    false
  else:
    module == self.name & "/internal" or
      newGlob(self.name & "/internal/*").value.isMatch(module)

const CompilerVersion* = "1.19.2"
  ## `COMPILER_VERSION`: the version of the snapshot this port follows.

type IncompatibleCompilerVersion* = object
  ## The fields of `Error::IncompatibleCompilerVersion`, which the build wraps.
  package*: string
  requiredVersion*: string
  gleamVersion*: string

proc checkGleamCompatibility*(self: PackageConfig): Option[IncompatibleCompilerVersion] =
  ## `check_gleam_compatibility`: `none` when the compiler is in the package's
  ## `gleam` range. Pre-release and build metadata of the compiler are ignored.
  if self.gleamVersion.isSome:
    let range = self.gleamVersion.get.range.toPubgrub
    var compiler = Version.parse(CompilerVersion).value
    compiler.pre = @[]
    compiler.build = none(string)
    if not range.contains(compiler):
      return some(IncompatibleCompilerVersion(package: self.name,
        requiredVersion: $range, gleamVersion: CompilerVersion))
  none(IncompatibleCompilerVersion)

func tagForVersion*(self: PackageConfig, version: Version): string =
  var prefix = none(string)
  if self.repository.isSome:
    let r = self.repository.get
    prefix = case r.kind
      of rpCustom: none(string)
      of rpGitHub, rpGitLab, rpBitBucket, rpCodeberg, rpGitea, rpForgejo, rpSourceHut,
         rpTangled: r.vHosted.tagPrefix
  (if prefix.isSome: prefix.get else: "") & "v" & $version

func url*(self: Repository): string =
  ## `Repository::url`: the address of the repository's home page.
  case self.kind
  of rpGitHub: "https://github.com/" & self.vHosted.user & "/" & self.vHosted.repo
  of rpGitLab: "https://gitlab.com/" & self.vHosted.user & "/" & self.vHosted.repo
  of rpBitBucket: "https://bitbucket.com/" & self.vHosted.user & "/" & self.vHosted.repo
  of rpCodeberg: "https://codeberg.org/" & self.vHosted.user & "/" & self.vHosted.repo
  of rpSourceHut: "https://git.sr.ht/~" & self.vHosted.user & "/" & self.vHosted.repo
  of rpTangled: "https://tangled.org/" & self.vHosted.user & "/" & self.vHosted.repo
  of rpGitea, rpForgejo:
    ($self.vHosted.host).strip(leading = false, chars = {'/'}) & "/" & self.vHosted.user &
      "/" & self.vHosted.repo
  of rpCustom: self.vCustom.url

func path*(self: Repository): Option[string] =
  ## `Repository::path`: where the package is inside the repository.
  case self.kind
  of rpCustom: none(string)
  of rpGitHub, rpGitLab, rpBitBucket, rpCodeberg, rpGitea, rpForgejo, rpSourceHut,
     rpTangled: self.vHosted.path

# --- to JSON, as serde_json writes the Serialize impls ------------------------------

proc toJson(o: Option[string]): JsonNode = (if o.isSome: %o.get else: newJNull())

proc toJson(f: DenoFlag): JsonNode =
  case f.kind
  of dfAllowAll: %true
  of dfAllow: %f.vAllow

proc toJson(r: Repository): JsonNode =
  result = %*{"type": repositoryVariants[ord(r.kind)][0]}
  case r.kind
  of rpCustom:
    result["url"] = %r.vCustom.url
    result["tag_prefix"] = toJson(r.vCustom.tagPrefix)
  of rpGitHub, rpGitLab, rpBitBucket, rpCodeberg, rpGitea, rpForgejo, rpSourceHut, rpTangled:
    result["user"] = %r.vHosted.user
    result["repo"] = %r.vHosted.repo
    result["path"] = toJson(r.vHosted.path)
    result["tag_prefix"] = toJson(r.vHosted.tagPrefix)
    if r.kind in {rpGitea, rpForgejo}: result["host"] = %($r.vHosted.host)

proc toJson(deps: OrderedTable[string, Requirement]): JsonNode =
  ## `ordered_map`
  result = newJObject()
  var names: seq[string]
  for name in deps.keys: names.add name
  for name in names.sorted(): result[name] = deps[name].toJson

proc toJson*(c: PackageConfig): JsonNode =
  result = newJObject()
  result["name"] = %c.name
  result["version"] = %($c.version)
  result["gleam"] = (if c.gleamVersion.isSome: %($c.gleamVersion.get.range) else: newJNull())
  var licences = newJArray()
  for l in c.licences: licences.add %l.licence
  result["licences"] = licences
  result["description"] = %c.description
  var pages = newJArray()
  for p in c.documentation.pages: pages.add %*{"title": p.title, "path": p.path, "source": p.source}
  result["documentation"] = %*{"pages": pages}
  result["dependencies"] = toJson(c.dependencies)
  result["dev_dependencies"] = toJson(c.devDependencies)
  result["repository"] = (if c.repository.isSome: toJson(c.repository.get) else: newJNull())
  var links = newJArray()
  for l in c.links: links.add %*{"title": l.title, "href": $l.href}
  result["links"] = links
  result["erlang"] = %*{"application_start_module": toJson(c.erlang.applicationStartModule),
    "application_start_argument": toJson(c.erlang.applicationStartArgument),
    "extra_applications": c.erlang.extraApplications}
  let d = c.javascript.deno
  let deno = %*{"allow_env": toJson(d.allowEnv), "allow_sys": d.allowSys,
    "allow_hrtime": d.allowHrtime, "allow_net": toJson(d.allowNet), "allow_ffi": d.allowFfi,
    "allow_read": toJson(d.allowRead), "allow_run": toJson(d.allowRun),
    "allow_write": toJson(d.allowWrite), "allow_all": d.allowAll, "unstable": d.unstable,
    "location": (if d.location.isSome: %($d.location.get) else: newJNull())}
  result["javascript"] = %*{"typescript_declarations": c.javascript.typescriptDeclarations,
    "source_maps": c.javascript.sourceMaps,
    "runtime": runtimeVariants[ord(c.javascript.runtime)][0], "deno": deno}
  result["target"] = %targetVariants[ord(c.target)][0]
  if c.internalModules.isSome:
    var globs = newJArray()
    for g in c.internalModules.get: globs.add %g.glob
    result["internal_modules"] = globs
  else:
    result["internal_modules"] = newJNull()
