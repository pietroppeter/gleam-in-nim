## Compares the port's module metadata (`.cache`, a `ModuleInterface` in
## bitcode) with the reference compiler, through the driver of
## tests/differential/metadata (gleam-core of the pinned snapshot).
##
##   nim r -d:release tools/metadatacheck.nim [--fast:N]
##
## 1. The serde shapes the port walks with (src/gleam_in_nim/metadata/
##    serde_shapes.json) are the ones the driver traces from gleam-core now,
##    and every Nim type matches them (`checkShapes`).
## 2. Every `.cache` file: the fixtures of tests/data/metadata (the values of
##    the upstream tests), and the files the reference `gleam` writes for the
##    packages of `.corpus-cache` and for tests/data/metadata_warnings (a
##    package full of warnings), built into build/metadatacheck. The port
##    decodes each, encodes it again, and the reference decodes both and finds
##    them equal. Upstream writes its `HashMap`s in a random order, so the
##    bytes of a file with a map of two entries or more differ; the count of
##    files written back byte for byte is printed too.
##
## Builds the driver (cargo, nightly toolchain, offline) the first time, with
## the patched serde-reflection of tests/differential/metadata. Needs the
## reference gleam (`$GLEAM_BIN`, reference/bin/gleam or the PATH) and
## `nim r tools/corpus.nim fetch` first; without them only the fixtures are
## checked. One `ERROR` line per difference, a summary last.
import std/[algorithm, json, os, osproc, parseopt, random, sequtils, strutils, tables]
import common
import gleam_in_nim/[metadata, typ, uid]
import gleam_in_nim/typ/module_interface

const shapesPath = "src/gleam_in_nim/metadata/serde_shapes.json"

proc gleamBin(): string =
  result = getEnv("GLEAM_BIN")
  if result == "":
    result = if fileExists(repoDir / "reference/bin/gleam"): repoDir / "reference/bin/gleam"
             else: findExe("gleam")

proc buildDriver(): string =
  let driverDir = repoDir / "tests" / "differential" / "metadata"
  let target = repoDir / "build" / "metadata"
  result = target / "release" / "metadata-driver"
  if not dirExists(repoDir / "build" / "serde-reflection-patched"):
    let (output, code) = execCmdEx("python3 patch_reflection.py " &
      quoteShell(repoDir / "build" / "serde-reflection-patched") & " " &
      quoteShell(getHomeDir() / ".cargo"), workingDir = driverDir)
    if code != 0:
      echo output
      quit "ERROR serde-reflection cannot be patched (is it in the cargo registry?)", 1
  if not fileExists(result):
    putEnv("RUSTUP_TOOLCHAIN", getEnv("RUSTUP_TOOLCHAIN", "nightly"))
    let (output, code) = execCmdEx("cargo build --release --offline --target-dir " &
      quoteShell(target), workingDir = driverDir)
    if code != 0:
      echo output
      quit "ERROR the driver does not build", 1

proc compileCorpus(gleam: string): seq[string] =
  ## The `.cache` files the reference writes for the packages of the corpus,
  ## each compiled once its dependencies are.
  let outDir = repoDir / "build" / "metadatacheck" / "corpus"
  removeDir(outDir)
  createDir(outDir)
  var pending: seq[string]
  for dir in walkDirs(repoDir / ".corpus-cache" / "*"):
    if fileExists(dir / "gleam.toml"): pending.add dir
  pending.sort()
  var compiled = 0
  while pending.len > 0:
    var next: seq[string]
    for dir in pending:
      var name = ""
      for line in lines(dir / "gleam.toml"):
        if line.startsWith("name") and '"' in line:
          name = line.split('"')[1]
          break
      let (log, code) = execCmdEx(quoteShell(gleam) & " compile-package --target erlang" &
        " --package " & quoteShell(dir) & " --out " & quoteShell(outDir / name) &
        " --lib " & quoteShell(outDir) & " --no-beam --no-dev")
      if code == 0: inc compiled
      elif existsEnv("METADATACHECK_DEBUG"): echo log
      else:
        removeDir(outDir / name)
        next.add dir
    if next.len == pending.len:
      for dir in next: echo "skipped: ", dir.extractFilename, " does not compile alone"
      break
    pending = next
  echo "packages compiled by the reference gleam: ", compiled
  for path in walkPattern(outDir / "*" / "_gleam_artefacts" / "*.cache"): result.add path
  # A package of ours that makes the reference warn in many ways. Only the
  # package being built keeps its warnings in its `.cache` (not a dependency,
  # which is what `compile-package` builds), so it goes through `gleam build`.
  let warnings = repoDir / "build" / "metadatacheck" / "warnings"
  removeDir(warnings)
  copyDir(repoDir / "tests" / "data" / "metadata_warnings", warnings)
  let (log, code) = execCmdEx(quoteShell(gleam) & " build --target javascript",
                              workingDir = warnings)
  if code != 0:
    echo log
    echo "ERROR tests/data/metadata_warnings does not build"
  for path in walkPattern(warnings / "build" / "dev" / "javascript" / "warnings" /
                          "_gleam_artefacts" / "*.cache"):
    result.add path
  result.sort()

