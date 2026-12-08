## port-part-of: hexpm/src/lib.rs
## (the types of a package and its releases, the repository side of the
## client: reading the signed registry and downloading tarballs, and of the
## API side the request for one release; publishing and accounts are not
## ported yet)
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The Gleam contributors
#
# Ported to Nim from the Gleam compiler, v1.19.2:
#   hexpm/src/lib.rs
# https://github.com/gleam-lang/gleam/blob/v1.19.2/hexpm/src/lib.rs
#
# `Release<Meta>` is used by the resolver as `Release<()>`, so the parameter
# is dropped: `Release<ReleaseMeta>` is `ReleaseWithMeta`. `HashMap<String, Dependency>` is a `Table`: the
# resolver never depends on its order (pubgrub sorts requirements by name,
# decision 0012).
#
# The `http` crate's request and response are two small objects here
# (`HttpRequest`, `HttpResponse`): upstream's functions only build requests
# and read responses, and the caller sends them. Signatures, digests and gzip
# are this repository's own (crypto/, flate.nim; decision 0018).

## What Hex says about a package: its releases, and what each one requires.
import std/[json, options, strutils, tables]
import hexpm/version
import hexpm/proto as protobuf
import crypto/[rsa, sha2]
import flate, base16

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

  AdvisorySeverity* = enum
    asNone, asLow, asMedium, asHigh, asCritical

  SecurityAdvisory* = object
    id*: string
      ## Advisory identifier (e.g. GHSA-xxxx-xxxx-xxxx or CVE-xxxx-xxxxx)
    summary*: string
      ## Short description of the advisory
    htmlUrl*: string
      ## OSV web URL for the advisory
    cvssRating*: Option[AdvisorySeverity]
      ## Severity of the advisory
    cvssScore*: Option[float32]
      ## CVSS score (0.0–10.0)
    apiUrl*: string
      ## OSV API URL for the advisory
    aliases*: seq[string]
      ## Other identifiers for the same vulnerability (e.g. a CVE id when the
      ## primary id is a GHSA id, or vice versa).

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
    securityAdvisories*: seq[SecurityAdvisory]
      ## Security advisories affecting this release of the package

  Package* = object
    name*: string
      ## Name of package
    repository*: string
      ## Name of repository
    releases*: seq[Release]
      ## All releases of the package
    advisories*: seq[SecurityAdvisory]
      ## All security advisories affecting any release of the package

func isRetired*(self: Release): bool =
  self.retirementStatus.isSome

func toStr*(self: RetirementReason): string =
  case self
  of rrOther: "other"
  of rrInvalid: "invalid"
  of rrSecurity: "security"
  of rrDeprecated: "deprecated"
  of rrRenamed: "renamed"

func toStr*(self: AdvisorySeverity): string =
  case self
  of asNone: "none"
  of asLow: "low"
  of asMedium: "medium"
  of asHigh: "high"
  of asCritical: "critical"

# --- Errors ---------------------------------------------------------------------

type
  ApiErrorKind* = enum
    aeJson, aeIo, aeRateLimited, aeInvalidCredentials, aeUnexpectedResponse,
    aeInvalidPackageNameFormat, aeIncorrectPayloadSignature, aeInvalidProtobuf,
    aeInvalidVersionFormat, aeNotFound, aeInvalidVersionRequirementFormat,
    aeIncorrectChecksum, aeForbidden, aeNotReplacing, aeLateModification,
    aeLateDeletion, aeOAuthTimeout, aeOAuthAccessDenied, aeExpiredToken,
    aeOAuthRefreshTokenRejected, aeIncorrectOneTimePassword

  ApiError* = object of CatchableError
    ## `ApiError`; `msg` is its `Display`.
    kind*: ApiErrorKind

