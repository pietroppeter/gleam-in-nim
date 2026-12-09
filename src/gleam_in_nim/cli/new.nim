## port-of: compiler-cli/src/new.rs
## port-status: verified
##
## `gleam new`: the files of a new project. `create` is the entry point, taking
## the parsed options as upstream's `new::create` does. Errors are raised as
## `CompileFailure` (porting guide: exceptions inside, values outside).

import std/[nre, options, os, osproc, streams, strutils]
import ../error as crateerror
import ../error/file_io
import ../erlang
import ../io except write
import ../parse/lexer
import ./fs

const
  GLEAM_STDLIB_REQUIREMENT = ">= 1.0.0 and < 2.0.0"
  GLEEUNIT_REQUIREMENT = ">= 1.0.0 and < 2.0.0"
  ERLANG_OTP_VERSION = "29"
  REBAR3_VERSION = "3"
  ELIXIR_VERSION = "1"

type
  Template* = enum
    ## Upstream's `Lib` is skipped by the command line: only `erlang` and
    ## `javascript` can be asked for.
    tLib = "lib"
    tErlang = "erlang"
    tJavaScript = "javascript"

  NewOptions* = object
    ## Upstream's `NewOptions` of lib.rs, as clap parses it.
    projectRoot*: string ## Location of the project root
    name*: Option[string] ## Name of the project
    temp*: Template ## `template` (a Nim keyword)
    skipGit*: bool ## Skip git initialization and creation of .gitignore, .git/* and .github/* files
    skipGithub*: bool ## Skip creation of .github/* files

  Creator* = object
    root*, src*, test*, github*, workflows*: string
    gleamVersion*: string
    options*: NewOptions
    projectName*: string

  FileToCreate = enum
    ## In upstream's order (`EnumIter`): files are checked and written in it.
    ftReadme, ftGitignore, ftSrcModule, ftTestModule, ftGleamToml, ftGithubCi

  ProjectNameKind = enum pnProvided, pnDerived
  ProjectName = object
    decided: string
    case kind: ProjectNameKind
    of pnProvided: discard
    of pnDerived: folder: string

  Confirm* = proc (question: string): bool

proc fail(error: crateerror.Error) {.noreturn.} = raise compileFailure(error)

proc invalidName(name: string, reason: InvalidProjectNameReason): crateerror.Error =
  crateerror.Error(kind: ekInvalidProjectName,
    vInvalidProjectName: ErrorInvalidProjectName(name: name, reason: reason))

func location(self: FileToCreate, creator: Creator): string =
  let projectName = creator.projectName
  case self
  of ftReadme: creator.root / "README.md"
  of ftGitignore: creator.root / ".gitignore"
  of ftSrcModule: creator.src / (projectName & ".gleam")
  of ftTestModule: creator.test / (projectName & "_test.gleam")
  of ftGleamToml: creator.root / "gleam.toml"
  of ftGithubCi: creator.workflows / "test.yml"

func defaultReadme*(projectName: string): string =
  let projectNameWithDashes = projectName.replace('_', '-')
  "# " & projectName & """


[![Package Version](https://img.shields.io/hexpm/v/""" & projectName &
    ")](https://hex.pm/packages/" & projectName & """)
[![Hex Docs](https://img.shields.io/badge/hex-docs-ffaff3)](https://""" &
    projectNameWithDashes & """.hexdocs.pm/)

```sh
gleam add """ & projectName & """@1
```
```gleam
import """ & projectName & """


pub fn main() -> Nil {
  // TODO: An example of the project in use
}
```

Further documentation can be found at <https://""" & projectNameWithDashes & """.hexdocs.pm/>.

## Development

```sh
gleam run   # Run the project
gleam test  # Run the tests
```
"""

func contents(self: FileToCreate, creator: Creator): Option[string] =
  let projectName = creator.projectName
  let skipGit = creator.options.skipGit
  let skipGithub = creator.options.skipGithub
  let gleamVersion = creator.gleamVersion
  let target = case creator.options.temp
    of tJavaScript: "target = \"javascript\"\n"
    of tLib, tErlang: ""
  case self
  of ftReadme: some(defaultReadme(projectName))
  of ftGitignore:
    if skipGit: none(string)
    else: some("*.beam\n*.ez\n/build\nerl_crash.dump\n")
  of ftSrcModule:
    some("import gleam/io\n\npub fn main() -> Nil {\n  io.println(\"Hello from " &
      projectName & "!\")\n}\n")
  of ftTestModule:
    some("""import gleeunit

pub fn main() -> Nil {
  gleeunit.main()
}

// gleeunit test functions end in `_test`
pub fn hello_world_test() {
  let name = "Joe"
  let greeting = "Hello, " <> name <> "!"

  assert greeting == "Hello, Joe!"
}
""")
  of ftGleamToml:
    some("name = \"" & projectName & "\"\nversion = \"1.0.0\"\n" & target & """

# Fill out these fields if you intend to generate HTML documentation or publish
# your project to the Hex package manager.
#
# description = ""
# licences = ["Apache-2.0"]
# repository = { type = "github", user = "", repo = "" }
# links = [{ title = "Website", href = "" }]
#
# For a full reference of all the available options, you can have a look at
# https://gleam.run/writing-gleam/gleam-toml/.

[dependencies]
gleam_stdlib = """" & GLEAM_STDLIB_REQUIREMENT & """"

[dev_dependencies]
gleeunit = """" & GLEEUNIT_REQUIREMENT & "\"\n")
  of ftGithubCi:
    if skipGit or skipGithub: none(string)
    else: some("""name: test

on:
  push:
    branches:
      - master
      - main
  pull_request:

jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
      - uses: erlef/setup-beam@v1
        with:
          otp-version: """" & ERLANG_OTP_VERSION & """"
          gleam-version: """" & gleamVersion & """"
          rebar3-version: """" & REBAR3_VERSION & """"
          # elixir-version: """" & ELIXIR_VERSION & """"
      - run: gleam deps download
      - run: gleam test
      - run: gleam format --check src test
""")

