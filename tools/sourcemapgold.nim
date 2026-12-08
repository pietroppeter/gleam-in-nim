## Writes the golden data of the source map tests: for each of upstream's source map
## snapshots, the JavaScript and the source map that the reference `gleam` writes for its
## Gleam source, next to a copy of the snapshot (`tests/golden/source_maps/`).
##
## The snapshots come from a unit test that compiles a module `my/mod` with no package around
## it; here the source is built as `src/my/mod.gleam` of a package with `source_maps = true`,
## so the reference binary writes `my/mod.mjs` and `my/mod.mjs.map`. The only difference is
## the path in `FILEPATH`, which the test puts back (`src/module.gleam`).
##
##   nim r tools/sourcemapgold.nim [--ref:PATH] [--bin:GLEAM]
import std/[os, osproc, strutils]
import common, snapshots

const goldDir = repoDir / "tests" / "golden" / "source_maps"
const under = "compiler-core/src/javascript/tests/snapshots"

proc unquote*(expression: string): string =
  ## The source of a snapshot: its `expression:`, a YAML string in double quotes.
  doAssert expression.len >= 2 and expression[0] == '"' and expression[^1] == '"'
  var i = 1
  while i < expression.len - 1:
    let c = expression[i]
    if c == '\\':
      inc i
      case expression[i]
      of 'n': result.add '\n'
      of 't': result.add '\t'
      of '"': result.add '"'
      of '\\': result.add '\\'
      else: quit "ERROR escape not handled: \\" & expression[i], 1
    else:
      result.add c
    inc i

proc main() =
  var refArg, bin = ""
  for arg in commandLineParams():
    if arg.startsWith("--ref:"): refArg = arg[6 .. ^1]
    elif arg.startsWith("--bin:"): bin = arg[6 .. ^1]
  let refDir = refDirFrom(refArg)
  if bin.len == 0: bin = getEnv("GLEAM_BIN", findExe("gleam"))
  if bin.len == 0: quit "ERROR no reference gleam (pass --bin:PATH or set GLEAM_BIN)", 2
  createDir goldDir
  let work = getTempDir() / "gleam_in_nim_sourcemapgold"
  var written, errors = 0
  for path in snapPaths(refDir, under):
    if "__sourcemaps__" notin path: continue
    let snap = loadSnap(refDir, path)
    let package = work / snap.name
    removeDir package
    createDir package / "src" / "my"
    writeFile package / "gleam.toml",
      "name = \"my\"\nversion = \"0.1.0\"\ntarget = \"javascript\"\n\n[javascript]\nsource_maps = true\n"
    let source = unquote(snap.expression)
    writeFile package / "src" / "my" / "mod.gleam", source
    let (output, code) = execCmdEx(quoteShell(bin) & " build --target javascript", workingDir = package)
    let built = package / "build" / "dev" / "javascript" / "my" / "my"
    if code != 0 or not fileExists(built / "mod.mjs.map"):
      echo "ERROR ", snap.name, ": the reference did not build it: ", output.strip.splitLines[^1]
      inc errors
      continue
    let dir = goldDir / snap.name
    createDir dir
    writeFile dir / "mod.gleam", source
    copyFile built / "mod.mjs", dir / "mod.mjs"
    copyFile built / "mod.mjs.map", dir / "mod.mjs.map"
    copyFile refDir / path, dir / "expected.snap"
    inc written
  echo "wrote ", written, " cases in ", goldDir.relativePath(repoDir), ", ", errors, " errors"
  if errors > 0: quit 1

when isMainModule: main()
