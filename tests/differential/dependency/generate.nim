## Random package universes for the differential test of dependency resolution
## (see run.sh): one JSON object per line, in the shape src/main.rs describes.
##
##   generate SEED COUNT
##
## A universe is small on purpose (two to seven packages, one to five releases
## each, version numbers up to 3), so that requirements collide: about a third
## of the universes have no solution, and those are the interesting ones,
## because `gleam` then prints how the solver got there.
import std/[os, random, strutils, json, tables]

const names = ["a", "b", "c", "d", "e", "f", "g"]

proc version(rng: var Rand): string =
  result = $rng.rand(2) & "." & $rng.rand(3) & "." & $rng.rand(1)
  if rng.rand(7) == 0: result.add "-rc" & $rng.rand(1 .. 2)
  if rng.rand(15) == 0: result.add "+b" & $rng.rand(1 .. 2)

proc requirement(rng: var Rand): string =
  let (major, minor) = (rng.rand(2), rng.rand(3))
  # Half of the time a requirement anything can meet, or there is rarely a solution.
  if rng.rand(1) == 0: return (if rng.rand(1) == 0: ">= 0.0.0" else: "< " & $(major + 2) & ".0.0")
  case rng.rand(11)
  of 0, 1, 2: "~> " & $major & "." & $minor
  of 3: "~> " & $major & "." & $minor & "." & $rng.rand(1)
  of 4, 5: ">= " & $major & "." & $minor & ".0 and < " & $(major + 1) & ".0.0"
  of 6: ">= " & $major & "." & $minor & ".0"
  of 7: "< " & $(major + 1) & "." & $minor & ".0"
  of 8: (if rng.rand(1) == 0: "== " else: "") & rng.version()
  of 9: "~> " & $major & ".0 or ~> " & $(major + 1) & "." & $minor
  of 10: "!= " & rng.version()
  else: "> " & $major & "." & $minor & ".0-rc1"

proc universe(rng: var Rand): JsonNode =
  let count = rng.rand(2 .. names.len)
  var packages = newJObject()
  var released: Table[string, seq[string]]
  for name in names[0 ..< count]:
    # Now and then a package that others ask for is not in the repository.
    if rng.rand(60) == 0: continue
    var releases = newJArray()
    var seen: seq[string]
    for _ in 1 .. rng.rand(2 .. 6):
      let version = rng.version()
      # One release per version (the build metadata does not make another).
      if version.split('+')[0] in seen: continue
      seen.add version.split('+')[0]
      var requirements = newJArray()
      var required: seq[string]
      for _ in 1 .. rng.rand(0 .. 3):
        let other = names[rng.rand(count - 1)]
        if other == name or other in required: continue
        required.add other
        requirements.add %*[other, rng.requirement(), rng.rand(4) == 0]
      releases.add %*{"version": version, "retired": rng.rand(20) == 0, "requirements": requirements}
      released.mgetOrPut(name, @[]).add version
    packages[name] = releases
  var requirements = newJArray()
  var required: seq[string]
  for _ in 1 .. rng.rand(1 .. 3):
    let name = names[rng.rand(count - 1)]
    if name in required: continue
    required.add name
    requirements.add %*[name, rng.requirement()]
  var locked = newJObject()
  if rng.rand(3) == 0:
    for name, versions in released:
      if rng.rand(3) == 0: locked[name] = %versions[rng.rand(versions.high)]
  %*{"root": "app", "requirements": requirements, "locked": locked, "packages": packages}

when isMainModule:
  var rng = initRand(parseInt(paramStr(1)))
  for _ in 1 .. parseInt(paramStr(2)):
    echo rng.universe()
