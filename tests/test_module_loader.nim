## port-part-of: compiler-core/src/build/module_loader/tests.rs
## (all of it)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2023 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-core/src/build/module_loader/tests.rs.
import std/[sets, times, unittest]
import ../src/gleam_in_nim/[build, src_span, warning]
import ../src/gleam_in_nim/io/memory
import ../src/gleam_in_nim/build/module_loader
import ../src/gleam_in_nim/build/package_compiler/inputs
import ../src/gleam_in_nim/build/package_loader/gleam_file

const testSource1 = "const x = 1"
const testSource2 = "const x = 2"

func isNew(input: Input): bool = input.kind == inNew
func isCached(input: Input): bool = input.kind == inCached

proc writeCache(fs: InMemoryFileSystem, source, path: string, seconds: int64,
                codegenPerformed: bool) =
  let cacheMetadata = CacheMetadata(
    mtime: fromUnix(seconds),
    codegenPerformed: codegenPerformed,
    dependencies: @[],
    fingerprint: newSourceFingerprint(source),
    lineNumbers: initLineNumbers(source),
  )
  fs.writeBytes(path, cacheMetadata.toBinary)

proc writeSrc(fs: InMemoryFileSystem, source, path: string, seconds: int64) =
  fs.write(path, source)
  fs.setModificationTime(path, fromUnix(seconds))

proc makeLoader(warnings: WarningEmitter, packageName: string, fs: InMemoryFileSystem,
                artefact: string, incompleteModules: HashSet[string]): ModuleLoader =
  ModuleLoader(
    warnings: warnings,
    io: fs,
    mode: mdDev,
    target: tgErlang,
    codegen: crNo,
    packageName: packageName,
    artefactDirectory: artefact,
    origin: orSrc,
    incompleteModules: incompleteModules,
  )

template setup() {.dirty.} =
  let name = "package"
  let artefact = "/artefact"
  let fs = newInMemoryFileSystem()
  let warnings = nullWarningEmitter()

suite "module_loader/tests.rs":
  test "no_cache_present":
    setup()
    let loader = makeLoader(warnings, name, fs, artefact, initHashSet[string]())
    fs.write("/src/main.gleam", "const x = 1")
    let file = newGleamFile("/src", "/src/main.gleam")
    check loader.load(file).isNew

  test "cache_present_and_fresh":
    setup()
    let loader = makeLoader(warnings, name, fs, artefact, initHashSet[string]())
    # The mtime of the source is older than that of the cache
    writeSrc(fs, testSource1, "/src/main.gleam", 0)
    writeCache(fs, testSource1, "/artefact/main.cache_meta", 1, false)
    check loader.load(newGleamFile("/src", "/src/main.gleam")).isCached

  test "cache_present_and_stale":
    setup()
    let loader = makeLoader(warnings, name, fs, artefact, initHashSet[string]())
    # The mtime of the source is newer than that of the cache
    writeSrc(fs, testSource2, "/src/main.gleam", 2)
    writeCache(fs, testSource1, "/artefact/main.cache_meta", 1, false)
    check loader.load(newGleamFile("/src", "/src/main.gleam")).isNew

  test "cache_present_and_stale_but_source_is_the_same":
    setup()
    let loader = makeLoader(warnings, name, fs, artefact, initHashSet[string]())
    # The mtime of the source is newer than that of the cache
    writeSrc(fs, testSource1, "/src/main.gleam", 2)
    writeCache(fs, testSource1, "/artefact/main.cache_meta", 1, false)
    check loader.load(newGleamFile("/src", "/src/main.gleam")).isCached

  test "cache_present_and_stale_source_is_the_same_lsp_mode":
    setup()
    var loader = makeLoader(warnings, name, fs, artefact, initHashSet[string]())
    loader.mode = mdLsp
    # The mtime of the source is newer than that of the cache
    writeSrc(fs, testSource1, "/src/main.gleam", 2)
    writeCache(fs, testSource1, "/artefact/main.cache_meta", 1, false)
    check loader.load(newGleamFile("/src", "/src/main.gleam")).isCached

  test "cache_present_and_stale_source_is_the_same_lsp_mode_and_invalidated":
    setup()
    var incompleteModules = initHashSet[string]()
    incompleteModules.incl "main"
    var loader = makeLoader(warnings, name, fs, artefact, incompleteModules)
    loader.mode = mdLsp
    # The mtime of the source is newer than that of the cache
    writeSrc(fs, testSource1, "/src/main.gleam", 2)
    writeCache(fs, testSource1, "/artefact/main.cache_meta", 1, false)
    check loader.load(newGleamFile("/src", "/src/main.gleam")).isNew

  test "cache_present_without_codegen_when_required":
    setup()
    var loader = makeLoader(warnings, name, fs, artefact, initHashSet[string]())
    loader.codegen = crYes
    # The mtime of the cache is newer than that of the source
    writeSrc(fs, testSource1, "/src/main.gleam", 0)
    writeCache(fs, testSource1, "/artefact/main.cache_meta", 1, false)
    check loader.load(newGleamFile("/src", "/src/main.gleam")).isNew

  test "cache_present_with_codegen_when_required":
    setup()
    var loader = makeLoader(warnings, name, fs, artefact, initHashSet[string]())
    loader.codegen = crYes
    # The mtime of the cache is newer than that of the source
    writeSrc(fs, testSource1, "/src/main.gleam", 0)
    writeCache(fs, testSource1, "/artefact/main.cache_meta", 1, true)
    check loader.load(newGleamFile("/src", "/src/main.gleam")).isCached

  test "cache_present_without_codegen_when_not_required":
    setup()
    var loader = makeLoader(warnings, name, fs, artefact, initHashSet[string]())
    loader.codegen = crNo
    # The mtime of the cache is newer than that of the source
    writeSrc(fs, testSource1, "/src/main.gleam", 0)
    writeCache(fs, testSource1, "/artefact/main.cache_meta", 1, false)
    check loader.load(newGleamFile("/src", "/src/main.gleam")).isCached
