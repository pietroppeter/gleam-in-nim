## port-of: compiler-cli/src/lib.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2018 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-cli/src/lib.rs.

## The `gleam` command line: every command and its options as upstream
## declares them (the `Command` enum and its `#[derive(Parser)]`), the
## dispatch to the module of each command (`Command::run`) and `main`.
##
## Upstream declares the commands with clap's derive macro; here they are data
## for `../clap.nim`, built from the same doc comments (copied as they are,
## the `/// ` of each line taken off), so `gleam --help` and the errors of a
## wrong command line are the same text.
##
## Commands that are not ported yet print a line saying so and exit with 1.

import std/[options, os, strutils, tables]
import ../[build, clap, error, io, paths, requirement]
import ../analyse/inferred
import ../build/[module, project_compiler, telemetry]
import ./[cli, compile_package, dependencies, format, fs, lsp, run]
import ./new as clinew
import ./add as cliadd
import ./remove as cliremove
import ./fix as clifix
import ./docs as clidocs
import ./exports  # `export` is a keyword in Nim
import ./build as clibuild
import ./publish as clipublish
import ./hex as clihex
import ./owner as cliowner
import ./shell as clishell
import ./panic
from ../hexpm import RetirementReason, OwnerLevel

const CompilerVersion* = "1.19.2"

# -- The declaration ------------------------------------------------------------

const
  templateDoc = "The template to use"
  targetDoc = "The platform to target"
  noPrintProgressDoc = "Don't print progress information"
  runtimeDoc = "The JavaScript runtime to target. This is only available on the " &
    "JavaScript target"

proc targets(): seq[PossibleValue] =
  @[PossibleValue(name: "erlang", aliases: @["erl"]),
    PossibleValue(name: "javascript", aliases: @["js"])]

proc runtimes(): seq[PossibleValue] =
  @[PossibleValue(name: "nodejs", aliases: @["node"]),
    PossibleValue(name: "deno"), PossibleValue(name: "bun")]

proc targetArg(): Arg =
  option("target", targetDoc, short = 't', ignoreCase = true, possibleValues = targets())

proc runtimeArg(): Arg =
  option("runtime", runtimeDoc, ignoreCase = true, possibleValues = runtimes())

proc noPrintProgressArg(): Arg = flag("no_print_progress", noPrintProgressDoc)

proc outArg(what: string): Arg =
  option("output", "", long = "out").withDoc(
    "(optional) The path to write the " & what & " file to.\n\n" &
    "If ommited, the command will print to stdout.", verbatim = true)

proc hexApiKeyDoc(verb: string, against = false): string =
  "\n\nThis command uses this environment variable:\n\n" &
  "- HEXPM_API_KEY: (optional) A Hex API key to authenticate " &
  (if against: "against" else: "with") & " the Hex package manager.\n"

proc updateArgs(): seq[Arg] =
  @[positional("packages", "", multiple = true).withDoc(
    "(optional) Names of the packages to update.\n\nIf omitted, all dependencies will be updated.",
    verbatim = true)]

