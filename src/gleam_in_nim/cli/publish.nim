## port-of: compiler-cli/src/publish.rs
## port-status: verified
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-cli/src/publish.rs.

## The package a release sends to Hex: a tar file holding `VERSION`,
## `metadata.config` (Erlang terms), `contents.tar.gz` (the sources, the
## generated Erlang, `priv`, the README and licence files) and `CHECKSUM`,
## the SHA-256 of the three. `gleam export hex-tarball` writes it; `gleam
## publish` sends it, with the HTML documentation, after a few questions:
## the core team's password for a name starting `gleam_`, a typed promise for
## a version below 1.0.0, a look at the repository's URL, and a last yes.
##
## The archive is the reference's byte for byte: the tar writer is a port of
## the tar crate (`../tar_builder.nim`) and the compressor of zlib-rs, the
## backend of flate2 in the reference compiler (`../gz_encoder.nim`). Files
## are archived in the order the file system lists them, as upstream does.
##
## A difference with upstream (`docs/divergences.md`): `metadata.config` lists
## the requirements in the order of `gleam.toml`; upstream lists them in the
## order of a `HashMap`, which changes from one run to the next, and so does
## its checksum.

import std/[algorithm, options, os, sequtils, strutils, tables]
import ../[build, config, error, gz_encoder, http_uri, manifest, paths, requirement, tar,
           tar_builder]
import ../ast

import ../build/[module, project_compiler]
import ../crypto/sha2
import ../docs as coredocs
import ../build/package_loader/gleam_file
import ../hexpm/version
import ../typ/module_interface
import ../version_ranges
import ./[cli, fs, new, http]
import ./build as clibuild
import ./docs as clidocs
import ./hex/auth
import ../hex as corehex
import ../io as gleamio
from ../hexpm import newConfig, HttpRequest, statusDisplay

type
  Tarball* = object
    compileResult*: Package
    cachedModules*: TableRef[string, ModuleInterface]
    data*: seq[byte]
    srcFilesAdded*: seq[string]
    generatedFilesAdded*: seq[(string, string)]
    dependencies*: OrderedTable[string, coredocs.Dependency]

  ReleaseRequirement* = object
    name*: string
    requirement*: string ## the range as `gleam.toml` writes it
    otpApp*: string

  ReleaseMetadata* = object
    name*: string
    version*: Version
    description*: string
    sourceFiles*: seq[string]
    generatedFiles*: seq[(string, string)]
    licenses*: seq[SpdxLicense]
    links*: seq[(string, Uri)]
    requirements*: seq[ReleaseRequirement]
    buildTools*: seq[string]

proc fail(error: Error) {.noreturn.} = raise compileFailure(error)

const corePublishPassword = "Trans rights are human rights"

# -- the checks --------------------------------------------------------------------

proc checkForInvalidReadme*(config: PackageConfig, paths: ProjectPaths) =
  ## The README must exist, hold something, and not be the one `gleam new`
  ## writes (spaces, tabs and line ends aside).
  proc normalise(text: string): string =
    text.strip.replace("\r\n", "").replace("\n", "").replace("\t", "").replace(" ", "")
  let path = paths.readme
  if not fileExists(path) and not dirExists(path):
    fail Error(kind: ekCannotPublishWithInvalidReadme, vCannotPublishWithInvalidReadme: irrMissing)
  let projectReadme = normalise(withFileIo(fs.read(path)))
  if projectReadme.len == 0:
    fail Error(kind: ekCannotPublishWithInvalidReadme, vCannotPublishWithInvalidReadme: irrEmpty)
  if projectReadme == normalise(defaultReadme(config.name)):
    fail Error(kind: ekCannotPublishWithInvalidReadme, vCannotPublishWithInvalidReadme: irrDefault)

func definitionsLen(module: TypedModule): int =
  let d = module.definitions
  d.imports.len + d.constants.len + d.customTypes.len + d.typeAliases.len + d.functions.len

