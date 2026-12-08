## depscheck: resolving and downloading dependencies, the port against the reference.
##
##   nim r -d:release tools/depscheck.nim [--keep] [--json:FILE] [WORD ...]
##
## Each scenario is a small project and a few steps: write or delete some files (gleam.toml,
## a path dependency's gleam.toml, build/packages/packages.toml), then run one command:
## `deps download`, `update [PACKAGES]`, `deps update`, `build --target javascript`. Every step
## runs twice, in two copies of the project: with the reference `gleam` ($GLEAM_BIN, or
## reference/bin/gleam) and with the port's `build/gleamc` (build it first:
## `nim c -d:release -o:build/gleamc tools/gleamc.nim`). After each step these must be equal:
##
## - the exit code, stdout and stderr (the timings and the project's directory taken out);
## - `manifest.toml`, and `build/packages/packages.toml` with the lines of each table sorted (the
##   reference writes them in hash order);
## - every file under `build/packages` (but the lock file `gleam.lock`), its path and bytes.
##
## It asks Hex for real, so it needs the network. Both compilers share the global package
## cache, so a package is downloaded at most once. WORDs pick the scenarios whose name contains
## one of them. Prints one `ERROR ...` line per difference and a summary last; `--json:FILE`
## writes the results for a post; `--keep` keeps the projects in build/depscheck.
import std/[algorithm, json, os, osproc, re, sequtils, sets, streams, strutils, tables, times]

const
  root = currentSourcePath().parentDir.parentDir
  workDir = root / "build" / "depscheck"
  repoDir = workDir / "repos" / "monorepo" ## the git repository of the git stories

type
  Step = object
    write: seq[(string, string)]   ## files to write, relative to the project
    delete: seq[string]            ## files or directories to delete
    command: seq[string]           ## the command line, after `gleam`
    commit: seq[(string, string)]  ## files to commit to the git repository first
  Scenario = object
    name, about: string
    steps: seq[Step]

proc toml(name: string, deps: openArray[(string, string)],
          devDeps: openArray[(string, string)] = []): string =
  result = "name = \"" & name & "\"\nversion = \"1.0.0\"\ntarget = \"javascript\"\n\n" &
    "[dependencies]\n"
  for (dep, req) in deps: result.add dep & " = " & req & "\n"
  result.add "\n[dev-dependencies]\n"
  for (dep, req) in devDeps: result.add dep & " = " & req & "\n"

const
  stdlib = "\">= 0.44.0 and < 2.0.0\""
  stdlibOld = "\">= 0.44.0 and < 0.45.0\""
  gleamJson = "\">= 1.0.0 and < 4.0.0\""
  gleeunit = "\">= 1.0.0 and < 2.0.0\""
  mainSource = "pub fn main() {\n  Nil\n}\n"

proc step(command: openArray[string], write: openArray[(string, string)] = [],
          delete: openArray[string] = [], commit: openArray[(string, string)] = []): Step =
  Step(command: @command, write: @write, delete: @delete, commit: @commit)

proc gitDep(path = "", reference = "main"): string =
  result = "{ git = \"" & repoDir & "\", ref = \"" & reference & "\""
  if path.len > 0: result.add ", path = \"" & path & "\""
  result.add " }"

proc libToml(name, version: string, deps: openArray[(string, string)] = []): string =
  result = "name = \"" & name & "\"\nversion = \"" & version & "\"\n\n[dependencies]\n"
  for (dep, req) in deps: result.add dep & " = " & req & "\n"

