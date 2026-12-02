## The cases of upstream's Erlang tests, for the Erlang oracle.
##
## Finds every `assert_erl!` call under `compiler-core/src/erlang/tests` (and
## in `erlang/tests.rs` itself) and writes one line per case, in the format of
## tests/differential/erlang: the name (`file:test`, with `#2` and so on when a
## test has several calls), the source, then package, module name and source
## of each dependency, separated by tabs and escaped as tools/lexdump.nim does.
##
##   nim r tools/erlcases.nim > build/erlang/cases.txt
##   nim r tools/erlcases.nim --all > build/erlang/more.txt
##
## With `--all` it takes instead the modules of the other tests of the whole
## `compiler-core` (`assert_js!`, `assert_ts_def!`, `assert_warning!`,
## `assert_no_warnings!`): more programs for the same generator. Those that do
## not compile for Erlang come back from the oracle as `failed`.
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
  let all = "--all" in commandLineParams()
  let macros =
    if all: @["assert_js", "assert_ts_def", "assert_warning", "assert_no_warnings"]
    else: @["assert_erl"]
  var files: seq[string]
  if all:
    for path in walkDirRec(refDir / "compiler-core/src", relative = true):
      if path.endsWith(".rs"):
        files.add "compiler-core/src/" & path.unixPath
  else:
    files.add "compiler-core/src/erlang/tests.rs"
    for path in walkDirRec(refDir / "compiler-core/src/erlang/tests", relative = true):
      if path.endsWith(".rs"):
        files.add "compiler-core/src/erlang/tests/" & path.unixPath
  var cases, skipped = 0
  var seen: CountTable[string]
  for file in files:
    for c in harvestFile(refDir, file):
      if c.macroName notin macros: continue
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
      if all: name = c.macroName & ":" & file.parentDir.splitPath.tail & "/" & name
      seen.inc name
      if seen[name] > 1: name.add "#" & $seen[name]
      var line = escapeBytes(name) & "\t" & escapeBytes(c.args[^1].text)
      for f in fields: line.add "\t" & escapeBytes(f)
      echo line
      inc cases
  if not all:
    # The one test of erlang/tests.rs that calls `compile_test_project`
    # itself, from a Windows path (the oracle knows it by its name).
    echo escapeBytes("tests:windows_file_escaping_bug") & "\t" &
      escapeBytes("pub fn main() { panic }")
    inc cases
  stderr.writeLine "erlcases: ", cases, " cases, ", skipped, " skipped"

main()
