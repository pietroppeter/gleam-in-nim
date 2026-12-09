## port-of: compiler-cli/src/hex.rs
## port-status: verified
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-cli/src/hex.rs.

## The Hex commands that act on a release: retire, unretire, revert, and
## signing in (`gleam hex authenticate`).

import std/options
import ../[hexpm, paths]
import ../io/tar_http
import ../hex as corehex
import ./[cli, config, http]
import ./hex/auth

export auth.HexAuthentication, auth.newHexAuthentication, auth.readEnvReadonlyApiKey,
  auth.getOrCreateApiCredentials, auth.createAndStoreNewCredentialsViaOauth,
  auth.writeCredentials

proc credentials(http: HttpClient, config: Config): Credentials =
  newHexAuthentication(http, config).getOrCreateApiCredentials()

proc retire*(package, version: string, reason: RetirementReason, message: Option[string]) =
  let config = newConfig()
  let http = newHttpClient()
  let credentials = credentials(http, config)
  corehex.retireRelease(package, version, reason, message, writeCredentials(credentials),
                        config, http)
  printRetired(package, version)

proc unretire*(package, version: string) =
  let http = newHttpClient()
  let config = newConfig()
  let credentials = credentials(http, config)
  corehex.unretireRelease(package, version, writeCredentials(credentials), config, http)
  printUnretired(package, version)

proc revert*(paths: ProjectPaths, package, version: Option[string]) =
  var package = package
  var version = version
  if package.isSome and version.isSome: discard
  elif package.isNone and version.isSome:
    package = some(readRootConfig(paths).name)
  elif package.isSome and version.isNone:
    version = some(ask("Which version of package " & package.get & " do you want to revert?"))
  else:
    # the root config once rather than twice
    let config = readRootConfig(paths)
    package = some(config.name)
    version = some($config.version)
  let (package2, version2) = (package.get, version.get)
  if not confirm("Do you wish to revert " & package2 & " version " & version2 & "?"):
    echo "Not reverting."
    return
  let hexConfig = newConfig()
  let http = newHttpClient()
  let credentials = credentials(http, hexConfig)
  var request: HttpRequest
  try: request = apiRevertReleaseRequest(package2, version2, writeCredentials(credentials), hexConfig)
  except ApiError as error: raise hexError(error)
  let response = http.send(request)
  try: apiRevertReleaseResponse(response)
  except ApiError as error: raise hexError(error)
  echo package2 & " " & version2 & " has been removed from Hex"

proc authenticate*() =
  let http = newHttpClient()
  let config = newConfig()
  let credentials = newHexAuthentication(http, config).createAndStoreNewCredentialsViaOauth()
  let request = getMeRequest(credentials, config)
  let response = http.send(request)
  var me: Me
  try: me = getMeResponse(response)
  except ApiError as error: raise hexError(error)
  echo "\nSuccessfully logged in as " & me.username
