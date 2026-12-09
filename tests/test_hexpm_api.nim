## port-part-of: hexpm/src/tests.rs
## (the tests of the API side: publishing, docs, releases, owners, keys and OAuth)
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The Gleam contributors
#
# The tests of the API side of hexpm/src/tests.rs (Gleam v1.19.2), translated.
# `make_json_response(status, json!(...))` bodies are written here as the JSON
# text serde_json makes of them (keys sorted). Every request and answer is also
# compared with the crate itself by tests/differential/hexapi.
#
# Two tests (`..._invalid_app_name`) expect serde_json's message with where in
# the text it stopped (`at line 1 column 179`); the port's JSON reader does not
# know, so they check the message before it (docs/divergences.md, "Where a Hex
# API answer is wrong").
import std/[json, options, os, strutils, tables, unittest]
import ../src/gleam_in_nim/hexpm

const golden = currentSourcePath().parentDir / "golden" / "hexpm"

let tarball = cast[seq[byte]](readFile(golden / "example.tar.gz"))

proc makeResponse(status: int, body: string = ""): HttpResponse =
  HttpResponse(status: status, body: cast[seq[byte]](body))

proc errorOf(body: proc ()): ref ApiError =
  try: body()
  except ApiError as error: return error
  doAssert false, "no error"

func path(request: HttpRequest): string =
  let start = request.url.find('/', request.url.find("://") + 3)
  request.url[start .. ^1]

func header(request: HttpRequest, name: string): string =
  ## `headers().get(name)`: the first value.
  for (key, value) in request.headers:
    if key == name: return value

proc json(request: HttpRequest): JsonNode = parseJson(cast[string](request.body))

let oauthKey = WriteActionCredentials(kind: wcOAuthAccessToken, accessToken: "my-api-key-here",
                                      oneTimePassword: "test-otp")

proc checkWriteHeaders(request: HttpRequest) =
  check request.header("authorization") == "Bearer my-api-key-here"
  check request.header("accept") == "application/json"
  check request.header("x-hex-otp") == "test-otp"

proc makeDeviceAuthorisation(): OAuthDeviceAuthorisation =
  oauthDeviceAuthorisationResponse("test-client-id", makeResponse(200,
    """{"device_code":"device-code-123","interval":5,"user_code":"USER-CODE","verification_uri":"https://hex.pm/oauth/device"}"""))

