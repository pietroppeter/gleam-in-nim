## playground: compile a program against a precompiled gleam_stdlib, on either backend.
##
## Upstream's compiler in the browser (`src/gleam_in_nim/wasm.nim`) compiles
## every module it is given, so a program that uses the standard library is
## given the library's sources too, and types them all each time. On Nim's
## JavaScript backend that takes about a minute for gleam_stdlib (the post
## *The compiler in the browser* says why). The playground does what
## `gleam build` does for a dependency instead: gleam_stdlib is compiled once,
## ahead of time, with the C backend (`compileLibrary`), and its module
## interfaces (the `.cache` files) and its JavaScript go to the page. In the
## browser, `newPlayground` decodes the interfaces, and `compile` types only
## the program's own modules against them, as `gleam compile-package --lib`
## does.
##
## Not a port of anything upstream: a tool of this repository.

import std/[algorithm, base64, json, options, sets, strutils, tables]
import ../src/gleam_in_nim/[analyse, build, config, error, io, metadata, paths, uid, warning]
import ../src/gleam_in_nim/build/[package_compiler, package_loader, telemetry]
import ../src/gleam_in_nim/io/memory
import ../src/gleam_in_nim/hexpm/version
import ../src/gleam_in_nim/requirement
import ../src/gleam_in_nim/typ/module_interface

type
  Library* = object
    ## A package compiled ahead of time: its name, the `.cache` file of each
    ## module, and every file its JavaScript build writes (`.mjs`), by path
    ## under the package's output directory.
    name*: string
    caches*: seq[(string, seq[byte])]
    javascript*: seq[(string, string)]

  Playground* = ref object
    library: Library
    interfaces: Table[string, ModuleInterface]
    ids: UniqueIdGenerator

  Compiled* = object
    ok*: bool
    error*: string             ## the error, as `gleam` prints it, when not `ok`
    warnings*: seq[string]     ## as `gleam` prints them, in the order emitted
    modules*: seq[(string, string)] ## each module's Erlang or JavaScript

proc codegenFor(target: Target, prelude: string): TargetCodegenConfiguration =
  case target
  of tgErlang:
    TargetCodegenConfiguration(kind: tcErlang,
      appFile: none(ErlangAppCodegenConfiguration), output: eoTextual)
  of tgJavaScript:
    TargetCodegenConfiguration(kind: tcJavaScript, emitTypescriptDefinitions: false,
      emitSourceMaps: false, preludeLocation: prelude)

proc outcomeError(outcome: Outcome[package_compiler.Compiled, Error]): Option[string] =
  case outcome.kind
  of ocOk: none(string)
  of ocPartialFailure: some(outcome.errors.prettyString)
  of ocTotalFailure: some(outcome.vTotalFailure.prettyString)

proc compileLibrary*(name: string, sources: openArray[(string, string)]): Library =
  ## Compiles a package that depends on nothing (gleam_stdlib) to JavaScript,
  ## with its module interfaces. `sources` are the files of its `src`, by
  ## path under `src`: `.gleam` modules and the `.mjs` files they call.
  result.name = name
  let fs = newInMemoryFileSystem()
  for (path, code) in sources: fs.write("/src/" & path, code)
  var config = defaultPackageConfig()
  config.name = name
  config.target = tgJavaScript
  var compiler = newPackageCompiler(config, mdProd, "/", "/build", "/lib",
    codegenFor(tgJavaScript, "../prelude.mjs"), newUniqueIdGenerator(), fs)
  compiler.writeMetadata = true
  let outcome = compiler.compile(nullWarningEmitter(), newTable[string, ModuleInterface](),
    newTable[string, DefinedModuleOrigin](), newStaleTracker(), new HashSet[string],
    nullTelemetry())
  let failed = outcomeError(outcome)
  if failed.isSome: raise newException(ValueError, "the library does not compile:\n" & failed.get)
  let artefacts = "/build/" & ArtefactDirectoryName & "/"
  for path in fs.files.sorted:
    if path.startsWith(artefacts) and path.endsWith(".cache"):
      result.caches.add (path[artefacts.len .. ^1], fs.readBytes(path))
    elif path.endsWith(".mjs") and path.startsWith("/build/") and
        not path.startsWith(artefacts):
      result.javascript.add (path["/build/".len .. ^1], fs.read(path))

