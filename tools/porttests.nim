## porttests: Gleam's own test suites, compiled by the port and run.
##
##   nim r -d:release tools/porttests.nim [language|stdlib|all] [--compare]
##
## `language` is upstream's `test/language` (from reference/gleam, or
## $GLEAM_REF), with its dependencies from Hex at the versions of its
## manifest.toml (the tarballs' sha256 checked against the manifest).
## `stdlib` is gleam_stdlib at the corpus commit (`nim r tools/corpus.nim fetch
## stdlib` first), with the gleeunit copy in its own test/ folder.
##
## For each suite it does what `gleam test --target javascript --runtime
## nodejs` does, with the port: compiles every dependency, then the package
## with its tests, into build/porttests/<suite>/build/dev/javascript (through
## `compile-package`, as the build tool calls it for each package), writes the
## prelude and the entry module, and runs it with Node from the package folder.
## A suite passes when Node exits with 0.
##
## With --compare it also runs the reference (`$GLEAM_BIN`, or reference/bin/gleam,
## or gleam on the PATH) on a second copy and checks that every generated file
## outside `_gleam_artefacts` (whose caches hold times) is byte for byte the
## reference's, and that the tests print the same summary.
##
## Prints one `ERROR ...` line per problem and a summary line per suite; the
## compiler's warnings go to build/porttests/warnings.txt.
import std/[options, os, osproc, sequtils, strutils, tables]
import gleam_in_nim/[build, error, javascript]
import gleam_in_nim/cli/compile_package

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

proc compare(port, reference: string): int =
  ## Generated files that differ, outside `_gleam_artefacts`.
  let portLib = port / "build" / "dev" / "javascript"
  let refLib = reference / "build" / "dev" / "javascript"
  for path in walkDirRec(refLib, relative = true):
    if "_gleam_artefacts" in path or path == "fingerprint": continue
    if path.startsWith("gleam@@") or "/gleam@@private_main" in path: continue
    if not fileExists(portLib / path):
      problem "missing in the port's build: " & path
      inc result
    elif readFile(portLib / path) != readFile(refLib / path):
      problem "different from the reference: " & path
      inc result
  for path in walkDirRec(portLib, relative = true):
    if "_gleam_artefacts" in path or "/gleam@@private_main" in path: continue
    if not fileExists(refLib / path):
      problem "only in the port's build: " & path
      inc result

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
  else: quit "unknown suite " & suite, 2

proc testSuite(suite: string, withReference: bool) =
  let dest = root / "build" / "porttests" / suite
  prepare(suite, dest)
  let testModule = packageName(dest) & "_test"
  if not compileWithPort(dest):
    echo suite, ": does not compile"
    return
  let (output, code) = runOnNode(dest, testModule)
  let portSummary = output.summary
  if code != 0:
    problem suite & ": Node exited with " & $code & "\n" & output.strip.splitLines[^min(20, output.strip.splitLines.len) .. ^1].join("\n")
  var line = suite & ": " & portSummary & " (node exit " & $code & ")"
  if withReference:
    let bin = referenceBinary()
    if bin.len == 0: quit "ERROR --compare needs the reference binary", 1
    let refDir = root / "build" / "porttests" / suite & "-reference"
    prepare(suite, refDir)
    let (refOutput, refCode) = run(quoteShell(bin) & " test --target javascript --runtime nodejs", refDir)
    if refCode != 0: problem suite & ": the reference's tests fail\n" & refOutput
    if refOutput.summary != portSummary:
      problem suite & ": the reference reports " & refOutput.summary
    let files = toSeq(walkDirRec(dest / "build" / "dev" / "javascript", relative = true)).countIt(
      "_gleam_artefacts" notin it and "gleam@@private_main" notin it)
    let different = compare(dest, refDir)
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
  for arg in commandLineParams():
    if arg == "--compare": withReference = true
    elif arg == "all": suites.add @["language", "stdlib"]
    else: suites.add arg
  if suites.len == 0: suites = @["language", "stdlib"]
  for suite in suites: testSuite(suite, withReference)
  if problems > 0:
    echo problems, " problems"
    quit 1

main()