proc checkForNameSquatting*(package: Package) =
  ## A package of one module whose `main` starts by printing is taken to
  ## reserve a name.
  if package.modules.len > 1: return
  if package.modules.len == 0: fail Error(kind: ekHexPackageSquatting)
  let module = package.modules[0]
  if module.dependencies.len > 1: return
  if module.ast.definitionsLen > 2: return
  var main = none(TypedFunction)
  for function in module.ast.definitions.functions:
    main = function.mainFunction
    if main.isSome: break
  if main.isNone: return
  if main.get.body.len > 0 and main.get.body[0].isPrintln:
    fail Error(kind: ekHexPackageSquatting)

proc isDefaultMain(main: TypedFunction, packageName: string): bool =
  ## A `main` of one statement, `io.println("Hello from <package>!")`.
  if main.body.len != 1: return false
  let statement = main.body[0]
  if statement.kind != stExpression: return false
  let expression = statement.vExpression
  if not expression.isPrintln: return false
  if expression.kind != teCall: return false
  let arguments = expression.vCall.arguments
  if arguments.len != 1: return false
  let value = arguments[0].value
  value.kind == teString and value.vString.value == "Hello from " & packageName & "!"

proc checkForDefaultMain*(package: Package) =
  ## Publishing the `main` of `gleam new` is refused, unless it is documented.
  let packageName = package.config.name
  for module in package.modules:
    for function in module.ast.definitions.functions:
      let main = function.mainFunction
      if main.isSome and main.get.documentation.isNone and isDefaultMain(main.get, packageName):
        fail Error(kind: ekCannotPublishWithDefaultMain,
                   vCannotPublishWithDefaultMain: packageName)

proc checkForMultipleTopLevelModules*(package: Package, iAmSure: bool) =
  ## Several top-level modules are allowed after a warning and a question.
  var names: seq[string]
  for module in package.modules:
    if '/' notin module.name: names.add module.name
  names = names.sorted.deduplicate(isSorted = true)
  if names.len > 1:
    let text = wrap("Your package defines multiple top-level modules: " & names.join(", ") &
      ".\n\nDefining multiple top-level modules can lead to namespace pollution " &
      "and potential conflicts for consumers.\n\nTo fix this, move all your modules under " &
      "a single top-level module of your choice.\n\nFor example:\n  src/" &
      package.config.name & ".gleam\n  src/" & package.config.name & "/module1.gleam\n  src/" &
      package.config.name & "/module2.gleam")
    stdout.write text & "\n\n"
    let shouldPublish = iAmSure or confirm("\nDo you wish to continue publishing this package?")
    stdout.write "\n"
    if not shouldPublish:
      stdout.write "Not publishing.\n"
      quit(0)

proc checkConfigForPublishing*(config: PackageConfig) =
  ## Hex refuses a package without a description or a licence.
  if config.description.len == 0 or config.licences.len == 0:
    fail Error(kind: ekMissingHexPublishFields,
      vMissingHexPublishFields: ErrorMissingHexPublishFields(
        descriptionMissing: config.description.len == 0,
        licenceMissing: config.licences.len == 0))

# -- metadata.config ---------------------------------------------------------------

func quotes(x: string): string = "<<\"" & x & "\"/utf8>>"

func asErlang*(self: ReleaseRequirement): string =
  "\n  {<<\"" & self.name & "\"/utf8>>, [\n  {<<\"app\">>, <<\"" & self.otpApp &
    "\"/utf8>>},\n    {<<\"optional\">>, false},\n    {<<\"requirement\">>, <<\"" &
    self.requirement & "\"/utf8>>}\n  ]}"

