## Copies that cost, caught before they ship: a `let` or `var` taken from a table of module
## interfaces copies the whole interface (every type, value and accessor of a module), where
## upstream's `.get` lends it for free. Read it in place: `template m: untyped = table[key]`.
## The porting guide's *Copies that cost*; the side quest *Hover over the corpus* found eleven
## of these after the rule was written, so the rule is now a test.
import std/[os, re, strutils, unittest]
import gleam_in_nim/rust_enum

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

let loopOverAField = re"^\s*for\s+.+\s+in\s+(?!inPlace\(|\d)"

proc loopsThatCopy*(): seq[string] =
  ## `findNode` walks the whole module for every request of the language server. A
  ## `for x in self.vCall.arguments` there copied the sequence, and every subtree in it, before
  ## the first step (the post *A language server that borrows*): its loops go through
  ## `inPlace`, a view, or count with an index.
  let path = root / "src" / "gleam_in_nim" / "located.nim"
  var n = 0
  for line in lines(path):
    inc n
    if line.contains(loopOverAField):
      result.add relativePath(path, root) & ":" & $n & ": " & line.strip

type Counted = object
  ## Counts its copies: a stand-in for a statement or a clause.
  items: seq[int]

var copiesOfCounted = 0

proc `=copy`(a: var Counted, b: Counted) =
  inc copiesOfCounted
  a.items = b.items

proc lengthOf(x: Counted): int = x.items.len

proc lastLength(xs: seq[Counted]): int =
  lengthOf(xs[^1])

suite "no copies that cost":
  test "xs[^1] on a seq borrows the element (rust_enum's overload)":
    # System's `[](openArray, BackwardsIndex)` returns `T`: without the overload
    # this copies the element (the post *A faster type checker*).
    let xs = @[Counted(items: @[1, 2]), Counted(items: @[3])]
    copiesOfCounted = 0
    check lastLength(xs) == 1
    check copiesOfCounted == 0
    var ys = @[Counted(items: @[1])]
    ys[^1].items.add 2
    check ys[^1].items == @[1, 2]

  test "no module interface is copied out of its table":
    let found = copiesOfInterfaces()
    for f in found: echo "  ", f
    check found.len == 0

  test "findNode loops over the tree without copying it":
    let found = loopsThatCopy()
    for f in found: echo "  ", f
    check found.len == 0
