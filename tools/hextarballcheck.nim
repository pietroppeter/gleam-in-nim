## hextarballcheck: `gleam export hex-tarball`, the port against the reference, on real packages.
##
##   nim r -d:release tools/hextarballcheck.nim [--corpus] [--fast:N] [--keep] [--jobs:N] [--json:OUT] [WORD ...]
##
## With `--corpus` the packages are instead the projects of the corpus (`tools/corpus.nim fetch`
## first): every `gleam.toml` of a checkout in .corpus-cache (but the compiler's own), each
## project in its own copy of its whole repository, so that `.gitignore` files and the git root
## count as they do when someone publishes from a clone. A project without a description or a
## licence gets them (publishing refuses it otherwise, before building anything).
##
## The packages are real Hex releases: the tarballs that the tar test keeps in
## tests/differential/tar/cache/tarballs (run tests/differential/tar/run.sh once to fetch them),
## those whose name holds one of the WORDs if any are given. Each is unpacked into
## build/hextarballcheck/NAME-VERSION (its contents.tar.gz: gleam.toml, src, priv, README...),
## and in that directory the reference's `gleam export hex-tarball` runs, then the port's
## `build/gleamc export hex-tarball` (build it first: `nim c -d:release -o:build/gleamc
## tools/gleamc.nim`). The two run on the same files, so the same modification times go into
## the archives; the dependencies are downloaded from Hex by the first run and found on disk by
## the second (with the manifest the first wrote).
##
## As in tools/golden.nim, a stand-in `escript` answers "ok" to every request to compile to BEAM,
## and stand-ins for erl, rebar3, mix and elixir do nothing: no Erlang is needed, and the
## generated Erlang that a tarball carries is written all the same.
##
## Then, for each package: both must succeed or both fail; two failures must print the same
## error; two tarballs must be the same bytes. When they are not, the parts are compared:
## `contents.tar.gz` and `VERSION` byte for byte, and `metadata.config` with its requirements
## sorted, since upstream writes them in the order of a `HashMap` (docs/divergences.md).
## Prints one `ERROR ...` line per difference and a summary last. `--fast:N` takes N percent of
## the packages; `--keep` keeps the directories; `--json:OUT` writes the counts.
import std/[algorithm, json, os, osproc, sequtils, strformat, strutils, tables]

const
  root = currentSourcePath().parentDir.parentDir
  tarballDir = root / "tests" / "differential" / "tar" / "cache" / "tarballs"
  workDir = root / "build" / "hextarballcheck"
  corpusDir = root / ".corpus-cache"
  stubDir = workDir / "_stubs"
  timeoutSeconds = 600
  escriptStub = """#!/bin/sh
# Stand-in for escript, written by tools/hextarballcheck.nim: answers "ok" to each request to
# compile to BEAM, so the build goes on without Erlang.
while read -r line; do echo gleam-compile-result-ok; done
"""
  refuseStub = "#!/bin/sh\nexit 0\n"

type
  Job = object
    tarball, name, version, dir: string
    label: string ## how the job is named in the report
    repo, copy: string ## with --corpus: the checkout, and the copy of it the job runs in

  Outcome = object
    code: int
    output: string
    tar: string ## the bytes of the tarball written, if any

proc referenceBin(): string =
  result = getEnv("GLEAM_BIN")
  if result.len == 0 and fileExists(root / "reference" / "bin" / "gleam"):
    result = root / "reference" / "bin" / "gleam"
  if result.len == 0: result = findExe("gleam")
  if result.len == 0 or not fileExists(result):
    quit "ERROR no reference gleam (set GLEAM_BIN, or run reference/fetch.sh binary)", 2

proc writeStubs() =
  createDir stubDir
  for (name, text) in {"escript": escriptStub, "erl": refuseStub, "erlc": refuseStub,
      "rebar3": refuseStub, "mix": refuseStub, "elixir": refuseStub}:
    writeFile stubDir / name, text
    setFilePermissions stubDir / name, {fpUserRead, fpUserWrite, fpUserExec, fpGroupRead,
      fpGroupExec, fpOthersRead, fpOthersExec}