proc asErlang*(self: ReleaseMetadata): string =
  ## The Erlang terms of `metadata.config`. Paths use `/` on every platform.
  proc link(l: (string, Uri)): string =
    "\n  {<<\"" & l[0] & "\"/utf8>>, <<\"" & $l[1] & "\"/utf8>>}"
  proc file(name: string): string =
    var parts: seq[string]
    for part in name.split('/'):
      if part.len > 0 and part != ".": parts.add part
    "\n  <<\"" & parts.join("/") & "\"/utf8>>"
  var files: seq[string]
  for path in self.sourceFiles: files.add file(path)
  for (path, _) in self.generatedFiles: files.add file(path)
  files.sort()
  "{<<\"name\">>, <<\"" & self.name & "\"/utf8>>}.\n" &
    "{<<\"app\">>, <<\"" & self.name & "\"/utf8>>}.\n" &
    "{<<\"version\">>, <<\"" & $self.version & "\"/utf8>>}.\n" &
    "{<<\"description\">>, <<\"" & self.description & "\"/utf8>>}.\n" &
    "{<<\"licenses\">>, [" & self.licenses.mapIt(quotes(it.licence)).join(", ") & "]}.\n" &
    "{<<\"build_tools\">>, [" & self.buildTools.mapIt(quotes(it)).join(", ") & "]}.\n" &
    "{<<\"links\">>, [" & self.links.map(link).join(",") & "\n]}.\n" &
    "{<<\"requirements\">>, [" & self.requirements.mapIt(it.asErlang).join(",") & "\n]}.\n" &
    "{<<\"files\">>, [" & files.join(",") & "\n]}.\n"

proc metadataConfig*(config: PackageConfig, hexToOtpApp: Table[string, string],
                     sourceFiles: seq[string], generatedFiles: seq[(string, string)]): string =
  ## Every dependency must come from Hex; its OTP application is the one the
  ## manifest names.
  var requirements: seq[ReleaseRequirement]
  for name, requirement in config.dependencies:
    if requirement.kind != rkHex:
      fail Error(kind: ekPublishNonHexDependencies, vPublishNonHexDependencies: name)
    requirements.add ReleaseRequirement(name: name,
      otpApp: hexToOtpApp.getOrDefault(name, name),
      requirement: requirement.vHex.version.asStr)
  var links: seq[(string, Uri)]
  for l in config.links: links.add (l.title, l.href)
  let repoUrl = parseUri(if config.repository.isSome: config.repository.get.url else: "")
  if repoUrl.isOk: links.add ("Repository", repoUrl.value)
  ReleaseMetadata(name: config.name, version: config.version,
    description: config.description, sourceFiles: sourceFiles,
    generatedFiles: generatedFiles, licenses: config.licences, links: links,
    requirements: requirements, buildTools: @["gleam"]).asErlang

# -- the files ----------------------------------------------------------------------

proc projectFiles*(basePath: string): seq[string] =
  ## The files a package publishes: the modules and native files of `src`,
  ## everything in `priv`, and the README, licence and notice files that
  ## exist. Paths are relative to the working directory, as upstream's.
  proc join(base, path: string): string =
    if base.len == 0: path else: base / path
  let src = join(basePath, "src")
  result = gleamFilesInFsOrder(src) & nativeFiles(src)
  result.add privDirectoryFiles(join(basePath, "priv"))
  for name in ["README", "README.md", "README.txt", "gleam.toml", "LICENSE", "LICENCE",
               "LICENSE.md", "LICENCE.md", "LICENSE.txt", "LICENCE.txt", "NOTICE",
               "NOTICE.md", "NOTICE.txt"]:
    let path = join(basePath, name)
    if fileExists(path) or dirExists(path): result.add path

