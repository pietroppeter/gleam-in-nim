## The Nim half of the differential test of reading gleam.toml and manifest.toml: answers each
## document the way the Rust driver (src/main.rs) does, `OK` and the value as serde_json writes
## it, or `ERR` and the error as toml renders it, one line per document, so the two can be
## compared line by line. `tests/test_manifest.nim` uses `answerHex` on the committed cases;
## run.sh runs this file on fresh ones:  driver MODE CASES EXPECTED
import std/strutils
when isMainModule: import std/os
import ../../../src/gleam_in_nim/[config, manifest, rust_debug, toml]

proc esc(s: string): string = s.replace("\\", "\\\\").replace("\n", "\\n").replace("\r", "\\r")

proc answer*(mode, input: string): string =
  ## What the Rust driver prints for one document.
  case mode
  of "manifest":
    let r = parseManifest(input)
    if r.isOk: esc("OK " & serdeJson(r.value.toJson)) else: esc("ERR " & $r.error)
  of "config":
    let r = parsePackageConfig(input)
    if r.isOk: esc("OK " & serdeJson(r.value.toJson)) else: esc("ERR " & $r.error)
  else: raiseAssert "unknown mode " & mode

proc answerHex*(mode, line: string): string = answer(mode, parseHexStr(line.strip))

when isMainModule:
  let mode = paramStr(1)
  let cases = readFile(paramStr(2)).splitLines
  let expected = readFile(paramStr(3)).splitLines
  var failed = 0
  var n = 0
  for i in 0 ..< cases.len:
    if cases[i].len == 0: continue
    inc n
    let got = answerHex(mode, cases[i])
    if i >= expected.len or got != expected[i]:
      inc failed
      if failed <= 5:
        echo "ERROR ", mode, " case ", i + 1, ": ", parseHexStr(cases[i]).escape
        echo "  rust: ", (if i < expected.len: expected[i] else: "(none)")
        echo "  nim:  ", got
  echo mode, ": ", n, " documents, ", failed, " differ from the reference"
  if failed > 0: quit 1
