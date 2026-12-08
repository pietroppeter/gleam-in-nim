## speed: how long compilers take to compile packages with `compile-package`.
##
##   nim r -d:release tools/speed.nim [options] NAME=BINARY ...
##
##   options: --runs:N        runs per package and compiler (default 5); the median is kept
##            --cases:FILE    the packages, as `tools/golden.nim list` writes them (only the
##                            erlang ones are timed); default: gleam_stdlib alone
##            --out:FILE      write the results as JSON (default: print only)
##
## Each compiler compiles each package to Erlang (`--no-beam`) into a fresh folder, one
## run at a time, compilers interleaved so that a busy machine slows them alike. The
## JSON holds, per compiler, the median wall time of every package in seconds.
## The side quest *Where the time goes* made it; its post reads the JSON.
import std/[algorithm, json, monotimes, os, osproc, streams, strutils, tables, times]

type Case = object
  id, package, lib: string
  args: seq[string]

proc stdlibCase(): Case =
  let root = currentSourcePath().parentDir.parentDir
  let p = root / ".corpus-cache" / "gleam-lang__stdlib"
  Case(id: "gleam-lang__stdlib__gleam_stdlib", package: p, lib: p / "build" / "dev" / "erlang",
       args: @["--no-beam"])

proc readCases(path: string): seq[Case] =
  for line in lines(path):
    if line.strip.len == 0: continue
    let j = parseJson(line)
    if j["target"].getStr != "erlang": continue
    var c = Case(id: j["id"].getStr, package: j["package"].getStr, lib: j["lib"].getStr)
    for a in j{"args"}.getElems: c.args.add a.getStr
    result.add c

proc timeOnce(binary: string, c: Case, outDir: string): float =
  removeDir(outDir)
  var args = @["compile-package", "--target", "erlang", "--package", c.package,
               "--out", outDir, "--lib", c.lib]
  args.add c.args
  let start = getMonoTime()
  let p = startProcess(binary, args = args, options = {poStdErrToStdOut})
  discard p.outputStream.readAll()
  let code = p.waitForExit()
  p.close()
  result = (getMonoTime() - start).inNanoseconds.float / 1e9
  if code != 0: echo "ERROR ", binary, " failed on ", c.id

proc median(xs: seq[float]): float =
  let s = xs.sorted
  s[s.len div 2]

proc main() =
  var runs = 5
  var casesPath, outPath = ""
  var compilers: seq[(string, string)]
  for arg in commandLineParams():
    if arg.startsWith("--runs:"): runs = parseInt(arg[7 .. ^1])
    elif arg.startsWith("--cases:"): casesPath = arg[8 .. ^1]
    elif arg.startsWith("--out:"): outPath = arg[6 .. ^1]
    elif '=' in arg:
      let parts = arg.split('=', 1)
      compilers.add (parts[0], absolutePath(parts[1]))
    else: quit "usage: speed [--runs:N] [--cases:FILE] [--out:FILE] NAME=BINARY ..."
  if compilers.len == 0: quit "speed: no compiler given"
  let cases = if casesPath.len > 0: readCases(casesPath) else: @[stdlibCase()]
  let tmp = getTempDir() / "gleam-speed"
  var results = newJObject()
  var totals = initTable[string, float]()
  for (name, _) in compilers:
    results[name] = newJObject()
    totals[name] = 0.0
  for c in cases:
    var samples = initTable[string, seq[float]]()
    for r in 1 .. runs:
      for (name, binary) in compilers:
        samples.mgetOrPut(name, @[]).add timeOnce(binary, c, tmp / name)
    for (name, _) in compilers:
      let m = median(samples[name])
      results[name][c.id] = %m
      totals[name] += m
  removeDir(tmp)
  if outPath.len > 0: writeFile(outPath, results.pretty & "\n")
  for (name, _) in compilers:
    echo name, ": ", cases.len, " packages, ", formatFloat(totals[name], ffDecimal, 2), " s (median of ", runs, ")"

main()
