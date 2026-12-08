## Compares the command line of the port's `gleam` (build/gleamc, or
## `--candidate:PATH`) with the reference binary (`$GLEAM_BIN`, else `gleam` on
## the PATH): for every command, `-h`, `--help` and `gleam help ...`, and a
## list of wrong command lines. Each run is compared on its standard output,
## standard error and exit code, byte for byte. Runs in an empty folder, so no
## command finds a project.
##
## Then the commands that work on a project (`format`, `check`, `export`,
## `clean`): the same steps on two copies of a small project, one for each
## binary, comparing the output of each step and, at the end of each, the
## files of the project (the folder `build` by the names of its files only).
##
##   nim r tools/clicheck.nim [--candidate:PATH] [--list] [--verbose]
##
## `--verbose` prints a line `OK ...` for each command line that is the same.
import std/[algorithm, os, osproc, streams, strutils]
import gleam_in_nim/[clap, flate, zip_writer]
import gleam_in_nim/cli/lib

proc paths(cmd: Cmd, prefix: seq[string], into: var seq[seq[string]]) =
  for sub in cmd.subcommands:
    let path = prefix & sub.name
    into.add path
    paths(sub, path, into)

proc cases*(): seq[seq[string]] =
  result.add @[]
  result.add @["-h"]
  result.add @["--help"]
  result.add @["--version"]
  result.add @["-V"]
  result.add @["help"]
  var all: seq[seq[string]]
  paths(gleamCommand(), @[], all)
  for path in all:
    result.add path & "-h"
    result.add path & "--help"
    if path[^1] != "help":
      result.add "help" & path
  for path in all:
    # A command with subcommands and none given: its help, on stderr.
    if path.len >= 1 and path[0] in ["docs", "deps", "hex", "export"] and path.len == 1:
      result.add path
  result.add @[
    @["bogus"], @["buld"], @["biuld"], @["exprot"], @["help", "bogus"], @["help", "-h"],
    @["help", "deps", "bogus"],
    @["build", "--wat"], @["build", "--target"], @["build", "--target", "foo"],
    @["build", "-t", "ERL"], @["build", "--target=jss"], @["build", "-tfoo"],
    @["build", "--warnings-as-errors=true"], @["build", "--warnings-as-errors", "--warnings-as-errors"],
    @["build", "extra"], @["build", "--targt", "erlang"], @["build", "--no-print"],
    @["check", "-x"], @["format", "--chek"], @["format", "--stdin", "--check", "-z"],
    @["run", "--runtime", "nod"], @["run", "--runtime"], @["test", "--module", "x"],
    @["new"], @["new", "--template", "lib", "x"], @["new", "a", "b"],
    @["compile-package"], @["compile-package", "--target", "erlang"],
    @["compile-package", "--target", "erlang", "--package", "p", "--out", "o", "--lib", "l",
      "--otp-app-names", "a"],
    @["compile-package", "--target", "erlang", "--package", "p", "--out", "o", "--lib", "l",
      "--otp-app-names", "=b"],
    @["deps", "tree", "--package", "a", "--invert", "b"],
    @["deps", "tree", "-p"], @["deps", "lst"], @["hex", "retire", "--reason", "bad"],
    @["hex", "owner", "add", "--level", "ful"], @["hex", "owner"],
    @["add"], @["remove"], @["export", "escrpt"], @["export", "javascript-prelude", "--out"],
    @["lsp", "--stdio"], @["--wat"], @["-x"], @["update", "--x"],
    @["docs", "remove", "--package", "a"], @["run", "--modul", "x"],
    @["build", "-t", "erlang", "--wat"], @["build", "-t", "erlang", "-x"],
    @["run", "-m", "a", "--modul", "b"], @["new", "--name", "x"], @["add", "--dev"],
    @["export", "javascript-prelude", "--ot", "x"], @["format", "a", "--stdin=1"],
    @["help", "export", "escript", "x"], @["hex", "retire", "--package", "a"]]

proc runOne(binary: string, args: seq[string], dir: string, input = ""): (string, string, int) =
  let process = startProcess(binary, workingDir = dir, args = args, options = {})
  if input.len > 0: process.inputStream.write input
  process.inputStream.close()
  let output = process.outputStream.readAll()
  let errors = process.errorStream.readAll()
  let code = process.waitForExit()
  process.close()
  (output, errors, code)