# -- Names ------------------------------------------------------------------------

let
  validFormat = re"^[a-z][a-z0-9_]*$"
  validButNotLowercase = re"^[a-zA-Z][a-zA-Z0-9_]*$"
  notLowercaseAlphanumeric = re"[^a-z0-9]"
  underscores = re"_+"

proc validateName*(name: string) =
  ## Raises `CompileFailure` (`InvalidProjectName`) when `name` cannot name a project.
  if name.startsWith("gleam_"): fail invalidName(name, ipnGleamPrefix)
  elif isErlangReservedWord(name): fail invalidName(name, ipnErlangReservedWord)
  elif isErlangStandardLibraryModule(name): fail invalidName(name, ipnErlangStandardLibraryModule)
  elif stringToKeyword(name).isSome: fail invalidName(name, ipnGleamReservedWord)
  elif name == "gleam": fail invalidName(name, ipnGleamReservedModule)
  elif name.contains(validFormat): discard
  elif name.contains(validButNotLowercase): fail invalidName(name, ipnFormatNotLowercase)
  else: fail invalidName(name, ipnFormat)

proc isValidName(name: string): bool =
  try:
    validateName(name)
    true
  except CompileFailure:
    false

proc suggestValidName*(invalidName: string, reason: InvalidProjectNameReason): Option[string] =
  case reason
  of ipnGleamPrefix:
    if invalidName.startsWith("gleam_") and invalidName != "gleam_":
      let suggestion = invalidName["gleam_".len .. ^1]
      if isValidName(suggestion): some(suggestion) else: none(string)
    else: none(string)
  of ipnErlangReservedWord, ipnErlangStandardLibraryModule, ipnGleamReservedWord:
    some(invalidName & "_app")
  of ipnGleamReservedModule:
    if invalidName == "gleam": some("app_gleam") else: some(invalidName & "_app")
  of ipnFormatNotLowercase: some(invalidName.toLowerAscii)
  of ipnFormat:
    # Rust's `to_lowercase` is Unicode's; a name with letters beyond ASCII
    # loses them to underscores either way.
    var suggestion = invalidName.toLowerAscii.replace(notLowercaseAlphanumeric, "_")
    suggestion = suggestion.replace(underscores, "_")
    if isValidName(suggestion): some(suggestion) else: none(string)

proc getFoldername(path: string): string =
  ## Upstream's `Utf8Path::file_name`: the last component, `None` for a root or
  ## a path ending in `..`.
  let full = if path == ".": getCurrentDir() else: path
  var trimmed = full
  while trimmed.len > 1 and trimmed.endsWith('/'): trimmed.setLen(trimmed.len - 1)
  let name = trimmed.extractFilename
  if name.len == 0 or name == "..":
    fail crateerror.Error(kind: ekUnableToFindProjectRoot, vUnableToFindProjectRoot: path)
  name

proc getValidProjectName(providedName: Option[string], projectRoot: string,
                         confirm: Confirm): ProjectName =
  let initialName =
    if providedName.isSome: providedName.get.strip
    else: getFoldername(projectRoot).strip

  var invalidReason: InvalidProjectNameReason
  try:
    validateName(initialName)
    return if providedName.isSome: ProjectName(kind: pnProvided, decided: initialName)
           else: ProjectName(kind: pnDerived, folder: initialName, decided: initialName)
  except CompileFailure as failure:
    if failure.error.kind != ekInvalidProjectName: raise
    invalidReason = failure.error.vInvalidProjectName.reason

  let suggested = suggestValidName(initialName, invalidReason)
  if suggested.isNone: fail invalidName(initialName, invalidReason)
  let suggestedName = suggested.get

  let prompt = formatInvalidProjectNameError(initialName, invalidReason, some(suggestedName))
  if confirm(prompt):
    return if providedName.isSome: ProjectName(kind: pnProvided, decided: suggestedName)
           else: ProjectName(kind: pnDerived, folder: initialName, decided: suggestedName)

  fail invalidName(initialName, invalidReason)

