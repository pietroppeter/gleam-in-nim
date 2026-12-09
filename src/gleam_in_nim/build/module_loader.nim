## port-of: compiler-core/src/build/module_loader.rs
## port-status: draft
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-core/src/build/module_loader.rs.

## Loads one module: from its cache when the cache is fresh, otherwise by
## reading and parsing its source. Errors are raised as `CompileFailure`
## (upstream `Result<_, Error>`).

import std/[options, sets, times]
import ../[ast, bitcode, build, error, io, parse, warning]
import ./package_compiler/inputs
import ./package_loader/gleam_file

type ModuleLoader* = object
  io*: FileSystem
  warnings*: WarningEmitter
  mode*: Mode
  target*: Target
  codegen*: CodegenRequired
  packageName*: string
  artefactDirectory*: string
  origin*: Origin
  incompleteModules*: HashSet[string]

proc readSource*(io: FileSystem, target: Target, origin: Origin, path, name,
                 packageName: string, mtime: Time, emitter: WarningEmitter): UncompiledModule =
  ## `read_source`: reads and parses the source of a module.
  let code = withFileIo(io.read(path))

  var parserWarnings: ParserWarnings
  var parsed = parseModule(code, parserWarnings)
  if not parsed.isOk:
    raise compileFailure(Error(kind: ekParse,
      vParse: ErrorParse(path: path, src: code, error: parsed.error)))
  # Upstream `parse_module` emits these with the path and the source.
  for w in parserWarnings.deprecatedSyntax:
    emitter.emit Warning(kind: wkDeprecatedSyntax,
      vDeprecatedSyntax: WarningDeprecatedSyntax(path: path, src: code, warning: w))
  for detached in parserWarnings.detachedDocComments:
    emitter.emit Warning(kind: wkDetachedDocComment,
      vDetachedDocComment: WarningDetachedDocComment(path: path, src: code, location: detached))

  var ast = move parsed.value.module
  let extra = move parsed.value.extra
  let dependencies = ast.dependencies(target)

  ast.name = name
  UncompiledModule(
    package: packageName,
    dependencies: dependencies,
    origin: origin,
    extra: extra,
    mtime: mtime,
    path: path,
    name: name,
    code: code,
    ast: move ast,
  )

proc readSource(self: ModuleLoader, path, name: string, mtime: Time): UncompiledModule =
  readSource(self.io, self.target, self.origin, path, name, self.packageName, mtime,
             self.warnings)

proc readCacheMetadata(self: ModuleLoader, sourceFile: GleamFile): Option[CacheMetadata] =
  let metaPath = sourceFile.cacheFiles(self.artefactDirectory).metaPath

  if not self.io.isFile(metaPath):
    return none(CacheMetadata)

  let binary = withFileIo(self.io.readBytes(metaPath))
  try:
    some(fromBinary(binary))
  except BitcodeError:
    raise compileFailure(Error(kind: ekFileIo, vFileIo: FileIoError(
      action: action(fiaParse), kind: fkFile, path: metaPath,
      cause: FileIoCause(kind: ficCacheMetadataFormatIncorrect))))

func cached(self: ModuleLoader, file: GleamFile, meta: CacheMetadata): CachedModule =
  CachedModule(
    dependencies: meta.dependencies,
    sourcePath: file.path,
    origin: self.origin,
    name: file.moduleName,
  )

proc newInput(module: sink UncompiledModule): Input =
  let boxed = new UncompiledModule
  boxed[] = move module
  Input(kind: inNew, vNew: boxed)

proc load*(self: ModuleLoader, file: GleamFile): Input =
  let name = file.moduleName
  let sourceMtime = withFileIo(self.io.modificationTime(file.path))

  let metaOption = self.readCacheMetadata(file)
  if metaOption.isNone:
    return newInput(self.readSource(file.path, name, sourceMtime))
  let meta = metaOption.get

  # The cache currently does not contain enough data to perform codegen,
  # so if codegen is required in this compiler run then we must check
  # that codegen has already been performed before using a cache.
  if self.codegen.isRequired and not meta.codegenPerformed:
    return newInput(self.readSource(file.path, name, sourceMtime))

  # If the timestamp of the source is newer than the cache entry and
  # the hash of the source differs from the one in the cache entry,
  # then we need to recompile.
  if meta.mtime < sourceMtime:
    let sourceModule = self.readSource(file.path, name, sourceMtime)
    if meta.fingerprint != newSourceFingerprint(sourceModule.code):
      return newInput(sourceModule)
    elif self.mode == mdLsp and name in self.incompleteModules:
      # Since the lsp can have valid but incorrect intermediate code states between
      # successful compilations, we need to invalidate the cache even if the fingerprint matches
      return newInput(sourceModule)

  Input(kind: inCached, vCached: self.cached(file, meta))
