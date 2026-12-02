## The cases of upstream's Erlang tests, for the Erlang oracle.
##
## Finds every `assert_erl!` call under `compiler-core/src/erlang/tests` (and
## in `erlang/tests.rs` itself) and writes one line per case, in the format of
## tests/differential/erlang: the name (`file:test`, with `#2` and so on when a
## test has several calls), the source, then package, module name and source
## of each dependency, separated by tabs and escaped as tools/lexdump.nim does.
##
##   nim r tools/erlcases.nim > build/erlang/cases.txt
##
## A call whose arguments are not all string literals (a `&format!(...)`, a
## constant) cannot be replayed and is counted as skipped.
import std/[os, strutils, tables]
import common, harvest, lexdump

proc dependency(code: string): seq[string] =
  ## `("package", "name", "source")` written as Rust: its three literals.
  let inner = harvestSource("assert_x!" & code)
  if inner.len != 1 or inner[0].args.len != 3: return @[]
  for arg in inner[0].args:
    if arg.kind != akString: return @[]
    result.add arg.text

proc main() =
  let refDir = refDirFrom("")
  var files = @["compiler-core/src/erlang/tests.rs"]
  for path in walkDirRec(refDir / "compiler-core/src/erlang/tests", relative = true):
    if path.endsWith(".rs"):
      files.add "compiler-core/src/erlang/tests/" & path.unixPath
  var cases, skipped = 0
  var seen: CountTable[string]
  for file in files:
    for c in harvestFile(refDir, file):
      if c.macroName != "assert_erl": continue
      var fields: seq[string]
      var ok = c.args.len >= 1 and c.args[^1].kind == akString
      for arg in c.args[0 ..< ^1]:
        let dep = if arg.kind == akCode: dependency(arg.text) else: @[]
        if dep.len != 3: ok = false
        fields.add dep
      if not ok:
        inc skipped
        continue
      var name = file.splitFile.name & ":" & c.test
      seen.inc name
      if seen[name] > 1: name.add "#" & $seen[name]
      var line = escapeBytes(name) & "\t" & escapeBytes(c.args[^1].text)
      for f in fields: line.add "\t" & escapeBytes(f)
      echo line
      inc cases
  stderr.writeLine "erlcases: ", cases, " cases, ", skipped, " skipped"

main()
