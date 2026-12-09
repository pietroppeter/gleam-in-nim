## port-of: compiler-cli/src/owner.rs
## port-status: verified
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2025 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-cli/src/owner.rs.

## `gleam hex owner add` and `gleam hex owner transfer`.

import ../hexpm
import ../io/tar_http
import ../hex as corehex
import ./[cli, http]
import ./hex/auth

proc add*(package, newOwnerUsernameOrEmail: string, level: OwnerLevel) =
  let http = newHttpClient()
  let hexConfig = newConfig()
  let credentials = newHexAuthentication(http, hexConfig).getOrCreateApiCredentials()
  printAddingOwner()
  corehex.addOwner(writeCredentials(credentials), package, newOwnerUsernameOrEmail, level,
                   hexConfig, http)
  printAddedOwner()

proc transfer*(package, newOwnerUsernameOrEmail: string) =
  echo "Transferring ownership of this package will remove all current owners and make\n" &
    newOwnerUsernameOrEmail & " its new owner.\nDo you wish to transfer ownership of `" &
    package & "` to " & newOwnerUsernameOrEmail & "?"
  if not confirmWithText(package):
    echo "Not transferring ownership."
    return
  let http = newHttpClient()
  let hexConfig = newConfig()
  let credentials = newHexAuthentication(http, hexConfig).getOrCreateApiCredentials()
  printTransferringOwnership()
  corehex.transferOwner(writeCredentials(credentials), package, newOwnerUsernameOrEmail,
                        hexConfig, newHttpClient())
  printTransferredOwnership()
