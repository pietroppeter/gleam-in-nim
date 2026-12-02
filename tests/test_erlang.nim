# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2026 The gleam-in-nim contributors

## The Erlang code generator (`erlang.nim`) against upstream's, on recorded
## cases: typed modules from upstream's tests, and what upstream's generator
## makes of them (Erlang source, binary output, record headers). Recorded by
## `tools/erlgen.sh golden` from the Erlang oracle (tests/differential/erlang),
## so CI needs no cargo. `tools/erlgen.sh` compares every case, not only these.
import std/[os, strutils, tables, unittest]
import ../tools/erlgencheck

const golden = currentSourcePath().parentDir / "golden" / "erlang"

for prefix in ["assert_erl", "other_tests"]:
  suite "erlang generator: " & prefix:
    let sources = readSources(golden / prefix & ".txt")
    let cases = readOracle(golden / prefix & ".expected")
    test $cases.len & " recorded cases":
      check cases.len > 50
      var bad: seq[string]
      for c in cases:
        let problems = differences(c, generate(c, sources[c.name]))
        if problems.len > 0:
          bad.add c.name & ": different " & problems.join(", ")
      if bad.len > 0:
        echo bad.join("\n")
      check bad.len == 0
