## port-part-of: compiler-core/src/build/package_loader/tests.rs
## (all of it)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-core/src/build/package_loader/tests.rs.
import std/[algorithm, sets, tables, times, unittest]
import ../src/gleam_in_nim/[build, error, metadata, paths, src_span, uid, warning]
import ../src/gleam_in_nim/hexpm/version
import ../src/gleam_in_nim/io/memory
import ../src/gleam_in_nim/typ/module_interface
import ../src/gleam_in_nim/build/package_loader
import ../src/gleam_in_nim/build/package_compiler/inputs

type LoaderTestOutput = object
  toCompile: seq[string]
  cached: seq[string]
  warnings: seq[Warning]

const testSource1 = "const x = 1"
const testSource2 = "const x = 2"

proc writeSrc(fs: InMemoryFileSystem, path: string, seconds: int64, src: string) =
  fs.write(path, src)
  fs.setModificationTime(path, fromUnix(seconds))

proc writeCache(fs: InMemoryFileSystem, name: string, seconds: int64,
                deps: seq[(string, SrcSpan)], src: string) =
  let lineNumbers = initLineNumbers(src)
  let cacheMetadata = CacheMetadata(
    mtime: fromUnix(seconds),
    codegenPerformed: true,
    dependencies: deps,
    fingerprint: newSourceFingerprint(src),
    lineNumbers: lineNumbers,
  )

  var artefactName = name
  for c in artefactName.mitems:
    if c == '/': c = '@'
  fs.writeBytes("/artefact/" & artefactName & ".cache_meta", cacheMetadata.toBinary)

  let cache = ModuleInterface(
    name: name,
    origin: orSrc,
    package: "my_package",
    lineNumbers: lineNumbers,
    isInternal: false,
    srcPath: "/src/" & name & ".gleam",
    minimumRequiredVersion: Version.new(0, 1, 0),
    containsEcho: false,
  )
  fs.writeBytes("/artefact/" & artefactName & ".cache", metadata.encode(cache))

proc runLoaderWithMode(fs: InMemoryFileSystem, root, artefact: string,
                       mode: Mode): LoaderTestOutput =
  let defined = newTable[string, DefinedModuleOrigin]()
  let ids = newUniqueIdGenerator()
  let (emitter, warnings) = vectorWarningEmitter()

  let loader = PackageLoader(
    io: fs,
    ids: ids,
    mode: mode,
    paths: newProjectPaths(root),
    warnings: emitter,
    codegen: crYes,
    artefactDirectory: artefact,
    packageName: "my_package",
    target: tgJavaScript,
    staleModules: newStaleTracker(),
    alreadyDefinedModules: defined,
    incompleteModules: initHashSet[string](),
    cachedWarnings: cwIgnore,
  )
  let loaded = loader.run()

  for m in loaded.toCompile: result.toCompile.add m.name
  for m in loaded.cached: result.cached.add m.name
  result.warnings = warnings.take()

proc runLoader(fs: InMemoryFileSystem, root, artefact: string): LoaderTestOutput =
  runLoaderWithMode(fs, root, artefact, mdDev)

template setup() {.dirty.} =
  let fs = newInMemoryFileSystem()
  let root = "/"
  let artefact = "/artefact"

