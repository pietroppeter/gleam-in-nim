## Writes random package universes for the differential test of pubgrub, one
## per block, on stdout: `nim r generate.nim SEED COUNT`.
##
## ```
## root p0 0               the package and version to solve for
## p0 0 p1=i1-e3 p2=u-u    a package, a version and its dependencies
## p1 2 !                  a version whose dependencies are unavailable
## end
## ```
##
## A range is `0` (empty) or segments joined by `|`; a segment is two bounds
## joined by `-`, each `u` (unbounded), `iN` (N included) or `eN` (N
## excluded). Segments may be empty or overlap: the ranges are built with
## `from_range_bounds` and `union`, as the crate's users do.

import std/[random, os, strutils]

proc bound(r: var Rand): string =
  case r.rand(5)
  of 0: "u"
  of 1, 2, 3: "i" & $r.rand(6)
  else: "e" & $r.rand(6)

proc range(r: var Rand): string =
  case r.rand(9)
  of 0: "0"
  of 1, 2, 3: "u-u"
  else:
    var segments: seq[string]
    for _ in 0 .. r.rand(2):
      segments.add bound(r) & "-" & bound(r)
    segments.join("|")

proc universe(r: var Rand): string =
  let count = 2 + r.rand(6)
  result = "root p0 0\n"
  for p in 0 ..< count:
    var versions: seq[int]
    if p == 0: versions.add 0
    else:
      for v in 0 .. 6:
        if r.rand(2) == 0: versions.add v
    # Some packages have no versions at all.
    if p > 0 and r.rand(7) == 0: versions.setLen(0)
    for v in versions:
      var line = "p" & $p & " " & $v
      # Some versions are unavailable, as a retired release is for Gleam.
      if p > 0 and r.rand(9) == 0:
        result.add line & " !\n"
        continue
      # The root always depends on something.
      let deps = if p == 0: 1 + r.rand(2) else: r.rand(3)
      for _ in 0 ..< deps:
        # May name a package that is never listed, or the root (the root
        # itself too: that is how a tree reaches "we are solving
        # dependencies of" the root).
        let dep = if r.rand(9) == 0: 0 else: r.rand(count)
        if dep == p and p != 0: continue
        line.add " p" & $dep & "=" & range(r)
      result.add line & "\n"
  result.add "end\n"

when isMainModule:
  var r = initRand(parseInt(paramStr(1)))
  let count = parseInt(paramStr(2))
  var output = ""
  for _ in 0 ..< count:
    output.add universe(r)
  stdout.write output