proc apiError*(kind: ApiErrorKind, detail = ""): ref ApiError =
  let message = case kind
    of aeJson, aeIo, aeInvalidProtobuf: detail
    of aeRateLimited: "The rate limit for the Hex API has been exceeded"
    of aeInvalidCredentials: "Invalid authentication credentials"
    of aeUnexpectedResponse: "An unexpected response was sent by Hex: " & detail
    of aeInvalidPackageNameFormat: "The given package name " & detail & " is not valid"
    of aeIncorrectPayloadSignature: "The payload signature does not match the downloaded payload"
    of aeInvalidVersionFormat: "Unexpected version format " & detail
    of aeNotFound: "Resource was not found"
    of aeInvalidVersionRequirementFormat: "The version requirement format " & detail & " is not valid"
    of aeIncorrectChecksum: "The downloaded data did not have the expected checksum"
    of aeForbidden: "This account is not authorized for this action"
    of aeNotReplacing: "Must explicitly express your intention to replace the release"
    of aeLateModification: "Can only modify a release up to one hour after publication"
    of aeLateDeletion: "Can only delete a release up to one hour after publication"
    of aeOAuthTimeout: "The oauth request wasn't approved in time"
    of aeOAuthAccessDenied: "The oauth request was rejected"
    of aeExpiredToken: "The oauth token expired before the request was approved"
    of aeOAuthRefreshTokenRejected: "The oauth refresh token was expired, revoked, or already used"
    of aeIncorrectOneTimePassword: "The supplied one-time-password was not correct"
  (ref ApiError)(kind: kind, msg: message)

# --- Requests and responses ------------------------------------------------------

const userAgent* = "Gleam v1.19.2"

type
  HttpRequest* = object
    `method`*: string
    url*: string
    headers*: seq[(string, string)]
    body*: seq[byte]

  HttpResponse* = object
    status*: int
    headers*: seq[(string, string)]
    body*: seq[byte]

  Config* = object
    apiBase*: string         ## Defaults to https://hex.pm/api/
    repositoryBase*: string  ## Defaults to https://repo.hex.pm/

  CredentialsKind* = enum
    cOAuthAccessToken  ## Short lived credential from OAuth
    cApiKey            ## Long lived API key

  Credentials* = object
    kind*: CredentialsKind
    value*: string

func newConfig*(): Config =
  Config(apiBase: "https://hex.pm/api/", repositoryBase: "https://repo.hex.pm/")

func header*(response: HttpResponse, name: string): string =
  for (key, value) in response.headers:
    if cmpIgnoreCase(key, name) == 0: return value

func makeRequest(base, httpMethod, pathSuffix: string): HttpRequest =
  ## The base's scheme and host, its path with a `/` and the suffix after it;
  ## its query is dropped.
  var base = base
  let query = base.find('?')
  if query >= 0: base = base[0 ..< query]
  let schemeEnd = base.find("://")
  let pathStart = if schemeEnd >= 0: base.find('/', schemeEnd + 3) else: -1
  var url = if pathStart >= 0: base else: base & "/"
  if not url.endsWith('/'): url.add '/'
  url.add pathSuffix
  HttpRequest(`method`: httpMethod, url: url, headers: @[("user-agent", userAgent)])

func readCredentials(request: var HttpRequest, credentials: Option[Credentials]) =
  if credentials.isSome:
    let credentials = credentials.get
    case credentials.kind
    of cOAuthAccessToken: request.headers.add ("authorization", "Bearer " & credentials.value)
    of cApiKey: request.headers.add ("authorization", credentials.value)

func repositoryRequest(config: Config, httpMethod, pathSuffix: string,
                       credentials: Option[Credentials]): HttpRequest =
  result = makeRequest(config.repositoryBase, httpMethod, pathSuffix)
  result.readCredentials(credentials)

proc unauthorisedResponse(response: HttpResponse): ref ApiError =
  if response.header("www-authenticate").startsWith("Bearer realm=\"hex\", error=\"invalid_totp\""):
    return apiError(aeIncorrectOneTimePassword)
  apiError(aeInvalidCredentials)

