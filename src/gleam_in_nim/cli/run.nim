## port-of: compiler-cli/src/run.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-cli/src/run.rs.

## `gleam run`, `gleam test` and `gleam dev`: build the project, check that
## the module has a public `main` function, and start the runtime on it. On
## Erlang that is `erl` with every package's `ebin` folder on the code path;
## on JavaScript a small entry module, `gleam@@private_main_v<version>.mjs`,
## that imports `main` and calls it, run by Node, Deno or Bun.
##
## Errors: upstream returns `Result<Command, Error>`; here `CompileFailure`
## is raised, as in the rest of the command line.
##
## Not here: upstream sets a Ctrl-C handler that ignores the signal, so that
## the Erlang shell gets it; the port lets the child have the terminal and
## does not install one.

import std/[options, os, strutils]
import ../[build, config, error, io, paths]
import ../analyse/inferred
import ../build/[project_compiler, telemetry]
import ../typ/module_interface
import ./[build as clibuild, cli, config as cliconfig, fs]

type Which* = enum
  whSrc
  whTest
  whDev

proc isGleamModule*(module: string): bool
proc getOrSuggestMainFunction(built: Built, module: string, target: Target): ModuleFunction
proc runErlangCommand(paths: ProjectPaths, package, module: string,
                      arguments: seq[string]): Command
proc runJavascriptBunCommand(paths: ProjectPaths, package, module: string,
                             arguments: seq[string]): Command
proc runJavascriptNodeCommand(paths: ProjectPaths, package, module: string,
                              arguments: seq[string]): Command
proc runJavascriptDenoCommand(paths: ProjectPaths, config: PackageConfig,
                              package, module: string, arguments: seq[string]): Command

proc setup*(paths: ProjectPaths, arguments: seq[string], target: Option[Target],
            runtime: Option[Runtime], module: Option[string], which: Which,
            noPrintProgress: bool): Command =
  # Validate the module path
  if module.isSome and not isGleamModule(module.get):
    raise compileFailure(Error(kind: ekInvalidModuleName, vInvalidModuleName: module.get))

  let telemetry: Telemetry = if noPrintProgress: nullTelemetry() else: newReporter()

  # Download dependencies
  let manifest = downloadDependencies(paths, telemetry)

  # Get the config for the module that is being run to check the target.
  # Also get the kind of the package the module belongs to: wether the module
  # belongs to a dependency or to the root package.
  let (modConfig, packageKind) =
    if module.isSome: findPackageConfigForModule(module.get, manifest, paths)
    else: (readRootConfig(paths), pkRoot)

  # The root config is required to run the project.
  let rootConfig = readRootConfig(paths)

  # Determine which module to run
  let module = module.get(case which
    of whSrc: rootConfig.name
    of whTest: rootConfig.name & "_test"
    of whDev: rootConfig.name & "_dev")

  let target = target.get(modConfig.target)

  let options = Options(
    warningsAsErrors: false,
    compile: (case packageKind
      # If we're trying to run a dependecy module we do not compile and
      # check the root package. So we can run the main function from a
      # dependency's module even if the root package doesn't compile.
      of pkDependency: cpDepsOnly
      of pkRoot: cpAll),
    codegen: cgAll,
    mode: mdDev,
    target: some(target),
    rootTargetSupport: (case packageKind
      # The module we want to run is in the root package, so we make sure that the package
      # can compile successfully for the current target.
      of pkRoot: tsEnforced
      # On the other hand, if we're trying to run a module that belongs to a dependency, we
      # only care if the dependency can compile for the current target.
      of pkDependency: tsNotEnforced),
    noPrintProgress: noPrintProgress,
    erlangOutput: eoBinary)

  let built = clibuild.main(paths, options, manifest)

  # A module can not be run if it does not exist or does not have a public main function.
  let mainFunction = getOrSuggestMainFunction(built, module, target)

  telemetry.running(module & ".main")

  # Get the command to run the project.
  case target
  of tgErlang:
    if runtime.isSome:
      raise compileFailure(Error(kind: ekInvalidRuntime, vInvalidRuntime: ErrorInvalidRuntime(
        target: tgErlang, invalidRuntime: runtime.get)))
    runErlangCommand(paths, rootConfig.name, module, arguments)
  of tgJavaScript:
    case runtime.get(modConfig.javascript.runtime)
    of rtDeno:
      runJavascriptDenoCommand(paths, rootConfig, mainFunction.package, module, arguments)
    of rtNodeJs:
      runJavascriptNodeCommand(paths, mainFunction.package, module, arguments)
    of rtBun:
      runJavascriptBunCommand(paths, mainFunction.package, module, arguments)

proc command*(paths: ProjectPaths, arguments: seq[string], target: Option[Target],
              runtime: Option[Runtime], module: Option[string], which: Which,
              noPrintProgress: bool) {.noreturn.} =
  let command = setup(paths, arguments, target, runtime, module, which, noPrintProgress)
  let status = newProjectIO().exec(command)
  quit status