proc generatedErlangFiles*(paths: ProjectPaths, package: Package): seq[(string, string)] =
  ## The Erlang the package compiles to, with its headers and `.app.src`,
  ## from the production build directory; not the modules of `test` or `dev`.
  let dir = paths.buildDirectoryForPackage(mdProd, tgErlang, package.config.name)
  let ebin = dir / "ebin"
  let build = dir / ArtefactDirectoryName
  let includeDir = dir / "include"
  for module in package.modules:
    if not module.origin.isSrc: continue
    let name = module.compiledTextualErlangPath
    result.add ("src" / name, withFileIo(fs.read(build / name)))
  if dirExists(includeDir):
    for file in erlangFiles(includeDir):
      result.add ("include" / file.extractFilename, withFileIo(fs.read(file)))
  let app = package.config.name & ".app"
  result.add ("src" / app & ".src", withFileIo(fs.read(ebin / app)))

proc addToTarFromMemory*(tarball: Builder, path: string, data: openArray[byte]) =
  var header = newGnuHeader()
  header.setMode(0o600)
  header.setSize(uint64(data.len))
  header.setCksum()
  try:
    tarball.appendData(header, path, data)
  except TarError as e:
    fail Error(kind: ekAddTar, vAddTar: ErrorAddTar(path: path, err: e.msg))

proc addToTarFromFileSystem*(tarball: Builder, paths: ProjectPaths, path: string) =
  ## A file of the project, by its path inside the project; one outside the
  ## project (through a link, say) is refused.
  let path = canonicalise(path)
  let root = canonicalise(paths.root)
  let prefix = if root.endsWith('/'): root else: root & "/"
  if not path.startsWith(prefix) and path != root:
    fail Error(kind: ekTarPathOutsideOfProjectRoot, vTarPathOutsideOfProjectRoot: path)
  let relativePath = if path == root: "" else: path[prefix.len .. ^1]
  try:
    tarball.appendPathWithName(path, relativePath)
  except TarError as e:
    fail Error(kind: ekAddTar, vAddTar: ErrorAddTar(path: relativePath, err: e.msg))

proc contentsTarball*(paths: ProjectPaths, files: seq[string],
                      dataFiles: seq[(string, string)]): seq[byte] =
  ## `contents.tar.gz`.
  var encoder = newGzEncoder()
  var tarball = newBuilder(proc (data: openArray[byte]) = encoder.write(data))
  for path in files: tarball.addToTarFromFileSystem(paths, path)
  for (path, contents) in dataFiles:
    tarball.addToTarFromMemory(path, contents.toOpenArrayByte(0, contents.high))
  tarball.finish()
  encoder.finish()

# -- the tarball --------------------------------------------------------------------

func toHexUpper(bytes: openArray[byte]): string =
  for b in bytes: result.add toHex(int(b), 2)