func lossyUtf8(bytes: seq[byte]): string =
  ## `String::from_utf8_lossy`, for the ASCII and UTF-8 Hex sends; other bytes
  ## are kept as they are.
  result = newString(bytes.len)
  for i, b in bytes: result[i] = char(b)

const statusReasons = {
  100: "Continue", 101: "Switching Protocols", 200: "OK", 201: "Created", 202: "Accepted",
  204: "No Content", 301: "Moved Permanently", 302: "Found", 304: "Not Modified",
  307: "Temporary Redirect", 308: "Permanent Redirect", 400: "Bad Request",
  401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed",
  408: "Request Timeout", 409: "Conflict", 410: "Gone", 413: "Payload Too Large",
  415: "Unsupported Media Type", 422: "Unprocessable Entity", 429: "Too Many Requests",
  500: "Internal Server Error", 501: "Not Implemented", 502: "Bad Gateway",
  503: "Service Unavailable", 504: "Gateway Timeout"}

proc unexpectedResponse(status: int, body: seq[byte]): ref ApiError =
  ## `ApiError::UnexpectedResponse`, whose status prints as the `http`
  ## crate's `StatusCode` does: the number and its canonical reason.
  var shown = $status
  for (code, reason) in statusReasons:
    if code == status: shown.add " " & reason
  apiError(aeUnexpectedResponse, shown & ": " & lossyUtf8(body))

# --- The registry ------------------------------------------------------------------

proc decodeOrFail[T](decode: proc (data: seq[byte]): T {.nimcall.}, data: seq[byte]): T =
  try: decode(data)
  except DecodeError as error:
    raise apiError(aeInvalidProtobuf, "failed to decode Protobuf message: " & error.msg)

proc verifyPayload(signed: Signed, pemPublicKey: string): seq[byte] =
  ## > The signature is an (unencoded) RSA signature of the (unencoded)
  ## > SHA-512 digest of the payload.
  ##
  ## https://github.com/hexpm/specifications/blob/master/registry-v2.md#signing
  let key =
    try: rsaPublicKeyFromSpki(pemContents(pemPublicKey))
    except RsaError: raise apiError(aeIncorrectPayloadSignature)
  let signature = if signed.signature.isSome: signed.signature.get else: @[]
  if key.verifySha512(signed.payload, signature): signed.payload
  else: raise apiError(aeIncorrectPayloadSignature)

proc protoToRetirementStatus(status: Option[protobuf.RetirementStatus]): Option[RetirementStatus] =
  if status.isNone: return none(RetirementStatus)
  let stat = status.get
  # prost's `reason()` gives the default, RETIRED_OTHER, for an unknown number.
  let reason = if stat.reason in 0'i32 .. 4'i32: RetirementReason(stat.reason) else: rrOther
  some(RetirementStatus(message: stat.message.get(""), reason: reason))

proc protoToDependency(dependency: protobuf.Dependency): (string, Dependency) =
  let requirement = Range.new(dependency.requirement)
  if not requirement.isOk:
    raise apiError(aeInvalidVersionFormat, dependency.requirement)
  (dependency.package, Dependency(requirement: requirement.value,
    optional: dependency.optional.isSome, app: dependency.app,
    repository: dependency.repository))

proc protoToRelease(release: protobuf.Release, packageAdvisories: seq[SecurityAdvisory]): Release =
  var dependencies: Table[string, Dependency]
  for dependency in release.dependencies:
    let (name, value) = protoToDependency(dependency)
    dependencies[name] = value
  let version = Version.parse(release.version)
  doAssert version.isOk, "valid version format from Hex"
  var securityAdvisories: seq[SecurityAdvisory]
  for index in release.advisoryIndexes:
    securityAdvisories.add packageAdvisories[int(index)]
  Release(version: version.value, outerChecksum: release.outerChecksum.get(@[]),
    retirementStatus: protoToRetirementStatus(release.retired),
    requirements: dependencies, securityAdvisories: securityAdvisories)