proc dependenciesCommand(): Cmd =
  command("deps", """Work with dependency packages

The packages and the acceptable version ranges are specified in
`gleam.toml`. You can edit this file manually, or use the `gleam add`
and `gleam remove` commands.

Package versions follow semantic versioning: MAJOR.MINOR.PATCH.
- Major updates include breaking changes, either type changes or
  semantic changes.
- Minor updates include new functionality, but no breaking changes.
- Patch updates include only bug fixes.

Dependency resolution will be performed automatically by any command
that builds your project. Once versions have been selected they are
written to `manifest.toml`, which locks the package to those versions,
making your build deterministic. You should not edit this file manually.

To upgrade the dependencies you can use the `gleam update` command,
which will select the newest versions compatible with the requirements
in `gleam.toml`.

The `[dependencies]` section of `gleam.toml` holds the production
dependencies. These are included in your production application, or
are used as the dependencies when published as a library. The
`[dev_dependencies]` section holds dependencies that are only used
during development, e.g. code used for testing the package.

## Syntax examples:

   [dependencies]
   wibble = ">= 1.2.0 and < 2.0.0"

Require the package `wibble`, permitting versions greater than or
equal to 1.2.0, but lower than 2.0.0.

   [dependencies]
   wibble = ">= 1.2.0 and < 2.0.0 and != 1.4.1"

Permit a range, but deny a specific version within that range. This
could be useful if there is a version known to have a bug.

   [dependencies]
   wibble = { git = "https://example.com/wibble.git", ref = "a8b3c5d82" }

A dependency fetched from Git instead of from Hex. This is useful
for using packages of yours that are not-yet production-ready, or
for bug fixes that have not yet been published to Hex.

   [dependencies]
   wibble = { path = "../wibble" }

A local dependency, on your computer. This is useful for testing and
and for applications made of multiple packages in a single version
control repository.

This command optionally accepts the environment variable
`HEXPM_READ_API_KEY`, which can hold a Hex API key to authenticate
with Hex with a higher rate limit.
""", verbatim = true, subcommandRequired = true, subcommands = @[
    command("list", "List all dependency packages"),
    command("download", "Download all dependency packages"),
    command("outdated", "List all outdated dependencies"),
    command("update", "Update dependency packages to their latest versions", updateArgs()),
    command("tree", "Tree of all the dependency packages", @[
      block:
        var arg = option("package", "Package to be used as the root of the tree", short = 'p',
                         ignoreCase = true)
        arg.conflictsWith = "invert"
        arg,
      block:
        var arg = option("invert", "Invert the tree direction and focus on the given package",
                         short = 'i', ignoreCase = true, valueName = "PACKAGE")
        arg.conflictsWith = "package"
        arg])])

proc docsCommand(): Cmd =
  command("docs", """Render HTML documentation for the package

There are several options in `gleam.toml` that can be used to
configure the output.

   repository = { type = "github", user = "lpil", repo = "wibble" }

Specify the location of the source code repository for the package.
This will add a link to the side bar, and add "view code" links for
the documented types and values.

   links = [
     { title = "Home page", href = "https://example.com" },
     { title = "Other site", href = "https://another.example.com" },
   ]

Specify some additional links to include in the sidebar.

   [documentation]
   pages = [
     { title = "My Page", path = "my-page.html", source = "./path/to/my-page.md" },
   ]

Specify additional markdown pages to include in the documentation,
with links for each added to the sidebar.
""", verbatim = true, subcommandRequired = true, subcommands = @[
    command("build", "Render HTML docs locally", @[
      flag("open", "Opens the docs in a browser after rendering"),
      targetArg()]),
    command("publish", "Publish HTML docs to HexDocs" & hexApiKeyDoc("with"), verbatim = true),
    command("remove", "Remove HTML docs from HexDocs" & hexApiKeyDoc("with"), verbatim = true, args = @[
      option("package", "The name of the package", required = true),
      option("version", "The version of the docs to remove", required = true)])])

proc hexCommand(): Cmd =
  command("hex", "Work with the Hex package manager", subcommandRequired = true, subcommands = @[
    command("retire", "Retire a release from Hex" & hexApiKeyDoc("with").replace(
      "uses this environment variable", "uses the environment variable"), verbatim = true, args = @[
      option("package", "The name of the package to retire", required = true),
      option("version", "The version to retire", required = true),
      option("reason", "The reason for the retirement", required = true,
             possibleValues = values("other", "invalid", "security", "deprecated", "renamed")),
      positional("message", "")]),
    command("unretire", "Un-retire a release from Hex" & hexApiKeyDoc("with"), verbatim = true,
      args = @[
        option("package", "The name of the package to unretire", required = true),
        option("version", "The version to unretire", required = true)]),
    command("revert", "Revert a release, removing it from Hex.\n\n" &
      "Releases can only be reverted within 24 hours since they were published." &
      hexApiKeyDoc("with"), verbatim = true, args = @[
        option("package", "The name of the package to revert"),
        option("version", "The version to revert")]),
    command("owner", "Deal with package ownership", subcommandRequired = true, subcommands = @[
      command("add", "Adds a new owner to the given package on Hex" &
        hexApiKeyDoc("with", against = true), verbatim = true, args = @[
          option("package", "", required = true),
          option("username_or_email", "The username or email of the additional owner",
                 long = "user", required = true),
          option("level", "The ownership level", defaultValue = some("maintainer"),
                 possibleValues = @[
                   PossibleValue(name: "maintainer", help: "Has every package permission " &
                     "EXCEPT the ability to change who owns the package"),
                   PossibleValue(name: "full", help: "Has every package permission " &
                     "including the ability to change who owns the package")])]),
      command("transfer", "Transfers ownership of the given package to a new Hex user" &
        hexApiKeyDoc("with", against = true), verbatim = true, args = @[
          option("package", "The name of the package", required = true),
          option("username_or_email", "The username or email of the new owner",
                 long = "user", required = true)])]),
    command("authenticate",
      "Log in to Hex. Replaces the credentials with new ones if already logged in.")])