proc scenarios(): seq[Scenario] =
  let download = ["deps", "download"]
  result.add Scenario(name: "fresh", about: "a new project with Hex dependencies, twice",
    steps: @[
      step(download, write = {"gleam.toml": toml("app", {"gleam_stdlib": stdlib,
        "gleam_json": gleamJson}, {"gleeunit": gleeunit}), "src/app.gleam": mainSource}),
      step(download)])
  result.add Scenario(name: "no-dependencies", about: "a project with no dependencies",
    steps: @[step(download, write = {"gleam.toml": toml("app", []),
                                     "src/app.gleam": mainSource})])
  result.add Scenario(name: "locked", about: "a requirement widened, its dependants keep it locked",
    steps: @[
      step(download, write = {"gleam.toml": toml("app", {"gleam_stdlib": stdlibOld,
        "gleam_json": gleamJson})}),
      step(download, write = {"gleam.toml": toml("app", {"gleam_stdlib": stdlib,
        "gleam_json": gleamJson})}),
      step(["update", "gleam_json"]),
      step(["update"])])
  result.add Scenario(name: "major-versions", about: "update says which majors are held back",
    steps: @[
      step(["deps", "update"], write = {"gleam.toml": toml("app", {"gleam_stdlib": stdlibOld})})])
  result.add Scenario(name: "removed", about: "a dependency taken out of gleam.toml",
    steps: @[
      step(download, write = {"gleam.toml": toml("app", {"gleam_stdlib": stdlib,
        "gleam_json": gleamJson})}),
      step(download, write = {"gleam.toml": toml("app", {"gleam_stdlib": stdlib})})])
  result.add Scenario(name: "dev-added", about: "a dev dependency added, then moved",
    steps: @[
      step(download, write = {"gleam.toml": toml("app", {"gleam_stdlib": stdlib})}),
      step(download, write = {"gleam.toml": toml("app", {"gleam_stdlib": stdlib},
        {"gleeunit": gleeunit})}),
      step(download, write = {"gleam.toml": toml("app", {"gleam_stdlib": stdlib,
        "gleeunit": gleeunit})})])
  result.add Scenario(name: "path", about: "a path dependency, then its own gleam.toml changes",
    steps: @[
      step(download, write = {
        "gleam.toml": toml("app", {"gleam_stdlib": stdlib,
                                   "local_lib": "{ path = \"vendor/local_lib\" }"}),
        "vendor/local_lib/gleam.toml": toml("local_lib", {"gleam_stdlib": stdlib}),
        "vendor/local_lib/src/local_lib.gleam": mainSource}),
      step(download),
      step(download, write = {"vendor/local_lib/gleam.toml": toml("local_lib",
        {"gleam_stdlib": stdlib, "gleam_json": gleamJson})})])
  result.add Scenario(name: "git", about: "git dependencies: a subdirectory with a sibling, " &
    "the root at a tag, then a new commit", steps: @[
      step(download, write = {"gleam.toml": toml("app", {"one": gitDep("libs/one"),
        "rootlib": gitDep(reference = "v1"), "later": gitDep("libs/later")}),
        "src/app.gleam": mainSource}),
      step(download),
      step(download, commit = {"libs/later/gleam.toml": libToml("later", "1.1.0")}),
      step(["update", "later"])])
  result.add Scenario(name: "git-path-missing", about: "a git dependency at a path the " &
    "repository does not have", steps: @[step(download, write = {
      "gleam.toml": toml("app", {"nope": gitDep("libs/nope")}), "src/app.gleam": mainSource})])
  result.add Scenario(name: "git-bad-ref", about: "a git dependency at a ref that does not exist",
    steps: @[step(download, write = {
      "gleam.toml": toml("app", {"rootlib": gitDep(reference = "nope")}),
      "src/app.gleam": mainSource})])
  result.add Scenario(name: "git-bad-ref-subdir", about: "the same, for a package in a " &
    "subdirectory", steps: @[step(download, write = {
      "gleam.toml": toml("app", {"one": gitDep("libs/one", reference = "nope")}),
      "src/app.gleam": mainSource})])
  result.add Scenario(name: "git-escape", about: "a path dependency out of a git repository",
    steps: @[step(download, write = {
      "gleam.toml": toml("app", {"escape": gitDep("libs/escape")}),
      "src/app.gleam": mainSource})])
  let commented = "name = \"app\"\nversion = \"1.0.0\"\ntarget = \"javascript\"\n\n" &
    "[dependencies]\n# the stdlib\ngleam_stdlib = " & stdlib & " # trailing\n\n" &
    "# comment after\n\n[dev-dependencies]\ngleeunit = " & gleeunit & "\n"
  let bare = "name = \"app\"\nversion = \"1.0.0\"\ntarget = \"javascript\"\n"
  result.add Scenario(name: "add", about: "gleam add into a gleam.toml with comments, " &
    "a version given, then a dev dependency", steps: @[
      step(["add", "gleam_json", "gleam_stdlib@0.60"],
           write = {"gleam.toml": commented, "src/app.gleam": mainSource}),
      step(["add", "--dev", "birdie"])])
  result.add Scenario(name: "add-new-tables", about: "gleam add into a gleam.toml with " &
    "no dependency tables", steps: @[
      step(["add", "gleam_stdlib"], write = {"gleam.toml": bare, "src/app.gleam": mainSource}),
      step(["add", "--dev", "gleeunit@1.0"])])
  result.add Scenario(name: "add-errors", about: "gleam add of the project itself, of a " &
    "bad version, of a dev dependency", steps: @[
      step(["add", "app"], write = {"gleam.toml": commented, "src/app.gleam": mainSource}),
      step(["add", "gleam_json@one"]),
      step(["add", "gleeunit"])])
  result.add Scenario(name: "remove", about: "gleam remove, its comments with it, then " &
    "packages that are not there", steps: @[
      step(download, write = {"gleam.toml": commented, "src/app.gleam": mainSource}),
      step(["remove", "gleam_stdlib"]),
      step(["remove", "nope", "gleeunit", "wibble"]),
      step(["remove", "gleeunit"])])
  result.add Scenario(name: "list-tree", about: "deps list, deps tree, its options, and " &
    "outdated on a project held back", steps: @[
      step(download, write = {"gleam.toml": toml("app", {"gleam_stdlib": stdlibOld,
        "gleam_json": "\">= 1.0.0 and < 2.0.0\""}, {"gleeunit": gleeunit}),
        "src/app.gleam": mainSource}),
      step(["deps", "list"]),
      step(["deps", "tree"]),
      step(["deps", "tree", "--package", "gleam_json"]),
      step(["deps", "tree", "--invert", "gleam_stdlib"]),
      step(["deps", "tree", "-i", "nope"]),
      step(["deps", "outdated"]),
      step(["deps", "list"], write = {"gleam.toml": toml("app", {"gleam_stdlib": stdlib}, [])})])
  result.add Scenario(name: "list-git", about: "deps tree and outdated with path and git " &
    "dependencies", steps: @[
      step(download, write = {"gleam.toml": toml("app", {"one": gitDep("libs/one"),
        "local_lib": "{ path = \"vendor/local_lib\" }", "gleam_stdlib": stdlib}),
        "vendor/local_lib/gleam.toml": toml("local_lib", {"gleam_stdlib": stdlib}),
        "vendor/local_lib/src/local_lib.gleam": mainSource,
        "src/app.gleam": mainSource}),
      step(["deps", "tree"]),
      step(["deps", "outdated"])])
  result.add Scenario(name: "path-wrong-name", about: "a path dependency with another name",
    steps: @[step(download, write = {
      "gleam.toml": toml("app", {"wibble": "{ path = \"vendor/local_lib\" }"}),
      "vendor/local_lib/gleam.toml": toml("local_lib", [])})])
  result.add Scenario(name: "path-cycle", about: "two path dependencies that need each other",
    steps: @[step(download, write = {
      "gleam.toml": toml("app", {"one": "{ path = \"vendor/one\" }"}),
      "vendor/one/gleam.toml": toml("one", {"two": "{ path = \"../two\" }"}),
      "vendor/two/gleam.toml": toml("two", {"one": "{ path = \"../one\" }"})})])
  result.add Scenario(name: "no-solution", about: "a requirement no version satisfies",
    steps: @[step(download, write = {"gleam.toml": toml("app",
      {"gleam_stdlib": "\">= 99.0.0\""})})])
  result.add Scenario(name: "conflict", about: "two requirements that cannot both hold",
    steps: @[step(download, write = {"gleam.toml": toml("app",
      {"gleam_stdlib": stdlibOld, "gleam_json": "\">= 3.0.0 and < 4.0.0\""})})])
  result.add Scenario(name: "unknown-package", about: "a package Hex does not have",
    steps: @[step(download, write = {"gleam.toml": toml("app",
      {"no_such_package_in_hex_zz": "\">= 1.0.0\""})})])
  result.add Scenario(name: "duplicate", about: "the same package in both sections",
    steps: @[step(download, write = {"gleam.toml": toml("app", {"gleam_stdlib": stdlib},
      {"gleam_stdlib": stdlib})})])
  result.add Scenario(name: "update-unknown", about: "update a package that is not there",
    steps: @[
      step(download, write = {"gleam.toml": toml("app", {"gleam_stdlib": stdlib})}),
      step(["update", "gleam_json"])])
  result.add Scenario(name: "packages-toml-gone", about: "build/packages/packages.toml deleted",
    steps: @[
      step(download, write = {"gleam.toml": toml("app", {"gleam_stdlib": stdlib})}),
      step(download, delete = ["build/packages/packages.toml"])])
  result.add Scenario(name: "packages-toml-broken", about: "a package name that is not one",
    steps: @[
      step(download, write = {"gleam.toml": toml("app", {"gleam_stdlib": stdlib})}),
      step(download, write = {"build/packages/packages.toml":
        "[packages]\n\"../../stuff\" = \"1.1.0\"\n"})])
  result.add Scenario(name: "build", about: "gleam build downloads first",
    steps: @[step(["build", "--target", "javascript"], write = {
      "gleam.toml": toml("app", {"gleam_stdlib": stdlib}),
      "src/app.gleam": "import gleam/io\n\npub fn main() {\n  io.println(\"hi\")\n}\n"})])

