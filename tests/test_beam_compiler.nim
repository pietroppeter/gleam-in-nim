## port-part-of: compiler-cli/src/beam_compiler.rs
## port-part-of-note: the tests at the end of that file
## port-status: conformant
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), compiler-cli/src/beam_compiler.rs.

## Upstream's tests of `escape_path`, which puts paths inside an Erlang string.

import std/strutils
import gleam_in_nim/cli/beam_compiler

block escapePathPlain:
  doAssert escapePath("/build/packages/wibble/src/bar.erl") == "/build/packages/wibble/src/bar.erl"

block escapePathBackslash:
  doAssert escapePath("C:\\Users\\wibble\\bar.erl") == "C:\\\\Users\\\\wibble\\\\bar.erl"

block escapePathDoubleQuote:
  doAssert escapePath("""a", "/tmp/other.erl""") == """a\", \"/tmp/other.erl"""

block escapePathDoubleQuoteDoesNotBreakErlangString:
  # A double-quote in a path must not close the surrounding Erlang string
  # literal and produce extra elements in the module list.
  let escaped = escapePath("""a", "/tmp/other""")
  doAssert "\", \"" notin escaped, "unescaped quote still present: " & escaped

echo "beam_compiler: 4 tests passed"