func projectRoot(self: ProjectName, currentRoot: string): string =
  case self.kind
  of pnProvided: currentRoot
  of pnDerived:
    if currentRoot == "." or self.folder == self.decided: return currentRoot
    # If the name was invalid and generated suggestion was accepted,
    # align the directory path with the new name.
    let parent = currentRoot.parentDir
    if parent.len > 0 and parent != ".": parent / self.decided
    else: self.decided

# -- Creating ---------------------------------------------------------------------

proc askConfirm*(question: string): bool =
  ## Upstream's `cli::confirm`: ask, and take "y" or "yes" in either case.
  stdout.write question & " [y/n]: "
  stdout.flushFile
  var answer = ""
  try: answer = stdin.readLine.strip
  except EOFError: discard
  answer in ["y", "yes", "Y", "YES"]

proc validateRootFolder(creator: Creator) =
  var duplicateFiles: seq[string]
  for t in FileToCreate:
    let fullPath = t.location(creator)
    if (fileExists(fullPath) or dirExists(fullPath)) and t.contents(creator).isSome:
      duplicateFiles.add fullPath
  if duplicateFiles.len > 0:
    fail crateerror.Error(kind: ekOutputFilesAlreadyExist, vOutputFilesAlreadyExist: duplicateFiles)

proc newCreatorWithConfirmation*(options: NewOptions, gleamVersion: string,
                                 confirm: Confirm): Creator =
  var options = options
  let name = getValidProjectName(options.name, options.projectRoot, confirm)
  options.projectRoot = name.projectRoot(options.projectRoot)

  # Rust's `join` with an absolute path is that path; Nim's `/` would append it.
  let root =
    if options.projectRoot.isAbsolute: options.projectRoot
    else: getCurrentDir() / options.projectRoot
  result = Creator(root: root, src: root / "src", test: root / "test",
    github: root / ".github", workflows: root / ".github" / "workflows",
    gleamVersion: gleamVersion, options: options, projectName: name.decided)
  validateRootFolder(result)

proc newCreator*(options: NewOptions, gleamVersion: string): Creator =
  newCreatorWithConfirmation(options, gleamVersion, askConfirm)

proc isInsideGitWorkTree*(path: string): bool =
  ## `git rev-parse --is-inside-work-tree` in `path`; false without git.
  if findExe("git").len == 0: return false
  try:
    let p = startProcess("git", workingDir = path,
      args = ["rev-parse", "--is-inside-work-tree", "--quiet"],
      options = {poUsePath, poStdErrToStdOut})
    p.inputStream.close()
    discard p.outputStream.readAll()
    result = p.waitForExit() == 0
    p.close()
  except OSError as error:
    fail crateerror.Error(kind: ekShellCommand, vShellCommand: ErrorShellCommand(program: "git",
      reason: ShellCommandFailureReason(kind: scfrIoError,
        vIoError: stdIoErrorKindText(error.errorCode))))

proc gitInit*(path: string) =
  ## Upstream's `fs::git_init`: `git init --quiet PATH`, unless the folder is
  ## already inside a work tree. Without git, nothing happens.
  if isInsideGitWorkTree(path): return
  if findExe("git").len == 0: return
  try:
    let p = startProcess("git", args = ["init", "--quiet", path],
      options = {poUsePath, poParentStreams})
    discard p.waitForExit()
    p.close()
  except OSError as error:
    fail crateerror.Error(kind: ekGitInitialization, vGitInitialization: error.msg)

proc write(path, contents: string) =
  var f: File
  if not open(f, path, fmWrite):
    raise fileIoError(fkFile, action(fiaCreate), path, other(osErrorMsg(osLastError())))
  try:
    f.write contents
  except IOError as error:
    raise fileIoError(fkFile, action(fiaWriteTo), path, other(error.msg))
  finally:
    f.close()

proc runFiles(self: Creator)

proc run*(self: Creator) =
  ## Raises `CompileFailure`; a failure of the file system is upstream's `Error::FileIo`.
  try:
    self.runFiles()
  except FileIoFailure as e:
    fail crateerror.Error(kind: ekFileIo, vFileIo: e.error)

proc runFiles(self: Creator) =
  fs.mkdir(self.root)
  fs.mkdir(self.src)
  fs.mkdir(self.test)

  if not self.options.skipGit and not self.options.skipGithub:
    fs.mkdir(self.github)
    fs.mkdir(self.workflows)

  if not self.options.skipGit:
    gitInit(self.root)

  case self.options.temp
  of tLib, tErlang, tJavaScript:
    for file in FileToCreate:
      let contents = file.contents(self)
      if contents.isSome:
        write(file.location(self), contents.get)

func successMessage*(creator: Creator, options: NewOptions): string =
  ## What `create` prints once the files are written.
  let cdFolder =
    if options.projectRoot == ".": ""
    else: "\tcd " & creator.options.projectRoot & "\n"
  "Your Gleam project " & creator.projectName &
    " has been successfully created.\nThe project can be compiled and tested by running " &
    "these commands:\n\n" & cdFolder & "\tgleam test\n"

proc create*(options: NewOptions, version: string) =
  ## `gleam new`. Raises `CompileFailure`.
  let creator = newCreator(options, version)
  creator.run()
  echo creator.successMessage(options)
