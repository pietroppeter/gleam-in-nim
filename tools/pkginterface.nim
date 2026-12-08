## pkginterface: the port's `gleam export package-interface`, against the reference's.
##
##   nim r -d:release tools/pkginterface.nim DIR [GOLDEN]
##
## The manifest.toml beside GOLDEN (the one the reference build wrote) says
## where the dependencies are; without GOLDEN, DIR/manifest.toml.
##
## DIR is a Gleam package (its gleam.toml and src/); GOLDEN is the reference's
## interface.json for it (by default the corpus golden of the standard library,
## .corpus-cache/golden/gleam-lang__stdlib/_root/interface.json).
##
## It does what `export::package_interface` (compiler-cli/src/export.rs) does
## for a package: compile its dependencies, then the package, in production mode,
## without code generation (`Codegen::None`), for the target of its gleam.toml,
## through the port's package compiler; attach the doc comments; and print the
## package interface as JSON. Then it compares that with GOLDEN, byte for byte,
## and prints the first differing lines. The dependencies are the Hex packages
## that the reference build (tools/golden.nim) left in DIR/build/packages.
##
## It writes the port's JSON to build/pkginterface/<package name>.json, and
## prints a summary last: `identical` or `different`, modules, bytes.
import std/[algorithm, os, sets, strutils, tables]
import gleam_in_nim/[build, dep_tree, error, manifest, package_interface, uid, warning]
import gleam_in_nim/build/[module, package_compiler, package_loader]
import gleam_in_nim/analyse/inferred
import gleam_in_nim/io/memory
import gleam_in_nim/typ/module_interface

const root = currentSourcePath().parentDir.parentDir

proc loadPackage(fs: InMemoryFileSystem, dir, root: string, dirs: openArray[string]) =
  ## gleam.toml and the Gleam files of `dirs` (src/; test/ and dev/ in a
  ## development build) of the package in `dir`, at `root` in `fs`.
  let toml = readFile(dir / "gleam.toml")
  fs.writeBytes(root / "gleam.toml", toml.toOpenArrayByte(0, toml.high))
  for sub in dirs:
    if not dirExists(dir / sub): continue
    for path in walkDirRec(dir / sub, relative = true):
      let content = readFile(dir / sub / path)
      fs.writeBytes(root / sub / path, content.toOpenArrayByte(0, content.high))

proc compilePackage(dir: string, target: Target, ids: UniqueIdGenerator,
                    modules: TableRef[string, ModuleInterface],
                    warnings: WarningEmitter, mode = mdProd, root = "",
                    isRoot = false): (PackageConfig, Outcome[Compiled, Error]) =
  ## One package, without code generation. `root` is where the build tool
  ## would find it, which is the path its warnings and errors print.
  let fs = newInMemoryFileSystem()
  fs.loadPackage(dir, root, if mode == mdProd: @["src"] else: @["src", "test", "dev"])
  let parsed = parsePackageConfig(readFile(dir / "gleam.toml"))
  doAssert parsed.isOk, "gleam.toml of " & dir
  let config = parsed.value
  let codegen =
    case target
    of tgErlang: TargetCodegenConfiguration(kind: tcErlang, output: eoBinary)
    of tgJavaScript:
      TargetCodegenConfiguration(kind: tcJavaScript, preludeLocation: "../prelude.mjs")
  var compiler = newPackageCompiler(config, mode, root, root / "build", "", codegen, ids, fs)
  compiler.performCodegen = false
  compiler.writeEntrypoint = false
  compiler.writeMetadata = false
  compiler.copyNativeFiles = false
  if isRoot:
    # `compile_gleam_package` for the root package of `gleam build`
    compiler.targetSupport = tsEnforced
    compiler.cachedWarnings = cwUse
  let outcome = compiler.compile(warnings, modules,
    newTable[string, DefinedModuleOrigin](), newStaleTracker(), new HashSet[string],
    nullTelemetry())
  (config, outcome)

proc errorText(outcome: Outcome[Compiled, Error]): string =
  case outcome.kind
  of ocOk: ""
  of ocPartialFailure: outcome.errors.prettyString
  of ocTotalFailure: outcome.vTotalFailure.prettyString