proc metadataValue(metadata, key: string): string =
  ## The binary after `{<<"key">>, <<"` in a metadata.config.
  let marker = "{<<\"" & key & "\">>, <<\""
  let at = metadata.find(marker)
  if at < 0: return ""
  let start = at + marker.len
  metadata[start ..< metadata.find('"', start)]

proc run(cmd: string): (string, int) =
  execCmdEx(cmd, options = {poStdErrToStdOut, poUsePath, poEvalCommand})

proc jobs(words: seq[string], fast: int): seq[Job] =
  if not dirExists(tarballDir):
    quit "ERROR no tarballs in " & tarballDir & ": run tests/differential/tar/run.sh once", 2
  var seen: seq[string]
  var all: seq[string]
  for kind, path in walkDir(tarballDir):
    if path.endsWith(".tar"): all.add path
  all.sort()
  for i, path in all:
    if fast < 100 and (i * 7919) mod 100 >= fast: continue
    let (metadata, code) = run("tar -xOf " & quoteShell(path) & " metadata.config")
    if code != 0: continue
    if "<<\"gleam\">>" notin metadata: continue  # build_tools: Gleam packages only
    let name = metadataValue(metadata, "name")
    let version = metadataValue(metadata, "version")
    if name.len == 0 or (name & "-" & version) in seen: continue
    if words.len > 0 and not words.anyIt(it in name): continue
    seen.add name & "-" & version
    result.add Job(tarball: path, name: name, version: version,
                   dir: workDir / (name & "-" & version), label: name & "-" & version)

proc tomlString(toml, key: string): string =
  ## The value of a top-level `key = "..."` line of a gleam.toml.
  for line in toml.splitLines:
    let l = line.strip
    if l.startsWith("["): return ""
    if l.startsWith(key) and l[key.len .. ^1].strip.startsWith("="):
      let a = l.find('"')
      if a < 0: return ""
      return l[a + 1 ..< l.find('"', a + 1)]

proc hasTopKey(toml, key: string): bool =
  ## Whether a gleam.toml sets `key` before its first table.
  for line in toml.splitLines:
    let l = line.strip
    if l.startsWith("["): return false
    if l.startsWith(key) and l[key.len .. ^1].strip.startsWith("="): return true

proc corpusJobs(words: seq[string], fast: int): seq[Job] =
  if not dirExists(corpusDir):
    quit "ERROR no " & corpusDir & ": run tools/corpus.nim fetch once", 2
  var all: seq[(string, string)]
  for kind, repo in walkDir(corpusDir):
    if kind != pcDir or repo.extractFilename in ["gleam-lang__gleam", "hex"]: continue
    if not dirExists(repo / ".git"): continue
    for file in walkDirRec(repo, relative = true):
      if file.extractFilename != "gleam.toml": continue
      if file.split(DirSep).anyIt(it in ["build", ".git", "node_modules"]): continue
      all.add (repo, file.parentDir)
  all.sort()
  for i, (repo, sub) in all:
    if fast < 100 and (i * 7919) mod 100 >= fast: continue
    let label = repo.extractFilename & (if sub.len > 0: "/" & sub else: "")
    if words.len > 0 and not words.anyIt(it in label): continue
    let toml = readFile(repo / sub / "gleam.toml")
    let name = tomlString(toml, "name")
    if name.len == 0: continue
    var version = tomlString(toml, "version")
    if version.len == 0: version = "0.0.0"
    let copy = workDir / ("c" & $i & "-" & repo.extractFilename)
    result.add Job(name: name, version: version, label: label, repo: repo, copy: copy,
                   dir: copy / sub)

proc script(job: Job, gleam, side: string): string =
  ## Runs one compiler's `export hex-tarball` in the package directory; the output goes to
  ## `side.out`, the exit code to `side.code`, the tarball to `side.tar`.
  let d = job.dir.quoteShell
  let tarName = job.name & "-" & job.version & ".tar"
  let base = quoteShell(workDir / (job.label.replace("/", "~") & "." & side))
  &"""
export PATH={stubDir.quoteShell}:"$PATH"
cd {d} || exit 1
rm -f build/{tarName}
timeout {timeoutSeconds} {gleam.quoteShell} export hex-tarball > {base}.out 2>&1 < /dev/null
echo $? > {base}.code
if [ -f build/{tarName} ]; then cp build/{tarName} {base}.tar; fi
"""

