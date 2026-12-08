## porttests: Gleam's own test suites, compiled by the port and run.
##
##   nim r -d:release tools/porttests.nim [language|stdlib|all] [--target erlang|javascript] [--compare]
##
## `language` is upstream's `test/language` (from reference/gleam, or
## $GLEAM_REF), with its dependencies from Hex at the versions of its
## manifest.toml (the tarballs' sha256 checked against the manifest).
## `stdlib` is gleam_stdlib at the corpus commit (`nim r tools/corpus.nim fetch
## stdlib` first), with the gleeunit copy in its own test/ folder.
##
## For each suite it does what `gleam test` does, with the port.
##
## - JavaScript (the default): compiles every dependency, then the package
##   with its tests, into build/porttests/<suite>/build/dev/javascript
##   (through `compile-package`, as the build tool calls it for each
##   package), writes the prelude and the entry module, and runs it with Node
##   from the package folder.
## - Erlang: builds the project with the port's `gleam build --target erlang`
##   (the project compiler, which hands the Erlang to an escript that writes
##   the .beam files: it needs Erlang/OTP 27 or newer on the PATH), then runs
##   `erl -pa .../ebin -eval "<package>@@main:run(<package>_test)" -noshell`.
##
## A suite passes when Node or the BEAM exits with 0.
##
## With --compare it also runs the reference (`$GLEAM_BIN`, or reference/bin/gleam,
## or gleam on the PATH) on a second copy and checks that every generated file
## outside `_gleam_artefacts` (whose caches hold times) is byte for byte the
## reference's, and that the tests print the same summary. The reference
## builds in the same folder (the port's build is moved aside first), because
## a .beam file keeps the folder it was built in; so the .beam files are
## compared byte for byte too.
##
## Prints one `ERROR ...` line per problem and a summary line per suite; the
## compiler's warnings go to build/porttests/warnings.txt.
import std/[options, os, osproc, sequtils, strutils, tables]
import gleam_in_nim/[build, error, javascript, manifest, paths]
import gleam_in_nim/analyse/inferred
import gleam_in_nim/build/project_compiler
import gleam_in_nim/cli/[build as clibuild, compile_package]

const root = currentSourcePath().parentDir.parentDir
const compilerVersion = "1.19.2"

var problems = 0

proc problem(text: string) =
  echo "ERROR ", text
  inc problems

proc run(cmd: string, dir = ""): (string, int) =
  execCmdEx(cmd, workingDir = dir)

proc referenceSource(): string =
  getEnv("GLEAM_REF", root / "reference" / "gleam")

proc referenceBinary(): string =
  let env = getEnv("GLEAM_BIN")
  if env.len > 0: return env
  if fileExists(root / "reference" / "bin" / "gleam"): return root / "reference" / "bin" / "gleam"
  findExe("gleam")

proc hexDependencies(dir: string) =
  ## Every package of manifest.toml into build/packages/<name>, from Hex.
  let manifest = readFile(dir / "manifest.toml")
  for line in manifest.splitLines:
    if not line.strip.startsWith("{ name = "): continue
    proc field(name: string): string =
      let start = line.find(name & " = \"")
      if start < 0: return ""
      let from0 = start + name.len + 4
      line[from0 ..< line.find('"', from0)]
    let (name, version, checksum) = (field("name"), field("version"), field("outer_checksum"))
    let tarball = root / ".corpus-cache" / "hex" / name & "-" & version & ".tar"
    if not fileExists(tarball):
      createDir tarball.parentDir
      let (output, code) = run("curl -sSfL -o " & quoteShell(tarball) &
        " https://repo.hex.pm/tarballs/" & name & "-" & version & ".tar")
      if code != 0: quit "ERROR downloading " & name & ": " & output, 1
    let (sum, _) = run("sha256sum " & quoteShell(tarball))
    if sum.splitWhitespace[0].toUpperAscii != checksum.toUpperAscii:
      quit "ERROR checksum of " & tarball & " is not the manifest's", 1
    let target = dir / "build" / "packages" / name
    createDir target
    let (output, code) = run("tar -xOf " & quoteShell(tarball) & " contents.tar.gz | tar -xz -C " &
      quoteShell(target))
    if code != 0: quit "ERROR unpacking " & name & ": " & output, 1