proc referenceBinary(): string =
  result = getEnv("GLEAM_BIN")
  if result.len == 0: result = root / "reference" / "bin" / "gleam"
  if not fileExists(result): result = findExe("gleam")

proc normalise(text, dir: string): string =
  result = text.replace(dir, "<project>").replace(repoDir, "<repository>")
  result = result.replacef(re"in \d+\.\d\ds", "in <time>")

proc sortedSections(toml: string): string =
  ## packages.toml with the lines of each table sorted, and the tables too:
  ## the reference writes them from `HashMap`s, in no set order
  ## (docs/divergences.md).
  var tables: seq[(string, seq[string])]
  for line in toml.splitLines:
    if line.startsWith('['): tables.add (line, newSeq[string]())
    elif line.len > 0:
      if tables.len == 0: tables.add ("", newSeq[string]())
      tables[^1][1].add line
  tables.sort(proc (a, b: (string, seq[string])): int = cmp(a[0], b[0]))
  for (header, lines) in tables:
    result.add header & "\n" & lines.sorted.join("\n") & "\n\n"

proc snapshot(dir: string): Table[string, string] =
  ## The files the step is judged on.
  for name in ["gleam.toml", "manifest.toml"]:
    if fileExists(dir / name): result[name] = readFile(dir / name)
  let packagesToml = "build/packages/packages.toml"
  if fileExists(dir / packagesToml):
    result[packagesToml] = sortedSections(readFile(dir / packagesToml))
  if dirExists(dir / "build" / "packages"):
    for path in walkDirRec(dir / "build" / "packages", yieldFilter = {pcFile, pcLinkToFile}):
      let rel = path.relativePath(dir)
      if rel.endsWith("gleam.lock") or rel == packagesToml: continue
      # git's own files (an index holds times)
      if "/.git/" in rel: continue
      result[rel] = readFile(path)