const
  tidy = "pub fn main() {\n  echo 1\n}\n"
  untidy = "pub fn   main( ) {  echo 1 }"
  broken = "pub fn main( {\n"

proc writeProject(dir: string) =
  removeDir(dir)
  createDir(dir / "src" / "nested")
  createDir(dir / "test")
  createDir(dir / "other")
  writeFile(dir / "gleam.toml", "name = \"tidy\"\nversion = \"1.0.0\"\n")
  writeFile(dir / "src" / "tidy.gleam", "/// A module.\n\n/// The main.\n" & tidy)
  writeFile(dir / "src" / "untidy.gleam", untidy)
  writeFile(dir / "src" / "nested" / "deep.gleam", untidy)
  writeFile(dir / "src" / "Invalid.gleam", untidy)
  writeFile(dir / "test" / "tidy_test.gleam", untidy)
  writeFile(dir / "other" / "broken.gleam", broken)

const projectSteps: seq[(seq[string], string)] = @[
  (@["format", "--check"], ""),
  (@["format", "--check", "src/tidy.gleam"], ""),
  (@["format", "--check", "src", "src/untidy.gleam"], ""),
  (@["format", "--check", "missing.gleam"], ""),
  (@["format", "--stdin"], untidy),
  (@["format", "--stdin", "--check"], untidy),
  (@["format", "--stdin", "--check"], tidy),
  (@["format", "--stdin"], broken),
  (@["format", "other/broken.gleam"], ""),
  (@["format", "src"], ""),
  (@["format", "--check"], ""),
  (@["format"], ""),
  (@["format", "--check"], ""),
  (@["check"], ""),
  (@["export", "javascript-prelude"], ""),
  (@["export", "typescript-prelude"], ""),
  (@["export", "javascript-prelude", "--out", "prelude.mjs"], ""),
  (@["export", "typescript-prelude", "--out=prelude.d.mts"], ""),
  (@["export", "package-interface"], ""),
  (@["export", "package-interface", "--out", "out/interface.json"], ""),
  (@["export", "package-information"], ""),
  (@["export", "package-information", "--out", "out/information.json"], ""),
  (@["export", "escript"], ""),
  (@["export", "erlang-shipment"], ""),
  (@["clean"], ""),
  (@["clean"], ""),
  (@["build", "--target", "javascript"], ""),
  (@["check", "--target", "erlang"], ""),
]

proc normalise(text, dir: string): string =
  ## The project's folder as `$DIR`, and `Compiled in 0.02s` as `in TIME`.
  for line in text.replace(dir, "$DIR").splitLines(keepEol = true):
    var at = line.find("Compiled in ")
    if at < 0: at = line.find("Checked in ")
    if at >= 0: result.add line[0 .. line.find(" in ", at)] & "in TIME\n"
    else: result.add line

proc escriptSummary(escript: string): string =
  ## The escript `tidy`: its three header lines, the names in its archive, and
  ## whether src/gleam_in_nim/zip_writer.nim, given the same files, writes the
  ## archive byte for byte. The BEAM files hold the path of their project, so
  ## the two escripts differ there; for the reference's this says that the
  ## port's archive is the one zip 8.6 writes.
  let lines = escript.split('\n')
  let header = lines[0 .. 2].join("\n") & "\n"
  let archive = escript[header.len .. ^1]
  proc u16(at: int): int = ord(archive[at]) or (ord(archive[at + 1]) shl 8)
  proc u32(at: int): int = u16(at) or (u16(at + 2) shl 16)
  result = header
  var zip = ZipWriter()
  var at = 0
  while at + 4 <= archive.len and u32(at) == 0x04034b50:
    let (meth, csize) = (u16(at + 8), u32(at + 18))
    let (nameLen, extraLen) = (u16(at + 26), u16(at + 28))
    let name = archive[at + 30 ..< at + 30 + nameLen]
    let start = at + 30 + nameLen + extraLen
    let content = if meth == 8: inflate(archive.toOpenArrayByte(start, start + csize - 1))
                  else: @(archive.toOpenArrayByte(start, start + csize - 1))
    zip.addFile(name, content)
    result.add name & "\n"
    at = start + csize
  let rewritten = zip.finish()
  let same = rewritten.len == archive.len and
    (archive.len == 0 or equalMem(unsafeAddr rewritten[0], unsafeAddr archive[0], archive.len))
  result.add "archive as zip_writer.nim writes it: " & $same