proc exportCommand(): Cmd =
  command("export", "Export something useful from the Gleam project", subcommandRequired = true,
    subcommands = @[
      command("escript", "Precompiled Erlang in a single file, suitable for CLIs"),
      command("erlang-shipment", "Precompiled Erlang, suitable for deployment"),
      command("hex-tarball", "The package bundled into a tarball, suitable for publishing to Hex"),
      command("javascript-prelude", "The JavaScript prelude module", @[outArg("JavaScript")]),
      command("typescript-prelude", "The TypeScript prelude module", @[outArg("TypeScript")]),
      command("package-interface", "Information on the modules, functions, and types in the " &
        "project in JSON format", @[outArg("JSON")]),
      command("package-information", "Package information (gleam.toml) in JSON format",
        @[outArg("JSON")])])

proc runCommand(name, doc: string, module, noPrintProgress: bool): Cmd =
  var args = @[targetArg(), runtimeArg()]
  if module: args.add option("module", "The module to run", short = 'm')
  if noPrintProgress: args.add noPrintProgressArg()
  args.add positional("arguments", "", multiple = true, trailingVarArg = true)
  command(name, doc, args)

proc gleamCommand*(version = CompilerVersion): Cmd =
  ## `Command::command()`: the whole command line, built.
  result = Cmd(name: "gleam", version: version, sortSubcommands: true, subcommandRequired: true,
    helpTemplate: "{before-help}{name} {version}\n\n{usage-heading} {usage}\n\n{all-args}{after-help}",
    subcommands: @[
      command("build", """Build the project

This command optionally accepts the environment variable
`HEXPM_READ_API_KEY`, which can hold a Hex API key to authenticate
with Hex with a higher rate limit.
""", verbatim = true, args = @[
        flag("warnings_as_errors", "Consider the build failed if the package contains any warnings"),
        targetArg(),
        noPrintProgressArg()]),
      command("check", "Type check the project", @[targetArg()]),
      command("publish", """Publish the project to the Hex package repository

Please ensure your package is suitable for production use before
publishing. If you have a prototype package that you wish to use
in another project then use git dependencies instead of publishing
to the package repository.

This command optionally accepts the environment variable
`HEXPM_API_KEY`, which can hold a Hex API key to authenticate
with Hex.
""", verbatim = true, args = @[
        flag("replace", "Replace the latest release with this one"),
        flag("yes", "Automatically accept confirmation prompts", short = 'y')]),
      docsCommand(),
      dependenciesCommand(),
      command("update", """Update dependency packages to their latest versions

This command optionally accepts the environment variable
`HEXPM_READ_API_KEY`, which can hold a Hex API key to authenticate
with Hex with a higher rate limit.
""", updateArgs(), verbatim = true),
      hexCommand(),
      command("new", "Create a new project", @[
        positional("project_root", "Location of the project root", required = true),
        option("name", "Name of the project"),
        option("template", templateDoc, ignoreCase = true, defaultValue = some("erlang"),
               possibleValues = values("erlang", "javascript")),
        flag("skip_git", "Skip git initialization and creation of .gitignore, .git/* and " &
             ".github/* files"),
        flag("skip_github", "Skip creation of .github/* files")]),
      command("format", "Format source code", @[
        positional("files", "The files or directories to format", multiple = true,
                   defaultValue = some(".")),
        flag("stdin", "Read source from standard-input"),
        flag("check", "Only check if inputs are formatted correctly, erroring if they are not")]),
      command("fix", "Rewrite deprecated Gleam code"),
      command("shell", "Start an Erlang REPL with the Gleam code loaded"),
      runCommand("run", "Run the project\n\n" &
        "This command runs the `main` function from the `<PROJECT_NAME>` module.",
        module = true, noPrintProgress = true),
      runCommand("test", "Run the project tests\n\n" &
        "This command runs the `main` function from the `<PROJECT_NAME>_test` module.",
        module = false, noPrintProgress = false),
      runCommand("dev", "Run the project development entrypoint\n\n" &
        "This command runs the `main` function from the `<PROJECT_NAME>_dev` module.",
        module = false, noPrintProgress = true),
      command("compile-package", """A low-level API for compiling a single Gleam package

This is to be used by other build tools to implement support for Gleam
code. It is not used directly by humans.
""", verbatim = true, args = @[
        option("target", targetDoc, ignoreCase = true, required = true,
               possibleValues = targets()),
        option("package_directory", "The directory of the Gleam package", long = "package",
               required = true),
        option("output_directory", "A directory to write compiled package to", long = "out",
               required = true),
        option("libraries_directory", "A directories of packages already compiled with the " &
               "same version of Gleam", long = "lib", required = true),
        option("javascript_prelude", "", long = "javascript-prelude").withDoc("""The location of the JavaScript prelude module, relative to the `out`
directory.

Required when compiling to JavaScript.

This likely wants to be a `.mjs` file as NodeJS does not permit
importing of other JavaScript file extensions.
""", verbatim = true),
        flag("skip_beam_compilation", "Skip Erlang to BEAM bytecode compilation", long = "no-beam"),
        flag("no_dev", "", long = "no-dev").withDoc("""Skip development code such as the `dev/` and `test/` directories, and the
`dev_dependencies` packages."""),
        option("otp_app_names", "", long = "otp-app-names", defaultValue = some("")).withDoc(
          """OTP application names for dependencies, in the form
`package=otp_app`, separated by commas.

Required for any dependency whose OTP application name differs from
its package name. For example:
`--otp-app-names package1=some_app,package2=another_app`""", verbatim = true)]),
      command("print-config", "Read and print gleam.toml for debugging", hidden = true),
      command("add", """Add new dependencies

The newest compatible version of the package is determined, and then
`gleam.toml` is updated to require at least that version, with a range
permitting future patch and minor updates.

Add the package "wibble":
    gleam add wibble

Add the package "wibble", requiring version >= v2.0.0 and < v3.0.0:
    gleam add wibble@2

Add the package "wibble", requiring version >= v2.5.1 and < v3.0.0:
    gleam add wibble@2.5.1

Add multiple packages:
    gleam add wibble@2 warble@1

Add a package as a non-production dependency:
    gleam add --dev wibble

You can also edit `gleam.toml` directly, for further control over your
package dependencies. Run `gleam help deps` for documentation on the
format.
""", verbatim = true, args = @[
        positional("packages", "The names of Hex packages to add", required = true,
                   multiple = true),
        flag("dev", "Add the packages as dev-only dependencies")]),
      command("remove", "Remove project dependencies", @[
        positional("packages", "The names of packages to remove", required = true,
                   multiple = true)]),
      command("clean", "Delete any build artefacts for this project"),
      command("lsp", "Run the language server, to be used by editors"),
      exportCommand()])
  result.build()

