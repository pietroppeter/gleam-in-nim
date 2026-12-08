## Compares the port's cache metadata (`.cache_meta`: XXH3 fingerprint and
## bitcode) with the crates of the reference compiler, through the driver of
## tests/differential/cachemeta.
##
##   nim r -d:release tools/cachemetacheck.nim [--cases:N] [--seed:S]
##
## Builds the driver (cargo, nightly toolchain, offline) the first time. The
## cases are every `.gleam` file of the reference checkout and of
## `.corpus-cache` (each with random metadata around it), then N random ones
## (default 3000): random times, dependency lists (long names and long lists
## included) and sources (non-ASCII, many lines). For each case the
## fingerprint and the bytes must be the same; where the source has more than
## one non-ASCII character upstream writes its `HashMap` in a random order, so
## there the port checks the length, and that it reads upstream's bytes back
## to the same metadata. One `ERROR` line per difference, a summary last.
import std/[os, osproc, parseopt, random, strutils, tables, times]
from std/unicode import validateUtf8
import common
import gleam_in_nim/[build, src_span]
import gleam_in_nim/build/package_compiler/inputs

proc toHex(bytes: openArray[uint8]): string =
  for b in bytes: result.add b.toHex(2).toLowerAscii

proc fromHex(s: string): seq[uint8] =
  for i in 0 ..< s.len div 2: result.add uint8(parseHexInt(s[2 * i .. 2 * i + 1]))

proc randomName(r: var Rand): string =
  let n = if r.rand(20) == 0: r.rand(250 .. 600) else: r.rand(1 .. 30)
  for i in 0 ..< n: result.add r.sample("abcdefghijklmnopqrstuvwxyz_/0123456789")

proc randomSource(r: var Rand): string =
  let pieces = ["fn main() {\n", "  1 + 2\n", "}\n", "\n", "// è ü ñ\n", "\"😀\"",
    "let x = \"日本語\"\n", "pub type T { A B }\n", "import gleam/io\n"]
  let n = case r.rand(3)
    of 0: r.rand(0 .. 3)
    of 1: r.rand(0 .. 40)
    of 2: r.rand(0 .. 400)
    else: r.rand(0 .. 3000)
  for i in 0 ..< n: result.add r.sample(pieces)

proc randomMeta(r: var Rand, source: string): CacheMetadata =
  let secs = case r.rand(4)
    of 0: int64(r.rand(0 .. 255))
    of 1: 663112800'i64
    of 2: int64(r.rand(1_600_000_000 .. 1_900_000_000))
    of 3: int64(r.rand(0 .. (1 shl 40)))
    else: int64(r.rand(0 .. 65535))
  let nanos = case r.rand(2)
    of 0: 0
    of 1: r.rand(0 .. 255)
    else: r.rand(0 .. 999_999_999)
  result.mtime = initTime(secs, nanos)
  result.codegenPerformed = r.rand(1) == 1
  let deps = case r.rand(3)
    of 0: 0
    of 1: r.rand(1 .. 5)
    of 2: r.rand(1 .. 40)
    else: r.rand(200 .. 400)
  for i in 0 ..< deps:
    let start = case r.rand(2)
      of 0: r.rand(0 .. 255)
      of 1: r.rand(0 .. 70000)
      else: r.rand(4_294_966_995)
    result.dependencies.add (r.randomName, SrcSpan(start: start, stop: start + r.rand(0 .. 300)))
  result.fingerprint = newSourceFingerprint(source)
  result.lineNumbers = initLineNumbers(source)

proc caseLine(meta: CacheMetadata, source: string): string =
  var deps: seq[string]
  for (name, span) in meta.dependencies: deps.add name & ":" & $span.start & ":" & $span.stop
  result = $meta.mtime.toUnix & " " & $meta.mtime.nanosecond & " " &
    (if meta.codegenPerformed: "1" else: "0") & " " &
    (if deps.len == 0: "-" else: deps.join(",")) & " " &
    toHex(source.toOpenArrayByte(0, source.high))

proc sameMeta(a, b: CacheMetadata): bool =
  a.mtime == b.mtime and a.codegenPerformed == b.codegenPerformed and
    a.dependencies == b.dependencies and a.fingerprint == b.fingerprint and
    a.lineNumbers.lineStarts == b.lineNumbers.lineStarts and
    a.lineNumbers.length == b.lineNumbers.length and
    a.lineNumbers.mapping == b.lineNumbers.mapping

when isMainModule:
  var count = 3000
  var seed = 2026
  for kind, key, val in getopt():
    if kind == cmdLongOption and key == "cases": count = parseInt(val)
    elif kind == cmdLongOption and key == "seed": seed = parseInt(val)
  let driverDir = repoDir / "tests" / "differential" / "cachemeta"
  let target = repoDir / "build" / "cachemeta"
  let driver = target / "release" / "cachemeta-driver"
  if not fileExists(driver):
    putEnv("RUSTUP_TOOLCHAIN", getEnv("RUSTUP_TOOLCHAIN", "nightly"))
    let (output, code) = execCmdEx("cargo build --release --offline --target-dir " &
      quoteShell(target), workingDir = driverDir)
    if code != 0:
      echo output
      quit "ERROR the driver does not build", 1
  var r = initRand(seed)
  var sources: seq[string]
  for dir in [refDirFrom(""), repoDir / ".corpus-cache"]:
    if dirExists(dir):
      for path in walkDirRec(dir):
        if path.endsWith(".gleam") and validateUtf8(readFile(path)) == -1:
          sources.add readFile(path)
  let fromFiles = sources.len
  for i in 0 ..< count: sources.add r.randomSource
  var metas: seq[CacheMetadata]
  var input = ""
  for source in sources:
    let meta = r.randomMeta(source)
    metas.add meta
    input.add caseLine(meta, source) & "\n"
  let inputFile = target / "cases.txt"
  createDir(target)
  writeFile(inputFile, input)
  let (output, code) = execCmdEx(quoteShell(driver) & " < " & quoteShell(inputFile))
  if code != 0:
    echo output
    quit "ERROR the driver failed", 1
  let answers = output.strip.splitLines
  if answers.len != metas.len: quit "ERROR the driver answered " & $answers.len & " of " & $metas.len, 1
  var identical, sameLength, failed = 0
  for i, meta in metas:
    let parts = answers[i].split(' ')
    let expected = fromHex(parts[1])
    let got = meta.toBinary
    let unordered = meta.lineNumbers.mapping.len > 1
    var problem = ""
    if parseBiggestUInt(parts[0]) != meta.fingerprint.value:
      problem = "fingerprint " & $meta.fingerprint.value & ", expected " & parts[0]
    elif not unordered and got != expected:
      problem = "bytes " & toHex(got) & ", expected " & parts[1]
    elif got.len != expected.len:
      problem = "length " & $got.len & ", expected " & $expected.len
    else:
      try:
        if not sameMeta(fromBinary(expected), meta): problem = "reading upstream's bytes gives other metadata"
        elif not sameMeta(fromBinary(got), meta): problem = "reading the port's bytes gives other metadata"
      except CatchableError:
        problem = "reading: " & getCurrentExceptionMsg()
    if problem.len > 0:
      inc failed
      if failed <= 20: echo "ERROR case ", i, ": ", problem
    elif unordered: inc sameLength
    else: inc identical
  echo "cachemetacheck: ", metas.len, " cases (", fromFiles, " Gleam files, ", count,
    " random): ", identical, " identical, ", sameLength,
    " same length (map order is upstream's random), ", failed, " different"
  if failed > 0: quit 1
