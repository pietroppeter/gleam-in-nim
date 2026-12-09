## port-of: compiler-core/src/hex.rs
## port-status: verified
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
#
# Ported to Nim from the Gleam compiler, v1.19.2:
#   compiler-core/src/hex.rs
# https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/hex.rs

## Getting packages from Hex: download a release's tarball into the global
## cache (checked against the manifest's checksum), then unpack its sources
## into `build/packages/<name>`.
##
## How this differs from the Rust:
##
## - `async` is gone: `download_hex_packages` runs the packages one after the
##   other. Upstream runs them together with `join_all` and reports the first
##   error in the packages' order once all have finished; so does this, so a
##   failure leaves the same packages downloaded and unpacked.
## - The tarball is read whole (`FileSystem.reader`), not streamed; `tar.nim`
##   reads archives from memory.
## - `tracing` lines are not ported.
import std/options
import ./[error, hexpm, io, manifest, paths]
import ./io/tar_http
import ./flate

export tar_http

const hexpmPublicKey* = """-----BEGIN PUBLIC KEY-----
MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEApqREcFDt5vV21JVe2QNB
Edvzk6w36aNFhVGWN5toNJRjRJ6m4hIuG4KaXtDWVLjnvct6MYMfqhC79HAGwyF+
IqR6Q6a5bbFSsImgBJwz1oadoVKD6ZNetAuCIK84cjMrEFRkELtEIPNHblCzUkkM
3rS9+DPlnfG8hBvGi6tvQIuZmXGCxF/73hU0/MyGhbmEjIKRtG6b0sJYKelRLTPW
XgK7s5pESgiwf2YC/2MGDXjAJfpfCd0RpLdvd4eRiXtVlE9qO9bND94E7PgQ/xqZ
J1i2xWFndWa6nfFnRxZmCStCOZWYYPlaxr+FZceFbpMwzTNs4g3d4tLNUcbKAIH4
0wIDAQAB
-----END PUBLIC KEY-----
"""
  ## Hex's key: the registry's records are signed with it.

func keyName*(hostname: string): string = "gleam-" & hostname

type Downloader* = ref object
  fsReader: FileSystem
  fsWriter: FileSystem
  http: HttpClient
  untar: TarUnpacker
  hexConfig: Config
  credentials: Option[Credentials]
  paths: ProjectPaths

proc newDownloader*(fsReader, fsWriter: FileSystem, http: HttpClient, untar: TarUnpacker,
    credentials: Option[Credentials], paths: ProjectPaths): Downloader =
  Downloader(fsReader: fsReader, fsWriter: fsWriter, http: http, untar: untar,
    hexConfig: newConfig(), credentials: credentials, paths: paths)

proc hexChecksum(package: ManifestPackage): Base16Checksum =
  case package.source.kind
  of mpsHex: package.source.vHex.outerChecksum
  of mpsGit, mpsLocal: raiseAssert "Attempt to download non-hex package from hex"

proc ensurePackageDownloaded*(self: Downloader, package: ManifestPackage): bool =
  ## Downloads the package's tarball into the global cache, unless it is
  ## there: true when it was downloaded.
  let outerChecksum = package.hexChecksum
  let tarballPath = globalPackageCachePackageTarball(outerChecksum)
  if self.fsReader.isFile(tarballPath):
    return false
  let request = repositoryGetPackageTarballRequest(package.name, $package.version,
    self.credentials, self.hexConfig)
  let response = self.http.send(request)
  var tarball: seq[byte]
  try:
    tarball = repositoryGetPackageTarballResponse(response, outerChecksum.bytes)
  except ApiError as error:
    raise compileFailure(Error(kind: ekDownloadPackageError,
      vDownloadPackageError: ErrorDownloadPackageError(packageName: package.name,
        packageVersion: $package.version, error: error.msg)))
  self.fsWriter.writeBytes(tarballPath, tarball)
  true

proc extractPackageFromCache*(self: Downloader, package: ManifestPackage): bool =
  ## Unpacks the sources of the cached tarball into `build/packages/<name>`,
  ## unless that directory is there: true when they were unpacked.
  const contentsPath = "contents.tar.gz"
  let destination = self.paths.buildPackagesPackage(package.name)
  let outerChecksum = package.hexChecksum

  # If the directory already exists then there's nothing for us to do
  if self.fsReader.isDirectory(destination):
    return false

  let tarball = globalPackageCachePackageTarball(outerChecksum)
  let archive = newArchive(self.fsReader.reader(tarball))

  # Find the source code from within the outer tarball
  let entries = self.untar.entries(archive)
  while true:
    var entry: Option[Entry]
    try:
      entry = entries.next
    except TarError as error:
      raise compileFailure(Error(kind: ekExpandTar, vExpandTar: error.msg))
    if entry.isNone: break
    let file = entry.get
    # Upstream compares `Path`s, which ignore a `.` part and repeated slashes.
    if file.path.samePath(contentsPath):
      # Expand this inner source code and write to the file system. The gzip
      # file is decoded as flate2's `GzDecoder` hands it to the tar reader.
      let (contents, failure) = gunzipPrefix(file.readAll)
      let inner = newArchive(Source(data: contents, failure: failure))
      try:
        self.untar.unpack(destination, inner)
      except CatchableError:
        # If we failed to expand the tarball remove any source code that was
        # partially written so that we don't mistakenly think the operation
        # succeeded next time we run.
        self.fsWriter.deleteDirectory(destination)
        raise
      return true

  raise compileFailure(Error(kind: ekExpandTar,
    vExpandTar: "Unable to locate Hex package contents.tar.gz"))

