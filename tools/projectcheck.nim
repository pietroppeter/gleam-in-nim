## projectcheck: `gleam build` of whole projects, the port against the reference.
##
##   nim r -d:release tools/projectcheck.nim [--fast:N] [--keep] [WORD ...]
##
## For every package of the corpus that has goldens (`nim r tools/golden.nim run` first), and
## for each target, the project is built twice in the same copy of its repository (the caches
## hold absolute paths): once by the reference `gleam build --target T`, once by the port's
## `gleamc build --target T`
## (build it first: `nim c -d:release -o:build/gleamc tools/gleamc.nim`). The dependencies are
## the ones the goldens left in build/packages and manifest.toml, so nothing is downloaded.
## Then the two build/dev/T directories are compared, file by file:
##
## - every file and symlink must be in both, with the same bytes (a symlink: the same target);
## - a `.cache` file is upstream's `ModuleInterface` in bitcode, written with its `HashMap`s in
##   a random order: the reference's own driver (tests/differential/metadata, built by
##   tools/metadatacheck.nim) decodes both and compares the values;
## - a `.cache_meta` file holds a `HashMap` too (in its `LineNumbers`): both are decoded with
##   the port's reader, which tools/cachemetacheck.nim checks against Rust, and compared;
## - the exit code, and what the build printed, with the timings and the paths taken out.
##
## As in tools/golden.nim, stand-ins for escript, erl, rebar3, mix and elixir are first on the
## PATH (.corpus-cache/stubs): no Erlang is needed, and both builds stop before the BEAM in the
## same way. Prints one `ERROR ...` line per difference, the times of both compilers, and a
## summary last. `--fast:N` takes N percent of the packages; `--keep` keeps the copies in
## build/projectcheck.
import std/[algorithm, json, os, osproc, sequtils, sets, streams, strformat, strutils, tables, times]
import gleam_in_nim/build/package_compiler/inputs

const
  root = currentSourcePath().parentDir.parentDir
  cacheDir = root / ".corpus-cache"
  stubDir = cacheDir / "stubs"
  workDir = root / "build" / "projectcheck"
  timeoutSeconds = 600

type
  Job = object
    id, target, slug, package: string ## package: its path inside the repository

  Run = object
    code: int
    output: string
    seconds: float

proc referenceBin(): string =
  result = getEnv("GLEAM_BIN")
  if result.len == 0 and fileExists(root / "reference" / "bin" / "gleam"):
    result = root / "reference" / "bin" / "gleam"
  if result.len == 0: result = findExe("gleam")
  if result.len == 0 or not fileExists(result):
    quit "ERROR no reference gleam (set GLEAM_BIN, or run reference/fetch.sh binary)", 2

proc driver(): string =
  result = root / "build" / "metadata" / "release" / "metadata-driver"
  if not fileExists(result):
    quit "ERROR no metadata driver: run `nim r -d:release tools/metadatacheck.nim` once", 2

proc jobs(words: seq[string]): seq[Job] =
  let (listing, code) = execCmdEx("nim r --hints:off " & quoteShell(root / "tools" / "golden.nim") &
    " list " & words.mapIt(quoteShell(it)).join(" "), workingDir = root)
  if code != 0:
    quit "ERROR tools/golden.nim list failed:\n" & listing, 2
  var seen: HashSet[string]
  for line in listing.splitLines:
    if not line.startsWith("{"): continue
    let j = parseJson(line)
    let package = j["package"].getStr
    let rel = package.relativePath(cacheDir)
    let slug = rel.split(DirSep)[0]
    for target in ["erlang", "javascript"]:
      let key = package & " " & target
      if key in seen: continue
      seen.incl key
      result.add Job(id: j["id"].getStr, target: target, slug: slug,
        package: (if rel == slug: "." else: rel[slug.len + 1 .. ^1]))

proc copyRepository(slug, dest: string) =
  ## The repository without what a build makes: the dependencies stay.
  removeDir(dest)
  createDir(dest)
  let cmd = "tar -C " & quoteShell(cacheDir / slug) &
    " --exclude=build/dev --exclude=build/prod --exclude=build/lsp --exclude='build/gleam-*.lock'" &
    " -cf - . | tar -C " & quoteShell(dest) & " -xf -"
  let (output, code) = execCmdEx(cmd)
  if code != 0:
    quit "ERROR cannot copy " & slug & ": " & output, 2

proc build(bin, dir, target: string): Run =
  let cmd = "cd " & quoteShell(dir) & " && PATH=" & quoteShell(stubDir) & ":\"$PATH\" timeout " &
    $timeoutSeconds & " " & quoteShell(bin) & " build --target " & target & " 2>&1"
  let start = epochTime()
  let (output, code) = execCmdEx(cmd)
  Run(code: code, output: output, seconds: epochTime() - start)

proc normaliseOutput(text, copy: string): string =
  for line in text.replace(copy, "<copy>").splitLines:
    let s = line.strip
    if s.startsWith("Compiled in ") or s.startsWith("Checked in "):
      result.add line[0 ..< line.find(" in ")] & " in <time>\n"
    else:
      result.add line & "\n"

proc firstDifference(a, b: string): string =
  ## The first line where two outputs part, and its number.
  let x = a.splitLines
  let y = b.splitLines
  for i in 0 ..< max(x.len, y.len):
    let l = if i < x.len: x[i] else: "<end>"
    let r = if i < y.len: y[i] else: "<end>"
    if l != r:
      return &"line {i + 1}: {l.strip} | {r.strip}"
  "?"

