## port-of: test-package-compiler/src/lib.rs
## port-status: draft
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2022 The Gleam contributors
#
# The package compiler's test harness (Gleam v1.19.2): `TestHarness` of
# test-package-compiler/src/lib.rs, and `TestCompileOutput::as_overview_text`,
# `to_in_memory_filesystem` and `normalise_diagnostic` of test-helpers-rs,
# translated. The cases are upstream's, copied unchanged to
# tests/data/package_compiler/cases/; the snapshots to
# tests/golden/package_compiler/.
import std/[algorithm, options, os, sets, strutils, tables]
import ../src/gleam_in_nim/[build, error, io, uid, warning]
import ../src/gleam_in_nim/build/[module, package_compiler, package_loader]
import ../src/gleam_in_nim/io/memory
import ../src/gleam_in_nim/javascript
import ../src/gleam_in_nim/typ/module_interface
import ../tools/snapshots

const
  cases* = currentSourcePath().parentDir / "data" / "package_compiler" / "cases"
  golden* = currentSourcePath().parentDir / "golden" / "package_compiler"
  compilerVersion = "1.19.2"

proc snapshot*(name: string): string =
  ## Insta compares without the trailing newlines.
  parseSnap(readFile(golden / "test_package_compiler__tests__" & name & ".snap")).section("").strip(leading = false)

# -- test-helpers-rs ------------------------------------------------------------

proc toInMemoryFilesystem*(root: string): InMemoryFileSystem =
  let fs = newInMemoryFileSystem()
  for path in walkDirRec(root, relative = true):
    let extension = path.splitFile.ext
    # Do not add build files
    if extension in [".lock", ".cache", ".cache_meta", ".abstr"]: continue
    let content = readFile(root / path)
    fs.writeBytes(path, content.toOpenArrayByte(0, content.high))
  fs

proc normaliseDiagnostic*(text: string): string =
  ## There is an extra ^ on Windows in some error messages' code snippets:
  ## upstream squashes every run of `^` into one.
  var i = 0
  while i < text.len:
    if text[i] == '^':
      result.add '^'
      while i < text.len and text[i] == '^': inc i
    else:
      result.add(if text[i] == '\\': '/' else: text[i])
      inc i

proc pathCmp(a, b: string): int =
  ## `Utf8PathBuf`'s order: component by component.
  let x = a.split('/')
  let y = b.split('/')
  for i in 0 ..< min(x.len, y.len):
    let c = cmp(x[i], y[i])
    if c != 0: return c
  cmp(x.len, y.len)

proc normalisePath(path: string): string =
  ## A path under a `cases` directory is shown from the directory of its case.
  if "cases" in path:
    let parts = path.split("cases")
    parts[1 .. ^1].join("").replace('\\', '/').split('/')[1 .. ^1].join("/")
  else:
    path.replace('\\', '/')

proc asOverviewText*(files: Table[string, Content], warnings: seq[Warning]): string =
  var paths: seq[string]
  for path in files.keys: paths.add path
  paths.sort(pathCmp)
  for path in paths:
    let content = files[path]
    result.add "//// " & normalisePath(path) & "\n"
    if path.endsWith(".cache"):
      result.add "<.cache binary>"
    elif content.kind == ckText and content.vText == PRELUDE:
      result.add "<javascript prelude>"
    elif content.kind == ckText and content.vText == PRELUDE_TS_DEF:
      result.add "<typescript prelude>"
    elif content.kind == ckBinary:
      result.add "<" & $content.vBinary.len & " byte binary>"
    elif path.endsWith("@@main.erl"):
      result.add "<erlang entrypoint>"
    else:
      # Upstream also rewrites `-file(...)` and `-define(FILEPATH, ...)` paths
      # with Windows separators; there are none here.
      result.add content.vText.replace(compilerVersion, "<gleam compiler version string>")
    result.add "\n\n"
  var pretty: seq[string]
  for warning in warnings: pretty.add warning.toPrettyString
  pretty.sort()
  for warning in pretty:
    result.add "//// Warning\n" & normaliseDiagnostic(warning) & "\n\n"

# -- test-package-compiler/src/lib.rs -------------------------------------------

type
  TestHarness* = object
    fileSystem: InMemoryFileSystem
    initialFiles: seq[string]
    warnings: VectorWarningEmitterIO
    ids: UniqueIdGenerator

  CompileResult* = object
    isOk*: bool
    error*: string

  Compilation* = object
    package*: string
    target*: Option[Target]
    noDev*: bool
    otpAppOverrides*: Table[string, string]

proc newTestHarness*(): TestHarness =
  let fs = toInMemoryFilesystem(cases)
  TestHarness(initialFiles: fs.files, fileSystem: fs,
              warnings: newVectorWarningEmitterIO(), ids: newUniqueIdGenerator())

proc forPackage*(package: string): Compilation = Compilation(package: package)

proc compile*(self: var TestHarness, arguments: Compilation): CompileResult =
  let root = arguments.package
  let toml = self.fileSystem.read(io.joinPath(root, "gleam.toml"))
  let parsed = parsePackageConfig(toml)
  doAssert parsed.isOk
  let config = parsed.value
  let mode = if arguments.noDev: mdProd else: mdDev
  let target =
    case arguments.target.get(config.target)
    of tgErlang:
      TargetCodegenConfiguration(kind: tcErlang,
        appFile: some(ErlangAppCodegenConfiguration(
          includeDevDeps: mode.includesDevDependencies,
          packageNameOverrides: arguments.otpAppOverrides)),
        output: eoBinary)
    of tgJavaScript:
      TargetCodegenConfiguration(kind: tcJavaScript,
        emitTypescriptDefinitions: config.javascript.typescriptDeclarations,
        emitSourceMaps: config.javascript.sourceMaps,
        preludeLocation: "../prelude.mjs")
  let modules = newTable[string, ModuleInterface]()
  let warningEmitter = newWarningEmitter(self.warnings)
  var compiler = newPackageCompiler(config, mode, root, root, "", target, self.ids,
                                    self.fileSystem)
  compiler.writeEntrypoint = false
  compiler.writeMetadata = true
  compiler.copyNativeFiles = false
  let incomplete = new HashSet[string]
  let outcome = compiler.compile(warningEmitter, modules,
    newTable[string, DefinedModuleOrigin](), newStaleTracker(), incomplete,
    nullTelemetry())
  case outcome.kind
  of ocOk: CompileResult(isOk: true)
  of ocPartialFailure:
    CompileResult(isOk: false, error: normaliseDiagnostic(outcome.errors.prettyString))
  of ocTotalFailure:
    CompileResult(isOk: false, error: normaliseDiagnostic(outcome.vTotalFailure.prettyString))

proc intoSnapshot*(self: TestHarness): string =
  for path in self.initialFiles:
    if self.fileSystem.isFile(path):
      self.fileSystem.deleteFile(path)
  asOverviewText(self.fileSystem.intoContents, self.warnings.take)

proc runPackageCompiler*(package: string): string =
  var harness = newTestHarness()
  let result = harness.compile(forPackage(package))
  if result.isOk: harness.intoSnapshot else: result.error

