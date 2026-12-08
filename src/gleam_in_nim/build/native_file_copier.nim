## port-of: compiler-core/src/build/native_file_copier.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2022 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-core/src/build/native_file_copier.rs.

## Copies the native files of a package (`.erl`, `.hrl`, `.ex`, `.mjs`, `.js`,
## `.ts` and the others of `is_native_file_extension`) from `src/`, `test/`
## and `dev/` into the build directory, and says which of them must be
## compiled to BEAM. On the way it finds clashes: two native files at one
## path, two Erlang modules of one name anywhere in the tree, a Gleam module
## and a native file that would write the same module.
##
## Errors are raised as `CompileFailure` (porting guide).

import std/[algorithm, options, sets, tables, times]
import ../[error, io, paths]
import ./package_loader/gleam_file

type
  CopiedNativeFiles* = object
    anyElixir*: bool
    toCompile*: seq[string]

  NativeFileCopier* = object
    io: FileSystem
    paths: ProjectPaths
    destinationDir: string
    seenNativeFiles: HashSet[string]
    seenModules: Table[string, string]
    toCompile: seq[string]
    elixirFilesCopied: bool
    checkModuleConflicts: bool
      ## Upstream `CheckModuleConflicts` (kept in package_compiler.rs, which
      ## imports this module): here its `should_check`.
    precompiledErlangFileNames: HashSet[string]
      ## Gleam dependencies come with precompiled Erlang files as a nicety for
      ## other build tools if they don’t have Gleam installed.
      ##
      ## When Gleam used to compile to textual Erlang we would simply overwrite
      ## those and compile the up-to-date `.erl` files. So we could simply copy
      ## over all `.erl` files and call it a day.
      ##
      ## However, now that Gleam compiler to `.abstr` files we need to explicitly
      ## avoid to copy those precompiled `.erl` files, or we would be wasting a
      ## lot of time compiling those and then compiling the up-to-date `.abstr`
      ## files!
      ##
      ## If we're copying some `.erl` files those must be the ffi files included
      ## in the project and nothing else.
      ##
      ## So this contains a set with the names of the precompiled Erlang files
      ## that we have to ignore when copying Erlang files over.

proc newNativeFileCopier*(io: FileSystem, root, output: string, checkModuleConflicts: bool,
                          precompiledErlangFileNames: HashSet[string]): NativeFileCopier =
  NativeFileCopier(io: io, paths: newProjectPaths(root), destinationDir: output,
                   checkModuleConflicts: checkModuleConflicts,
                   precompiledErlangFileNames: precompiledErlangFileNames)

proc pathCmp(a, b: string): int =
  ## `Utf8PathBuf`'s order: component by component.
  let x = a.components
  let y = b.components
  for i in 0 ..< min(x.len, y.len):
    let c = cmp(x[i], y[i])
    if c != 0: return c
  cmp(x.len, y.len)

proc fail(error: Error) {.noreturn.} = raise compileFailure(error)

proc ext(path: string): string = path.extension.get("")

proc clash(existing, relativePath: string) {.noreturn.} =
  let existingIsGleam = existing.ext == "gleam"
  let (gleamFile, nativeFile) =
    if existingIsGleam: (existing, relativePath) else: (relativePath, existing)
  fail Error(kind: ekClashingGleamModuleAndNativeFileName,
    vClashingGleamModuleAndNativeFileName: ErrorClashingGleamModuleAndNativeFileName(
      module: gleamFile.withExtension(""), gleamFile: gleamFile, nativeFile: nativeFile))

proc checkForDuplicate(self: var NativeFileCopier, relativePath: string) =
  if self.seenNativeFiles.containsOrIncl(relativePath):
    fail Error(kind: ekDuplicateSourceFile, vDuplicateSourceFile: relativePath)

proc checkForConflictingJavascriptModules(self: var NativeFileCopier, relativePath: string) =
  ## Gleam files are compiled to `.mjs` files, which must not conflict with
  ## an FFI `.mjs` file with the same name, so we check for this case here.
  let mjsPath =
    case relativePath.ext
    of "gleam": relativePath.withExtension("mjs")
    of "mjs": relativePath
    else: return

  # Insert the full relative `.mjs` path in `seen_modules` as there is
  # no conflict if two `.mjs` files have the same name but are in
  # different subpaths, unlike Erlang files.
  let existing = self.seenModules.getOrDefault(mjsPath, "")
  let hadExisting = mjsPath in self.seenModules
  self.seenModules[mjsPath] = relativePath

  # If there was no already existing one then there's no problem.
  if not hadExisting: return

  if existing.ext == "gleam" or relativePath.ext == "gleam":
    clash(existing, relativePath)

  # The only way for two `.mjs` files to clash is by having
  # the exact same path.
  doAssert existing == relativePath
  fail Error(kind: ekDuplicateSourceFile, vDuplicateSourceFile: existing)