proc parseOtpAppNames*(input: string): Option[Table[string, string]] =
  ## `parse_otp_app_names`: `package=otp_app` pairs separated by commas, or
  ## none for the error "expected the format `package=otp_app[,package=otp_app]`".
  var names = initTable[string, string]()
  for pair in input.split(','):
    if pair.len == 0: continue
    let at = pair.find('=')
    if at <= 0 or at == pair.high: return none(Table[string, string])
    names[pair[0 ..< at]] = pair[at + 1 .. ^1]
  some(names)

# -- Running a command --------------------------------------------------------------

proc toTarget(name: string): Target =
  if name == "erlang": tgErlang else: tgJavaScript

proc toRuntime(name: string): Runtime =
  case name
  of "deno": rtDeno
  of "bun": rtBun
  else: rtNodeJs

proc optionalTarget(m: Matches): Option[Target] =
  let value = m.get("target")
  if value.isSome: some(toTarget(value.get)) else: none(Target)

proc optionalRuntime(m: Matches): Option[Runtime] =
  let value = m.get("runtime")
  if value.isSome: some(toRuntime(value.get)) else: none(Runtime)

proc findProjectPaths(currentDir: string): ProjectPaths =
  newProjectPaths(getProjectRoot(currentDir))

proc commandCheck(paths: ProjectPaths, target: Option[Target]) =
  discard clibuild.main(paths, Options(
    rootTargetSupport: tsEnforced,
    warningsAsErrors: false,
    codegen: cgDepsOnly,
    compile: cpAll,
    mode: mdDev,
    target: target,
    noPrintProgress: false,
    erlangOutput: eoBinary), downloadDependencies(paths, newReporter()))