proc run(binary, dir: string, command: seq[string]): (int, string, string) =
  let p = startProcess(binary, workingDir = dir, args = command, options = {})
  let stdout = p.outputStream.readAll
  let stderr = p.errorStream.readAll
  let code = p.waitForExit
  p.close
  (code, normalise(stdout, dir), normalise(stderr, dir))

proc git(args: varargs[string]) =
  let p = startProcess("git", workingDir = repoDir, args = @["-c", "user.name=depscheck",
    "-c", "user.email=depscheck@example.invalid", "-c", "commit.gpgsign=false"] & @args,
    options = {poUsePath, poStdErrToStdOut})
  let output = p.outputStream.readAll
  if p.waitForExit != 0: quit "ERROR git " & args.join(" ") & ": " & output, 2
  p.close

proc commitToRepo(files: openArray[(string, string)], tag = "") =
  for (path, content) in files:
    createDir((repoDir / path).parentDir)
    writeFile(repoDir / path, content)
  git("add", "-A")
  git("commit", "-q", "-m", "depscheck")
  if tag.len > 0: git("tag", tag)

proc makeRepo() =
  ## A repository with packages at its root and in libs/: one needs its
  ## sibling two by path; escape needs a directory outside the repository.
  createDir(repoDir)
  createDir(workDir / "repos" / "outside")
  writeFile(workDir / "repos" / "outside" / "gleam.toml", libToml("outside", "1.0.0"))
  git("init", "-q", "-b", "main")
  commitToRepo({
    "gleam.toml": libToml("rootlib", "0.3.0"),
    "src/rootlib.gleam": mainSource,
    "libs/one/gleam.toml": libToml("one", "1.0.0", {"two": "{ path = \"../two\" }"}),
    "libs/one/src/one.gleam": mainSource,
    "libs/two/gleam.toml": libToml("two", "2.0.0"),
    "libs/two/src/two.gleam": mainSource,
    "libs/later/gleam.toml": libToml("later", "1.0.0"),
    "libs/later/src/later.gleam": mainSource,
    "libs/escape/gleam.toml": libToml("escape", "1.0.0",
      {"outside": "{ path = \"../../../outside\" }"})}, tag = "v1")