proc checkForConflictingErlangModules(self: var NativeFileCopier, relativePath: string) =
  ## Erlang module files cannot have the same name regardless of their
  ## relative positions within the project. Ensure we raise an error if the
  ## user attempts to create `.erl` files with the same name.
  var erlangModuleName: string
  case relativePath.ext
  of "erl": erlangModuleName = relativePath.fileName.get
  of "gleam":
    if not self.checkModuleConflicts: return
    var name = relativePath.withExtension("erl")
    for c in name.mitems:
      if c == '/': c = '@'
    erlangModuleName = name
  else: return

  # Insert just the `.erl` module filename in `seen_modules` instead of
  # its full relative path, because `.erl` files with the same name
  # cause a conflict when targetting Erlang regardless of subpath.
  if erlangModuleName in self.seenModules:
    let existing = self.seenModules[erlangModuleName]
    self.seenModules[erlangModuleName] = relativePath
    if existing.ext == "gleam" or relativePath.ext == "gleam":
      clash(existing, relativePath)
    fail Error(kind: ekDuplicateNativeErlangModule,
      vDuplicateNativeErlangModule: ErrorDuplicateNativeErlangModule(
        module: relativePath.fileStem.get, first: existing, second: relativePath))
  self.seenModules[erlangModuleName] = relativePath

proc copy(self: var NativeFileCopier, file, srcRoot: string) =
  let extension = file.ext
  let stripped = file.stripPrefix(srcRoot)
  doAssert stripped.isSome, "copy_native_files strip prefix"
  let relativePath = stripped.get

  # No need to run duplicate native file checks for .gleam files, but we
  # still need to check for conflicting `.gleam` and `.mjs` files, so we
  # add a special case for `.gleam`.
  if extension == "gleam":
    self.checkForConflictingJavascriptModules(relativePath)
    self.checkForConflictingErlangModules(relativePath)
    return

  # Skip unknown file formats that are not supported native files
  if not isNativeFileExtension(extension):
    return

  # Skip precompiled Erlang files
  if relativePath in self.precompiledErlangFileNames:
    return

  let destination = self.destinationDir.joinPath(relativePath)

  # Check that this native file was not already copied
  self.checkForDuplicate(relativePath)

  # Check for JavaScript modules conflicting between each other within
  # the same relative path. We need to do this as '.gleam' files can
  # also cause a conflict, despite not being native files, as they are
  # compiled to `.mjs`.
  self.checkForConflictingJavascriptModules(relativePath)

  # Check for Erlang modules conflicting between each other anywhere in
  # the tree.
  self.checkForConflictingErlangModules(relativePath)

  # If the source file's mtime is older than the destination file's mtime
  # then it has not changed and as such does not need to be copied.
  #
  # This makes no practical difference for JavaScript etc files, but for
  # Erlang and Elixir files it mean we can skip compiling them.
  if withFileIo(self.io.isFile(destination)) and
      withFileIo(self.io.modificationTime(file)) <= withFileIo(self.io.modificationTime(destination)):
    return

  # Ensure destination exists (subdir might not exist yet in the output)
  let parent = destination.parent
  if parent.isSome:
    withFileIo(self.io.mkdir(parent.get))

  withFileIo(self.io.copy(file, destination))
  self.elixirFilesCopied = self.elixirFilesCopied or extension == "ex"

  # BEAM native modules need to be compiled
  if extension in ["erl", "ex"]:
    self.toCompile.add relativePath

proc copyFiles(self: var NativeFileCopier, srcRoot: string) =
  var dirWalker = newDirWalker(srcRoot)
  while true:
    let path = withFileIo(dirWalker.nextFile(self.io))
    if path.isNone: break
    self.copy(path.get, srcRoot)

proc run*(self: var NativeFileCopier): CopiedNativeFiles =
  ## Copy native files from the given directory to the build directory.
  ##
  ## Errors if any duplicate files are found.
  ##
  ## Returns a list of files that need to be compiled (Elixir and Erlang).
  withFileIo(self.io.mkdir(self.destinationDir))

  self.copyFiles(self.paths.srcDirectory)

  let test = self.paths.testDirectory
  if withFileIo(self.io.isDirectory(test)):
    self.copyFiles(test)

  let dev = self.paths.devDirectory
  if withFileIo(self.io.isDirectory(dev)):
    self.copyFiles(dev)

  # Sort for deterministic output
  self.toCompile.sort(pathCmp)

  CopiedNativeFiles(toCompile: self.toCompile, anyElixir: self.elixirFilesCopied)
