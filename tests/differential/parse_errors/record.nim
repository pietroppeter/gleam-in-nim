## Records upstream's syntax error snapshots for tests/test_parse_errors.nim
## to replay without a Gleam checkout (CI has none).
##
##   nim r tests/differential/parse_errors/record.nim
##
## Reads every `.snap` of compiler-core/src/parse/snapshots that has an
## `----- ERROR` section, finds whether its source comes from
## `assert_module_error!` (a module) or `assert_error!` (statements) among
## the calls of compiler-core/src/parse/tests.rs, and writes
## tests/golden/parse_errors/cases.txt: per case three lines, the mode, the
## source and the expected error, bytes escaped as in tools/lexdump.nim.

import std/[os, strutils, tables]
import ../../../tools/[common, harvest, lexdump, snapshots]

const golden = currentSourcePath().parentDir.parentDir.parentDir / "golden" / "parse_errors"

proc main() =
  let refDir = refDirFrom("")
  var modeOf: Table[string, string]
  for c in harvestFile(refDir, "compiler-core/src/parse/tests.rs"):
    if c.args.len > 0 and c.args[0].kind == akString:
      if c.macroName == "assert_module_error": modeOf[c.args[0].text] = "module"
      elif c.macroName == "assert_error": modeOf[c.args[0].text] = "statements"
  var lines: seq[string]
  var count, unknown = 0
  for path in snapPaths(refDir, "compiler-core/src/parse/snapshots"):
    let snap = loadSnap(refDir, path)
    if not snap.has("ERROR"): continue
    let source = snap.section("SOURCE CODE")
    var mode = modeOf.getOrDefault(source)
    if mode == "":
      # The snapshot drops the source's trailing empty lines: try them back.
      for key, m in modeOf:
        if key.strip(leading = false, chars = {'\n'}) == source:
          mode = m
          lines.add mode
          lines.add escapeBytes(key)
          break
      if mode == "":
        inc unknown
        echo "ERROR no assert_*error! call for ", path
        continue
    else:
      lines.add mode
      lines.add escapeBytes(source)
    lines.add escapeBytes(snap.section("ERROR"))
    inc count
  createDir golden
  writeFile golden / "cases.txt", lines.join("\n") & "\n"
  echo "recorded ", count, " cases in ", golden, ", ", unknown, " without a source"

main()