proc tree(dir: string): string =
  var files: seq[string]
  for path in walkDirRec(dir, relative = true):
    # The lock files and `build/packages` are made by `download_dependencies`,
    # which the port does not have yet (cli/build.nim has a stand-in; the
    # step hex-client ports it).
    if path.endsWith(".lock") or path.startsWith("build/packages/"): continue
    if path.startsWith("build/"): files.add path & " (build)"
    elif path == "tidy": files.add path & "\n" & escriptSummary(readFile(dir / path))
    else: files.add path & "\n" & readFile(dir / path)
  files.sort()
  files.join("\n---\n")

var verbose = false

proc checkProjects(reference, candidate: string, same, different: var int) =
  let root = getTempDir() / "clicheck-projects"
  let refDir = root / "reference"
  let portDir = root / "candidate" # as long as "reference": paths wrap the same
  writeProject(refDir)
  writeProject(portDir)
  for (args, input) in projectSteps:
    var want = runOne(reference, args, refDir, input)
    var got = runOne(candidate, args, portDir, input)
    want[0] = want[0].normalise(refDir)
    want[1] = want[1].normalise(refDir)
    got[0] = got[0].normalise(portDir)
    got[1] = got[1].normalise(portDir)
    let wantTree = tree(refDir)
    let gotTree = tree(portDir)
    let label = "(in a project) gleam " & args.join(" ") & (if input.len > 0: " < " & input.escape else: "")
    if want == got and wantTree == gotTree:
      inc same
      if verbose: echo "OK ", label, " (exit ", want[2], ")"
      continue
    inc different
    echo "ERROR ", label
    if want[2] != got[2]: echo "  exit code: reference ", want[2], ", port ", got[2]
    for (name, a, b) in [("stdout", want[0], got[0]), ("stderr", want[1], got[1]),
                         ("files", wantTree, gotTree)]:
      if a != b:
        echo "  ", name, " reference:\n", a.indent(4), "\n  ", name, " port:\n", b.indent(4)

proc main() =
  var candidate = absolutePath("build/gleamc")
  var list = false
  for arg in commandLineParams():
    if arg.startsWith("--candidate:"): candidate = absolutePath(arg["--candidate:".len .. ^1])
    elif arg == "--list": list = true
    elif arg == "--verbose": verbose = true
  var reference = getEnv("GLEAM_BIN", findExe("gleam"))
  # The runs happen in another folder: a relative path would not be found.
  if reference.len > 0: reference = absolutePath(reference)
  if list:
    for c in cases(): echo c.join(" ")
    return
  if reference.len == 0:
    quit "ERROR no reference binary: set GLEAM_BIN"
  let dir = getTempDir() / "clicheck"
  createDir(dir)
  # clap names the program by its file: both are run as `gleam`.
  for (name, path) in [("reference", reference), ("candidate", candidate)]:
    let copy = getTempDir() / "clicheck-bin" / name / "gleam"
    createDir(copy.parentDir)
    copyFileWithPermissions(path, copy)
  reference = getTempDir() / "clicheck-bin" / "reference" / "gleam"
  candidate = getTempDir() / "clicheck-bin" / "candidate" / "gleam"
  var same, different = 0
  for args in cases():
    let want = runOne(reference, args, dir)
    let got = runOne(candidate, args, dir)
    if want == got:
      inc same
      if verbose: echo "OK gleam ", args.join(" "), " (exit ", want[2], ")"
    else:
      inc different
      echo "ERROR gleam ", args.join(" ")
      if want[2] != got[2]: echo "  exit code: reference ", want[2], ", port ", got[2]
      for (name, a, b) in [("stdout", want[0], got[0]), ("stderr", want[1], got[1])]:
        if a != b:
          echo "  ", name, " reference:\n", a.indent(4), "\n  ", name, " port:\n", b.indent(4)
  checkProjects(reference, candidate, same, different)
  echo same, " of ", same + different, " command lines identical"
  if different > 0: quit 1

when isMainModule: main()