proc protoToSecurityAdvisory(advisory: protobuf.SecurityAdvisory): SecurityAdvisory =
  # Upstream keeps `None` for a missing severity, and drops a number that is
  # not a severity.
  let rating =
    if advisory.severity.isSome and advisory.severity.get in 0'i32 .. 4'i32:
      some(AdvisorySeverity(advisory.severity.get))
    else: none(AdvisorySeverity)
  SecurityAdvisory(id: advisory.id, summary: advisory.summary, htmlUrl: advisory.htmlUrl,
    cvssRating: rating, cvssScore: advisory.cvssScore, apiUrl: advisory.apiUrl,
    aliases: advisory.aliases)

proc repositoryV2PackageParseBody*(protobufBytes: seq[byte], publicKey: string): Package =
  ## Parse a signed binary message containing the information for a package
  ## in the repository.
  let signed = decodeOrFail(decodeSigned, protobufBytes)
  let payload = verifyPayload(signed, publicKey)
  let package = decodeOrFail(decodePackage, payload)
  var advisories: seq[SecurityAdvisory]
  for advisory in package.advisories: advisories.add protoToSecurityAdvisory(advisory)
  var releases: seq[Release]
  for release in package.releases: releases.add protoToRelease(release, advisories)
  Package(name: package.name, repository: package.repository, advisories: advisories,
          releases: releases)

proc repositoryV2GetVersionsBody*(protobufBytes: seq[byte], publicKey: string): Table[string, seq[Version]] =
  ## Parse a signed binary message containing all of the packages on the
  ## package registry.
  let signed = decodeOrFail(decodeSigned, protobufBytes)
  let payload = verifyPayload(signed, publicKey)
  for package in decodeOrFail(decodeVersions, payload).packages:
    var versions: seq[Version]
    for version in package.versions:
      let parsed = Version.parse(version)
      if not parsed.isOk: raise apiError(aeInvalidVersionFormat, version)
      versions.add parsed.value
    result[package.name] = versions

proc gunzipBody(body: seq[byte]): seq[byte] =
  try: gunzip(body)
  except FlateError as error: raise apiError(aeIo, error.msg)

func repositoryV2GetVersionsRequest*(credentials: Option[Credentials], config: Config): HttpRequest =
  ## Create a request that gets the names and versions of all of the packages
  ## on the package registry.
  result = config.repositoryRequest("GET", "versions", credentials)
  result.headers.add ("accept", "application/json")

proc repositoryV2GetVersionsResponse*(response: HttpResponse, publicKey: string): Table[string, seq[Version]] =
  if response.status != 200: raise unexpectedResponse(response.status, response.body)
  repositoryV2GetVersionsBody(gunzipBody(response.body), publicKey)

func repositoryV2GetPackageRequest*(name: string, credentials: Option[Credentials], config: Config): HttpRequest =
  ## Create a request to get the information for a package in the repository.
  ##
  ## https://github.com/hexpm/specifications/blob/main/registry-v2.md
  result = config.repositoryRequest("GET", "packages/" & name, credentials)
  result.headers.add ("accept", "application/json")

proc repositoryV2GetPackageResponse*(response: HttpResponse, publicKey: string): Package =
  ## Parse a response to get the information for a package in the repository.
  case response.status
  of 200: discard
  of 429: raise apiError(aeRateLimited)
  of 401: raise unauthorisedResponse(response)
  of 403, 404: raise apiError(aeNotFound)
  else: raise unexpectedResponse(response.status, response.body)
  repositoryV2PackageParseBody(gunzipBody(response.body), publicKey)

func repositoryGetPackageTarballRequest*(name, version: string, credentials: Option[Credentials],
                                         config: Config): HttpRequest =
  ## Create a request to download a version of a package as a tarball
  result = config.repositoryRequest("GET", "tarballs/" & name & "-" & version & ".tar", credentials)
  result.headers.add ("accept", "application/x-tar")

proc readAndCheckBody(body: seq[byte], checksum: seq[byte]): seq[byte] =
  ## Read a body and ensure it has the given sha256 digest.
  if @(sha256(body)) == checksum: body
  else: raise apiError(aeIncorrectChecksum)

