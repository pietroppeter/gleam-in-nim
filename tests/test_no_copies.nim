## Copies that cost, caught before they ship: a `let` or `var` taken from a table of module
## interfaces copies the whole interface (every type, value and accessor of a module), where
## upstream's `.get` lends it for free. Read it in place: `template m: untyped = table[key]`.
## The porting guide's *Copies that cost*; the side quest *Hover over the corpus* found eleven
## of these after the rule was written, so the rule is now a test.
import std/[os, re, strutils, unittest]

const root = currentSourcePath().parentDir.parentDir

let copy = re"^\s*(let|var)\s+\w+(\s*:\s*\w+)?\s*=\s*[A-Za-z_.]*importableModules(\[\])?\["

proc copiesOfInterfaces*(): seq[string] =
  for path in walkDirRec(root / "src"):
    if not path.endsWith(".nim"): continue
    var n = 0
    for line in lines(path):
      inc n
      if line.contains(copy):
        result.add relativePath(path, root) & ":" & $n & ": " & line.strip

suite "no copies that cost":
  test "no module interface is copied out of its table":
    let found = copiesOfInterfaces()
    for f in found: echo "  ", f
    check found.len == 0