proc packageName(dir: string): string =
  for line in readFile(dir / "gleam.toml").splitLines:
    if line.startsWith("name"): return line.split('"')[1]

proc compileWithPort(dir: string): bool =
  ## Dependencies (in production mode, as `--no-dev`), then the package.
  let lib = dir / "build" / "dev" / "javascript"
  createDir lib
  var packages: seq[(string, string, bool)]
  if dirExists(dir / "build" / "packages"):
    # Hex packages here depend on nothing but each other in the order the
    # manifest's requirements give; for these suites the standard library is
    # the only one the others need.
    var names = toSeq(walkDirs(dir / "build" / "packages" / "*")).mapIt(it.lastPathPart)
    names = names.filterIt(it == "gleam_stdlib") & names.filterIt(it != "gleam_stdlib")
    for name in names: packages.add (name, dir / "build" / "packages" / name, true)
  let name = packageName(dir)
  packages.add (name, dir, false)
  for (name, path, noDev) in packages:
    try:
      command(CompilePackage(target: tgJavaScript, packageDirectory: path,
        outputDirectory: lib / name, librariesDirectory: lib,
        javascriptPrelude: some("../prelude.mjs"), noDev: noDev))
    except CompileFailure as failure:
      problem "the port did not compile " & name & ":\n" & failure.error.prettyString
      return false
  writeFile(lib / "prelude.mjs", PRELUDE)
  # `write_prelude` writes prelude.d.mts only when TypeScript declarations are on
  true

proc buildWithPort(dir: string): bool =
  ## `gleam build --target erlang`: the port's project compiler, from the
  ## folder of the project, with the dependencies already in build/packages.
  let previous = getCurrentDir()
  setCurrentDir dir
  defer: setCurrentDir previous
  let parsed = parseManifest(readFile(dir / "manifest.toml"))
  if not parsed.isOk:
    problem "manifest.toml of " & dir
    return false
  try:
    discard clibuild.main(newProjectPaths(dir), Options(rootTargetSupport: tsEnforced,
      codegen: cgAll, compile: cpAll, mode: mdDev, target: some(tgErlang),
      noPrintProgress: true, erlangOutput: eoBinary), parsed.value)
  except CompileFailure as failure:
    problem "the port did not build " & dir.lastPathPart & ":\n" & failure.error.prettyString
    return false
  true

proc runOnBeam(dir, testModule: string): (string, int) =
  ## `run_erlang_command` of compiler-cli/src/run.rs.
  var args = ""
  for path in walkDirs(dir / "build" / "dev" / "erlang" / "*"):
    args.add " -pa " & quoteShell(path / "ebin")
  run("erl" & args & " -eval " & quoteShell(packageName(dir) & "@@main:run(" &
    testModule.replace('/', '@') & ")") & " -noshell -extra", dir)

proc runOnNode(dir, testModule: string): (string, int) =
  ## `write_javascript_entrypoint` and `run_javascript_node_command` of
  ## compiler-cli/src/run.rs.
  let packageDir = dir / "build" / "dev" / "javascript" / packageName(dir)
  let entry = packageDir / "gleam@@private_main_v" & compilerVersion & ".mjs"
  writeFile(entry, "import { main } from \"./" & testModule & ".mjs\";\nmain();\n")
  run("node " & quoteShell(entry), dir)

proc summary(output: string): string =
  ## The last line of gleeunit's report, without colours.
  var lines = output.strip.splitLines
  result = lines[^1]
  while '\e' in result:
    let a = result.find('\e')
    let b = result.find('m', a)
    result = result[0 ..< a] & result[b + 1 .. ^1]

proc isCache(path: string): bool =
  path.splitFile.ext in [".cache", ".cache_meta", ".cache_inline", ".cache_warnings"]

proc compare(port, reference, target: string): (int, int) =
  ## Generated files compared and those that differ. Caches hold times and
  ## are not compared.
  let portLib = port / "build" / "dev" / target
  let refLib = reference / "build" / "dev" / target
  for path in walkDirRec(refLib, relative = true):
    if path.isCache or path == "fingerprint" or "gleam@@private_main" in path: continue
    if target == "javascript" and "_gleam_artefacts" in path: continue
    inc result[0]
    if not fileExists(portLib / path):
      problem "missing in the port's build: " & path
      inc result[1]
    elif readFile(portLib / path) != readFile(refLib / path):
      problem "different from the reference: " & path
      inc result[1]
  for path in walkDirRec(portLib, relative = true):
    if path.isCache or "gleam@@private_main" in path: continue
    if target == "javascript" and "_gleam_artefacts" in path: continue
    if not fileExists(refLib / path):
      problem "only in the port's build: " & path
      inc result[1]