proc ensurePackageInBuildDirectory*(self: Downloader, package: ManifestPackage): bool =
  discard self.ensurePackageDownloaded(package)
  self.extractPackageFromCache(package)

proc downloadHexPackages*(self: Downloader, packages: openArray[ManifestPackage],
    projectName: string) =
  ## Every package but the project itself, into the build directory.
  var firstError: ref CatchableError = nil
  for package in packages:
    if package.name == projectName: continue
    try:
      discard self.ensurePackageInBuildDirectory(package)
    except CatchableError as error:
      if firstError == nil: firstError = error
  if firstError != nil: raise firstError

proc hexError*(error: ref ApiError): ref CompileFailure =
  ## `Error::hex`
  case error.kind
  of aeOAuthRefreshTokenRejected: compileFailure(Error(kind: ekHexSessionRevoked))
  of aeIncorrectOneTimePassword: compileFailure(Error(kind: ekIncorrectHexOneTimePassword))
  else: compileFailure(Error(kind: ekHex, vHex: error.msg))

proc getPackageRelease*(name: string, version: Version, credentials: Option[Credentials],
                        config: Config, http: HttpClient): ReleaseWithMeta =
  ## What the Hex API says about one release of a package: its requirements,
  ## checksum, OTP application and build tools.
  let request = apiGetPackageReleaseRequest(name, $version, credentials, config)
  let response = http.send(request)
  try: apiGetPackageReleaseResponse(response)
  except ApiError as error: raise hexError(error)

proc publishPackage*(releaseTarball: seq[byte], version, name: string,
                     apiKey: WriteActionCredentials, config: Config, replace: bool,
                     http: HttpClient) =
  ## Sends the release tarball to Hex. Raises `CompileFailure`.
  let request = apiPublishPackageRequest(releaseTarball, apiKey, config, replace)
  let response = http.send(request)
  try: apiPublishPackageResponse(response)
  except ApiError as error:
    case error.kind
    of aeNotReplacing:
      raise compileFailure(Error(kind: ekHexPublishReplaceRequired,
        vHexPublishReplaceRequired: version))
    of aeForbidden:
      raise compileFailure(Error(kind: ekHexPublishAccessDenied,
        vHexPublishAccessDenied: ErrorHexPublishAccessDenied(name: name, version: version)))
    else: raise hexError(error)

proc addOwner*(apiKey: WriteActionCredentials, packageName, newOwnerUsernameOrEmail: string,
               level: OwnerLevel, config: Config, http: HttpClient) =
  let request = apiAddOwnerRequest(packageName, newOwnerUsernameOrEmail, level, apiKey, config)
  let response = http.send(request)
  try: apiAddOwnerResponse(response)
  except ApiError as error: raise hexError(error)

proc transferOwner*(apiKey: WriteActionCredentials, packageName, newOwnerUsernameOrEmail: string,
                    config: Config, http: HttpClient) =
  let request = apiTransferOwnerRequest(packageName, newOwnerUsernameOrEmail, apiKey, config)
  let response = http.send(request)
  try: apiTransferOwnerResponse(response)
  except ApiError as error: raise hexError(error)

proc retireRelease*(package, version: string, reason: RetirementReason,
                    message: Option[string], apiKey: WriteActionCredentials, config: Config,
                    http: HttpClient) =
  ## Upstream's own `RetirementReason` (for the command line) is the
  ## library's, so the library's enum serves both here.
  let request = apiRetireReleaseRequest(package, version, reason, message, apiKey, config)
  let response = http.send(request)
  try: apiRetireReleaseResponse(response)
  except ApiError as error: raise hexError(error)

proc unretireRelease*(package, version: string, apiKey: WriteActionCredentials,
                      config: Config, http: HttpClient) =
  let request = apiUnretireReleaseRequest(package, version, apiKey, config)
  let response = http.send(request)
  try: apiUnretireReleaseResponse(response)
  except ApiError as error: raise hexError(error)

proc removeApiKey*(hostname: string, config: Config, authKey: WriteActionCredentials,
                   http: HttpClient) =
  let request = apiRemoveApiKeyRequest(keyName(hostname), authKey, config)
  let response = http.send(request)
  try: apiRemoveApiKeyResponse(response)
  except ApiError as error: raise hexError(error)

proc publishDocumentation*(name: string, version: Version, archive: seq[byte],
                           apiKey: WriteActionCredentials, config: Config, http: HttpClient) =
  var request: HttpRequest
  try: request = apiPublishDocsRequest(name, $version, archive, apiKey, config)
  except ApiError as error: raise hexError(error)
  let response = http.send(request)
  try: apiPublishDocsResponse(response)
  except ApiError as error: raise hexError(error)