proc repositoryGetPackageTarballResponse*(response: HttpResponse, checksum: seq[byte]): seq[byte] =
  ## Parse a response to download a version of a package as a tarball
  case response.status
  of 200: discard
  of 429: raise apiError(aeRateLimited)
  of 401: raise unauthorisedResponse(response)
  of 403, 404: raise apiError(aeNotFound)
  else: raise unexpectedResponse(response.status, response.body)
  readAndCheckBody(response.body, checksum)

# --- The API: one release -----------------------------------------------------------
#
# serde_json reads the body upstream; here std/json, and a few procs that
# raise `ApiError::Json` with serde's message for the shapes Hex could send
# wrong. serde_json adds where in the text the problem is (`at line 1
# column 42`); std/json's tree does not know, so the message stops before
# (docs/divergences.md).

type
  ReleaseMeta* = object
    app*: string
    buildTools*: seq[string]

  ReleaseWithMeta* = object
    ## `Release<ReleaseMeta>`
    release*: Release
    meta*: ReleaseMeta

proc jsonError(message: string): ref ApiError = apiError(aeJson, message)

proc jsonKind(node: JsonNode): string =
  ## serde's `Unexpected`, as `invalid type: ...` names it
  case node.kind
  of JNull: "null"
  of JBool: "boolean `" & $node.getBool & "`"
  of JInt: "integer `" & $node.getBiggestInt & "`"
  of JFloat: "floating point `" & $node.getFloat & "`"
  of JString: "string " & escapeJson(node.getStr)
  of JArray: "sequence"
  of JObject: "map"

proc expect(node: JsonNode, kind: JsonNodeKind, expecting: string) =
  if node.kind != kind:
    raise jsonError("invalid type: " & jsonKind(node) & ", expected " & expecting)

proc field(node: JsonNode, name: string): JsonNode =
  if not node.hasKey(name): raise jsonError("missing field `" & name & "`")
  node[name]

proc jsonStr(node: JsonNode): string =
  node.expect(JString, "a string")
  node.getStr

proc jsonOptionalStr(node: JsonNode, name: string): Option[string] =
  ## A field of type `Option<String>`: missing or null is `None`.
  if not node.hasKey(name) or node[name].kind == JNull: none(string)
  else: some(jsonStr(node[name]))

proc isPackageName(name: string): bool =
  ## `^[a-z][a-z0-9_]*$`
  if name.len == 0 or name[0] notin {'a' .. 'z'}: return false
  for c in name:
    if c notin {'a' .. 'z', '0' .. '9', '_'}: return false
  true

proc jsonDependency(node: JsonNode): Dependency =
  node.expect(JObject, "struct Dependency")
  let range = Range.new(jsonStr(node.field("requirement")))
  if not range.isOk: raise jsonError($range.error)
  let optional = node.field("optional")
  optional.expect(JBool, "a boolean")
  # `deserialize_with`: the field must be there, null or a valid name
  let app = node.field("app")
  var appName = none(string)
  if app.kind != JNull:
    let name = jsonStr(app)
    if not isPackageName(name): raise jsonError("not a valid package name")
    appName = some(name)
  Dependency(requirement: range.value, optional: optional.getBool, app: appName,
             repository: jsonOptionalStr(node, "repository"))

proc jsonRetirementStatus(node: JsonNode): RetirementStatus =
  node.expect(JObject, "struct RetirementStatus")
  let reason = case jsonStr(node.field("reason"))
    of "other": rrOther
    of "invalid": rrInvalid
    of "security": rrSecurity
    of "deprecated": rrDeprecated
    of "renamed": rrRenamed
    else: raise jsonError("unknown retirement reason type")
  RetirementStatus(reason: reason, message: jsonStr(node.field("message")))

