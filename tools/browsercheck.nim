## browsercheck: the compiler in the browser answers on JavaScript what it answers on C.
##
##   nim r -d:release tools/browsercheck.nim [--fast:N] [--keep]
##
## The cases are the `src` modules of the packages of `.corpus-cache`
## (`tools/corpus.nim fetch`) that depend on nothing or on gleam_stdlib alone,
## and of gleam_stdlib itself. gleam_stdlib, and the packages that depend on
## nothing, go through upstream's API (`src/gleam_in_nim/wasm.nim`); the
## packages that depend on gleam_stdlib go through `tools/playground.nim`,
## against gleam_stdlib compiled ahead of time with the C backend. Each case is
## compiled to Erlang and to JavaScript by `tools/browsercheck_driver.nim`,
## built once with the C backend and once with the JavaScript one (run on
## Node). The two reports (results, errors, warnings, every module written)
## must be equal, byte for byte. The C backend is the one the other checks
## compare with the reference `gleam`.
##
## Prints one `ERROR` line per case that differs, the times, and a summary.
import std/[algorithm, hashes, json, monotimes, os, osproc, sequtils, sets, strutils, tables, times]
import pkg/parsetoml
import ./playground

const root = currentSourcePath().parentDir.parentDir
let work = root / "build" / "browsercheck"

proc modulesOf(package: string): seq[(string, string)] =
  let src = package / "src"
  for path in walkDirRec(src, relative = true):
    if path.endsWith(".gleam"):
      result.add (path[0 ..< ^6].replace('\\', '/'), readFile(src / path))
  result.sort

proc dependencies(toml: string): HashSet[string] =
  let t = parsetoml.parseFile(toml)
  if t.hasKey("dependencies"):
    for name, _ in t["dependencies"].getTable: result.incl name

proc library(): Library =
  ## gleam_stdlib, compiled ahead of time, as the page carries it.
  let src = root / ".corpus-cache" / "gleam-lang__stdlib" / "src"
  var sources: seq[(string, string)]
  for path in walkDirRec(src, relative = true):
    if path.endsWith(".gleam") or path.endsWith(".mjs"):
      sources.add (path.replace('\\', '/'), readFile(src / path))
  sources.sort
  compileLibrary("gleam_stdlib", sources)

proc cases(fast: int): seq[JsonNode] =
  let corpus = root / ".corpus-cache"
  let stdlib = modulesOf(corpus / "gleam-lang__stdlib")
  let stdlibNames = stdlib.mapIt(it[0]).toHashSet
  var found: seq[(string, string, seq[(string, string)])]
  found.add ("gleam-lang__stdlib", "wasm", stdlib)
  for toml in walkDirRec(corpus):
    if not toml.endsWith(DirSep & "gleam.toml"): continue
    let package = toml.parentDir
    let rel = package.relativePath(corpus)
    if rel == "gleam-lang__stdlib" or "/build/" in rel & "/" or
        not dirExists(package / "src"): continue
    var deps: HashSet[string]
    try: deps = dependencies(toml)
    except CatchableError: continue
    if not (deps <= ["gleam_stdlib"].toHashSet): continue
    var modules = modulesOf(package)
    if modules.len == 0: continue
    if modules.anyIt(it[0] in stdlibNames): continue # a module of the same name
    found.add (rel, (if "gleam_stdlib" in deps: "playground" else: "wasm"), modules)
  found.sort(proc (a, b: (string, string, seq[(string, string)])): int = cmp(a[0], b[0]))
  for (id, via, modules) in found:
    if fast in 1 .. 99 and id != "gleam-lang__stdlib" and
        (hash(id) and 0x7fffffff) mod 100 >= fast: continue
    var ms = newJArray()
    for (name, code) in modules: ms.add %*[name, code]
    result.add %*{"id": id, "via": via, "modules": ms}

proc timed(cmd: string): (int, float) =
  let start = getMonoTime()
  let code = execCmd(cmd)
  (code, (getMonoTime() - start).inNanoseconds.float / 1e9)

proc main() =
  var fast = 0
  var keep = false
  for arg in commandLineParams():
    if arg.startsWith("--fast:"): fast = parseInt(arg[7 .. ^1])
    elif arg == "--keep": keep = true
  createDir(work)
  let all = cases(fast)
  writeFile(work / "input.json", $(%all))
  writeFile(work / "library.json", $library().toJson)
  echo "cases: ", all.len, " packages (",
    all.countIt(it["via"].getStr == "playground"), " against the precompiled gleam_stdlib)"

  let driver = root / "tools" / "browsercheck_driver.nim"
  for (cmd, what) in [
      ("nim c -d:release --hints:off --warnings:off -o:" & work / "driver-c " & driver, "C"),
      ("nim js -d:release -d:nodejs --hints:off --warnings:off -o:" & work / "driver.js " & driver,
       "JavaScript")]:
    if execCmd(cmd) != 0: quit "ERROR the driver does not build with the " & what & " backend", 1

  let (cCode, cTime) = timed(work / "driver-c " & work / "input.json " & work / "library.json " & work / "c.txt")
  let (jsCode, jsTime) = timed("node --stack-size=65500 " & work / "driver.js " &
    work / "input.json " & work / "library.json " & work / "js.txt")
  if cCode != 0: quit "ERROR the C driver failed", 1
  if jsCode != 0: quit "ERROR the JavaScript driver failed", 1

  proc sections(path: string): OrderedTable[string, string] =
    var current = ""
    for line in readFile(path).splitLines(keepEol = true):
      if line.startsWith("=== "): current = line.strip
      result.mgetOrPut(current, "").add line
  let c = sections(work / "c.txt")
  let js = sections(work / "js.txt")
  var same, ok, errors = 0
  for key, text in c:
    if key.len == 0: continue
    if js.getOrDefault(key) == text:
      inc same
      if text.splitLines()[1] == "ok": inc ok else: inc errors
    else: echo "ERROR differs: ", key
  for key in js.keys:
    if key notin c: echo "ERROR only on JavaScript: ", key
  echo "C: ", cTime.formatFloat(ffDecimal, 1), " s, JavaScript (Node): ",
    jsTime.formatFloat(ffDecimal, 1), " s"
  echo "summary: ", same, "/", c.len - (if c.hasKey(""): 1 else: 0),
    " compilations identical (", ok, " compiled, ", errors, " with an error), ",
    readFile(work / "c.txt").len, " bytes of report"
  if not keep:
    for f in ["c.txt", "js.txt", "input.json", "library.json"]: removeFile(work / f)
  if same != c.len - (if c.hasKey(""): 1 else: 0): quit 1

main()
