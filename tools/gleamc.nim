## gleamc: the port's `gleam`, as far as it goes, for tools/difftest.nim and
## by hand. It takes the command line of the reference binary:
##
##   gleamc compile-package --target erlang|javascript --package DIR --out DIR --lib DIR
##          [--no-beam] [--no-dev] [--javascript-prelude PATH] [--otp-app-names a=b,c=d]
##   gleamc build [--target erlang|javascript] [--warnings-as-errors] [--no-print-progress]
##   gleamc run [--target T] [--runtime nodejs|deno|bun] [--module M] [--no-print-progress] [ARGS...]
##   gleamc test [--target T] [--runtime R] [ARGS...]
##   gleamc dev [--target T] [--runtime R] [--no-print-progress] [ARGS...]
##   gleamc lsp
##   gleamc docs build [--target erlang|javascript]
##
## `build` runs in the current directory, which must be the root of the
## project; `run`, `test` and `dev` look for it in the parent directories too,
## as upstream does. All take the dependencies as they are
## (`downloadDependencies` in `cli/build.nim`): they read `manifest.toml` and
## expect the packages in `build/packages`, where an earlier `gleam build` put
## them. Resolving and downloading them is the step hex-client.
##
## Build it with `nim c -d:release -o:build/gleamc tools/gleamc.nim`. An error
## is printed to stderr as the reference prints it, and the exit code is 1.
## The rest of the command line is the step everyday-commands.
import std/[options, os, strutils, tables]
import gleam_in_nim/[build, error, paths]
import gleam_in_nim/analyse/inferred
import gleam_in_nim/build/[module, project_compiler, telemetry]
import gleam_in_nim/cli/[build as clibuild, compile_package, docs as clidocs, fs, lsp, run]
import gleam_in_nim/cli/new as clinew
import gleam_in_nim/cli/fix as clifix
import gleam_in_nim/config as gleamconfig

proc usage() {.noreturn.} =
  stderr.writeLine "usage: gleamc build [--target T] [--warnings-as-errors] [--no-print-progress]"
  stderr.writeLine "usage: gleamc run|test|dev [--target T] [--runtime R] [--module M] [--no-print-progress] [ARGS...]"
  stderr.writeLine "usage: gleamc lsp"
  stderr.writeLine "usage: gleamc fix"
  stderr.writeLine "usage: gleamc new PROJECT_ROOT [--name NAME] [--template erlang|javascript] [--skip-git] [--skip-github]"
  stderr.writeLine "usage: gleamc docs build [--target T]"
  stderr.writeLine "usage: gleamc compile-package --target T --package P --out O --lib L [--no-beam] [--no-dev] [--javascript-prelude J] [--otp-app-names a=b,...]"
  quit 2

proc commandDocsBuild(args: seq[string]) =
  ## `gleam docs build` (compiler-cli/src/docs.rs `build`). `--open` needs a browser: not here.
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
  clidocs.build(paths, clidocs.BuildOptions(target: target))

proc commandBuild(args: seq[string]) =
  ## `command_build` of compiler-cli/src/lib.rs.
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
  let manifest = downloadDependencies(paths, nullTelemetry())
  discard clibuild.main(paths, Options(
    rootTargetSupport: tsEnforced,
    warningsAsErrors: warningsAsErrors,
    codegen: cgAll,
    compile: cpAll,
    mode: mdDev,
    target: target,
    noPrintProgress: noPrintProgress,
    erlangOutput: eoBinary), manifest)

proc commandRun(args: seq[string]) =
  ## `run`, `test` and `dev` of compiler-cli/src/lib.rs: options first, then
  ## the program's own arguments (clap's `trailing_var_arg`).
  let which = case args[0]
    of "test": whTest
    of "dev": whDev
    else: whSrc
  var target = none(Target)
  var runtime = none(Runtime)
  var module = none(string)
  var noPrintProgress = false
  var arguments: seq[string]
  var i = 1
  while i < args.len:
    var arg = args[i]
    if arguments.len > 0 or not arg.startsWith("-"):
      arguments.add arg
      inc i
      continue
    if arg == "--":
      arguments.add args[i + 1 .. ^1]
      break
    var value = ""
    if arg.startsWith("--") and '=' in arg:
      value = arg.split('=', 1)[1]
      arg = arg.split('=', 1)[0]
    proc next(): string =
      if value.len > 0: return value
      inc i
      if i >= args.len: usage()
      args[i]
    case arg
    of "--target", "-t":
      case next().toLowerAscii
      of "erlang", "erl": target = some(tgErlang)
      of "javascript", "js": target = some(tgJavaScript)
      else: usage()
    of "--runtime":
      case next().toLowerAscii
      of "nodejs", "node": runtime = some(rtNodeJs)
      of "deno": runtime = some(rtDeno)
      of "bun": runtime = some(rtBun)
      else: usage()
    of "--module", "-m":
      if which != whSrc: usage()
      module = some(next())
    of "--no-print-progress":
      if which == whTest: usage()
      noPrintProgress = true
    else: usage()
    inc i
  let paths = newProjectPaths(getProjectRoot(getCurrentDir()))
  run.command(paths, arguments, target, runtime, module, which, noPrintProgress)

proc commandNew(args: seq[string]): clinew.NewOptions =
  ## The options of `gleam new` (`NewOptions` of compiler-cli/src/lib.rs).
  result = clinew.NewOptions(temp: clinew.tErlang)
  var root = none(string)
  var positionalOnly = false
  var i = 1
  while i < args.len:
    var arg = args[i]
    if positionalOnly or arg == "--":
      if arg == "--" and not positionalOnly: positionalOnly = true
      else:
        if root.isSome: usage()
        root = some(arg)
      inc i
      continue
    var value = none(string)
    if arg.startsWith("--") and '=' in arg:
      value = some(arg.split('=', 1)[1])
      arg = arg.split('=', 1)[0]
    template v(): string =
      if value.isNone:
        inc i
        if i >= args.len: usage()
        value = some(args[i])
      value.get
    case arg
    of "--name": result.name = some(v())
    of "--template":
      case v().toLowerAscii
      of "erlang": result.temp = clinew.tErlang
      of "javascript": result.temp = clinew.tJavaScript
      else: usage()
    of "--skip-git": result.skipGit = true
    of "--skip-github": result.skipGithub = true
    else:
      if arg.startsWith("-") or root.isSome: usage()
      root = some(arg)
    inc i
  if root.isNone: usage()
  result.projectRoot = root.get

proc main() =
  let args = commandLineParams()
  if args.len > 0 and args[0] in ["run", "test", "dev"]:
    try:
      commandRun(args)
    except CompileFailure as failure:
      stderr.write failure.error.prettyString
      quit 1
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
  if args.len > 0 and args[0] == "fix":
    if args.len > 1: usage()
    try:
      # `find_project_paths` of lib.rs: the project around the current directory.
      clifix.run(newProjectPaths(getProjectRoot(getCurrentDir())))
    except CompileFailure as failure:
      stderr.write failure.error.prettyString
      quit 1
    return
  if args.len > 0 and args[0] == "new":
    try:
      clinew.create(commandNew(args), gleamconfig.CompilerVersion)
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
