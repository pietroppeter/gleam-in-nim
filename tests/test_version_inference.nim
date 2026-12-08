## port-part-of: compiler-core/src/type_/tests/version_inference.rs
## port-part-of-note: the `infer_version` tests; the ones with a Gleam version range print warnings and are replayed by the errors oracle
## port-status: conformant
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2024 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), the file above.
#
# Each test `let version = infer_version("src"); assert_eq!(version,
# Version::new(A, B, C))` is read from a copy of the Rust file
# (tests/golden/units/), its module typed by the port, and the module's
# minimum required Gleam version compared with the test's.

import std/[os, re, strutils]
import ./module_typing
import gleam_in_nim/hexpm/version
import ../tools/[common, harvest]

const rustFile = currentSourcePath().parentDir / "golden" / "units" /
  "compiler-core/src/type_/tests/version_inference.rs"

let rust = readFile(rustFile)
var count = 0
for m in rust.findAll(re"#\[test\]\s*fn [a-z0-9_]+"):
  let name = m.split(' ')[^1]
  let body = rustFunctionBody(rust, name)
  if "infer_version(" notin body:
    continue
  var parts: array[3, string]
  doAssert body.find(re"Version::new\((\d+),\s*(\d+),\s*(\d+)\)", parts) >= 0, name
  let want = Version.new(parts[0].parseInt.uint32, parts[1].parseInt.uint32, parts[2].parseInt.uint32)
  let outcome = typeModule(stringLiterals(body)[0])
  doAssert outcome.kind == ocOk, name
  let got = outcome.vOk.typeInfo.minimumRequiredVersion
  doAssert got == want, name & ": " & $got & ", expected " & $want
  auditNote("case", "compiler-core/src/type_/tests/version_inference.rs", name)
  inc count
doAssert count == 33, $count
echo "version inference: ", count, " tests passed"