proc commandBuild(paths: ProjectPaths, target: Option[Target],
                  warningsAsErrors, noPrintProgress: bool) =
  let manifest = if noPrintProgress: downloadDependencies(paths, nullTelemetry())
                 else: downloadDependencies(paths, newReporter())
  discard clibuild.main(paths, Options(
    rootTargetSupport: tsEnforced,
    warningsAsErrors: warningsAsErrors,
    codegen: cgAll,
    compile: cpAll,
    mode: mdDev,
    target: target,
    noPrintProgress: noPrintProgress,
    erlangOutput: eoBinary), manifest)

proc clean(paths: ProjectPaths) =
  fs.deleteDirectory(paths.buildDirectory)

proc notPorted(name: string) {.noreturn.} =
  stderr.write "error: `gleam " & name & "` is not in the port yet\n"
  quit 1

const portedCommands* = ["build", "check", "docs build", "format", "run", "test", "dev", "compile-package",
                         "clean", "lsp", "export escript", "export erlang-shipment", "export hex-tarball",
                         "export javascript-prelude", "export typescript-prelude",
                         "export package-interface", "export package-information", "new", "fix",
                         "deps download", "deps update", "update", "add", "remove",
                         "deps list", "deps tree", "deps outdated", "publish", "docs publish",
                         "docs remove", "hex retire", "hex unretire", "hex revert",
                         "hex owner add", "hex owner transfer", "hex authenticate", "shell"]
  ## The commands `run` can do so far, by their path of subcommands.