proc apply(dir: string, s: Step) =
  for path in s.delete:
    if dirExists(dir / path): removeDir(dir / path)
    elif fileExists(dir / path): removeFile(dir / path)
  for (path, content) in s.write:
    createDir((dir / path).parentDir)
    writeFile(dir / path, content)

proc main() =
  var keep = false
  var jsonOut = ""
  var words: seq[string]
  for arg in commandLineParams():
    if arg == "--keep": keep = true
    elif arg.startsWith("--json:"): jsonOut = arg["--json:".len .. ^1]
    else: words.add arg
  let reference = referenceBinary()
  let candidate = root / "build" / "gleamc"
  if reference.len == 0: quit "ERROR no reference gleam: set GLEAM_BIN", 2
  if not fileExists(candidate):
    quit "ERROR no build/gleamc: nim c -d:release -o:build/gleamc tools/gleamc.nim", 2
  removeDir(workDir)
  makeRepo()
  var steps, identical, errors = 0
  var results = newJArray()
  for scenario in scenarios():
    if words.len > 0 and not words.anyIt(it in scenario.name): continue
    let refDir = workDir / "reference" / scenario.name
    let portDir = workDir / "port" / scenario.name
    createDir(refDir)
    createDir(portDir)
    var same = 0
    var outputs: seq[string]
    for i, s in scenario.steps:
      inc steps
      if s.commit.len > 0: commitToRepo(s.commit)
      refDir.apply(s)
      portDir.apply(s)
      let (refCode, refOut, refErr) = run(reference, refDir, s.command)
      let (portCode, portOut, portErr) = run(candidate, portDir, s.command)
      var problems: seq[string]
      if refCode != portCode: problems.add "exit code " & $refCode & " vs " & $portCode
      if refOut != portOut: problems.add "stdout:\n" & refOut & "---\n" & portOut
      if refErr != portErr: problems.add "stderr:\n" & refErr & "---\n" & portErr
      let refFiles = snapshot(refDir)
      let portFiles = snapshot(portDir)
      var names = toHashSet(toSeq(refFiles.keys)) + toHashSet(toSeq(portFiles.keys))
      for name in names.toSeq.sorted:
        if name notin refFiles: problems.add "only the port wrote " & name
        elif name notin portFiles: problems.add "only the reference wrote " & name
        elif refFiles[name] != portFiles[name]: problems.add "different " & name
      let label = scenario.name & " step " & $(i + 1) & " (gleam " & s.command.join(" ") & ")"
      if problems.len == 0:
        inc identical
        inc same
      else:
        for problem in problems:
          inc errors
          echo "ERROR ", label, ": ", problem
      outputs.add refErr & refOut
    results.add %*{"scenario": scenario.name, "about": scenario.about,
                   "steps": scenario.steps.len, "identical": same,
                   "commands": scenario.steps.mapIt(it.command.join(" ")),
                   "output": outputs}
    echo scenario.name, ": ", same, "/", scenario.steps.len, " steps identical"
  if jsonOut.len > 0:
    writeFile(jsonOut, pretty(%*{"date": now().format("yyyy-MM-dd"), "steps": steps,
                                 "identical": identical, "scenarios": results}) & "\n")
  if not keep: removeDir(workDir)
  echo "depscheck: ", identical, "/", steps, " steps identical, ", errors, " differences"
  if errors > 0: quit 1

main()