proc toJson*(library: Library): JsonNode =
  ## The library as the page carries it: `.cache` bytes in base64.
  result = %*{"name": library.name, "caches": [], "javascript": []}
  for (file, bytes) in library.caches:
    result["caches"].add %*[file, encode(bytes)]
  for (path, code) in library.javascript:
    result["javascript"].add %*[path, code]

proc parseLibrary*(text: string): Library =
  let j = parseJson(text)
  result.name = j["name"].getStr
  for c in j["caches"]:
    let raw = decode(c[1].getStr)
    var bytes = newSeq[byte](raw.len)
    for i in 0 ..< raw.len: bytes[i] = byte(raw[i])
    result.caches.add (c[0].getStr, bytes)
  for f in j["javascript"]:
    result.javascript.add (f[0].getStr, f[1].getStr)

proc newPlayground*(library: Library): Playground =
  ## Decodes the library's interfaces, once.
  result = Playground(library: library, ids: newUniqueIdGenerator())
  for (file, bytes) in library.caches:
    let decoded = metadata.decode(bytes, result.ids)
    if decoded.isNone: raise newException(ValueError, "not an interface: " & file)
    result.interfaces[decoded.get.name] = decoded.get

proc compile*(self: Playground, modules: openArray[(string, string)],
              target: Target): Compiled =
  ## Compiles the program's modules (name and source) as a package named
  ## `playground` whose dependency is the library, the way `gleam build`
  ## compiles a root package.
  let fs = newInMemoryFileSystem()
  for (name, code) in modules: fs.write("/src/" & name & ".gleam", code)
  var config = defaultPackageConfig()
  config.name = "playground"
  config.version = Version.new(1, 0, 0)
  config.target = target
  # The library is a direct dependency, as in a project's gleam.toml.
  config.dependencies[self.library.name] = Requirement.hex(">= 0.0.0").get
  let (emitter, warnings) = vectorWarningEmitter()
  var compiler = newPackageCompiler(config, mdDev, "/", "/build", "/lib",
    codegenFor(target, "../prelude.mjs"), self.ids, fs)
  compiler.writeMetadata = false
  compiler.targetSupport = tsEnforced
  let existing = newTable[string, ModuleInterface](self.interfaces.len)
  for name, i in self.interfaces: existing[name] = i
  let outcome = compiler.compile(emitter, existing, newTable[string, DefinedModuleOrigin](),
    newStaleTracker(), new HashSet[string], nullTelemetry())
  let failed = outcomeError(outcome)
  result.ok = failed.isNone
  if failed.isSome: result.error = failed.get
  for w in warnings.take: result.warnings.add w.toPrettyString
  for (name, _) in modules:
    let path =
      if target == tgErlang:
        "/build/" & ArtefactDirectoryName & "/" & name.replace('/', '@') & ".erl"
      else: "/build/" & name & ".mjs"
    if fs.exists(path): result.modules.add (name, fs.read(path))

when isMainModule and not defined(js):
  import std/os

  proc sourcesOf(src: string, extensions: openArray[string]): seq[(string, string)] =
    for path in walkDirRec(src, relative = true):
      for e in extensions:
        if path.endsWith(e): result.add (path.replace('\\', '/'), readFile(src / path))
    result.sort

  ##   nim r -d:release tools/playground.nim library SRC OUT.json
  ##       gleam_stdlib's `src` compiled ahead of time, as the page carries it
  ##   nim r -d:release tools/playground.nim modules SRC OUT.json
  ##       the `.gleam` modules of SRC, `[[name, code], ...]`
  let args = commandLineParams()
  if args.len != 3: quit "usage: playground (library|modules) SRC OUT.json", 2
  case args[0]
  of "library":
    writeFile(args[2], $compileLibrary("gleam_stdlib", sourcesOf(args[1], [".gleam", ".mjs"])).toJson)
  of "modules":
    var j = newJArray()
    for (path, code) in sourcesOf(args[1], [".gleam"]): j.add %*[path[0 ..< ^6], code]
    writeFile(args[2], $j)
  else: quit "usage: playground (library|modules) SRC OUT.json", 2