proc exportPackageInterface*(dir: string, manifestPath = ""): (string, seq[string], seq[Warning]) =
  ## The JSON, the errors (pretty printed) if a package does not compile, and
  ## the warnings of the root package. The dependencies are compiled first,
  ## each after its own dependencies, as the build tool does. The manifest
  ## (MANIFEST, or DIR/manifest.toml) says where each one is: a path
  ## dependency at its path from DIR, any other in DIR/build/packages, where
  ## the reference build left it. A package that Gleam does not build (its
  ## `build_tools` lack "gleam": rebar3, mix) has no Gleam modules to type.
  var sources: Table[string, ManifestPackage]
  let manifestFile = if manifestPath.len > 0: manifestPath else: dir / "manifest.toml"
  if fileExists(manifestFile):
    let manifest = parseManifest(readFile(manifestFile))
    doAssert manifest.isOk, "manifest.toml of " & dir
    for package in manifest.value.packages: sources[package.name] = package
  let parsed = parsePackageConfig(readFile(dir / "gleam.toml"))
  doAssert parsed.isOk, "gleam.toml"
  let target = parsed.value.target
  let ids = newUniqueIdGenerator()
  let modules = newTable[string, ModuleInterface]()
  var done: HashSet[string]
  var errors: seq[string]

  proc compileDependencies(config: PackageConfig) =
    for name in config.dependencies.keys:
      if name in done: continue
      done.incl name
      var depDir = dir / "build" / "packages" / name
      if name in sources:
        let source = sources[name]
        if "gleam" notin source.buildTools: continue
        if source.source.kind == mpsLocal:
          depDir = normalizedPath(dir / source.source.vLocal.path)
      let depConfig = parsePackageConfig(readFile(depDir / "gleam.toml"))
      doAssert depConfig.isOk, "gleam.toml of " & name
      compileDependencies(depConfig.value)
      let (_, outcome) = compilePackage(depDir, target, ids, modules, nullWarningEmitter())
      if outcome.kind != ocOk:
        errors.add name & ": " & outcome.errorText

  compileDependencies(parsed.value)
  if errors.len > 0:
    return ("", errors, @[])
  let warnings = newVectorWarningEmitterIO()
  let (config, outcome) = compilePackage(dir, target, ids, modules,
                                         newWarningEmitter(warnings), isRoot = true)
  if outcome.kind != ocOk:
    return ("", @[outcome.errorText], warnings.take)
  let compiled = outcome.vOk
  # `built.root_package.attach_doc_and_module_comments()`: the package
  # compiler has already attached them to each module it analysed.
  let packageInterface = fromPackage(config, compiled.modules, compiled.cachedModuleNames,
                                     modules[])
  (packageInterface.toPrettyJson, @[], warnings.take)

proc normalise(text, dir: string): string =
  ## What tools/golden.nim keeps of `gleam build`'s output: the package's own
  ## folder removed from paths, and no progress lines.
  for raw in text.replace(dir & "/", "").replace(dir, ".").splitLines:
    let line = raw.strip(leading = false)
    let t = line.strip
    if t.startsWith("Compiled in") or t.startsWith("Downloading packages") or
        t.startsWith("Downloaded ") or t.startsWith("Resolving versions") or
        t.startsWith("Compiling ") or t.startsWith("Added ") or t.startsWith("Checked in"): continue
    result.add line & "\n"
  result = result.strip & "\n"