proc outcome(job: Job, side: string): Outcome =
  let base = workDir / (job.label.replace("/", "~") & "." & side)
  result.code = try: parseInt(readFile(base & ".code").strip) except CatchableError: -1
  result.output = try: readFile(base & ".out") except IOError: ""
  result.tar = try: readFile(base & ".tar") except IOError: ""

proc normalise(output, dir: string): string =
  ## What a run printed, without its timings and paths, and without the lines about
  ## downloading (the first run downloads, the second does not).
  for line in output.splitLines:
    let l = line.replace(dir, "DIR")
    # Which non-Hex dependency this error names depends on the order of a
    # `HashMap` upstream (docs/divergences.md), as the requirements do, and
    # the name changes how the text wraps: the title is compared.
    if l == "error: Unpublished dependencies":
      result.add l & "\n"
      return
    if l.strip.startsWith("Compiled in") or l.strip.startsWith("Downloading") or
        l.strip.startsWith("Downloaded") or l.strip.startsWith("Resolving") or
        l.strip.startsWith("Compiling") or l.strip.startsWith("Added") or
        l.strip.startsWith("Removed"):
      continue
    result.add l & "\n"

proc members(tar: string, dir: string): Table[string, string] =
  ## The files of an outer Hex tarball.
  createDir dir
  writeFile(dir / "t.tar", tar)
  discard run("tar -xf " & quoteShell(dir / "t.tar") & " -C " & quoteShell(dir))
  for name in ["VERSION", "metadata.config", "contents.tar.gz", "CHECKSUM"]:
    result[name] = try: readFile(dir / name) except IOError: ""

proc sortedRequirements(metadata: string): string =
  ## metadata.config with the blocks of its requirements in order.
  let start = metadata.find("{<<\"requirements\">>, [")
  let stop = metadata.find("\n]}.\n{<<\"files\">>")
  if start < 0 or stop < 0: return metadata
  let head = start + "{<<\"requirements\">>, [".len
  var blocks = metadata[head ..< stop].split(",\n  {<<\"")
  for i in 1 ..< blocks.len: blocks[i] = "\n  {<<\"" & blocks[i]
  blocks.sort()
  metadata[0 ..< head] & blocks.join(",") & metadata[stop .. ^1]

type
  VerdictKind = enum vIdentical, vOrder, vSameError, vDifferent
  Verdict = object
    kind: VerdictKind
    report: string ## for `vDifferent`: the `ERROR` lines

proc compare(job: Job): Verdict =
  let r = outcome(job, "ref")
  let p = outcome(job, "port")
  let label = job.label
  if r.code != 0 or p.code != 0:
    if r.code != 0 and p.code != 0 and normalise(r.output, job.dir) == normalise(p.output, job.dir):
      return Verdict(kind: vSameError)
    var report = &"ERROR {label}: reference exit {r.code}, port exit {p.code}"
    let rl = normalise(r.output, job.dir).splitLines
    let pl = normalise(p.output, job.dir).splitLines
    for i in 0 ..< max(rl.len, pl.len):
      let a = if i < rl.len: rl[i] else: "<none>"
      let b = if i < pl.len: pl[i] else: "<none>"
      if a != b:
        report.add "\n  reference: " & a & "\n  port:      " & b
        break
    return Verdict(kind: vDifferent, report: report)
  if r.tar == p.tar: return Verdict(kind: vIdentical)
  let rm = members(r.tar, workDir / "_cmp" / label / "ref")
  let pm = members(p.tar, workDir / "_cmp" / label / "port")
  var problems: seq[string]
  for name in ["VERSION", "contents.tar.gz"]:
    if rm[name] != pm[name]: problems.add name
  if sortedRequirements(rm["metadata.config"]) != sortedRequirements(pm["metadata.config"]):
    problems.add "metadata.config"
  if problems.len == 0: Verdict(kind: vOrder)
  else: Verdict(kind: vDifferent, report: &"ERROR {label}: different {problems.join(\", \")}")

