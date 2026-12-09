## port-of: compiler-cli/src/docs.rs
## (`remove`, `build`, `open_docs`, `build_documentation` and `publish`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-cli/src/docs.rs.

## `gleam docs build`: check the project (no code generation), then write
## its HTML documentation to build/dev/docs/NAME. `gleam docs publish` builds
## the same pages for Hex and sends them, as a tarball, to HexDocs;
## `gleam docs remove` takes a version's pages down.
##
## Errors: `CompileFailure` is raised, as in `build.nim`.

import std/[options, tables, times]
import ../[build, config, docs, error, io, manifest, opener, package_interface, paths]
import ../analyse/inferred
import ../build/[module, project_compiler]
import ../typ/module_interface
import ./[build as clibuild, cli, fs, http]
import ./hex/auth
from ../hexpm import newConfig, apiRemoveDocsRequest, apiRemoveDocsResponse, ApiError, HttpRequest
import ../hex as corehex
import ../io/tar_http

proc remove*(package, version: string) =
  let http = newHttpClient()
  let hexConfig = newConfig()
  let credentials = newHexAuthentication(http, hexConfig).getOrCreateApiCredentials()
  # Remove docs from API
  var request: HttpRequest
  try: request = apiRemoveDocsRequest(package, version, writeCredentials(credentials), hexConfig)
  except ApiError as error: raise hexError(error)
  let response = http.send(request)
  try: apiRemoveDocsResponse(response)
  except ApiError as error: raise hexError(error)
  echo "The docs for " & package & " " & version & " have been removed from HexDocs"

type
  BuildOptions* = object
    open*: bool ## Whether to open the docs after building.
    target*: Option[Target]

proc printGeneratingDocumentation() =
  printColourfulPrefix("Generating", "documentation")

proc buildDocumentation*(paths: ProjectPaths, config: PackageConfig,
                         dependencies: Table[string, Dependency], compiled: var Package,
                         isHexPublish: DocContext,
                         cachedModules: TableRef[string, ModuleInterface],
                         renderingTimestamp = getTime()): seq[OutputFile] =
  ## `rendering_timestamp` is `SystemTime::now()` upstream; a parameter here,
  ## so the tools can render two builds alike.
  compiled.attachDocAndModuleComments()
  printGeneratingDocumentation()
  var pages = @[DocsPage(title: "README", path: "index.html", source: paths.readme)]
  pages.add config.documentation.pages
  result = generateHtml(paths, DocumentationConfig(
    packageConfig: config,
    dependencies: dependencies,
    analysed: compiled.modules,
    docsPages: pages,
    renderingTimestamp: renderingTimestamp,
    context: isHexPublish), newProjectIO())

  result.add OutputFile(path: "package-interface.json", content: Content(kind: ckText,
    vText: fromPackage(compiled.config, compiled.modules, compiled.cachedModuleNames,
                       cachedModules[]).toPrettyJson))

proc openDocs(path: string) =
  ## Opens the indicated path in the default program configured by the system
  ## (`opener::open`: `xdg-open`).
  let failed = opener.open(path)
  if failed.isSome:
    raise compileFailure(Error(kind: ekFailedToOpenDocs,
      vFailedToOpenDocs: ErrorFailedToOpenDocs(path: path, error: $failed.get)))

proc build*(paths: ProjectPaths, options: BuildOptions, renderingTimestamp = getTime()) =
  let config = readRootConfig(paths)

  # Reset the build directory for the root package so that's recompiled and
  # the docs can be up to date for all modules.
  # Note how this doesn't delete the entire build directory, this way we can
  # avoid recompiling all the dependencies every time we're building the
  # documentation for our package.
  deleteDirectory(paths.buildDirectoryForPackage(mdProd, options.target.get(config.target),
                                                 config.name))

  let output = paths.buildDocumentationDirectory(config.name)

  let manifest = downloadDependencies(paths, newReporter())

  var dependencies = initTable[string, Dependency]()
  for package in manifest.packages:
    let kind = case package.source.kind
      of mpsHex: dkHex
      of mpsGit: dkGit
      of mpsLocal: dkPath
    dependencies[package.name] = Dependency(version: package.version, kind: kind)

  var built = clibuild.main(paths, Options(
    mode: mdProd,
    target: options.target,
    # Code generation is not needed when building docs, this can speed
    # up the docs building process quite drastically, especially on the
    # Erlang target where we can avoid calling erlc.
    codegen: cgNone,
    compile: cpAll,
    warningsAsErrors: false,
    rootTargetSupport: tsEnforced,
    noPrintProgress: false,
    erlangOutput: eoBinary), manifest)
  let outputs = buildDocumentation(paths, config, dependencies, built.rootPackage, dcBuild,
                                   built.moduleInterfaces, renderingTimestamp)

  # Write
  deleteDirectory(output)
  for file in outputs:
    let path = io.joinPath(output, file.path)
    case file.content.kind
    of ckBinary: writeBytes(path, file.content.vBinary)
    of ckText: write(path, file.content.vText)

  let indexHtml = io.joinPath(output, "index.html")
  echo "\nThe documentation for " & config.name & " has been rendered to \n" & indexHtml

  if options.open:
    openDocs(indexHtml)

proc publish*(paths: ProjectPaths) =
  let config = readRootConfig(paths)
  let http = newHttpClient()
  let hexConfig = newConfig()
  let credentials = newHexAuthentication(http, hexConfig).getOrCreateApiCredentials()

  # Reset the build directory so we know the state of the project
  deleteDirectory(paths.buildDirectoryForTarget(mdProd, config.target))

  let manifest = downloadDependencies(paths, newReporter())
  var dependencies = initTable[string, Dependency]()
  for package in manifest.packages:
    let kind = case package.source.kind
      of mpsHex: dkHex
      of mpsGit: dkGit
      of mpsLocal: dkPath
    dependencies[package.name] = Dependency(version: package.version, kind: kind)

  var built = clibuild.main(paths, Options(
    rootTargetSupport: tsEnforced,
    warningsAsErrors: false,
    codegen: cgAll,
    compile: cpAll,
    mode: mdProd,
    target: none(Target),
    noPrintProgress: false,
    erlangOutput: eoBinary), manifest)
  let outputs = buildDocumentation(paths, config, dependencies, built.rootPackage, dcHexPublish,
                                   built.moduleInterfaces)
  let archive = createTarArchive(outputs)

  printPublishingDocumentation()
  corehex.publishDocumentation(config.name, config.version, archive,
                               writeCredentials(credentials), hexConfig, http)
  printPublished("documentation")
