## port-of: compiler-core/src/codegen.rs
## port-status: verified
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2020 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-core/src/codegen.rs.

## The code generators of a package, one per kind of output: `Erlang` writes a
## module (`.abstr` or `.erl`) and its record headers (`.hrl`) per Gleam
## module, `ErlangApp` writes the `.app` file of the package, `JavaScript`
## writes a `.mjs` (and maybe a `.d.mts` and a `.mjs.map`) per module and the
## `gleam.mjs` that re-exports the prelude.
##
## Each is a struct with a constructor and a `render` upstream; here an object
## and a `render` proc. The writer is the `FileSystem` of `io.nim`.

import std/[algorithm, options, sequtils, strutils, tables]
import ./[build, erlang, erlang_generation, io, javascript, src_span, sourcemap]
import ./build/[module, package_config_standin]
import ./hexpm/version

export TypeScriptDeclarations

type
  Erlang* = object
    ## A code generator that creates a .erl Erlang module and record header
    ## files for each Gleam module in the package.
    buildDirectory: string
    includeDirectory: string

  ErlangApp* = object
    ## A code generator that creates a .app Erlang application file for the
    ## package.
    outputDirectory: string
    config: ErlangAppCodegenConfiguration

  JavaScript* = object
    outputDirectory: string
    preludeLocation: string
    projectRoot: string
    typescript: TypeScriptDeclarations
    sourceMap: bool

# -- Erlang ---------------------------------------------------------------------

func newErlang*(buildDirectory, includeDirectory: string): Erlang =
  Erlang(buildDirectory: buildDirectory, includeDirectory: includeDirectory)

proc erlangModule(self: Erlang, output: ErlangOutput, writer: FileSystem,
                  module: BuildModule, erlName, root: string) =
  let lineNumbers = initLineNumbers(module.code)
  case output
  of eoBinary:
    let path = self.buildDirectory.joinPath(erlName & ".abstr")
    let builder = newErlangBinaryBuilder(some(lineNumbers))
    let bytes = erlang.module(builder, module.ast, lineNumbers, root)
    writer.writeBytes(path, bytes)
  of eoTextual:
    let path = self.buildDirectory.joinPath(erlName & ".erl")
    let text = erlang.module(ErlangSourceBuilder(), module.ast, lineNumbers, root)
    writer.write(path, text)

proc erlangRecordHeaders(self: Erlang, writer: FileSystem, module: BuildModule,
                         erlName: string) =
  for (name, text) in records(module.ast):
    writer.write(self.includeDirectory.joinPath(erlName & "_" & name & ".hrl"), text)

proc render*(self: Erlang, output: ErlangOutput, writer: FileSystem,
             modules: openArray[BuildModule], root: string) =
  for module in modules:
    let erlName = module.erlangName
    self.erlangModule(output, writer, module, erlName, root)
    self.erlangRecordHeaders(writer, module, erlName)

# -- Erlang application file ----------------------------------------------------

func newErlangApp*(outputDirectory: string, config: ErlangAppCodegenConfiguration): ErlangApp =
  ErlangApp(outputDirectory: outputDirectory, config: config)

proc render*(self: ErlangApp, writer: FileSystem, config: PackageConfig,
             compiledModules: seq[string]) =
  func tupleEntry(key, value: string): string = "    {" & key & ", " & value & "},\n"

  let path = self.outputDirectory.joinPath(config.name & ".app")

  let startModule =
    if config.erlang.applicationStartModule.isNone: ""
    else:
      let module = moduleErlangName(config.erlang.applicationStartModule.get)
      let argument = config.erlang.applicationStartArgument.get("[]")
      tupleEntry("mod", "{'" & module & "', " & argument & "}")

  let modules = compiledModules.sorted.mapIt(escapeAtomString(it)).join(",\n               ")

  # TODO: When precompiling for production (i.e. as a precompiled hex
  # package) we will need to exclude the dev deps.
  var applications: seq[string]
  for name in config.dependencies.keys:
    applications.add self.config.packageNameOverrides.getOrDefault(name, name)
  if self.config.includeDevDeps:
    for name in config.devDependencies.keys:
      applications.add self.config.packageNameOverrides.getOrDefault(name, name)
  for name in config.erlang.extraApplications: applications.add name
  applications.sort()

  let text = "{application, " & config.name & ", [\n" &
    startModule & "    {vsn, \"" & $config.version & "\"},\n" &
    "    {applications, [" & applications.join(",\n                    ") & "]},\n" &
    "    {description, \"" & config.description & "\"},\n" &
    "    {modules, [" & modules & "]},\n" &
    "    {registered, []}\n" &
    "]}.\n"

  writer.write(path, text)

# -- JavaScript -----------------------------------------------------------------

func newJavaScript*(outputDirectory: string, typescript: TypeScriptDeclarations,
                    sourceMap: bool, preludeLocation, projectRoot: string): JavaScript =
  JavaScript(outputDirectory: outputDirectory, preludeLocation: preludeLocation,
             projectRoot: projectRoot, typescript: typescript, sourceMap: sourceMap)

proc writePrelude(self: JavaScript, writer: FileSystem) =
  let rexport = "export * from \"" & self.preludeLocation & "\";\n"
  let preludePath = self.outputDirectory.joinPath("gleam.mjs")

  # This check skips unnecessary `gleam.mjs` writes which confuse
  # watchers and HMR build tools
  if not writer.exists(preludePath):
    writer.write(preludePath, rexport)

  if self.typescript == tsEmit:
    let rexport = "export * from \"" & self.preludeLocation & "\";\n" &
      "export type * from \"" & self.preludeLocation.replace(".mjs", ".d.mts") & "\";\n"
    let preludeDeclarationPath = self.outputDirectory.joinPath("gleam.d.mts")

    # Type declaration may trigger badly configured watchers
    if not writer.exists(preludeDeclarationPath):
      writer.write(preludeDeclarationPath, rexport)

proc tsDeclaration(self: JavaScript, writer: FileSystem, module: BuildModule, jsName: string) =
  let path = self.outputDirectory.joinPath(jsName & ".d.mts")
  writer.write(path, tsDeclaration(module.ast))

proc jsModule(self: JavaScript, writer: FileSystem, module: BuildModule, jsName: string,
              stdlibPackage: StdlibPackage) =
  let path = self.outputDirectory.joinPath(jsName & ".mjs")
  let lineNumbers = initLineNumbers(module.code)
  let (output, sourceMap) = javascript.module(ModuleConfig(
    module: module.ast,
    lineNumbers: lineNumbers,
    path: module.inputPath,
    projectRoot: self.projectRoot,
    src: module.code,
    typescript: self.typescript,
    sourceMap: self.sourceMap,
    stdlibPackage: stdlibPackage))
  writer.write(path, output)

  if sourceMap.isSome:
    let sourceMapPath = self.outputDirectory.joinPath(jsName & ".mjs.map")
    writer.write(sourceMapPath, sourceMap.get.toJson)

proc render*(self: JavaScript, writer: FileSystem, modules: openArray[BuildModule],
             stdlibPackage: StdlibPackage) =
  for module in modules:
    let jsName = module.name
    if self.typescript == tsEmit:
      self.tsDeclaration(writer, module, jsName)
    self.jsModule(writer, module, jsName, stdlibPackage)
  self.writePrelude(writer)
