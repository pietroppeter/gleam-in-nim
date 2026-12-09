## port-part-of: compiler-core/src/type_/tests.rs
## port-part-of-note: the `assert_module_infer!` tests that load other modules first, and the `assert_js_module_infer!` tests, from every file of compiler-core/src/type_/tests/
## port-status: conformant
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2018 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace), the file above.
#
# The cases are upstream's, harvested by tools/moduleinfercases.nim into
# tests/golden/types/module_infer_deps.jsonl: the modules to load, the module
# to type, and the public values with the types the test expects. The port
# types them as `compile_module_with_opts` does (tests/module_typing.nim) and
# prints each type with its pretty printer.

import std/[json, os, strutils]
import ./module_typing
import ../tools/common

const golden = currentSourcePath().parentDir / "golden" / "types" / "module_infer_deps.jsonl"

var count = 0
for line in readFile(golden).splitLines:
  if line.len == 0: continue
  let c = parseJson(line)
  var deps: seq[DependencyModule]
  for d in c["deps"]: deps.add (d[0].getStr, d[1].getStr, d[2].getStr)
  var expected: seq[(string, string)]
  for e in c["expected"]: expected.add (e[0].getStr, e[1].getStr)
  let target = if c["target"].getStr == "javascript": tgJavaScript else: tgErlang
  let outcome = typeModule(c["src"].getStr, target, tsNotEnforced, deps)
  let test = c["test"].getStr
  doAssert outcome.kind == ocOk, test & ": should successfully infer"
  let got = outcome.vOk.publicValueTypes
  doAssert got == expected, test & "\n  got:      " & $got & "\n  expected: " & $expected
  auditNote("case", c["file"].getStr, test)
  inc count
doAssert count == 24, $count
echo "module infer (with dependencies, or for JavaScript): ", count, " tests passed"
