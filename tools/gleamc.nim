## gleamc: the port's `gleam`, as far as it goes, for tools/difftest.nim and
## by hand. It takes the command line of the reference binary:
##
##   gleamc compile-package --target erlang|javascript --package DIR --out DIR --lib DIR
##          [--no-beam] [--no-dev] [--javascript-prelude PATH] [--otp-app-names a=b,c=d]
##   gleamc build [--target erlang|javascript] [--warnings-as-errors] [--no-print-progress]
##   gleamc lsp
##   gleamc docs build [--target erlang|javascript]
##
## `build` runs in the current directory, which must be the root of the
## project (upstream also looks in the parent directories), and takes the
## dependencies as they are: it reads `manifest.toml` and expects the packages
## in `build/packages`, where an earlier `gleam build` put them. Resolving and
## downloading them is the step hex-client.
##
## Build it with `nim c -d:release -o:build/gleamc tools/gleamc.nim`. An error
## is printed to stderr as the reference prints it, and the exit code is 1.
## The rest of the command line is the step everyday-commands.
import std/[options, os, strutils, tables]
import gleam_in_nim/[build, error, manifest, paths]
import gleam_in_nim/analyse/inferred
import gleam_in_nim/build/[module, project_compiler]
import gleam_in_nim/cli/[build as clibuild, compile_package, docs as clidocs, lsp]
import gleam_in_nim/error/file_io

proc usage() {.noreturn.} =
  stderr.writeLine "usage: gleamc build [--target T] [--warnings-as-errors] [--no-print-progress]"
  stderr.writeLine "usage: gleamc lsp"
  stderr.writeLine "usage: gleamc docs build [--target T]"
  stderr.writeLine "usage: gleamc compile-package --target T --package P --out O --lib L [--no-beam] [--no-dev] [--javascript-prelude J] [--otp-app-names a=b,...]"
  quit 2

proc readManifest(paths: ProjectPaths): Manifest =
  ## In place of `download_dependencies`: the manifest an earlier `gleam build` left.
  let manifestPath = paths.manifest
  if not fileExists(manifestPath):
    raise compileFailure(Error(kind: ekFileIo, vFileIo: FileIoError(kind: fkFile,
      action: action(fiaRead), path: manifestPath,
      cause: other("gleamc does not download dependencies: run gleam build first"))))
  let parsed = parseManifest(readFile(manifestPath))
  if not parsed.isOk:
    raise compileFailure(Error(kind: ekFileIo, vFileIo: FileIoError(kind: fkFile,
      action: action(fiaParse), path: manifestPath, cause: other($parsed.error))))
  parsed.value

proc commandDocsBuild(args: seq[string]) =
  ## `gleam docs build` (compiler-cli/src/docs.rs `build`), with the manifest
  ## read from disk. `--open` needs a browser: not here.
  var target = none(Target)
  var i = 2
  while i < args.len:
    var arg = args[i]
    var value = ""
    if '=' in arg:
      value = arg.split('=', 1)[1]
      arg = arg.split('=', 1)[0]
    case arg
    of "--target", "-t":
      if value.len == 0:
        inc i
        if i >= args.len: usage()
        value = args[i]
      case value.toLowerAscii
      of "erlang", "erl": target = some(tgErlang)
      of "javascript", "js": target = some(tgJavaScript)
      else: usage()
    else: usage()
    inc i
  let paths = newProjectPaths(getCurrentDir())
  clidocs.build(paths, clidocs.BuildOptions(target: target), readManifest(paths))

proc commandBuild(args: seq[string]) =
  ## `command_build` of compiler-cli/src/lib.rs, with the manifest read from
  ## disk in place of `download_dependencies`.
  var target = none(Target)
  var warningsAsErrors, noPrintProgress = false
  var i = 1
  while i < args.len:
    var arg = args[i]
    var value = ""
    if '=' in arg:
      value = arg.split('=', 1)[1]
      arg = arg.split('=', 1)[0]
    case arg
    of "--target", "-t":
      if value.len == 0:
        inc i
        if i >= args.len: usage()
        value = args[i]
      case value.toLowerAscii
      of "erlang", "erl": target = some(tgErlang)
      of "javascript", "js": target = some(tgJavaScript)
      else: usage()
    of "--warnings-as-errors": warningsAsErrors = true
    of "--no-print-progress": noPrintProgress = true
    else: usage()
    inc i
  let paths = newProjectPaths(getCurrentDir())
  let manifestPath = paths.manifest
  if not fileExists(manifestPath):
    raise compileFailure(Error(kind: ekFileIo, vFileIo: FileIoError(kind: fkFile,
      action: action(fiaRead), path: manifestPath,
      cause: other("gleamc build does not download dependencies: run gleam build first"))))
  let parsed = parseManifest(readFile(manifestPath))
  if not parsed.isOk:
    raise compileFailure(Error(kind: ekFileIo, vFileIo: FileIoError(kind: fkFile,
      action: action(fiaParse), path: manifestPath, cause: other($parsed.error))))
  discard clibuild.main(paths, Options(
    rootTargetSupport: tsEnforced,
    warningsAsErrors: warningsAsErrors,
    codegen: cgAll,
    compile: cpAll,
    mode: mdDev,
    target: target,
    noPrintProgress: noPrintProgress,
    erlangOutput: eoBinary), parsed.value)

proc main() =
  let args = commandLineParams()
  if args.len > 1 and args[0] == "docs" and args[1] == "build":
    try:
      commandDocsBuild(args)
    except CompileFailure as failure:
      stderr.write failure.error.prettyString
      quit 1
    return
  if args.len > 0 and args[0] == "build":
    try:
      commandBuild(args)
    except CompileFailure as failure:
      stderr.write failure.error.prettyString
      quit 1
    return
  if args.len > 0 and args[0] == "lsp":
    try:
      lsp.main()
    except CompileFailure as failure:
      stderr.write failure.error.prettyString
      quit 1
    return
  if args.len == 0 or args[0] != "compile-package": usage()
  var options = CompilePackage(target: tgErlang)
  var i = 1
  proc value(): string =
    inc i
    if i >= args.len: usage()
    args[i]
  while i < args.len:
    var arg = args[i]
    var inline = ""
    if arg.startsWith("--") and '=' in arg:
      inline = arg.split('=', 1)[1]
      arg = arg.split('=', 1)[0]
    template v(): string = (if inline.len > 0: inline else: value())
    case arg
    of "--target":
      case v().toLowerAscii
      of "erlang", "erl": options.target = tgErlang
      of "javascript", "js": options.target = tgJavaScript
      else: usage()
    of "--package": options.packageDirectory = v()
    of "--out": options.outputDirectory = v()
    of "--lib": options.librariesDirectory = v()
    of "--javascript-prelude": options.javascriptPrelude = some(v())
    of "--no-beam": options.skipBeamCompilation = true
    of "--no-dev": options.noDev = true
    of "--otp-app-names":
      for pair in v().split(','):
        if pair.len == 0: continue
        let parts = pair.split('=', 1)
        if parts.len != 2: usage()
        options.otpAppNames[parts[0]] = parts[1]
    else: usage()
    inc i
  try:
    command(options)
  except CompileFailure as failure:
    stderr.write failure.error.prettyString
    quit 1

main()
