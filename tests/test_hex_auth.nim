## port-part-of: compiler-cli/src/hex/auth.rs
## port-status: conformant
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2024 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), the file above.
#
# Upstream's two tests of the API key from the environment.
# tests/differential/hexcli runs the commands that sign in against a local
# fake Hex, beside the reference.

import std/[options, unittest]
import gleam_in_nim/hexpm
import gleam_in_nim/cli/hex/auth

suite "compiler-cli/src/hex/auth.rs":
  test "apiKeyCredentialsTrimsSurroundingWhitespace":
    check apiKeyCredentials("  secret\n") == some(Credentials(kind: cApiKey, value: "secret"))

  test "apiKeyCredentialsBlankIsNone":
    check apiKeyCredentials("  \n") == none(Credentials)
