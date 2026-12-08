## port-part-of: compiler-core/src/hex.rs
## port-status: draft
# SPDX-License-Identifier: Apache-2.0
#
# Upstream's tests of `get_package_release` (hex.rs), and the reading of a
# release from the Hex API's JSON.
import std/[options, tables, unittest]
import ../src/gleam_in_nim/[error, hex, hexpm]

type AuthorizationCapturingHttpClient = ref object of HttpClient
  ## Records the `authorization` header of the last request and replies with
  ## a canned package release.
  lastAuthorization: Option[string]
  lastUrl: string

method send(self: AuthorizationCapturingHttpClient, request: HttpRequest): HttpResponse =
  self.lastAuthorization = none(string)
  self.lastUrl = request.url
  for (key, value) in request.headers:
    if key == "authorization": self.lastAuthorization = some(value)
  let body = """{"version":"1.0.0","checksum":"960090c2fb391784bb34267b099dc9315cc1b1f6013e7415bc763cef1905d7d3","requirements":{},"meta":{"app":"gleam_stdlib","build_tools":["gleam"]}}"""
  HttpResponse(status: 200, body: cast[seq[byte]](body))

suite "hex: get_package_release":
  test "get_package_release_authenticates_with_api_key":
    let http = AuthorizationCapturingHttpClient()
    let credentials = Credentials(kind: cApiKey, value: "secret-key")
    let release = getPackageRelease("gleam_stdlib", Version.new(1, 0, 0), some(credentials),
                                    newConfig(), http)
    check http.lastAuthorization == some("secret-key")
    check http.lastUrl == "https://hex.pm/api/packages/gleam_stdlib/releases/1.0.0"
    check release.meta.app == "gleam_stdlib"
    check release.meta.buildTools == @["gleam"]
    check release.release.outerChecksum.len == 32

  test "get_package_release_is_anonymous_without_api_key":
    let http = AuthorizationCapturingHttpClient()
    discard getPackageRelease("gleam_stdlib", Version.new(1, 0, 0), none(Credentials),
                              newConfig(), http)
    check http.lastAuthorization.isNone

suite "hexpm: a release from the API's JSON":
  test "the requirements, as Hex writes them":
    let r = parseReleaseWithMeta("""{"version": "0.5.0", "checksum": "AB01",
      "requirements": {"gleam_stdlib": {"app": "gleam_stdlib", "optional": false,
                                        "requirement": ">= 0.44.0 and < 2.0.0"},
                       "telemetry": {"app": null, "optional": true, "requirement": "~> 1.0",
                                     "repository": "hexpm"}},
      "retirement": null, "meta": {"app": "wisp", "build_tools": ["gleam"]}}""")
    check r.release.version == Version.new(0, 5, 0)
    check r.release.outerChecksum == @[0xAB'u8, 0x01]
    check r.release.requirements["gleam_stdlib"].app == some("gleam_stdlib")
    check not r.release.requirements["gleam_stdlib"].optional
    check r.release.requirements["telemetry"].optional
    check r.release.requirements["telemetry"].repository == some("hexpm")
    check r.release.retirementStatus.isNone

  test "serde's messages":
    proc message(body: string): string =
      try:
        discard parseReleaseWithMeta(body)
        ""
      except ApiError as error: error.msg
    check message("""{"version": "1.0.0", "checksum": "", "requirements": {}}""") ==
      "missing field `meta`"
    check message("""{"version": "1.0.0", "checksum": "", "requirements": {},
                     "meta": {"app": "Bad", "build_tools": []}}""") ==
      "not a valid package name"
    check message("""{"version": "1.0.0", "checksum": "abc", "requirements": {},
                     "meta": {"app": "a", "build_tools": []}}""") ==
      "Base16 data cannot have length 3 (must be even)"

  test "a status that is not 200":
    proc failure(status: int): ApiErrorKind =
      try:
        discard apiGetPackageReleaseResponse(HttpResponse(status: status))
        raiseAssert "no error"
      except ApiError as error: error.kind
    check failure(404) == aeNotFound
    check failure(429) == aeRateLimited
    check failure(401) == aeInvalidCredentials
    check failure(403) == aeForbidden
    check failure(500) == aeUnexpectedResponse

  test "Error::hex":
    proc errorOf(kind: ApiErrorKind): Error = hexError(apiError(kind)).error
    check errorOf(aeNotFound).kind == ekHex
    check errorOf(aeNotFound).vHex == "Resource was not found"
    check errorOf(aeOAuthRefreshTokenRejected).kind == ekHexSessionRevoked
    check errorOf(aeIncorrectOneTimePassword).kind == ekIncorrectHexOneTimePassword