proc main() =
  var fast = 100
  for kind, key, val in getopt():
    if kind == cmdLongOption and key == "fast": fast = parseInt(val)
  let driver = buildDriver()
  var errors = 0

  # 1. The shapes.
  let (traced, code) = execCmdEx(quoteShell(driver) & " schema", options = {poUsePath})
  if code != 0:
    echo traced
    quit "ERROR the driver cannot trace the shapes", 1
  if parseJson(traced) != parseJson(readFile(repoDir / shapesPath)):
    echo "ERROR ", shapesPath, " is not what gleam-core traces now: run ",
      "tests/differential/metadata/regenerate.sh"
    inc errors
  try:
    checkShapes()
  except BitcodeError as e:
    echo "ERROR ", e.msg
    inc errors
  echo "serde shapes: ", parseJson(traced).len, " Rust types, every Nim type matches"

  # 2. The files.
  var files: seq[string]
  for path in walkPattern(repoDir / "tests" / "data" / "metadata" / "*.cache"): files.add path
  files.sort()
  let fixtures = files.len
  let gleam = gleamBin()
  if gleam != "" and findExe(gleam) != "":
    files.add compileCorpus(gleam)
  else:
    echo "no reference gleam: only the fixtures"
  if fast < 100:
    var r = initRand(2026)
    files = files.filterIt(r.rand(99) < fast)

  let outDir = repoDir / "build" / "metadatacheck" / "nim"
  removeDir(outDir)
  createDir(outDir)
  var pairs: seq[string]
  var identical = 0
  var warnings: CountTable[string]
  for i, path in files:
    let bytes = cast[seq[uint8]](readFile(path))
    try:
      let module = decodeWithoutRemap(bytes)
      for w in module.warnings: warnings.inc $w.kind
      let again = encode(module)
      if again == bytes: inc identical
      let written = outDir / $i & ".cache"
      writeFile(written, cast[string](again))
      pairs.add path
      pairs.add written
      if metadata.decode(bytes, newUniqueIdGenerator()).isNone:
        echo "ERROR ", path, ": not decoded with fresh ids"
        inc errors
    except BitcodeError as e:
      echo "ERROR ", path, ": ", e.msg
      inc errors

  var same = 0
  var start = 0
  while start < pairs.len:
    let batch = pairs[start ..< min(start + 200, pairs.len)]
    start += 200
    let (answers, code) = execCmdEx(quoteShell(driver) & " same " &
      batch.mapIt(quoteShell(it)).join(" "))
    if code != 0:
      echo answers
      quit "ERROR the driver failed", 1
    for line in answers.splitLines:
      if line.endsWith(" SAME"): inc same
      elif line.len > 0 and not line.startsWith(" ") and " " in line and
          line.split(" ")[1] in ["DIFF", "ERROR"]:
        echo "ERROR ", line
        inc errors
  if warnings.len > 0:
    warnings.sort()
    echo "warnings kept in the files: ", toSeq(warnings.pairs).mapIt($it[1] & " " & it[0]).join(", ")
  echo files.len, " .cache files (", fixtures, " fixtures), ", same,
    " read back equal by the reference, ", identical, " byte for byte; ", errors, " errors"
  if errors > 0 or same != files.len: quit 1

main()
