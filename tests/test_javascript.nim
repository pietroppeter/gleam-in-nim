# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The gleam-in-nim contributors

## The JavaScript code generator (`javascript.nim`) and its TypeScript
## declarations against upstream's, on recorded cases: typed modules from
## upstream's tests, and what upstream makes of them. Recorded by
## `tools/jsgen.sh golden` from the JavaScript oracle
## (tests/differential/javascript), so CI needs no cargo. `tools/jsgen.sh`
## compares every case, and upstream's snapshots, not only these.
import std/[os, strutils, tables, unittest]
import ../tools/[erlgencheck, jsgencheck]

const golden = currentSourcePath().parentDir / "golden" / "javascript"

for prefix in ["assert_js", "other_tests"]:
  suite "javascript generator: " & prefix:
    let sources = readSources(golden / prefix & ".txt")
    let cases = readJsOracle(golden / prefix & ".expected")
    test $cases.len & " recorded cases":
      check cases.len > 50
      var bad: seq[string]
      for c in cases:
        if not c.ok: continue
        if generateJs(c, sources[c.name]) != c.javascript:
          bad.add c.name & ": different JavaScript"
        if generateTs(c) != c.typescript:
          bad.add c.name & ": different TypeScript declarations"
      if bad.len > 0:
        echo bad.join("\n")
      check bad.len == 0