proc doBuildHexTarball*(paths: ProjectPaths, config: var PackageConfig): Tarball =
  ## Builds the project in production mode from a clean build directory,
  ## refuses what Hex should not get, and writes the tarball.
  let target = config.target
  checkConfigForPublishing(config)

  # Reset the build directory so we know the state of the project
  deleteDirectory(paths.buildDirectoryForTarget(mdProd, target))

  let manifest = downloadDependencies(paths, newReporter())
  var dependencies: OrderedTable[string, coredocs.Dependency]
  var hexToOtpApp: Table[string, string]
  for package in manifest.packages:
    dependencies[package.name] = coredocs.Dependency(version: package.version,
      kind: case package.source.kind
            of mpsHex: dkHex
            of mpsGit: dkGit
            of mpsLocal: dkPath)
    if package.otpApp.isSome: hexToOtpApp[package.name] = package.otpApp.get

  # Build the project to check that it is valid
  let built = clibuild.main(paths, Options(rootTargetSupport: tsEnforced,
    warningsAsErrors: false, mode: mdProd, target: some(target), codegen: cgAll,
    compile: cpAll, noPrintProgress: false, erlangOutput: eoTextual), manifest)

  let minimumRequiredVersion = built.minimumRequiredVersion
  if config.gleamVersion.isNone:
    # No `gleam` range in `gleam.toml`: the inferred one, at least >= 1.0.0.
    let lowest = max(minimumRequiredVersion, Version.new(1, 0, 0))
    config.gleamVersion = some(GleamVersion(range: toRange(higherThan(lowest))))
  else:
    let lowestAllowed = config.gleamVersion.get.range.toPubgrub.lowestVersion
    if lowestAllowed.isSome and lowestAllowed.get < minimumRequiredVersion:
      fail Error(kind: ekCannotPublishWrongVersion,
        vCannotPublishWrongVersion: ErrorCannotPublishWrongVersion(
          minimumRequiredVersion: SmallVersion.fromHexpm(minimumRequiredVersion),
          wrongfullyAllowedVersion: SmallVersion.fromHexpm(lowestAllowed.get)))

  # Unfinished code (todo, echo) and empty modules are not published.
  var containingTodo, containingEcho: seq[string]
  for module in built.rootPackage.modules:
    if module.ast.typeInfo.containsTodo: containingTodo.add module.name
    elif module.ast.typeInfo.containsEcho: containingEcho.add module.name
  if containingTodo.len > 0:
    fail Error(kind: ekCannotPublishTodo, vCannotPublishTodo: containingTodo)
  if containingEcho.len > 0:
    fail Error(kind: ekCannotPublishEcho, vCannotPublishEcho: containingEcho)
  var emptyModules: seq[string]
  for module in built.rootPackage.modules:
    if module.name in built.moduleInterfaces:
      let moduleInterface = built.moduleInterfaces[module.name]
      if moduleInterface.values.len == 0 and moduleInterface.types.len == 0:
        emptyModules.add module.name
  if emptyModules.len > 0:
    fail Error(kind: ekCannotPublishEmptyModules, vCannotPublishEmptyModules: emptyModules)

  # Collect all the files we want to include in the tarball
  let generatedFiles =
    case target
    of tgErlang: generatedErlangFiles(paths, built.rootPackage)
    of tgJavaScript: @[]
  let srcFiles = projectFiles("")
  let contentsTarGz = contentsTarball(paths, srcFiles, generatedFiles)
  const version = "3"
  let metadata = metadataConfig(built.rootPackage.config, hexToOtpApp, srcFiles,
                                generatedFiles)

  # Calculate checksum
  var hashed: seq[byte]
  hashed.add version.toOpenArrayByte(0, version.high)
  hashed.add metadata.toOpenArrayByte(0, metadata.high)
  hashed.add contentsTarGz
  let checksum = toHexUpper(sha256(hashed))

  # Build tarball
  var data: seq[byte]
  block:
    var tarball = newBuilder(proc (bytes: openArray[byte]) = data.add bytes)
    tarball.addToTarFromMemory("VERSION", version.toOpenArrayByte(0, version.high))
    tarball.addToTarFromMemory("metadata.config", metadata.toOpenArrayByte(0, metadata.high))
    tarball.addToTarFromMemory("contents.tar.gz", contentsTarGz)
    tarball.addToTarFromMemory("CHECKSUM", checksum.toOpenArrayByte(0, checksum.high))
    tarball.finish()
  Tarball(compileResult: built.rootPackage, cachedModules: built.moduleInterfaces,
          data: data, srcFilesAdded: srcFiles, generatedFilesAdded: generatedFiles,
          dependencies: dependencies)

proc buildHexTarball*(paths: ProjectPaths, config: var PackageConfig): seq[byte] =
  doBuildHexTarball(paths, config).data

# -- the command ----------------------------------------------------------------------

proc checkRepoUrl(config: PackageConfig, iAmSure: bool): bool =
  ## The repository of `gleam.toml` should answer; if not, ask.
  if config.repository.isNone: return true
  let url = config.repository.get.url
  let response = newHttpClient().send(HttpRequest(`method`: "GET", url: url))
  if response.status in 200 .. 299: return true
  echo "The repository configuration in your `gleam.toml` file does not appear to be\n" &
    "valid, " & url & " returned status " & statusDisplay(response.status)
  let shouldPublish = iAmSure or confirm("\nDo you wish to continue?")
  echo ""
  shouldPublish