proc prepare(suite, dest: string) =
  removeDir dest
  createDir dest.parentDir
  case suite
  of "language":
    let source = referenceSource() / "test" / "language"
    if not dirExists(source): quit "ERROR no reference checkout: run reference/fetch.sh source", 1
    copyDir(source, dest)
    removeDir dest / "build"
    hexDependencies(dest)
  of "stdlib":
    let source = root / ".corpus-cache" / "gleam-lang__stdlib"
    if not dirExists(source): quit "ERROR no gleam_stdlib: run nim r tools/corpus.nim fetch stdlib", 1
    let (output, code) = run("git clone --quiet " & quoteShell(source) & " " & quoteShell(dest))
    if code != 0: quit "ERROR copying gleam_stdlib: " & output, 1
    # The standard library depends on nothing and commits no manifest; the
    # reference writes this one, the port's build (which does not resolve
    # dependencies) needs it written.
    if not fileExists(dest / "manifest.toml"):
      writeFile(dest / "manifest.toml", "packages = []\n\n[requirements]\n")
  else: quit "unknown suite " & suite, 2

proc testSuite(suite, target: string, withReference: bool) =
  let dest = root / "build" / "porttests" / target / suite
  prepare(suite, dest)
  let testModule = packageName(dest) & "_test"
  let runtime = if target == "erlang": "erl" else: "node"
  let built = if target == "erlang": buildWithPort(dest) else: compileWithPort(dest)
  if not built:
    echo suite, " on ", runtime, ": does not compile"
    return
  let (output, code) =
    if target == "erlang": runOnBeam(dest, testModule) else: runOnNode(dest, testModule)
  let portSummary = output.summary
  if code != 0:
    let lines = output.strip.splitLines
    problem suite & ": " & runtime & " exited with " & $code & "\n" &
      lines[^min(20, lines.len) .. ^1].join("\n")
  var line = suite & " on " & runtime & ": " & portSummary & " (exit " & $code & ")"
  if withReference:
    let bin = referenceBinary()
    if bin.len == 0: quit "ERROR --compare needs the reference binary", 1
    # The reference builds in the same folder as the port did, which is moved
    # aside first: compiled Erlang keeps the paths it was built at.
    let portDir = dest & "-port"
    removeDir portDir
    moveDir(dest, portDir)
    let refDir = dest
    prepare(suite, refDir)
    let command = quoteShell(bin) & " test --target " & target &
      (if target == "javascript": " --runtime nodejs" else: "")
    let (refOutput, refCode) = run(command, refDir)
    if refCode != 0: problem suite & ": the reference's tests fail\n" & refOutput
    if refOutput.summary != portSummary:
      problem suite & ": the reference reports " & refOutput.summary
    let (files, different) = compare(portDir, refDir, target)
    line.add ", " & $(files - different) & " generated files identical to the reference's, " &
      $different & " different"
  echo line

proc main() =
  # The port prints compile warnings to stderr, as `gleam` does: hundreds of
  # lines here (test/language has warnings on purpose). They go to a file.
  createDir root / "build" / "porttests"
  discard stderr.reopen(root / "build" / "porttests" / "warnings.txt", fmWrite)
  var suites: seq[string]
  var withReference = false
  var target = "javascript"
  let args = commandLineParams()
  var i = 0
  while i < args.len:
    let arg = args[i]
    if arg == "--compare": withReference = true
    elif arg == "--target" and i + 1 < args.len:
      inc i
      target = args[i]
    elif arg.startsWith("--target="): target = arg.split('=', 1)[1]
    elif arg == "all": suites.add @["language", "stdlib"]
    else: suites.add arg
    inc i
  if target notin ["erlang", "javascript"]: quit "unknown target " & target, 2
  if suites.len == 0: suites = @["language", "stdlib"]
  for suite in suites:
    try:
      testSuite(suite, target, withReference)
    except CatchableError as e:
      problem suite & ": " & e.msg
  if problems > 0:
    echo problems, " problems"
    quit 1

main()