proc main() =
  var words: seq[string]
  var fast = 100
  var keep = false
  var workers = 4
  var jsonOut = ""
  var corpus = false
  for arg in commandLineParams():
    if arg.startsWith("--fast:"): fast = parseInt(arg[7 .. ^1])
    elif arg == "--keep": keep = true
    elif arg.startsWith("--jobs:"): workers = parseInt(arg[7 .. ^1])
    elif arg.startsWith("--json:"): jsonOut = arg[7 .. ^1]
    elif arg == "--corpus": corpus = true
    else: words.add arg
  let reference = referenceBin()
  let port = root / "build" / "gleamc"
  if not fileExists(port):
    quit "ERROR no build/gleamc: nim c -d:release -o:build/gleamc tools/gleamc.nim", 2
  removeDir workDir
  createDir workDir
  writeStubs()
  let all = if corpus: corpusJobs(words, fast) else: jobs(words, fast)
  echo &"hextarballcheck: {all.len} packages"
  for job in all:
    if corpus:
      let (output, code) = run("cp -a " & quoteShell(job.repo) & " " & quoteShell(job.copy))
      if code != 0: echo "ERROR ", job.label, ": cannot copy: ", output.strip
      # what a fresh clone holds: no build directory left by another tool
      removeDir job.dir / "build"
      # Most projects of the corpus are not meant for Hex and have no
      # description or licence, which publishing asks for first; given both,
      # the rest of the way is tested too.
      let toml = readFile(job.dir / "gleam.toml")
      var fill = ""
      if tomlString(toml, "description").len == 0 and not toml.hasTopKey("description"):
        fill.add "description = \"A project of the corpus\"\n"
      if not toml.hasTopKey("licences"): fill.add "licences = [\"Apache-2.0\"]\n"
      if fill.len > 0: writeFile(job.dir / "gleam.toml", fill & toml)
      continue
    createDir job.dir
    let (output, code) = run("tar -xOf " & quoteShell(job.tarball) & " contents.tar.gz | tar -xzf - -C " &
      quoteShell(job.dir))
    if code != 0: echo "ERROR ", job.name, ": cannot unpack: ", output.strip
  # The reference first, in parallel; then the port, which finds the dependencies on disk.
  for (gleam, side) in [(reference, "ref"), (port, "port")]:
    let commands = all.mapIt("sh -c " & quoteShell(script(it, gleam, side)))
    discard execProcesses(commands, {poUsePath, poEvalCommand}, n = workers)
  # Runs of the reference in parallel can trip over each other in Gleam's
  # global package cache (one unpacks a tarball while another writes it):
  # a package whose results differ is run again on its own, both sides,
  # before it counts.
  var verdicts = all.mapIt(compare(it))
  var again: seq[int]
  for i, v in verdicts:
    if v.kind == vDifferent: again.add i
  if again.len > 0:
    echo &"hextarballcheck: {again.len} different, running them again one at a time"
    for i in again:
      for (gleam, side) in [(reference, "ref"), (port, "port")]:
        discard run("sh -c " & quoteShell(script(all[i], gleam, side)))
      verdicts[i] = compare(all[i])
  var identical, sameButOrder, sameError, different = 0
  for v in verdicts:
    case v.kind
    of vIdentical: inc identical
    of vOrder: inc sameButOrder
    of vSameError: inc sameError
    of vDifferent:
      inc different
      echo v.report
  if not keep: removeDir workDir
  echo &"hextarballcheck: {identical} of {all.len} tarballs identical, {sameButOrder} identical " &
    &"but for the order of the requirements, {sameError} the same error, {different} different"
  if jsonOut.len > 0:
    writeFile(jsonOut, $(%*{"packages": all.len, "identical": identical,
      "requirementOrder": sameButOrder, "sameError": sameError, "different": different}))
  if different > 0: quit 1

main()