proc filesUnder(dir: string): seq[string] =
  if not dirExists(dir): return
  for path in walkDirRec(dir, yieldFilter = {pcFile, pcLinkToFile, pcLinkToDir},
                         relative = true, followFilter = {pcDir}):
    result.add path
  result.sort()

proc sameCacheMeta(a, b: string): bool =
  try:
    let x = readFile(a)
    let y = readFile(b)
    let m = fromBinary(x.toOpenArrayByte(0, x.high))
    let n = fromBinary(y.toOpenArrayByte(0, y.high))
    m.mtime == n.mtime and m.codegenPerformed == n.codegenPerformed and
      m.dependencies == n.dependencies and m.fingerprint == n.fingerprint and
      m.lineNumbers == n.lineNumbers
  except CatchableError:
    false

proc compareTrees(refDir, portDir: string,
                  caches: var seq[(string, string)]): seq[string] =
  ## The differences, one line each; the `.cache` pairs go to the driver later.
  let a = filesUnder(refDir)
  let b = filesUnder(portDir)
  let inA = a.toHashSet
  let inB = b.toHashSet
  for path in a:
    if path notin inB: result.add "only in the reference: " & path
  for path in b:
    if path notin inA: result.add "only in the port: " & path
  for path in a:
    if path notin inB: continue
    let x = refDir / path
    let y = portDir / path
    if symlinkExists(x) or symlinkExists(y):
      let tx = if symlinkExists(x): expandSymlink(x) else: "<file>"
      let ty = if symlinkExists(y): expandSymlink(y) else: "<file>"
      if tx != ty: result.add &"symlink {path}: {tx} vs {ty}"
    elif path.endsWith(".cache"):
      if readFile(x) != readFile(y): caches.add (x, y)
    elif path.endsWith(".cache_meta"):
      if readFile(x) != readFile(y) and not sameCacheMeta(x, y):
        result.add "cache_meta differs: " & path
    elif readFile(x) != readFile(y):
      result.add "differs: " & path

proc sameCaches(pairs: seq[(string, string)]): seq[string] =
  ## The pairs the reference's driver does not find equal.
  const chunk = 200
  var i = 0
  while i < pairs.len:
    var args: seq[string]
    for (x, y) in pairs[i ..< min(i + chunk, pairs.len)]:
      args.add x
      args.add y
    let p = startProcess(driver(), args = @["same"] & args, options = {poStdErrToStdOut})
    let output = p.outputStream.readAll()
    let code = p.waitForExit()
    p.close()
    for line in output.splitLines:
      if line.endsWith(" DIFF") or line.contains(" ERROR "):
        result.add "cache differs: " & line
    if code != 0:
      result.add "the metadata driver failed: " & output[0 ..< min(output.len, 300)]
    i += chunk

proc main() =
  var words: seq[string]
  var fast = 100
  var keep = false
  for a in commandLineParams():
    if a.startsWith("--fast:"): fast = parseInt(a["--fast:".len .. ^1])
    elif a == "--keep": keep = true
    else: words.add a
  let gleam = referenceBin()
  let gleamc = root / "build" / "gleamc"
  if not fileExists(gleamc):
    quit "ERROR no build/gleamc: nim c -d:release -o:build/gleamc tools/gleamc.nim", 2
  discard driver()

  var all = jobs(words)
  if fast < 100:
    var sampled: seq[Job]
    for i, job in all:
      if (i * 7919) mod 100 < fast: sampled.add job
    all = sampled

  var byRepo: OrderedTable[string, seq[Job]]
  for job in all: byRepo.mgetOrPut(job.slug, @[]).add job

  var failures, identical, total = 0
  var refTime, portTime: float
  var timings: seq[(string, float, float)]
  for slug, repoJobs in byRepo:
    # One copy, both compilers in turn: the caches hold the absolute paths of
    # the sources, so both builds must see the same ones.
    let copy = workDir / slug / "repository"
    copyRepository(slug, copy)
    for n, job in repoJobs:
      inc total
      let dev = copy / job.package / "build" / "dev"
      let saved = workDir / slug / "out" / $n
      createDir(saved)
      removeDir(dev / job.target)
      let r = build(gleam, copy / job.package, job.target)
      if dirExists(dev / job.target): moveDir(dev / job.target, saved / "reference")
      let p = build(gleamc, copy / job.package, job.target)
      if dirExists(dev / job.target): moveDir(dev / job.target, saved / "port")
      var problems: seq[string]
      if r.code != p.code:
        problems.add &"exit code {r.code} vs {p.code}"
      let ro = normaliseOutput(r.output, copy)
      let po = normaliseOutput(p.output, copy)
      if ro != po:
        problems.add "output differs: " & firstDifference(ro, po)
      var caches: seq[(string, string)]
      problems.add compareTrees(saved / "reference", saved / "port", caches)
      problems.add sameCaches(caches)
      if problems.len == 0:
        inc identical
        if r.code == 0:
          refTime += r.seconds
          portTime += p.seconds
          timings.add (job.id & " " & job.target, r.seconds, p.seconds)
      else:
        inc failures
        echo &"ERROR {job.id} {job.target}: " & problems[0 ..< min(problems.len, 5)].join("; ")
    if not keep:
      removeDir(workDir / slug)

  timings.sort(proc (a, b: (string, float, float)): int = cmp(b[2], a[2]))
  for (name, r, p) in timings[0 ..< min(5, timings.len)]:
    echo &"slowest: {name}: reference {r:.2f}s, port {p:.2f}s"
  echo &"projectcheck: {identical}/{total} builds identical, {failures} different; " &
    &"time of the identical successful builds: reference {refTime:.1f}s, port {portTime:.1f}s"
  if failures > 0: quit 1

main()
