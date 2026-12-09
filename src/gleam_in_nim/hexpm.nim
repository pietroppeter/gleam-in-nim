## port-of: hexpm/src/lib.rs
## port-status: verified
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
import std/[algorithm, json, monotimes, options, strutils, tables, times, unicode]
import hexpm/version
import hexpm/proto as protobuf
import crypto/[rsa, sha2]
import flate, base16, perl_word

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

type UriPanic* = object of Defect
  ## The panic of `make_request` upstream (`.expect("api_uri path")`) when a
  ## name in the path holds a character a URI cannot: a space, a control
  ## character, `<`, `>`, a backquote... `msg` is the panic's message.

func checkedPath(path: string): string =
  ## `PathAndQuery::try_from` of http 1.5: the characters a path and a query
  ## may hold, `?` starting the query and `#` cutting off the rest (a
  ## fragment, dropped). Panics as upstream's `.expect` does otherwise.
  const
    pathChars = {'!', '$' .. ';', '=', '@' .. '_', 'a' .. 'z', '|', '~', '"', '{', '}', '\x80' .. '\xff'}
    queryChars = {'!', '$' .. ';', '=', '?' .. '~', '\x80' .. '\xff'}
  if path.len > 65534:
    raise newException(UriPanic, "api_uri path: InvalidUri(TooLong)")
  var inQuery = false
  for i, c in path:
    if c == '#': return path[0 ..< i]
    if not inQuery and c == '?':
      inQuery = true
      continue
    if c notin (if inQuery: queryChars else: pathChars):
      raise newException(UriPanic, "api_uri path: InvalidUri(InvalidUriChar)")
  path

func makeRequest(base, httpMethod, pathSuffix: string): HttpRequest =
  ## The base's scheme and host, its path with a `/` and the suffix after it;
  ## its query is dropped.
  var base = base
  let query = base.find('?')
  if query >= 0: base = base[0 ..< query]
  let schemeEnd = base.find("://")
  let pathStart = if schemeEnd >= 0: base.find('/', schemeEnd + 3) else: -1
  var origin, path: string
  if pathStart >= 0:
    origin = base[0 ..< pathStart]
    path = base[pathStart .. ^1]
  else:
    origin = base
    path = "/"
  if not path.endsWith('/'): path.add '/'
  path.add pathSuffix
  HttpRequest(`method`: httpMethod, url: origin & checkedPath(path),
              headers: @[("user-agent", userAgent)])

func appendHeader*(request: var HttpRequest, name, value: string) =
  ## `HeaderMap::append`: a second value of a header goes after the values it
  ## already has, where the first one is, as the map iterates them.
  var at = -1
  for i, (key, _) in request.headers:
    if key == name: at = i
  if at < 0: request.headers.add (name, value)
  else: request.headers.insert((name, value), at + 1)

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

