## Tests of the reference tracker (`src/gleam_in_nim/reference_tracker.nim`).
##
## Upstream tests it through the type checker (the tests of unused values and
## imports, and of the language server's renaming). Here it is replayed
## against upstream's own `ReferenceTracker`: 300 random scripts of calls,
## with what the Rust recorded, from `tools/typecheck.sh golden`
## (`tools/typecheck.sh refs COUNT SEED` runs the comparison live).
import std/[os, strutils, unittest]
import ../tools/refdump

const golden = currentSourcePath().parentDir / "golden" / "types"

suite "reference tracker: against upstream's":
  test "random scripts of calls":
    let scripts = readScripts(readFile(golden / "refs.txt"))
    let expected = readFile(golden / "refs.expected")
    check scripts.len == 300
    check answer(scripts) == expected