proc checkForVersionZero(config: PackageConfig): bool =
  ## A version 0.x.x is published only after the user types a promise.
  if config.version.major != 0: return true
  echo """You are about to publish a release that is below version 1.0.0.

Semantic versioning doesn't apply to version 0.x.x releases, so your
users will not be protected from breaking changes. This can result
in a poor user experience where packages can break unexpectedly with
updates that would normally be safe.

If your package is not ready to be used in production it should not
be published.

"""
  let shouldPublish = confirmWithText("I am not using semantic versioning")
  echo ""
  shouldPublish

proc checkForGleamPrefix(config: PackageConfig): bool =
  ## A name starting `gleam_` (but not `gleam_community_`) is the core
  ## team's: it takes their password.
  if not config.name.startsWith("gleam_") or config.name.startsWith("gleam_community_"):
    return true
  echo """You are about to publish a package with a name that starts with
the prefix `gleam_`, which is preferred for packages maintained by the
Gleam core team.

Security: do not assume the owner of a package from the name, always check
the maintainers listed on https://hex.pm/.

"""
  let password = askPassword("Please enter the core team password to continue")
  echo ""
  password == corePublishPassword

proc command*(paths: ProjectPaths, replace, iAmSure: bool) =
  var config = readRootConfig(paths)

  let shouldPublish = checkForGleamPrefix(config) and checkForVersionZero(config) and
    checkRepoUrl(config, iAmSure)

  checkForInvalidReadme(config, paths)

  if not shouldPublish:
    echo "Not publishing."
    return

  var tarball = doBuildHexTarball(paths, config)

  checkForNameSquatting(tarball.compileResult)
  checkForMultipleTopLevelModules(tarball.compileResult, iAmSure)
  checkForDefaultMain(tarball.compileResult)

  # Build HTML documentation
  var dependencies = initTable[string, coredocs.Dependency]()
  for name, dependency in tarball.dependencies: dependencies[name] = dependency
  let docsTarball = createTarArchive(clidocs.buildDocumentation(paths, config, dependencies,
    tarball.compileResult, dcHexPublish, tarball.cachedModules))

  # Ask user if this is correct
  if tarball.generatedFilesAdded.len > 0:
    echo "\nGenerated files:"
    for file in tarball.generatedFilesAdded.sorted:
      echo "  - " & file[0]
  echo "\nSource files:"
  for file in tarball.srcFilesAdded.sorted:
    echo "  - " & file
  echo "\nName: " & config.name
  echo "Version: " & $config.version

  let confirmed = iAmSure or confirm("\nDo you wish to publish this package?")
  if not confirmed:
    echo "Not publishing."
    return

  let http = newHttpClient()
  let hexConfig = newConfig()
  let credentials = writeCredentials(
    newHexAuthentication(http, hexConfig).getOrCreateApiCredentials())
  printPublishing(config.name, config.version)

  corehex.publishPackage(tarball.data, $config.version, config.name, credentials, hexConfig,
                         replace, http)

  printPublishingDocumentation()
  corehex.publishDocumentation(config.name, config.version, docsTarball, credentials,
                               hexConfig, http)
  printPublished("package and documentation")
  echo "\nView your package at https://hex.pm/packages/" & config.name

  # Prompt the user to make a git tag if they have not.
  let hasRepo = config.repository.isSome
  let repositoryRoot = getGitRepositoryRoot(".")
  if hasRepo and repositoryRoot.isSome:
    let git = repositoryRoot.get / ".git"
    let tagName = config.tagForVersion(config.version)
    let gitTag = git / "refs" / "tags" / tagName
    if not (fileExists(gitTag) or dirExists(gitTag)):
      echo "\nPlease push a git tag for this release so source code links in the\n" &
        "HTML documentation will work:\n\n    git tag " & tagName & "\n    git push origin " &
        tagName & "\n"