func lossyUtf8*(bytes: openArray[byte]): string =
  ## `String::from_utf8_lossy`: each maximal invalid part of a UTF-8 sequence
  ## (as `Utf8Chunks` finds them) becomes one U+FFFD.
  const replacement = "\xEF\xBF\xBD"
  var i = 0
  while i < bytes.len:
    let b = bytes[i]
    if b < 0x80:
      result.add char(b)
      inc i
      continue
    var need = 0
    var lo, hi = 0x80'u8
    hi = 0xBF
    case b
    of 0xC2 .. 0xDF: need = 1
    of 0xE0: (need, lo) = (2, 0xA0'u8)
    of 0xE1 .. 0xEC, 0xEE .. 0xEF: need = 2
    of 0xED: (need, hi) = (2, 0x9F'u8)
    of 0xF0: (need, lo) = (3, 0x90'u8)
    of 0xF1 .. 0xF3: need = 3
    of 0xF4: (need, hi) = (3, 0x8F'u8)
    else: need = 0
    if need == 0:
      result.add replacement
      inc i
      continue
    var j = i + 1
    var ok = true
    for k in 0 ..< need:
      let (low, high) = if k == 0: (lo, hi) else: (0x80'u8, 0xBF'u8)
      if j >= bytes.len or bytes[j] < low or bytes[j] > high:
        ok = false
        break
      inc j
    if ok:
      for k in i ..< j: result.add char(bytes[k])
    else:
      result.add replacement
    i = j

const statusReasons = {
  100: "Continue", 101: "Switching Protocols", 102: "Processing", 103: "Early Hints",
  200: "OK", 201: "Created", 202: "Accepted", 203: "Non Authoritative Information",
  204: "No Content", 205: "Reset Content", 206: "Partial Content", 207: "Multi-Status",
  208: "Already Reported", 226: "IM Used", 300: "Multiple Choices", 301: "Moved Permanently",
  302: "Found", 303: "See Other", 304: "Not Modified", 305: "Use Proxy",
  307: "Temporary Redirect", 308: "Permanent Redirect", 400: "Bad Request",
  401: "Unauthorized", 402: "Payment Required", 403: "Forbidden", 404: "Not Found",
  405: "Method Not Allowed", 406: "Not Acceptable", 407: "Proxy Authentication Required",
  408: "Request Timeout", 409: "Conflict", 410: "Gone", 411: "Length Required",
  412: "Precondition Failed", 413: "Payload Too Large", 414: "URI Too Long",
  415: "Unsupported Media Type", 416: "Range Not Satisfiable", 417: "Expectation Failed",
  418: "I'm a teapot", 421: "Misdirected Request", 422: "Unprocessable Entity", 423: "Locked",
  424: "Failed Dependency", 425: "Too Early", 426: "Upgrade Required",
  428: "Precondition Required", 429: "Too Many Requests",
  431: "Request Header Fields Too Large", 451: "Unavailable For Legal Reasons",
  500: "Internal Server Error", 501: "Not Implemented", 502: "Bad Gateway",
  503: "Service Unavailable", 504: "Gateway Timeout", 505: "HTTP Version Not Supported",
  506: "Variant Also Negotiates", 507: "Insufficient Storage", 508: "Loop Detected",
  510: "Not Extended", 511: "Network Authentication Required"}
  ## `StatusCode::canonical_reason` of http 1.5.

func statusDisplay*(status: int): string =
  ## A status as the `http` crate's `StatusCode` prints it: the number and
  ## its canonical reason.
  var reason = "<unknown status code>"
  for (code, phrase) in statusReasons:
    if code == status: reason = phrase
  $status & " " & reason

proc unexpectedResponse(status: int, body: seq[byte]): ref ApiError =
  ## `ApiError::UnexpectedResponse`.
  apiError(aeUnexpectedResponse, statusDisplay(status) & ": " & lossyUtf8(body))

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
  result.appendHeader("accept", "application/json")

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

# --- The API: accounts, publishing, owners, OAuth ---------------------------------
#
# The requests for writing: each takes `WriteActionCredentials`, and its body
# is what `serde_json::json!(...).to_string()` writes. Without serde_json's
# `preserve_order` feature (not on in Gleam's Cargo.lock), an object is a
# `BTreeMap`: its keys come out sorted.

type
  WriteActionCredentialsKind* = enum
    wcOAuthAccessToken  ## Short lived credential from OAuth; needs a one-time password
    wcApiKey            ## Long lived API key

  WriteActionCredentials* = object
    case kind*: WriteActionCredentialsKind
    of wcOAuthAccessToken:
      accessToken*, oneTimePassword*: string
    of wcApiKey:
      apiKey*: string

  OwnerLevel* = enum
    olMaintainer  ## Has every package permission EXCEPT the ability to change who owns the package
    olFull        ## Has every package permission including the ability to change who owns the package

  JsonField = (string, Option[string])
    ## A key and a string value (`None` is `null`) of a `json!` object.

func serdeJsonString(s: string): string =
  ## A string as serde_json writes it: `"` and `\` escaped, the control
  ## characters as `\n`, `\t`... or `\u00XX`, everything else as it is.
  result = "\""
  for c in s:
    case c
    of '"': result.add "\\\""
    of '\\': result.add "\\\\"
    of '\b': result.add "\\b"
    of '\f': result.add "\\f"
    of '\n': result.add "\\n"
    of '\r': result.add "\\r"
    of '\t': result.add "\\t"
    of '\0' .. '\7', '\11', '\14' .. '\31', '\127':
      if c == '\127': result.add c
      else: result.add "\\u00" & toHex(ord(c), 2).toLowerAscii
    else: result.add c
  result.add '"'

func jsonObject(fields: openArray[JsonField], extra: openArray[(string, string)] = []): seq[byte] =
  ## `json!({...}).to_string()`: the keys sorted; `extra` are values written
  ## as they are (booleans).
  var all: seq[(string, string)]
  for (key, value) in fields:
    all.add (key, if value.isSome: serdeJsonString(value.get) else: "null")
  for (key, raw) in extra: all.add (key, raw)
  all.sort(proc (a, b: (string, string)): int = cmp(a[0], b[0]))
  var text = "{"
  for i, (key, value) in all:
    if i > 0: text.add ','
    text.add serdeJsonString(key) & ":" & value
  text.add '}'
  @(text.toOpenArrayByte(0, text.high))

func setHeader(request: var HttpRequest, name, value: string) =
  ## `HeaderMap::insert`: replaces every value of the header, keeping its place.
  var at = -1
  var kept: seq[(string, string)]
  for (key, old) in request.headers:
    if key == name:
      if at < 0:
        at = kept.len
        kept.add (key, value)
    else: kept.add (key, old)
  if at < 0: kept.add (name, value)
  request.headers = kept

func writeCredentials(request: var HttpRequest, credentials: WriteActionCredentials) =
  case credentials.kind
  of wcOAuthAccessToken:
    request.headers.add ("authorization", "Bearer " & credentials.accessToken)
    request.headers.add ("x-hex-otp", credentials.oneTimePassword)
  of wcApiKey:
    request.headers.add ("authorization", credentials.apiKey)

func writeRequest(config: Config, httpMethod, path: string,
                  credentials: WriteActionCredentials, body: seq[byte] = @[]): HttpRequest =
  result = config.apiRequest(httpMethod, path)
  result.writeCredentials(credentials)
  result.body = body

proc validatePackageAndVersion(package, version: string) =
  ## `^[a-z]\w*$` for the package, `^[a-zA-Z-0-9\._-]+$` for the version.
  var ok = package.len > 0 and package[0] in {'a' .. 'z'} and package.validateUtf8 == -1
  if ok:
    for r in package.runes:
      if not isPerlWord(r):
        ok = false
        break
  if not ok: raise apiError(aeInvalidPackageNameFormat, package)
  if version.len == 0: raise apiError(aeInvalidVersionFormat, version)
  for c in version:
    if c notin {'a' .. 'z', 'A' .. 'Z', '-', '0' .. '9', '.', '_'}:
      raise apiError(aeInvalidVersionFormat, version)

proc commonErrors(response: HttpResponse) {.noreturn.} =
  ## The answers every write request reads the same way, once its own
  ## successes are handled.
  case response.status
  of 404: raise apiError(aeNotFound)
  of 429: raise apiError(aeRateLimited)
  of 401: raise unauthorisedResponse(response)
  of 403: raise apiError(aeForbidden)
  else: raise unexpectedResponse(response.status, response.body)

proc limitedErrors(response: HttpResponse) {.noreturn.} =
  ## The same for the requests that do not single out 404 and 403.
  case response.status
  of 429: raise apiError(aeRateLimited)
  of 401: raise unauthorisedResponse(response)
  else: raise unexpectedResponse(response.status, response.body)

func apiRemoveApiKeyRequest*(nameOfKeyToDelete: string, credentials: WriteActionCredentials,
                             config: Config): HttpRequest =
  ## Create a request that deletes an Hex API key.
  config.writeRequest("DELETE", "keys/" & nameOfKeyToDelete, credentials)

proc apiRemoveApiKeyResponse*(response: HttpResponse) =
  ## Parses a request that deleted a Hex API key. A key already removed (404) is fine.
  if response.status in [204, 200, 404]: return
  limitedErrors(response)

func apiRetireReleaseRequest*(package, version: string, reason: RetirementReason,
                              message: Option[string], credentials: WriteActionCredentials,
                              config: Config): HttpRequest =
  ## Retire an existing package release from Hex.
  let body = jsonObject([("reason", some(reason.toStr)), ("message", message)])
  config.writeRequest("POST", "packages/" & package & "/releases/" & version & "/retire",
                      credentials, body)

proc apiRetireReleaseResponse*(response: HttpResponse) =
  if response.status in [204, 200]: return
  limitedErrors(response)

func apiUnretireReleaseRequest*(package, version: string, credentials: WriteActionCredentials,
                                config: Config): HttpRequest =
  ## Un-retire an existing retired package release from Hex.
  config.writeRequest("DELETE", "packages/" & package & "/releases/" & version & "/retire",
                      credentials)

proc apiUnretireReleaseResponse*(response: HttpResponse) =
  if response.status in [204, 200]: return
  limitedErrors(response)

proc apiRemoveDocsRequest*(packageName, version: string, credentials: WriteActionCredentials,
                           config: Config): HttpRequest =
  validatePackageAndVersion(packageName, version)
  config.writeRequest("DELETE", "packages/" & packageName & "/releases/" & version & "/docs",
                      credentials)

proc apiRemoveDocsResponse*(response: HttpResponse) =
  if response.status == 204: return
  commonErrors(response)

proc apiPublishDocsRequest*(packageName, version: string, gzippedTarball: seq[byte],
                            credentials: WriteActionCredentials, config: Config): HttpRequest =
  validatePackageAndVersion(packageName, version)
  result = config.writeRequest("POST", "packages/" & packageName & "/releases/" & version &
                               "/docs", credentials, gzippedTarball)
  result.setHeader("content-encoding", "x-gzip")
  result.setHeader("content-type", "application/x-tar")

proc apiPublishDocsResponse*(response: HttpResponse) =
  if response.status == 201: return
  commonErrors(response)

func apiPublishPackageRequest*(releaseTarball: seq[byte], credentials: WriteActionCredentials,
                               config: Config, replace: bool): HttpRequest =
  result = config.writeRequest("POST", "publish?replace=" & $replace, credentials,
                               releaseTarball)
  result.setHeader("content-type", "application/x-tar")

proc apiPublishPackageResponse*(response: HttpResponse) =
  if response.status in [200, 201]: return
  if response.status == 422:
    let body = lossyUtf8(response.body)
    if "--replace" in body: raise apiError(aeNotReplacing)
    if "can only modify a release up to one hour after publication" in body:
      raise apiError(aeLateModification)
    raise unexpectedResponse(422, response.body)
  commonErrors(response)

proc apiRevertReleaseRequest*(packageName, version: string, credentials: WriteActionCredentials,
                              config: Config): HttpRequest =
  validatePackageAndVersion(packageName, version)
  config.writeRequest("DELETE", "packages/" & packageName & "/releases/" & version, credentials)

proc apiRevertReleaseResponse*(response: HttpResponse) =
  if response.status == 204: return
  if response.status == 422 and
      "can only delete a release up to one hour after publication" in lossyUtf8(response.body):
    raise apiError(aeLateDeletion)
  commonErrors(response)

func ownerLevelToJsonString(level: OwnerLevel): string =
  case level
  of olMaintainer: "maintainer"
  of olFull: "full"

func apiAddOwnerRequest*(packageName, owner: string, level: OwnerLevel,
                         credentials: WriteActionCredentials, config: Config): HttpRequest =
  let body = jsonObject([("level", some(ownerLevelToJsonString(level)))],
                        [("transfer", "false")])
  config.writeRequest("PUT", "packages/" & packageName & "/owners/" & owner, credentials, body)

proc apiAddOwnerResponse*(response: HttpResponse) =
  if response.status == 204: return
  commonErrors(response)

func apiTransferOwnerRequest*(packageName, owner: string, credentials: WriteActionCredentials,
                              config: Config): HttpRequest =
  let body = jsonObject([("level", some(ownerLevelToJsonString(olFull)))],
                        [("transfer", "true")])
  config.writeRequest("PUT", "packages/" & packageName & "/owners/" & owner, credentials, body)

proc apiTransferOwnerResponse*(response: HttpResponse) =
  if response.status == 204: return
  commonErrors(response)

func apiRemoveOwnerRequest*(packageName, owner: string, credentials: WriteActionCredentials,
                            config: Config): HttpRequest =
  config.writeRequest("DELETE", "packages/" & packageName & "/owners/" & owner, credentials)

proc apiRemoveOwnerResponse*(response: HttpResponse) =
  if response.status == 204: return
  commonErrors(response)

# --- OAuth ---------------------------------------------------------------------------

type
  OAuthDeviceAuthorisation* = object
    userCode*: string
      ## Show this code to the user for them to match against the one in the Hex UI.
    verificationUri*: string
      ## Send the user to this URI after showing them the code.
    clientId: string
    deviceCode: string
    pollIntervalSeconds*: int
    startTime: MonoTime

  OAuthTokens* = object
    accessToken*, refreshToken*: string

  PollStepKind* = enum
    psDone, psSleepThenPollAgain

  PollStep* = object
    case kind*: PollStepKind
    of psDone: tokens*: OAuthTokens
    of psSleepThenPollAgain: seconds*: int

  Me* = object
    username*: string

func asCredentials*(self: OAuthTokens): Credentials =
  Credentials(kind: cOAuthAccessToken, value: self.accessToken)

proc parseJsonBody(body: seq[byte]): JsonNode =
  try: parseJson(lossyUtf8(body))
  except JsonParsingError as error: raise jsonError(error.msg)

func oauthDeviceAuthorisationRequest*(hexOauthClientId, clientName: string,
                                      config: Config): HttpRequest =
  ## Create a device authorisation, kicking off the Hex oauth flow.
  result = config.apiRequest("POST", "oauth/device_authorization")
  result.body = jsonObject([("client_id", some(hexOauthClientId)), ("scope", some("api:write")),
                            ("name", some(clientName))])

proc oauthDeviceAuthorisationResponse*(hexOauthClientId: string,
                                       response: HttpResponse): OAuthDeviceAuthorisation =
  ## Parse the response of creating a device authorisation.
  case response.status
  of 200: discard
  of 429: raise apiError(aeRateLimited)
  else: raise unexpectedResponse(response.status, response.body)
  let node = parseJsonBody(response.body)
  node.expect(JObject, "struct DeviceAuthorisationResponseBody")
  var interval = 5
  if node.hasKey("interval"):
    let value = node["interval"]
    if value.kind != JInt or value.getBiggestInt < 0:
      raise jsonError("invalid type: " & jsonKind(value) & ", expected u64")
    interval = int(value.getBiggestInt)
  let deviceCode = jsonStr(node.field("device_code"))
  let userCode = jsonStr(node.field("user_code"))
  let verificationUri = jsonStr(node.field("verification_uri"))
  let complete = jsonOptionalStr(node, "verification_uri_complete")
  OAuthDeviceAuthorisation(userCode: userCode, deviceCode: deviceCode,
    startTime: getMonoTime(), clientId: hexOauthClientId, pollIntervalSeconds: interval,
    verificationUri: complete.get(verificationUri))

func pollTokenRequest*(self: OAuthDeviceAuthorisation, config: Config): HttpRequest =
  result = config.apiRequest("POST", "oauth/token")
  result.body = jsonObject([("grant_type", some("urn:ietf:params:oauth:grant-type:device_code")),
                            ("client_id", some(self.clientId)),
                            ("device_code", some(self.deviceCode))])

proc pollTokenResponse*(self: var OAuthDeviceAuthorisation, response: HttpResponse): PollStep =
  if getMonoTime() - self.startTime > initDuration(minutes = 10):
    raise apiError(aeOAuthTimeout)
  if response.status notin [200, 400, 403]:
    raise unexpectedResponse(response.status, response.body)
  let node = parseJsonBody(response.body)
  # `#[serde(untagged)]`: the first variant that fits, `Success` then `Fail`
  if node.kind == JObject and node.hasKey("access_token") and node.hasKey("refresh_token") and
      node["access_token"].kind == JString and node["refresh_token"].kind == JString:
    return PollStep(kind: psDone, tokens: OAuthTokens(
      accessToken: node["access_token"].getStr, refreshToken: node["refresh_token"].getStr))
  let error = if node.kind == JObject and node.hasKey("error") and node["error"].kind == JString:
                node["error"].getStr else: ""
  case error
  of "authorization_pending":
    PollStep(kind: psSleepThenPollAgain, seconds: self.pollIntervalSeconds)
  of "slow_down":
    self.pollIntervalSeconds = min(self.pollIntervalSeconds * 2, 30)
    PollStep(kind: psSleepThenPollAgain, seconds: self.pollIntervalSeconds)
  of "access_denied": raise apiError(aeOAuthAccessDenied)
  of "expired_token": raise apiError(aeExpiredToken)
  else: raise jsonError("data did not match any variant of untagged enum PollResponseBody")

func oauthRefreshTokenRequest*(hexOauthClientId, refreshToken: string,
                               config: Config): HttpRequest =
  ## Use a refresh token to get an access token for the API.
  result = config.apiRequest("POST", "oauth/token")
  result.body = jsonObject([("grant_type", some("refresh_token")),
                            ("client_id", some(hexOauthClientId)),
                            ("refresh_token", some(refreshToken))])

proc oauthTokens*(node: JsonNode): OAuthTokens =
  ## `OAuthTokens` deserialised.
  node.expect(JObject, "struct OAuthTokens")
  OAuthTokens(accessToken: jsonStr(node.field("access_token")),
              refreshToken: jsonStr(node.field("refresh_token")))

func toJson*(tokens: OAuthTokens): string =
  ## `serde_json::to_string(&tokens)`: the fields in their order.
  "{\"access_token\":" & serdeJsonString(tokens.accessToken) & ",\"refresh_token\":" &
    serdeJsonString(tokens.refreshToken) & "}"

proc oauthRefreshTokenResponse*(response: HttpResponse): OAuthTokens =
  case response.status
  of 200: discard
  of 429: raise apiError(aeRateLimited)
  of 400: raise apiError(aeOAuthRefreshTokenRejected)
  else: raise unexpectedResponse(response.status, response.body)
  oauthTokens(parseJsonBody(response.body))

func getMeRequest*(credentials: Credentials, config: Config): HttpRequest =
  ## Get information about the currently authenticated user.
  result = config.apiRequest("GET", "users/me")
  result.readCredentials(some(credentials))

proc getMeResponse*(response: HttpResponse): Me =
  if response.status != 200: raise unexpectedResponse(response.status, response.body)
  let node = parseJsonBody(response.body)
  node.expect(JObject, "struct Me")
  Me(username: jsonStr(node.field("username")))

func revokeOauthTokenByHashRequest*(refreshTokenHash: string,
                                    credentials: WriteActionCredentials,
                                    config: Config): HttpRequest =
  ## Create a request to revoke an OAuth token.
  result = config.writeRequest("POST", "oauth/revoke_by_hash", credentials,
                               jsonObject([("token_hash", some(refreshTokenHash))]))
  result.appendHeader("accept", "application/json")

proc revokeOauthTokenByHashResponse*(response: HttpResponse) =
  if response.status != 200: raise unexpectedResponse(response.status, response.body)
