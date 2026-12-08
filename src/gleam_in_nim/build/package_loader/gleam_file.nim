## port-part-of: compiler-core/src/build/package_loader.rs
## (what the module loader shares with it: `CodegenRequired`, `GleamFile`, `CacheFiles`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2022 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-core/src/build/package_loader.rs.

## The files of a module: its source (`GleamFile`, with the module name the
## path gives) and its two cache files (`CacheFiles`). A leaf module (decision
## 0014): upstream package_loader.rs and module_loader.rs use each other.

import std/[options, strutils]
import ../../[error, io, warning]

type
  CodegenRequired* = enum
    crYes
    crNo

  GleamFile* = object
    ## A Gleam source file (`.gleam`) and the module name deduced from it
    path*: string
    moduleName*: string

  CacheFiles* = object
    ## The collection of cache files paths related to a module.
    ## These files are not guaranteed to exist.
    cachePath*: string
    metaPath*: string

template withFileIo*(body: untyped): untyped =
  ## Upstream's `?` on a file operation: the `FileIoFailure` of the file
  ## system becomes the crate error `Error::FileIo`.
  try:
    body
  except FileIoFailure as e:
    raise compileFailure(Error(kind: ekFileIo, vFileIo: e.error))

func isRequired*(self: CodegenRequired): bool = self == crYes

func setExtensionEmpty(path: string): string =
  ## `Utf8PathBuf::set_extension("")`: drops the last extension of the file
  ## name, if it has one.
  let stem = path.fileStem
  let name = path.fileName
  if name.isNone or stem.isNone or stem.get == name.get: return path
  path[0 ..< path.len - name.get.len] & stem.get

func moduleName(path, dir: string): string =
  # /path/to/project/_build/default/lib/the_package/src/my/module.gleam

  # my/module.gleam
  let modulePath = path.stripPrefix(dir)
  doAssert modulePath.isSome, "Stripping package prefix from module path"

  # my/module
  let name = setExtensionEmpty(modulePath.get)

  # normalise windows paths
  name.replace("\\", "/")

func isModuleSegment(s: string): bool =
  ## `[a-z][_a-z0-9]*`
  if s.len == 0 or s[0] notin {'a' .. 'z'}: return false
  for c in s[1 .. ^1]:
    if c notin {'_', 'a' .. 'z', '0' .. '9'}: return false
  true

func isGleamPath*(path, dir: string): bool =
  ## Upstream matches the path relative to `dir` with the regular expression
  ## `^([a-z][_a-z0-9]*(/|\\))*[a-z][_a-z0-9]*\.gleam$`.
  let relative = path.stripPrefix(dir)
  doAssert relative.isSome, "is_gleam_path(): strip_prefix"
  let rel = relative.get
  if not rel.endsWith(".gleam"): return false
  let segments = rel[0 ..< rel.len - ".gleam".len].multiReplace(("\\", "/")).split('/')
  for s in segments:
    if not s.isModuleSegment: return false
  true

func newGleamFile*(dir, path: string): GleamFile =
  GleamFile(moduleName: moduleName(path, dir), path: path)

iterator iterateFilesInDirectory*(io: FileSystem, dir: string): tuple[ok: bool, file: GleamFile, warning: Warning] =
  ## Iterates over Gleam source files (`.gleam`) in a certain directory.
  ## Symlinks are followed.
  ## If the there is a .gleam file with a path that would be an
  ## invalid module name it should not be loaded. For example, if it
  ## has a uppercase letter in it.
  for path in io.filesWithExtension(dir, "gleam"):
    if isGleamPath(path, dir):
      yield (true, newGleamFile(dir, path), Warning(kind: wkInvalidSource))
    else:
      yield (false, GleamFile(), Warning(kind: wkInvalidSource,
        vInvalidSource: WarningInvalidSource(path: path)))

func newCacheFiles*(artefactDirectory, moduleName: string): CacheFiles =
  let fileName = moduleName.replace("/", "@")
  CacheFiles(
    cachePath: artefactDirectory.joinPath(fileName).withExtension("cache"),
    metaPath: artefactDirectory.joinPath(fileName).withExtension("cache_meta"))

func cacheFiles*(self: GleamFile, artefactDirectory: string): CacheFiles =
  newCacheFiles(artefactDirectory, self.moduleName)

proc delete*(self: CacheFiles, io: FileSystem) =
  io.deleteFile(self.cachePath)
  io.deleteFile(self.metaPath)

func cacheModuleName(dir, path: string): string =
  # /path/to/artefact/dir/my@module.cache_meta

  # my@module.cache_meta
  let modulePath = path.stripPrefix(dir)
  doAssert modulePath.isSome, "Stripping package prefix from module path"

  # my@module, then my/module
  setExtensionEmpty(modulePath.get).replace("@", "/")

iterator modulesWithMetaFiles*(io: FileSystem, dir: string): string =
  ## Iterates over `.cache_meta` files in the given directory,
  ## and returns the respective module names.
  ## Symlinks are followed.
  for path in io.filesWithExtension(dir, "cache_meta"):
    yield cacheModuleName(dir, path)
