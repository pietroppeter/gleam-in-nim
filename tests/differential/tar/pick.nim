## Picks the tarballs of the differential test of unpacking (fetch.sh): for
## COUNT packages of the registry records that tests/differential/hexpm
## fetched (a fixed seed), plus a few that Gleam projects use every day, the
## newest release. Prints `NAME<TAB>VERSION<TAB>CHECKSUM` lines.
import std/[algorithm, os, random, sequtils, strutils]
import gleam_in_nim/[hex, hexpm]

let count = if paramCount() >= 1: parseInt(paramStr(1)) else: 300
let dir = currentSourcePath.parentDir / ".." / "hexpm" / "cache" / "packages"
var names = toSeq(walkDir(dir, relative = true)).mapIt(it.path).sorted
var r = initRand(1)
r.shuffle(names)
var picked = names[0 ..< min(count, names.len)]
for name in ["gleam_stdlib", "gleam_otp", "gleam_erlang", "gleam_json", "lustre", "wisp", "mist",
    "gleam_http", "gleeunit", "phoenix", "plug", "jason"]:
  if name notin picked and fileExists(dir / name): picked.add name
for name in picked.sorted:
  let body = cast[seq[byte]](readFile(dir / name))
  try:
    let package = repositoryV2GetPackageResponse(HttpResponse(status: 200, body: body), hexpmPublicKey)
    if package.releases.len == 0: continue
    var newest = package.releases[0]
    for release in package.releases:
      if release.version > newest.version: newest = release
    if newest.outerChecksum.len == 0: continue
    echo name, "\t", newest.version, "\t", newest.outerChecksum.mapIt(it.toHex(2)).join
  except ApiError:
    discard