suite "package_loader/tests.rs":
  test "no_modules":
    setup()
    let loaded = runLoader(fs, root, artefact)
    check loaded.toCompile.len == 0
    check loaded.cached.len == 0

  test "one_src_module":
    setup()
    writeSrc(fs, "/src/main.gleam", 0, "const x = 1")
    let loaded = runLoader(fs, root, artefact)
    check loaded.toCompile == @["main"]
    check loaded.cached.len == 0

  test "all_folders_are_compiled_in_dev_mode":
    setup()
    writeSrc(fs, "/src/one.gleam", 0, "const x = 1")
    writeSrc(fs, "/test/two.gleam", 0, "const x = 1")
    writeSrc(fs, "/dev/three.gleam", 0, "const x = 1")
    var loaded = runLoaderWithMode(fs, root, artefact, mdDev)
    loaded.toCompile.sort()
    check loaded.toCompile == @["one", "three", "two"]
    check loaded.cached.len == 0

  test "only_src_modules_are_compiled_in_prod_mode":
    setup()
    writeSrc(fs, "/src/one.gleam", 0, "const x = 1")
    writeSrc(fs, "/test/two.gleam", 0, "const x = 1")
    writeSrc(fs, "/dev/three.gleam", 0, "const x = 1")
    let loaded = runLoaderWithMode(fs, root, artefact, mdProd)
    check loaded.toCompile == @["one"]
    check loaded.cached.len == 0

  test "importing":
    setup()
    writeSrc(fs, "/src/three.gleam", 0, "import two")
    writeSrc(fs, "/src/one.gleam", 0, "")
    writeSrc(fs, "/src/two.gleam", 0, "import one")
    let loaded = runLoader(fs, root, artefact)
    check loaded.toCompile == @["one", "two", "three"]
    check loaded.cached.len == 0

  test "reading_cache":
    setup()
    writeSrc(fs, "/src/one.gleam", 0, testSource1)
    writeCache(fs, "one", 0, @[], testSource1)
    let loaded = runLoader(fs, root, artefact)
    check loaded.toCompile.len == 0
    check loaded.cached == @["one"]

  test "module_is_stale_if_cache_older":
    setup()
    writeSrc(fs, "/src/one.gleam", 1, testSource2)
    writeCache(fs, "one", 0, @[], testSource1)
    let loaded = runLoader(fs, root, artefact)
    check loaded.toCompile == @["one"]
    check loaded.cached.len == 0

  test "module_is_stale_if_deps_are_stale":
    setup()
    # Cache is stale
    writeSrc(fs, "/src/one.gleam", 1, testSource2)
    writeCache(fs, "one", 0, @[], testSource1)

    # Cache is fresh but dep is stale
    writeSrc(fs, "/src/two.gleam", 1, "import one")
    writeCache(fs, "two", 2, @[("one", SrcSpan(start: 0, stop: 0))], "import one")

    # Cache is fresh
    writeSrc(fs, "/src/three.gleam", 1, testSource1)
    writeCache(fs, "three", 2, @[], testSource1)

    let loaded = runLoader(fs, root, artefact)
    check loaded.toCompile == @["one", "two"]
    check loaded.cached == @["three"]

  test "module_is_stale_if_deps_removed":
    setup()
    # Source is removed, cache is present
    writeCache(fs, "nested/one", 0, @[], testSource1)

    # Cache is fresh but dep is removed
    writeSrc(fs, "/src/two.gleam", 1, "import one")
    writeCache(fs, "two", 2, @[("nested/one", SrcSpan(start: 0, stop: 0))],
               "import nested/one")

    let loaded = runLoader(fs, root, artefact)
    check loaded.toCompile == @["two"]

  test "module_continues_to_be_stale_if_deps_get_updated":
    setup()
    # Cache is stale
    writeSrc(fs, "/src/one.gleam", 1, testSource2)
    writeCache(fs, "one", 0, @[], testSource1)

    # Cache is fresh but dep is stale
    writeSrc(fs, "/src/two.gleam", 1, "import one")
    writeCache(fs, "two", 2, @[("one", SrcSpan(start: 0, stop: 0))], "import one")

    # Cache is fresh
    writeSrc(fs, "/src/three.gleam", 1, testSource1)
    writeCache(fs, "three", 2, @[], testSource1)

    discard runLoader(fs, root, artefact)

    # update the dependency
    writeCache(fs, "one", 3, @[], testSource2)
    let loaded2 = runLoader(fs, root, artefact)

    check loaded2.toCompile == @["two"]
    check loaded2.cached == @["one", "three"]

  for (name, path) in [
      ("invalid_module_name", "/src/One.gleam"),
      ("invalid_nested_module_name", "/src/1/one.gleam"),
      ("invalid_module_name_in_test", "/test/One.gleam"),
      ("invalid_nested_module_name_in_test", "/test/1/one.gleam"),
      ("invalid_module_name_in_dev", "/dev/One.gleam"),
      ("invalid_nested_module_name_in_dev", "/dev/1/one.gleam")]:
    test name:
      setup()
      # Cache is stale
      writeSrc(fs, path, 1, testSource2)
      let loaded = runLoader(fs, root, artefact)
      check loaded.toCompile.len == 0
      check loaded.cached.len == 0
      check loaded.warnings.len == 1
      check loaded.warnings[0].kind == wkInvalidSource
      check loaded.warnings[0].vInvalidSource.path == path

  test "cache_files_are_removed_when_source_removed":
    setup()
    # Source is removed, cache is present
    writeCache(fs, "nested/one", 0, @[], testSource1)
    discard runLoader(fs, root, artefact)
    check fs.files().len == 0