proc run*(m: Matches, directory: string) =
  ## `Command::run`.
  let name = m.path.join(" ")
  if name notin portedCommands: notPorted(name)
  case name
  of "build":
    commandBuild(findProjectPaths(directory), m.optionalTarget,
                 m.has("warnings_as_errors"), m.has("no_print_progress"))
  of "check":
    commandCheck(findProjectPaths(directory), m.optionalTarget)
  of "docs build":
    clidocs.build(findProjectPaths(directory),
                  clidocs.BuildOptions(open: m.has("open"), target: m.optionalTarget))
  of "format":
    format.run(m.has("stdin"), m.has("check"), m.getAll("files"))
  of "run", "test", "dev":
    let which = case name
      of "test": whTest
      of "dev": whDev
      else: whSrc
    run.command(findProjectPaths(directory), m.getAll("arguments"), m.optionalTarget,
                m.optionalRuntime, m.get("module"), which, m.has("no_print_progress"))
  of "compile-package":
    let otpAppNames = parseOtpAppNames(m.get("otp_app_names").get)
    compile_package.command(CompilePackage(
      target: toTarget(m.get("target").get),
      packageDirectory: m.get("package_directory").get,
      outputDirectory: m.get("output_directory").get,
      librariesDirectory: m.get("libraries_directory").get,
      javascriptPrelude: m.get("javascript_prelude"),
      skipBeamCompilation: m.has("skip_beam_compilation"),
      noDev: m.has("no_dev"),
      otpAppNames: otpAppNames.get))
  of "clean":
    clean(findProjectPaths(directory))
  of "lsp":
    lsp.main()
  of "export escript":
    exports.escript(findProjectPaths(directory))
  of "export erlang-shipment":
    exports.erlangShipment(findProjectPaths(directory))
  of "export hex-tarball":
    exports.hexTarball(findProjectPaths(directory))
  of "deps download":
    discard resolveAndDownload(findProjectPaths(directory), newReporter(),
      none((seq[(string, Requirement)], bool)), @[],
      DependencyManagerConfig(useManifest: umYes, checkMajorVersions: cmvNo))
  of "deps list":
    dependencies.list(findProjectPaths(directory))
  of "deps tree":
    dependencies.tree(findProjectPaths(directory),
                      TreeOptions(package: m.get("package"), invert: m.get("invert")))
  of "deps outdated":
    dependencies.outdated(findProjectPaths(directory))
  of "add":
    cliadd.command(findProjectPaths(directory), m.getAll("packages"), m.has("dev"))
  of "remove":
    cliremove.command(findProjectPaths(directory), m.getAll("packages"))
  of "deps update", "update":
    dependencies.update(findProjectPaths(directory), m.getAll("packages"), newReporter())
  of "export javascript-prelude":
    exports.javascriptPrelude(m.get("output"))
  of "export typescript-prelude":
    exports.typescriptPrelude(m.get("output"))
  of "export package-interface":
    exports.packageInterface(findProjectPaths(directory), m.get("output"))
  of "export package-information":
    exports.packageInformation(findProjectPaths(directory), m.get("output"))
  of "new":
    clinew.create(clinew.NewOptions(
      projectRoot: m.get("project_root").get,
      name: m.get("name"),
      temp: if m.get("template").get.toLowerAscii == "javascript": clinew.tJavaScript
            else: clinew.tErlang,
      skipGit: m.has("skip_git"),
      skipGithub: m.has("skip_github")), CompilerVersion)
  of "fix":
    clifix.run(findProjectPaths(directory))
  of "publish":
    clipublish.command(findProjectPaths(directory), m.has("replace"), m.has("yes"))
  of "docs publish":
    clidocs.publish(findProjectPaths(directory))
  of "docs remove":
    clidocs.remove(m.get("package").get, m.get("version").get)
  of "hex retire":
    let reason = case m.get("reason").get
      of "other": rrOther
      of "invalid": rrInvalid
      of "security": rrSecurity
      of "deprecated": rrDeprecated
      else: rrRenamed
    clihex.retire(m.get("package").get, m.get("version").get, reason, m.get("message"))
  of "hex unretire":
    clihex.unretire(m.get("package").get, m.get("version").get)
  of "hex revert":
    clihex.revert(findProjectPaths(directory), m.get("package"), m.get("version"))
  of "hex owner add":
    let level = if m.get("level").get == "full": olFull else: olMaintainer
    cliowner.add(m.get("package").get, m.get("username_or_email").get, level)
  of "hex owner transfer":
    cliowner.transfer(m.get("package").get, m.get("username_or_email").get)
  of "hex authenticate":
    clihex.authenticate()
  of "shell":
    clishell.command(findProjectPaths(directory))
  else:
    notPorted(name)

proc parseArgs*(argv: seq[string], binName = "gleam"): Matches =
  ## `Command::parse`: the matches, or the help, the version or the error
  ## printed as clap prints them, and the exit.
  let command = gleamCommand()
  try:
    result = command.parse(argv, binName)
  except ClapError as e:
    if e.toStdout: stdout.write e.output
    else: stderr.write e.output
    quit e.exitCode
  if result.path == @["compile-package"]:
    # `value_parser = parse_otp_app_names`: a wrong value is clap's error.
    let value = result.get("otp_app_names").get
    if parseOtpAppNames(value).isNone:
      stderr.write "error: invalid value '" & value & "' for '--otp-app-names <OTP_APP_NAMES>': " &
        "expected the format `package=otp_app[,package=otp_app]`\n\n" &
        "For more information, try '--help'.\n"
      quit 2

proc main*() =
  ## `main`: run the command; an error is printed to stderr and the exit
  ## code is 1.
  # clap names the program by the file it was started from.
  let matches = parseArgs(commandLineParams(), extractFilename(paramStr(0)))
  try:
    run(matches, getCurrentDir())
  except CompileFailure as failure:
    stderr.write failure.error.prettyString
    quit 1
  except FileIoFailure as failure:
    # The file system's `Error::FileIo`, outside the build.
    stderr.write Error(kind: ekFileIo, vFileIo: failure.error).prettyString
    quit 1
  except Exception as bug:
    # A Defect, or an exception nothing else catches: a bug in the port, where
    # upstream would panic (`panic::add_handler`). Rust exits with 101 then.
    printCompilerBugMessage(bug)
    quit 101
