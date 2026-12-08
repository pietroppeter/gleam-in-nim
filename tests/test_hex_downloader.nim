# SPDX-License-Identifier: Apache-2.0
#
# Not a port of upstream tests (hex.rs has none for the `Downloader`): the
# `Downloader` of hex.nim on the tarball of upstream's hexpm tests, on disk
# in a temporary directory, with a fake HTTP client. The differential test in
# tests/differential/tar compares it with gleam-core's on real, broken and
# crafted tarballs.
import std/[options, os, strutils, tempfiles, times, unittest]
import ../src/gleam_in_nim/[error, hex, hexpm, io, manifest, paths]
import ../src/gleam_in_nim/cli/[fs, dependencies]
import ../src/gleam_in_nim/crypto/sha2

type FakeHttp = ref object of HttpClient
  requests: seq[HttpRequest]
  body: seq[byte]

method send(self: FakeHttp, request: HttpRequest): HttpResponse =
  self.requests.add request
  HttpResponse(status: 200, body: self.body)

let tarball = cast[seq[byte]](readFile(currentSourcePath.parentDir / "golden" / "hexpm" /
  "gleam_stdlib-0.14.0.tar"))

proc package(name: string, checksum: openArray[byte]): ManifestPackage =
  ManifestPackage(name: name, version: Version.parse("0.14.0").value, buildTools: @["gleam"],
    source: ManifestPackageSource(kind: mpsHex,
      vHex: ManifestPackageSourceHex(outerChecksum: Base16Checksum(bytes: @checksum))))

proc errorText(body: proc ()): string =
  try:
    body()
  except CompileFailure as failure:
    return failure.error.prettyString

suite "hex downloader":
  let dir = createTempDir("gleam_in_nim_", "_hex")
  putEnv("XDG_CACHE_HOME", dir / "cache")
  let checksum = sha256(tarball)
  let http = FakeHttp(body: tarball)
  let downloader = newDownloader(newProjectIO(), newProjectIO(), http, newUntar(),
    none(Credentials), newProjectPaths(dir / "project"))

  test "a package is downloaded once into the global cache":
    check downloader.ensurePackageDownloaded(package("gleam_stdlib", checksum))
    check http.requests.len == 1
    check http.requests[0].url == "https://repo.hex.pm/tarballs/gleam_stdlib-0.14.0.tar"
    check fileExists(globalPackageCachePackageTarball(Base16Checksum(bytes: @checksum)))
    check not downloader.ensurePackageDownloaded(package("gleam_stdlib", checksum))
    check http.requests.len == 1

  test "its sources are unpacked into build/packages once":
    check downloader.extractPackageFromCache(package("gleam_stdlib", checksum))
    let list = dir / "project" / "build" / "packages" / "gleam_stdlib" / "src" / "gleam" / "list.gleam"
    check fileExists(list)
    check getFileInfo(list).lastWriteTime.toUnix == 946684800  # 2000-01-01, as in the tarball
    check not downloader.extractPackageFromCache(package("gleam_stdlib", checksum))

  test "a tarball with another checksum is refused":
    var other = checksum
    other[0] = other[0] xor 1
    let text = errorText(proc () = discard downloader.ensurePackageDownloaded(package("other", other)))
    check text.startsWith("error: Failed to download package")
    check "A problem was encountered when downloading `other` 0.14.0." in text
    check "The downloaded data did not have the expected checksum" in text

  test "an outer tarball without contents.tar.gz":
    let fake = @(checksum)
    var bogus = fake
    bogus[1] = bogus[1] xor 1
    let path = globalPackageCachePackageTarball(Base16Checksum(bytes: bogus))
    writeFile(path, newString(1024))  # an empty archive: two zero blocks
    let text = errorText(proc () = discard downloader.extractPackageFromCache(package("empty", bogus)))
    check "Unable to locate Hex package contents.tar.gz" in text

  test "download_hex_packages skips the project itself":
    let before = http.requests.len
    downloader.downloadHexPackages([package("project", checksum)], "project")
    check http.requests.len == before
    check not dirExists(dir / "project" / "build" / "packages" / "project")

  removeDir(dir)