suite "hexpm/src/tests.rs (the API)":
  test "remove_docs_request":
    let request = apiRemoveDocsRequest("gleam_experimental_stdlib", "0.8.0", oauthKey, newConfig())
    check request.`method` == "DELETE"
    check request.path == "/api/packages/gleam_experimental_stdlib/releases/0.8.0/docs"
    checkWriteHeaders(request)

  test "remove_docs_response_success":
    apiRemoveDocsResponse(makeResponse(204))

  test "revert_release_request":
    let request = apiRevertReleaseRequest("gleam_experimental_stdlib", "0.8.0", oauthKey, newConfig())
    check request.`method` == "DELETE"
    check request.path == "/api/packages/gleam_experimental_stdlib/releases/0.8.0"
    checkWriteHeaders(request)

  test "revert_release_response_success":
    apiRevertReleaseResponse(makeResponse(204))

  test "revert_release_response_too_old_error":
    let response = makeResponse(422, """{"message":"Validation error(s)","status":422,"errors":{"inserted_at":"can only delete a release up to one hour after publication"}}""")
    check errorOf(proc () = apiRevertReleaseResponse(response)).kind == aeLateDeletion

  test "add_owner_request":
    let request = apiAddOwnerRequest("gleam_experimental_stdlib", "lpil", olMaintainer, oauthKey, newConfig())
    check request.`method` == "PUT"
    check request.path == "/api/packages/gleam_experimental_stdlib/owners/lpil"
    checkWriteHeaders(request)
    check request.json["level"].getStr == "maintainer"
    check request.json["transfer"].getBool == false

  test "add_owner_response_success":
    apiAddOwnerResponse(makeResponse(204))

  test "transfer_owner_request":
    let request = apiTransferOwnerRequest("gleam_experimental_stdlib", "lpil", oauthKey, newConfig())
    check request.`method` == "PUT"
    check request.path == "/api/packages/gleam_experimental_stdlib/owners/lpil"
    checkWriteHeaders(request)
    check request.json["level"].getStr == "full"
    check request.json["transfer"].getBool == true

  test "transfer_owner_response_success":
    apiTransferOwnerResponse(makeResponse(204))

  test "remove_owner_request":
    let request = apiRemoveOwnerRequest("gleam_experimental_stdlib", "lpil", oauthKey, newConfig())
    check request.`method` == "DELETE"
    check request.path == "/api/packages/gleam_experimental_stdlib/owners/lpil"
    checkWriteHeaders(request)

  test "remove_owner_response_success":
    apiRemoveOwnerResponse(makeResponse(204))

  test "remove_key_request":
    let key = WriteActionCredentials(kind: wcOAuthAccessToken, accessToken: "my-api-key-here",
                                     oneTimePassword: "test-otp")
    let request = apiRemoveApiKeyRequest("some-key-name", key, newConfig())
    check request.`method` == "DELETE"
    check request.path == "/api/keys/some-key-name"
    checkWriteHeaders(request)

  test "remove_key_response_success_204":
    apiRemoveApiKeyResponse(makeResponse(204))

  test "remove_key_response_success_200":
    apiRemoveApiKeyResponse(makeResponse(200))

  test "remove_docs_response_not_found":
    check errorOf(proc () = apiRemoveDocsResponse(makeResponse(404))).kind == aeNotFound

  test "remove_docs_response_rate_limited":
    check errorOf(proc () = apiRemoveDocsResponse(makeResponse(429))).kind == aeRateLimited

  test "remove_docs_response_invalid_key":
    let response = makeResponse(401, """{"message":"invalid API key","status":401}""")
    check errorOf(proc () = apiRemoveDocsResponse(response)).kind == aeInvalidCredentials

  test "remove_docs_response_forbidden":
    let response = makeResponse(403, """{"message":"account is not authorized for this action","status":403}""")
    check errorOf(proc () = apiRemoveDocsResponse(response)).kind == aeForbidden

  test "remove_docs_bad_package_name":
    let error = errorOf(proc () = discard apiRemoveDocsRequest("not valid", "1.2.0", oauthKey, newConfig()))
    check error.kind == aeInvalidPackageNameFormat
    check error.msg == "The given package name not valid is not valid"

  test "publish_docs_request":
    let request = apiPublishDocsRequest("gleam_experimental_stdlib_123", "0.8.0", tarball, oauthKey,
                                        newConfig())
    check request.`method` == "POST"
    check request.path == "/api/packages/gleam_experimental_stdlib_123/releases/0.8.0/docs"
    checkWriteHeaders(request)
    check request.header("content-type") == "application/x-tar"
    check request.header("content-encoding") == "x-gzip"
    check request.body == tarball

  test "publish_docs_response_success":
    apiPublishDocsResponse(makeResponse(201))

  test "publish_docs_bad_package_name":
    let error = errorOf(proc () = discard apiPublishDocsRequest("not valid", "1.2.0", tarball, oauthKey, newConfig()))
    check error.kind == aeInvalidPackageNameFormat
    check error.msg == "The given package name not valid is not valid"

  test "publish_docs_bad_package_version":
    let error = errorOf(proc () = discard apiPublishDocsRequest("name", "invalid version", tarball, oauthKey, newConfig()))
    check error.kind == aeInvalidVersionFormat
    check error.msg == "Unexpected version format invalid version"

  test "publish_docs_response_not_found":
    check errorOf(proc () = apiPublishDocsResponse(makeResponse(404))).kind == aeNotFound

  test "publish_docs_response_rate_limit":
    check errorOf(proc () = apiPublishDocsResponse(makeResponse(429))).kind == aeRateLimited

  test "publish_docs_response_invalid_api_key":
    let response = makeResponse(401, """{"message":"invalid API key","status":401}""")
    check errorOf(proc () = apiPublishDocsResponse(response)).kind == aeInvalidCredentials

  test "publish_docs_response_incorrect_totp_key":
    var response = makeResponse(401, """{"status":401}""")
    response.headers.add ("www-authenticate", "Bearer realm=\"hex\", error=\"invalid_totp\"")
    check errorOf(proc () = apiPublishDocsResponse(response)).kind == aeIncorrectOneTimePassword

  test "publish_docs_response_forbidden":
    let response = makeResponse(403, """{"message":"account is not authorized for this action","status":403}""")
    check errorOf(proc () = apiPublishDocsResponse(response)).kind == aeForbidden

  test "publish_package_request":
    let key = WriteActionCredentials(kind: wcApiKey, apiKey: "my-api-key-here")
    let request = apiPublishPackageRequest(tarball, key, newConfig(), false)
    check request.`method` == "POST"
    check request.path == "/api/publish?replace=false"
    check request.header("authorization") == "my-api-key-here"
    check request.header("accept") == "application/json"
    check request.header("content-type") == "application/x-tar"
    check request.body == tarball

  test "publish_package_request_replace":
    let request = apiPublishPackageRequest(tarball, oauthKey, newConfig(), true)
    check request.path == "/api/publish?replace=true"
    check request.header("x-hex-otp") == "test-otp"

  test "publish_package_response_success":
    apiPublishPackageResponse(makeResponse(201))

  test "modify_package_late":
    let response = makeResponse(422, """{"errors":{"inserted_at":"can only modify a release up to one hour after publication"},"message":"Validation error(s)","status":422}""")
    check errorOf(proc () = apiPublishPackageResponse(response)).kind == aeLateModification

  test "not_replacing":
    let response = makeResponse(422, """{"errors":{"inserted_at":"must include the --replace flag to update an existing release"},"message":"Validation error(s)","status":422}""")
    check errorOf(proc () = apiPublishPackageResponse(response)).kind == aeNotReplacing

  test "unknown_error_422":
    let response = makeResponse(422, """{"errors":{"tar":"file too big: metadata.config"},"message":"Validation error(s)","status":422}""")
    let error = errorOf(proc () = apiPublishPackageResponse(response))
    check error.kind == aeUnexpectedResponse
    check "422 Unprocessable Entity" in error.msg
    check "file too big: metadata.config" in error.msg

  test "get_package_release_request":
    let request = apiGetPackageReleaseRequest("clint", "0.0.1", none(Credentials), newConfig())
    check request.`method` == "GET"
    check request.path == "/api/packages/clint/releases/0.0.1"
    check request.header("accept") == "application/json"

  test "get_package_release_response_not_found":
    check errorOf(proc () = discard apiGetPackageReleaseResponse(makeResponse(404))).kind == aeNotFound

  test "get_package_release_response_ok":
    let response = apiGetPackageReleaseResponse(makeResponse(200, """{"checksum":"41C6781B5F4B986BCE14C3578D39C497BCB8427F1D36D8CDE5FCAA6E03CAE2B1","meta":{"app":"clint","build_tools":["mix"]},"requirements":{"cowboy":{"app":"cowboy","optional":false,"requirement":"~>1.0.0"},"plug":{"app":"plug","optional":false,"requirement":"~>0.11.0"}},"security_advisories":[],"version":"0.0.1"}"""))
    check $response.release.version == "0.0.1"
    check response.release.securityAdvisories.len == 0
    check response.release.requirements.len == 2
    for (name, requirement) in [("plug", "~>0.11.0"), ("cowboy", "~>1.0.0")]:
      let dependency = response.release.requirements[name]
      check dependency.requirement == Range.new(requirement).value
      check dependency.optional == false
      check dependency.app == some(name)
      check dependency.repository == none(string)
    check response.release.retirementStatus.isNone
    check response.release.outerChecksum == @[65'u8, 198, 120, 27, 95, 75, 152, 107, 206, 20,
      195, 87, 141, 57, 196, 151, 188, 184, 66, 127, 29, 54, 216, 205, 229, 252, 170, 110, 3, 202,
      226, 177]
    check response.meta.app == "clint"
    check response.meta.buildTools == @["mix"]

  test "oauth_device_authorisation_request":
    let request = oauthDeviceAuthorisationRequest("test-client-id", "My client", newConfig())
    check request.`method` == "POST"
    check request.path == "/api/oauth/device_authorization"
    check request.header("content-type") == "application/json"
    check request.header("accept") == "application/json"
    check request.json["client_id"].getStr == "test-client-id"
    check request.json["scope"].getStr == "api:write"
    check request.json["name"].getStr == "My client"

  test "oauth_device_authorisation_response_success":
    let authorisation = makeDeviceAuthorisation()
    check authorisation.userCode == "USER-CODE"
    check authorisation.verificationUri == "https://hex.pm/oauth/device"

  test "oauth_device_authorisation_response_success_with_complete_uri":
    let authorisation = oauthDeviceAuthorisationResponse("test-client-id", makeResponse(200,
      """{"device_code":"device-code-123","interval":5,"user_code":"USER-CODE","verification_uri":"https://hex.pm/oauth/device","verification_uri_complete":"https://hex.pm/oauth/device?user_code=USER-CODE"}"""))
    check authorisation.userCode == "USER-CODE"
    check authorisation.verificationUri == "https://hex.pm/oauth/device?user_code=USER-CODE"

  test "oauth_device_authorisation_response_default_interval":
    let authorisation = oauthDeviceAuthorisationResponse("test-client-id", makeResponse(200,
      """{"device_code":"device-code-123","user_code":"USER-CODE","verification_uri":"https://hex.pm/oauth/device"}"""))
    check authorisation.userCode == "USER-CODE"
    check authorisation.verificationUri == "https://hex.pm/oauth/device"
    check authorisation.pollIntervalSeconds == 5

  test "oauth_device_authorisation_response_rate_limited":
    check errorOf(proc () = discard oauthDeviceAuthorisationResponse("test-client-id",
      makeResponse(429))).kind == aeRateLimited

  test "oauth_device_authorisation_response_unexpected_status":
    let error = errorOf(proc () = discard oauthDeviceAuthorisationResponse("test-client-id",
      makeResponse(500, """{"message":"Internal server error","status":500}""")))
    check error.kind == aeUnexpectedResponse
    check error.msg.startsWith("An unexpected response was sent by Hex: 500 Internal Server Error: ")

  test "poll_token_request":
    let request = makeDeviceAuthorisation().pollTokenRequest(newConfig())
    check request.`method` == "POST"
    check request.path == "/api/oauth/token"
    check request.header("content-type") == "application/json"
    check request.header("accept") == "application/json"
    check request.json["grant_type"].getStr == "urn:ietf:params:oauth:grant-type:device_code"
    check request.json["client_id"].getStr == "test-client-id"
    check request.json["device_code"].getStr == "device-code-123"

  test "poll_token_response_success":
    var authorisation = makeDeviceAuthorisation()
    let step = authorisation.pollTokenResponse(makeResponse(200,
      """{"access_token":"access-token-abc","refresh_token":"refresh-token-xyz"}"""))
    check step.kind == psDone
    check step.tokens.accessToken == "access-token-abc"
    check step.tokens.refreshToken == "refresh-token-xyz"

  test "poll_token_response_authorization_pending":
    var authorisation = makeDeviceAuthorisation()
    let step = authorisation.pollTokenResponse(makeResponse(200, """{"error":"authorization_pending"}"""))
    check step.kind == psSleepThenPollAgain
    check step.seconds == 5

  test "poll_token_response_slow_down":
    var authorisation = makeDeviceAuthorisation()
    let step = authorisation.pollTokenResponse(makeResponse(200, """{"error":"slow_down"}"""))
    check step.kind == psSleepThenPollAgain
    check step.seconds == 10  # doubled from 5

  test "poll_token_response_unexpected_status":
    var authorisation = makeDeviceAuthorisation()
    let error = errorOf(proc () = discard authorisation.pollTokenResponse(makeResponse(500,
      """{"message":"Internal server error","status":500}""")))
    check error.kind == aeUnexpectedResponse
    check error.msg.startsWith("An unexpected response was sent by Hex: 500 Internal Server Error: ")

  test "get_package_release_response_requirement_invalid_app_name":
    let error = errorOf(proc () = discard apiGetPackageReleaseResponse(makeResponse(200,
      """{"checksum":"41C6781B5F4B986BCE14C3578D39C497BCB8427F1D36D8CDE5FCAA6E03CAE2B1","meta":{"app":"clint","build_tools":["mix"]},"requirements":{"plug":{"app":"../invalid/package/name","optional":false,"requirement":"~>0.11.0"}},"security_advisories":[],"version":"0.0.1"}""")))
    # upstream: "not a valid package name at line 1 column 179"
    check error.msg == "not a valid package name"

  test "get_package_release_response_meta_invalid_app_name":
    let error = errorOf(proc () = discard apiGetPackageReleaseResponse(makeResponse(200,
      """{"checksum":"41C6781B5F4B986BCE14C3578D39C497BCB8427F1D36D8CDE5FCAA6E03CAE2B1","meta":{"app":"../invalid/package/name","build_tools":["mix"]},"requirements":{},"security_advisories":[],"version":"0.0.1"}""")))
    # upstream: "not a valid package name at line 1 column 118"
    check error.msg == "not a valid package name"