proc runErlangCommand(paths: ProjectPaths, package, module: string,
                      arguments: seq[string]): Command =
  var args: seq[string]

  # Specify locations of Erlang applications
  let packages = paths.buildDirectoryForTarget(mdDev, tgErlang)

  for entry in fs.readDir(packages):
    args.add "-pa"
    args.add entry / "ebin"

  # gleam modules are separated by `/`. Erlang modules are separated by `@`.
  let module = module.replace('/', '@')

  args.add "-eval"
  args.add package & "@@main:run(" & module & ")"

  # Don't run the Erlang shell
  args.add "-noshell"

  # Tell the BEAM that any following argument are for the program
  args.add "-extra"
  for argument in arguments: args.add argument

  Command(program: "erl", args: args, stdio: sdInherit)

proc writeJavascriptEntrypoint(paths: ProjectPaths, package, module: string): string =
  let path = paths.buildDirectoryForPackage(mdDev, tgJavaScript, package) /
    ("gleam@@private_main_v" & CompilerVersion & ".mjs")
  let module = "import { main } from \"./" & module & ".mjs\";\nmain();\n"
  fs.write(path, module)
  path

proc runJavascriptBunCommand(paths: ProjectPaths, package, module: string,
                             arguments: seq[string]): Command =
  var args = @["run"]
  let entry = writeJavascriptEntrypoint(paths, package, module)
  args.add entry
  for arg in arguments: args.add arg
  Command(program: "bun", args: args, stdio: sdInherit)

proc runJavascriptNodeCommand(paths: ProjectPaths, package, module: string,
                              arguments: seq[string]): Command =
  var args: seq[string]
  let entry = writeJavascriptEntrypoint(paths, package, module)
  args.add entry
  for argument in arguments: args.add argument
  Command(program: "node", args: args, stdio: sdInherit)

proc addDenoFlag(args: var seq[string], flag: string, flags: DenoFlag) =
  case flags.kind
  of dfAllowAll: args.add flag
  of dfAllow:
    if flags.vAllow.len > 0:
      args.add flag & "=" & flags.vAllow.join(",")

proc runJavascriptDenoCommand(paths: ProjectPaths, config: PackageConfig,
                              package, module: string, arguments: seq[string]): Command =
  var args: seq[string]

  # Run the main function.
  args.add "run"

  let deno = config.javascript.deno
  # Enable unstable features and APIs
  if deno.unstable: args.add "--unstable"

  # Enable location API
  if deno.location.isSome:
    # Rust's `Url` prints its normalised form; `$` prints the URL as parsed.
    args.add "--location=" & $deno.location.get

  # Set deno permissions
  if deno.allowAll:
    # Allow all
    args.add "--allow-all"
  else:
    # Allow env
    addDenoFlag(args, "--allow-env", deno.allowEnv)
    # Allow sys
    if deno.allowSys: args.add "--allow-sys"
    # Allow hrtime
    if deno.allowHrtime: args.add "--allow-hrtime"
    # Allow net
    addDenoFlag(args, "--allow-net", deno.allowNet)
    # Allow ffi
    if deno.allowFfi: args.add "--allow-ffi"
    # Allow read
    addDenoFlag(args, "--allow-read", deno.allowRead)
    # Allow run
    addDenoFlag(args, "--allow-run", deno.allowRun)
    # Allow write
    addDenoFlag(args, "--allow-write", deno.allowWrite)

  let entrypoint = writeJavascriptEntrypoint(paths, package, module)
  args.add entrypoint
  for argument in arguments: args.add argument
  Command(program: "deno", args: args, stdio: sdInherit)

proc isGleamModule*(module: string): bool =
  ## Check if a module name is a valid gleam module name. Upstream matches
  ## the regex `^([a-z][_a-z0-9]*/)*[a-z][_a-z0-9]*$`; the port checks each
  ## `/`-separated part by hand (the compiler uses no regex library).
  for part in module.split('/'):
    if part.len == 0 or part[0] notin {'a'..'z'}: return false
    for c in part:
      if c notin {'a'..'z', '0'..'9', '_'}: return false
  true

proc getOrSuggestMainFunction(built: Built, module: string, target: Target): ModuleFunction =
  ## If provided module is not executable, suggest a possible valid module.
  # Check if the module exists
  try:
    return built.getMainFunction(module, target)
  except CompileFailure as failure:
    # Otherwise see if the module has been prefixed with "src/", "test/" or "dev/".
    for prefix in ["src/", "test/", "dev/"]:
      if not module.startsWith(prefix): continue
      let other = module[prefix.len .. ^1]
      var ok = true
      try: discard built.getMainFunction(other, target)
      except CompileFailure: ok = false
      if ok:
        raise compileFailure(Error(kind: ekModuleDoesNotExist,
          vModuleDoesNotExist: ErrorModuleDoesNotExist(module: module, suggestion: some(other))))
    raise failure
