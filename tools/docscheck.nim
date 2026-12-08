## docscheck: `gleam docs build` of whole projects, the port against the reference.
##
##   nim r -d:release tools/docscheck.nim [--fast:N] [--keep] [WORD ...]
##
## For every package of the corpus that has goldens (`nim r tools/golden.nim run` first), the
## documentation is built twice in the same copy of its repository: once by the reference
## `gleam docs build`, once by the port's `gleamc docs build` (build it first:
## `nim c -d:release -o:build/gleamc tools/gleamc.nim`). The dependencies are the ones the
## goldens left in build/packages and manifest.toml, so nothing is downloaded. Then the two
## build/dev/docs directories are compared, file by file, byte for byte, once the time of the
## build is taken out: the pages ask for `js/index.js?v=T` and `search-data.json?v=T`, with
## T the second the documentation was rendered, so in both outputs T becomes `TIME`.
##
## The reference does not always give the same pages: when two public modules alias the same
## internal type, the alias a signature shows depends on the order of a hash map
## (docs/divergences.md). So on a difference the reference is run again, up to 8 times, and the
## package counts as identical when one of those runs gives the port's pages.
##
## As in tools/projectcheck.nim, stand-ins for escript, erl, rebar3, mix and elixir are first
## on the PATH (.corpus-cache/stubs). Prints one `ERROR ...` line per difference and a
## summary last; also writes the counts to build/docscheck.json. `--fast:N` takes N percent
## of the packages; `--keep` keeps the copies in build/docscheck.
import std/[algorithm, json, os, osproc, sequtils, sets, strformat, strutils, tables, times]

const
  root = currentSourcePath().parentDir.parentDir
  cacheDir = root / ".corpus-cache"
  stubDir = cacheDir / "stubs"
  workDir = root / "build" / "docscheck"
  timeoutSeconds = 600
  retries = 8 ## how many more times the reference is asked, on a difference

type
  Job = object
    id, slug, package: string ## package: its path inside the repository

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
    if package in seen: continue
    seen.incl package
    let rel = package.relativePath(cacheDir)
    let slug = rel.split(DirSep)[0]
    result.add Job(id: j["id"].getStr, slug: slug,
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

proc docsBuild(bin, dir: string): Run =
  let cmd = "cd " & quoteShell(dir) & " && PATH=" & quoteShell(stubDir) & ":\"$PATH\" timeout " &
    $timeoutSeconds & " " & quoteShell(bin) & " docs build 2>&1"
  let start = epochTime()
  let (output, code) = execCmdEx(cmd)
  Run(code: code, output: output, seconds: epochTime() - start)

proc filesUnder(dir: string): seq[string] =
  if not dirExists(dir): return
  for path in walkDirRec(dir, relative = true):
    result.add path
  result.sort()

proc withoutTime(text: string): string =
  ## `?v=T` after `js/index.js` and `search-data.json` becomes `?v=TIME`.
  result = text
  for marker in ["js/index.js?v=", "search-data.json?v="]:
    var at = 0
    while true:
      let i = result.find(marker, at)
      if i < 0: break
      var j = i + marker.len
      while j < result.len and result[j] in Digits: inc j
      result = result[0 ..< i + marker.len] & "TIME" & result[j .. ^1]
      at = i + marker.len

proc firstDifference(a, b: string): string =
  let x = a.splitLines
  let y = b.splitLines
  for i in 0 ..< max(x.len, y.len):
    let l = if i < x.len: x[i] else: "<end>"
    let r = if i < y.len: y[i] else: "<end>"
    if l != r:
      return &"line {i + 1}: {l.strip[0 ..< min(120, l.strip.len)]} | " &
        &"{r.strip[0 ..< min(120, r.strip.len)]}"
  "?"

proc compareTrees(refDir, portDir: string, files: var int): seq[string] =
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
    inc files
    let x = readFile(refDir / path)
    let y = readFile(portDir / path)
    if x == y: continue
    let (nx, ny) =
      if path.endsWith(".html"): (withoutTime(x), withoutTime(y)) else: (x, y)
    if nx != ny:
      result.add &"differs: {path}: " & firstDifference(nx, ny)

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

  var all = jobs(words)
  if fast < 100:
    var sampled: seq[Job]
    for i, job in all:
      if (i * 7919) mod 100 < fast: sampled.add job
    all = sampled

  var byRepo: OrderedTable[string, seq[Job]]
  for job in all: byRepo.mgetOrPut(job.slug, @[]).add job

  var identical, different, failedBoth, total, files, pages, variable = 0
  var refTime, portTime: float
  for slug, repoJobs in byRepo:
    removeDir(workDir / slug)
    let copy = workDir / slug / "repository"
    copyRepository(slug, copy)
    for n, job in repoJobs:
      inc total
      let docs = copy / job.package / "build" / "dev" / "docs"
      let saved = workDir / slug / "out" / $n
      createDir(saved)
      removeDir(docs)
      let r = docsBuild(gleam, copy / job.package)
      if dirExists(docs): moveDir(docs, saved / "reference")
      let p = docsBuild(gleamc, copy / job.package)
      if dirExists(docs): moveDir(docs, saved / "port")
      var problems: seq[string]
      if r.code != p.code:
        problems.add &"exit code {r.code} vs {p.code}: " &
          (if r.code != 0: r.output else: p.output).strip.splitLines[^1]
      var count = 0
      problems.add compareTrees(saved / "reference", saved / "port", count)
      var retried = false
      if problems.len > 0 and r.code == 0 and p.code == 0:
        # The reference is not always the same: when two public modules alias the
        # same internal type, which alias a signature shows depends on the order
        # of a hash map (see docs/divergences.md). Ask it again a few times: if one
        # of its answers is the port's, the port gave a possible answer.
        for attempt in 1 .. retries:
          removeDir(docs)
          discard docsBuild(gleam, copy / job.package)
          var again = 0
          let others = compareTrees(docs, saved / "port", again)
          if others.len == 0:
            retried = true
            count = again
            problems = @[]
            break
      if problems.len == 0:
        if retried: inc variable
        if r.code != 0:
          inc failedBoth
        else:
          inc identical
          files += count
          for path in filesUnder(saved / "reference"):
            if path.endsWith(".html"): inc pages
          refTime += r.seconds
          portTime += p.seconds
      else:
        inc different
        echo &"ERROR {job.id}: " & problems[0 ..< min(problems.len, 5)].join("; ")
    if not keep:
      removeDir(workDir / slug)

  let summary = %*{"packages": total, "identical": identical, "different": different,
    "failedInBoth": failedBoth, "files": files, "pages": pages,
    "matchedOnRetry": variable,
    "referenceSeconds": refTime, "portSeconds": portTime}
  createDir(root / "build")
  writeFile(root / "build" / "docscheck.json", summary.pretty)
  echo &"docscheck: {identical}/{total} documentation builds identical ({files} files, " &
    &"{pages} pages; {variable} of them after asking the reference again), " &
    &"{different} different, {failedBoth} failed in both; " &
    &"time of the identical builds: reference {refTime:.1f}s, port {portTime:.1f}s"
  if different > 0: quit 1

main()