proc buildDiagnostics*(dir, manifestPath: string): (string, int) =
  ## What `gleam build --target erlang` prints, without its progress lines:
  ## the warnings of every package, in the order the build compiles them (the
  ## dependencies as `order_packages` sorts the manifest, in production mode;
  ## then the package itself in development mode, with its tests), and the
  ## error that stops the build, if one does. Also the number of warnings.
  let dir = absolutePath(dir)
  let manifest = parseManifest(readFile(manifestPath))
  doAssert manifest.isOk, "manifest.toml of " & dir
  var packages = manifest.value.packages
  packages.sort(proc (a, b: ManifestPackage): int = cmp(a.name, b.name))
  var inputs: seq[(string, seq[string])]
  var byName: Table[string, ManifestPackage]
  for package in packages:
    inputs.add (package.name, package.requirements)
    byName[package.name] = package
  let ids = newUniqueIdGenerator()
  let modules = newTable[string, ModuleInterface]()
  let sink = newVectorWarningEmitterIO()
  let warnings = newWarningEmitter(sink)
  var output = ""
  var count = 0
  proc flush() =
    for warning in sink.take:
      output.add warning.toPrettyString
      inc count
  for name in toposortDeps(inputs):
    let package = byName[name]
    if "gleam" notin package.buildTools: continue
    let depDir =
      if package.source.kind == mpsLocal: normalizedPath(dir / package.source.vLocal.path)
      else: dir / "build" / "packages" / name
    let (_, outcome) = compilePackage(depDir, tgErlang, ids, modules, warnings,
                                      root = depDir)
    flush()
    if outcome.kind != ocOk:
      return (normalise(output & outcome.errorText, dir), count)
  let (_, outcome) = compilePackage(dir, tgErlang, ids, modules, warnings,
                                    mode = mdDev, root = dir, isRoot = true)
  flush()
  if outcome.kind != ocOk:
    output.add outcome.errorText
  (normalise(output, dir), count)

proc showDifference(got, want: string) =
  let got = got.splitLines
  let want = want.splitLines
  var shown = 0
  for i in 0 ..< max(got.len, want.len):
    let a = if i < got.len: got[i] else: "<end>"
    let b = if i < want.len: want[i] else: "<end>"
    if a != b:
      echo "ERROR line ", i + 1, ": port ", a.strip, " | reference ", b.strip
      inc shown
      if shown == 20: break

const beforeCompiling = ["Hex API failure", "Incompatible locked version",
  "Dependency resolution failed", "File IO failure"]
  ## Errors of `gleam build` that come before the compiler runs: downloading
  ## and resolving dependencies, reading gleam.toml. Not this tool's to check.

proc checkBuild(dir, golden: string) =
  let manifest = golden.parentDir / "manifest.toml"
  let expected = readFile(golden)
  if expected.startsWith("error: "):
    let title = expected.splitLines[0]["error: ".len .. ^1]
    if title in beforeCompiling:
      echo "skipped: the reference stopped before compiling (", title, ")"
      return
  if not fileExists(manifest):
    echo "skipped: the reference build stopped before writing a manifest"
    return
  let (text, warnings) = buildDiagnostics(dir, manifest)
  let outDir = root / "build" / "pkginterface"
  createDir outDir
  writeFile(outDir / dir.lastPathPart & ".build.txt", text)
  if text == expected:
    echo "identical: ", warnings, " warnings, ", text.len, " bytes"
  else:
    showDifference(text, expected)
    echo "different: ", warnings, " warnings, ", text.len, " bytes, reference ",
      expected.len, " bytes"
    quit 1

proc main() =
  var args = commandLineParams()
  if args.len > 0 and args[0] == "--build":
    if args.len < 3: quit "usage: pkginterface --build DIR GOLDEN", 2
    checkBuild(args[1], args[2])
    return
  if args.len == 0:
    quit "usage: pkginterface DIR [GOLDEN]", 2
  let dir = args[0]
  let golden =
    if args.len > 1: args[1]
    else: root / ".corpus-cache/golden/gleam-lang__stdlib/_root/interface.json"
  let goldenManifest = golden.parentDir / "manifest.toml"
  let (json, errors, warnings) = exportPackageInterface(dir,
    if args.len > 1 and fileExists(goldenManifest): goldenManifest else: "")
  if errors.len > 0:
    for error in errors: echo "ERROR the package does not compile:\n", error
    quit 1
  let outDir = root / "build" / "pkginterface"
  createDir outDir
  let name = dir.lastPathPart
  writeFile(outDir / name & ".json", json)
  let expected = readFile(golden)
  let modules = json.count("\n    \"") # the keys of "modules", at four spaces
  if json == expected:
    echo "identical: ", modules, " modules, ", warnings.len, " warnings, ", json.len, " bytes"
  else:
    showDifference(json, expected)
    echo "different: ", modules, " modules, ", json.len, " bytes, reference ", expected.len, " bytes"
    quit 1

when isMainModule:
  main()
