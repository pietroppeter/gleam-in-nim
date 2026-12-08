## port-of: compiler-cli/src/export.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2022 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-cli/src/export.rs.

## (Named `exports.nim`: `export` is a keyword in Nim.)
##
## `gleam export`: an escript, an Erlang shipment, the Hex tarball (made by
## `publish.nim`), the preludes, the package interface and the package
## information.
##

import std/[options, os, strutils, tables]
import ../[build, docs, error, javascript, package_interface, paths, zip_writer]
import ../analyse/inferred
import ../build/[module, project_compiler]
import ../typ/module_interface
import ../hexpm/version
import ./[cli, fs, publish]
import ./build as clibuild

const
  entrypointFilenamePowershell = "entrypoint.ps1"
  entrypointFilenamePosixShell = "entrypoint.sh"
  entrypointTemplatePowershell = staticRead("../templates/erlang-shipment-entrypoint.ps1")
  entrypointTemplatePosixShell = staticRead("../templates/erlang-shipment-entrypoint.sh")

proc prodOptions(codegen: Codegen, target: Option[Target]): Options =
  Options(rootTargetSupport: tsEnforced, warningsAsErrors: false, codegen: codegen,
          compile: cpAll, mode: mdProd, target: target, noPrintProgress: false,
          erlangOutput: eoBinary)

proc escript*(paths: ProjectPaths) =
  ## Generate a single file of precompiled Erlang, suitable for CLIs.
  let target = tgErlang
  let build = paths.buildDirectoryForTarget(mdProd, target)
  # Reset the directories to ensure we have a clean slate and no old code
  fs.deleteDirectory(build)
  let manifest = downloadDependencies(paths, newReporter())
  let built = clibuild.main(paths, prodOptions(cgAll, some(target)), manifest)
  let packageName = built.rootPackage.config.name
  # The main function must exist for the escript to call. This will return an
  # error if it could not be found.
  discard built.getMainFunction(packageName, target)

  var zip = ZipWriter()
  for entry in fs.readDir(build):
    let ebin = os.joinPath(entry, "ebin")
    # We want the ebin code directories for each package
    if not dirExists(ebin): continue
    for path in fs.readDir(ebin):
      if not fileExists(path): continue
      # We want to copy compiled BEAM bytecode and app configuration files
      let extension = path.splitFile.ext
      if extension != ".beam" and extension != ".app": continue
      let name = path.extractFilename
      try:
        zip.addFile(name, fs.readBytes(path))
      except ZipError as e:
        raise compileFailure(Error(kind: ekZipAdd, vZipAdd: ErrorZipAdd(path: name, error: e.msg)))
  let archive = zip.finish()

  let escriptPath = os.joinPath(paths.root, packageName)
  # The -escript flag in the header instructs the BEAM `escript` program to run
  # the regular Gleam entrypoint module when running this escript.
  let header = "#!/usr/bin/env escript\n%%\n%%!-escript main " & packageName & "@@main\n"
  var bytes = newSeq[byte](header.len)
  for i, c in header: bytes[i] = byte(c)
  bytes.add archive
  fs.writeBytes(escriptPath, bytes)
  fs.makeExecutable(escriptPath)
  # Upstream writes a `.cmd` wrapper on Windows; the port runs on Unix.
  stdout.write "\nYour escript has been generated to " & escriptPath & ".\n\n"

proc writeEntrypointScript(path, entrypointTemplate, packageName: string) =
  fs.write(path, entrypointTemplate.replace("$PACKAGE_NAME_FROM_GLEAM", packageName))
  fs.makeExecutable(path)

proc erlangShipment*(paths: ProjectPaths) =
  ## Generate a directory of precompiled Erlang along with a start script.
  ## For each Erlang application (aka package) directory these directories
  ## are copied across: ebin, include, priv.
  let target = tgErlang
  let build = paths.buildDirectoryForTarget(mdProd, target)
  let output = paths.erlangShipmentDirectory
  fs.mkdir(output)
  # Reset the directories to ensure we have a clean slate and no old code
  fs.deleteDirectory(build)
  fs.deleteDirectory(output)
  let built = clibuild.main(paths, prodOptions(cgAll, some(target)),
                            downloadDependencies(paths, newReporter()))
  for path in fs.readDir(build):
    # We are only interested in package directories
    if not dirExists(path): continue
    let name = path.extractFilename
    let packageBuild = os.joinPath(build, name)
    let packageOut = os.joinPath(output, name)
    fs.mkdir(packageOut)
    for subdirectory in ["ebin", "priv", "include"]:
      let source = os.joinPath(packageBuild, subdirectory)
      if dirExists(source):
        fs.copyDir(fs.canonicalise(source), os.joinPath(packageOut, subdirectory))
  let packageName = built.rootPackage.config.name
  writeEntrypointScript(os.joinPath(output, entrypointFilenamePowershell),
                        entrypointTemplatePowershell, packageName)
  writeEntrypointScript(os.joinPath(output, entrypointFilenamePosixShell),
                        entrypointTemplatePosixShell, packageName)
  printExported(packageName)
  stdout.write "\nYour Erlang shipment has been generated to " & output & ".\n\n" &
    "It can be copied to a compatible server with Erlang installed and run with\n" &
    "one of the following scripts:\n" &
    "    - " & entrypointFilenamePowershell & " (PowerShell script)\n" &
    "    - " & entrypointFilenamePosixShell & " (POSIX Shell script)\n\n"

proc hexTarball*(paths: ProjectPaths) =
  ## The package as `gleam publish` would send it to Hex, written to the
  ## build directory.
  var config = readRootConfig(paths)
  let data = buildHexTarball(paths, config)
  let path = paths.buildExportHexTarball(config.name, $config.version)
  writeBytes(path, data)
  stdout.write "\nYour hex tarball has been generated in " & path & ".\n\n"

proc writeScopedPathOrStdout(paths: ProjectPaths, output: Option[string], content: string) =
  ## A path relative to the project (`Utf8Path::join`: an absolute one stays
  ## as it is), or standard output.
  if output.isSome:
    fs.write(if output.get.isAbsolute: output.get else: os.joinPath(paths.root, output.get),
             content)
  else: stdout.write content

proc writePathOrStdout(output: Option[string], content: string) =
  if output.isSome: fs.write(output.get, content)
  else: stdout.write content

proc javascriptPrelude*(output: Option[string]) = writePathOrStdout(output, PRELUDE)

proc typescriptPrelude*(output: Option[string]) = writePathOrStdout(output, PRELUDE_TS_DEF)

proc packageInterface*(paths: ProjectPaths, output: Option[string]) =
  # Build the project
  var built = clibuild.main(paths, prodOptions(cgNone, none(Target)),
                            downloadDependencies(paths, newReporter()))
  built.rootPackage.attachDocAndModuleComments()
  var cached = initTable[string, ModuleInterface]()
  for name, value in built.moduleInterfaces: cached[name] = value
  let root = built.rootPackage
  let packageInterface = fromPackage(root.config, root.modules, root.cachedModuleNames, cached)
  writeScopedPathOrStdout(paths, output, packageInterface.toPrettyJson)

proc packageInformation*(paths: ProjectPaths, output: Option[string]) =
  let config = readRootConfig(paths)
  writeScopedPathOrStdout(paths, output, packageInformationAsJson(config))
