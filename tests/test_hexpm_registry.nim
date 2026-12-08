## port-part-of: hexpm/src/tests.rs
## (the tests of the repository side: packages, versions and tarballs)
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The Gleam contributors
#
# The tests of the registry side of hexpm/src/tests.rs (Gleam v1.19.2),
# translated. Their files are in tests/golden/hexpm/; the package that
# upstream's `expected_package_exfmt` writes out by hand is compared as the
# text the crate itself prints for it (package_exfmt.expected).
import std/[options, os, strutils, tables, unittest]
import ../src/gleam_in_nim/[hexpm, flate]
import ./differential/hexpm/describe

const golden = currentSourcePath().parentDir / "golden" / "hexpm"

proc file(name: string): seq[byte] = cast[seq[byte]](readFile(golden / name))
let publicKey = readFile(golden / "public_key")

proc makeResponse(status: int, body: seq[byte]): HttpResponse =
  HttpResponse(status: status, body: body)

proc errorOf(body: proc ()): ref ApiError =
  try: body()
  except ApiError as error: return error
  doAssert false, "no error"

func path(request: HttpRequest): string =
  ## The path of the request's URL.
  let start = request.url.find('/', request.url.find("://") + 3)
  request.url[start .. ^1]

func header(request: HttpRequest, name: string): string =
  for (key, value) in request.headers:
    if key == name: return value

let exfmtVersions = @["0.0.0", "0.1.0", "0.2.0", "0.2.1", "0.2.2", "0.2.3", "0.2.4", "0.3.0", "0.4.0", "0.5.0"]

suite "hexpm/src/tests.rs (the repository)":
  test "get_package_request":
    let request = repositoryV2GetPackageRequest("exfmt", none(Credentials), newConfig())
    check request.`method` == "GET"
    check request.path == "/packages/exfmt"
    check request.header("accept") == "application/json"

  test "get_package_response_ok":
    let package = repositoryV2GetPackageResponse(makeResponse(200, file("package_exfmt")), publicKey)
    check describe(package) == readFile(golden / "package_exfmt.expected")

  test "get_package_response_not_found":
    let error = errorOf(proc () = discard repositoryV2GetPackageResponse(makeResponse(404, @[]), publicKey))
    check error.kind == aeNotFound

  test "get_package_response_unauthorized":
    let error = errorOf(proc () = discard repositoryV2GetPackageResponse(makeResponse(401, @[]), publicKey))
    check error.msg == "Invalid authentication credentials"

  test "get_package_from_bytes_ok":
    let package = repositoryV2PackageParseBody(gunzip(file("package_exfmt")), publicKey)
    check describe(package) == readFile(golden / "package_exfmt.expected")

  test "get_package_from_bytes_malformed":
    # Public key should not be a valid protobuf and should therefore fail
    let bytes = file("public_key")
    let error = errorOf(proc () = discard repositoryV2PackageParseBody(bytes, publicKey))
    check error.kind == aeInvalidProtobuf

  test "get_repository_versions_request":
    let request = repositoryV2GetVersionsRequest(none(Credentials), newConfig())
    check request.`method` == "GET"
    check request.path == "/versions"
    check request.header("accept") == "application/json"

  test "get_repository_versions_response_ok":
    let versions = repositoryV2GetVersionsResponse(makeResponse(200, file("versions")), publicKey)
    var exfmt: seq[string]
    for version in versions["exfmt"]: exfmt.add $version
    check exfmt == exfmtVersions

  test "get_repository_versions_from_bytes_ok":
    let versions = repositoryV2GetVersionsBody(gunzip(file("versions")), publicKey)
    var exfmt: seq[string]
    for version in versions["exfmt"]: exfmt.add $version
    check exfmt == exfmtVersions

  test "get_repository_versions_from_bytes_malformed":
    let bytes = file("public_key")
    let error = errorOf(proc () = discard repositoryV2GetVersionsBody(bytes, publicKey))
    check error.kind == aeInvalidProtobuf

  test "get_repository_tarball_request":
    let request = repositoryGetPackageTarballRequest("gleam_stdlib", "0.14.0", none(Credentials), newConfig())
    check request.`method` == "GET"
    check request.path == "/tarballs/gleam_stdlib-0.14.0.tar"
    check request.header("accept") == "application/x-tar"

  test "get_repository_tarball_response_ok":
    let tarball = file("gleam_stdlib-0.14.0.tar")
    var checksum: seq[byte]
    let text = "9107f6a859cb96945ad9a099085db028ca2bebb3c8ea42eec227b51c614cc2e0"
    for i in countup(0, text.high, 2): checksum.add byte(parseHexInt(text[i .. i + 1]))
    check repositoryGetPackageTarballResponse(makeResponse(200, tarball), checksum) == tarball

  test "get_repository_tarball_response_bad_checksum":
    let tarball = file("gleam_stdlib-0.14.0.tar")
    let error = errorOf(proc () = discard repositoryGetPackageTarballResponse(makeResponse(200, tarball), @[1'u8, 2, 3, 4, 5]))
    check error.msg == "The downloaded data did not have the expected checksum"

  test "get_repository_tarball_response_not_found":
    let error = errorOf(proc () = discard repositoryGetPackageTarballResponse(makeResponse(404, @[]), @[1'u8, 2, 3, 4, 5]))
    check error.msg == "Resource was not found"

  test "get_repository_tarball_response_rate_limited":
    let error = errorOf(proc () = discard repositoryGetPackageTarballResponse(makeResponse(429, @[]), @[1'u8, 2, 3, 4, 5]))
    check error.msg == "The rate limit for the Hex API has been exceeded"

  test "make_request_base_trailing_slash_is_optional":
    var config = newConfig()
    config.repositoryBase = "http://host/path/"
    check repositoryV2GetVersionsRequest(none(Credentials), config).path == "/path/versions"
    config.repositoryBase = "http://host/path"
    check repositoryV2GetVersionsRequest(none(Credentials), config).path == "/path/versions"
