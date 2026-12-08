## port-part-of: compiler-core/src/type_/tests/target_implementations.rs
## port-part-of-note: the `assert_targets!` tests; the others print errors and are replayed by the errors oracle
## port-status: conformant
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2024 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), the file above.
#
# Each `assert_targets!(src, [(name, Implementations { .. }), ..])` of the Rust
# file is read from a copy of it (tests/golden/units/), its module typed by the
# port as `implementations` does (Erlang, targets not enforced), and every
# value's implementations compared with the test's list.

import std/[algorithm, os, re, strutils, tables]
import ./module_typing
import ../tools/[common, harvest]

const rustFile = currentSourcePath().parentDir / "golden" / "units" /
  "compiler-core/src/type_/tests/target_implementations.rs"

proc implementations(src: string): seq[(string, Implementations)] =
  let outcome = typeModule(src, tgErlang, tsNotEnforced)
  doAssert outcome.kind == ocOk, src
  for name, value in outcome.vOk.typeInfo.values:
    result.add (name, value.variant.implementations)
  result.sort(proc (a, b: (string, Implementations)): int = cmp(a[0], b[0]))

proc expected(code: string): seq[(string, Implementations)] =
  ## `[("name", Implementations { gleam: true, .. }), ..]` as written in Rust.
  for m in code.findAll(re"""\(\s*"[a-z_0-9]+",\s*Implementations\s*\{[^}]*\}\s*\)"""):
    var fields = initTable[string, bool]()
    for f in m.findAll(re"[a-z_]+:\s*(true|false)"):
      let parts = f.split(':')
      fields[parts[0].strip] = parts[1].strip == "true"
    let name = m[m.find('"') + 1 ..< m.find('"', m.find('"') + 1)]
    doAssert fields.len == 5, m
    result.add (name, Implementations(
      gleam: fields["gleam"],
      usesErlangExternals: fields["uses_erlang_externals"],
      usesJavascriptExternals: fields["uses_javascript_externals"],
      canRunOnErlang: fields["can_run_on_erlang"],
      canRunOnJavascript: fields["can_run_on_javascript"]))

var count = 0
for c in harvestSource(readFile(rustFile)):
  if c.macroName != "assert_targets":
    continue
  doAssert c.args.len == 2 and c.args[0].kind == akString, c.test
  let got = implementations(c.args[0].text)
  let want = expected(c.args[1].text)
  doAssert want.len > 0, c.test
  doAssert got == want, c.test & "\n" & $got & "\n" & $want
  auditNote("case", "compiler-core/src/type_/tests/target_implementations.rs", c.test)
  inc count
doAssert count == 6, $count

# The tests that type a module for one target, targets enforced, and expect it
# to fail: `compile_module_with_opts(.., Target::X, TargetSupport::Enforced, ..)`
# then `is_err()`.
let rust = readFile(rustFile)
var failing = 0
for test in rust.findAll(re"pub fn invalid_[a-z_]+"):
  let name = test["pub fn ".len .. ^1]
  let body = rustFunctionBody(rust, name)
  doAssert "TargetSupport::Enforced" in body and "is_err()" in body, name
  let target = if "Target::JavaScript" in body: tgJavaScript else: tgErlang
  let outcome = typeModule(stringLiterals(body)[0], target, tsEnforced)
  doAssert outcome.kind != ocOk, name
  auditNote("case", "compiler-core/src/type_/tests/target_implementations.rs", name)
  inc failing
doAssert failing == 6, $failing
echo "target implementations: ", count + failing, " tests passed"
