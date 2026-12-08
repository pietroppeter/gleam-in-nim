## port-of: compiler-cli/src/fix.rs
## port-status: verified
##
## `gleam fix` has no tests upstream. These are the cases of
## `tests/golden/fix/cases.jsonl`, the reference `gleam fix` recorded by
## `tests/differential/fix/record.py` on small projects: each is played here in
## process, and gleam.toml afterwards and the exit code must be the reference's.
## (`record.py check build/gleamc ...` also compares the output, byte for byte.)
import std/[json, os, strutils, unittest]
import gleam_in_nim/[error, paths]
import gleam_in_nim/cli/fix

const golden = currentSourcePath().parentDir / "golden" / "fix" / "cases.jsonl"

suite "gleam fix":
  test "setGleamRequirement keeps the key, drops the old value and its comment":
    check setGleamRequirement("name = \"p\"\ngleam = \">= 1.0.0\" # old\n", ">= 1.4.0") ==
      "name = \"p\"\ngleam = \">= 1.4.0\"\n"
    check setGleamRequirement("gleam=\"~> 1.0\"\r\nx = 1", ">= 1.4.0") ==
      "gleam= \">= 1.4.0\"\nx = 1\n"
    check setGleamRequirement("name = \"p\"\n\n[dependencies]\n", ">= 1.4.0") ==
      "name = \"p\"\ngleam = \">= 1.4.0\"\n\n[dependencies]\n"

  test "the reference's gleam fix, case by case":
    var same = 0
    var total = 0
    let previous = getCurrentDir()
    for line in lines(golden):
      let c = parseJson(line)
      if c["label"].getStr == "erlang target": continue # needs `escript` missing on purpose
      inc total
      let root = getTempDir() / "gleam-in-nim-fix-" & $getCurrentProcessId()
      removeDir(root)
      createDir(root / "src")
      writeFile(root / "gleam.toml", c["before"].getStr)
      writeFile(root / "src" / "p.gleam", c["code"].getStr)
      var exit = 0
      setCurrentDir(root)
      try:
        fix.run(newProjectPaths(root))
      except CompileFailure:
        exit = 1
      finally:
        setCurrentDir(previous)
      let after = readFile(root / "gleam.toml")
      if exit == c["exit"].getInt and after == c["toml"].getStr: inc same
      else: echo "  DIFFERENT: ", c["label"].getStr, " exit ", exit, " toml ", after.escape
      removeDir(root)
    echo "  fix: ", same, " of ", total, " cases identical"
    check same == total
