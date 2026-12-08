## port-part-of: compiler-cli/src/docs.rs
## (`build` and `build_documentation`; `remove` and `publish` talk to Hex and wait for the step hex-client)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-cli/src/docs.rs.

## `gleam docs build`: check the project (no code generation), then write
## its HTML documentation to build/dev/docs/NAME.
##
## Upstream first calls `download_dependencies`; until the step hex-client
## ports it, `build` takes the manifest as an argument, as `gleamc build`
## does, and expects the packages to be in build/packages already.
##
## Errors: `CompileFailure` is raised, as in `build.nim`.

import std/[options, tables, times]
import ../[build, config, docs, io, manifest, package_interface, paths]
import ../analyse/inferred
import ../build/[module, project_compiler]
import ../typ/module_interface
import ./[build as clibuild, cli, fs]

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

proc build*(paths: ProjectPaths, options: BuildOptions, manifest: Manifest,
            renderingTimestamp = getTime()) =
  let config = readRootConfig(paths)

  # Reset the build directory for the root package so that's recompiled and
  # the docs can be up to date for all modules.
  # Note how this doesn't delete the entire build directory, this way we can
  # avoid recompiling all the dependencies every time we're building the
  # documentation for our package.
  deleteDirectory(paths.buildDirectoryForPackage(mdProd, options.target.get(config.target),
                                                 config.name))

  let output = paths.buildDocumentationDirectory(config.name)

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