proc jsonSecurityAdvisory(node: JsonNode): SecurityAdvisory =
  node.expect(JObject, "struct SecurityAdvisory")
  result.id = jsonStr(node.field("id"))
  result.summary = jsonStr(node.field("summary"))
  result.htmlUrl = jsonStr(node.field("html_url"))
  let rating = jsonOptionalStr(node, "cvss_rating")
  if rating.isSome:
    result.cvssRating = some(case rating.get
      of "none": asNone
      of "low": asLow
      of "medium": asMedium
      of "high": asHigh
      of "critical": asCritical
      else: raise jsonError("unknown advisory severity type"))
  if node.hasKey("cvss_score") and node["cvss_score"].kind != JNull:
    let score = node["cvss_score"]
    if score.kind notin {JInt, JFloat}:
      raise jsonError("invalid type: " & jsonKind(score) & ", expected f32")
    result.cvssScore = some(float32(score.getFloat))
  result.apiUrl = jsonStr(node.field("api_url"))
  let aliases = node.field("aliases")
  aliases.expect(JArray, "a sequence")
  for alias in aliases: result.aliases.add jsonStr(alias)

proc jsonReleaseMeta(node: JsonNode): ReleaseMeta =
  node.expect(JObject, "struct ReleaseMeta")
  result.app = jsonStr(node.field("app"))
  if not isPackageName(result.app): raise jsonError("not a valid package name")
  let tools = node.field("build_tools")
  tools.expect(JArray, "a sequence")
  for tool in tools: result.buildTools.add jsonStr(tool)

proc parseReleaseWithMeta*(body: string): ReleaseWithMeta =
  ## `serde_json::from_slice::<Release<ReleaseMeta>>`
  let node =
    try: parseJson(body)
    except JsonParsingError as error: raise jsonError(error.msg)
  node.expect(JObject, "struct Release")
  let version = Version.parse(jsonStr(node.field("version")))
  if not version.isOk: raise jsonError($version.error)
  var release = Release(version: version.value)
  let requirements = node.field("requirements")
  requirements.expect(JObject, "a map")
  for name, dependency in requirements:
    release.requirements[name] = jsonDependency(dependency)
  if node.hasKey("retirement_status") and node["retirement_status"].kind != JNull:
    release.retirementStatus = some(jsonRetirementStatus(node["retirement_status"]))
  # `#[serde(alias = "checksum")]`
  let checksumKey = if node.hasKey("checksum") and not node.hasKey("outer_checksum"): "checksum"
                    else: "outer_checksum"
  var error = ""
  release.outerChecksum = base16Decode(jsonStr(node.field(checksumKey)), error)
  if error.len > 0: raise jsonError(error)
  if node.hasKey("security_advisories"):
    let advisories = node["security_advisories"]
    advisories.expect(JArray, "a sequence")
    for advisory in advisories: release.securityAdvisories.add jsonSecurityAdvisory(advisory)
  ReleaseWithMeta(release: release, meta: jsonReleaseMeta(node.field("meta")))

func apiRequest(config: Config, httpMethod, pathSuffix: string): HttpRequest =
  result = makeRequest(config.apiBase, httpMethod, pathSuffix)
  result.headers.add ("content-type", "application/json")
  result.headers.add ("accept", "application/json")

func apiGetPackageReleaseRequest*(name, version: string, credentials: Option[Credentials],
                                  config: Config): HttpRequest =
  ## Create a request to get the information for a package release.
  result = config.apiRequest("GET", "packages/" & name & "/releases/" & version)
  result.readCredentials(credentials)
  result.headers.add ("accept", "application/json")

proc apiGetPackageReleaseResponse*(response: HttpResponse): ReleaseWithMeta =
  ## Parse a response to get the information for a package release.
  case response.status
  of 200: discard
  of 404: raise apiError(aeNotFound)
  of 429: raise apiError(aeRateLimited)
  of 401: raise unauthorisedResponse(response)
  of 403: raise apiError(aeForbidden)
  else: raise unexpectedResponse(response.status, response.body)
  parseReleaseWithMeta(lossyUtf8(response.body))
