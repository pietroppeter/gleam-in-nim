## Records what the reference `gleam format` makes of upstream's own formatter
## tests, for tests/test_format.nim to replay without Rust or a Gleam binary.
##
##   nim r tests/differential/format/record.nim
##
## Reads the sources of every `assert_format*!` call in `format/src` of the
## pinned checkout (reference/gleam or $GLEAM_REF), runs `gleam format --stdin`
## ($GLEAM_BIN, or `gleam` on the PATH) on each, and writes
## tests/golden/format/sources.txt and expected.txt: one case per line, bytes
## escaped as in tools/lexdump.nim; a source the reference refuses is `error`.
##
## For any other source (the snapshots, a corpus), `tools/difftest.nim format
## --candidate:build/gleamfmt` compares the two live.

import std/[os, osproc, sets, streams, strutils]
import ../../../tools/[common, harvest, lexdump]

const golden = currentSourcePath().parentDir.parentDir.parentDir / "golden" / "format"

proc main() =
  let refDir = refDirFrom("")
  let bin = getEnv("GLEAM_BIN", "gleam")
  var sources, expected: seq[string]
  var seen: HashSet[string]
  for file in rustFiles(refDir, "format/src"):
    for c in harvestFile(refDir, file):
      if c.macroName.startsWith("assert_format") and c.args.len > 0 and c.args[0].kind == akString:
        let source = c.args[0].text
        if source in seen: continue
        seen.incl source
        let process = startProcess(bin, args = ["format", "--stdin"], options = {poUsePath})
        process.inputStream.write source
        process.inputStream.close()
        let output = process.outputStream.readAll
        let code = process.waitForExit
        process.close()
        sources.add escapeBytes(source)
        expected.add(if code == 0: escapeBytes(output) else: "error")
  createDir golden
  writeFile golden / "sources.txt", sources.join("\n") & "\n"
  writeFile golden / "expected.txt", expected.join("\n") & "\n"
  echo "recorded ", sources.len, " cases in ", golden

main()
