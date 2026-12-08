## The port's JavaScript code generator against upstream's, on upstream's typed
## modules (the JavaScript oracle, tests/differential/javascript).
##
##   nim r tools/jsgencheck.nim read ORACLE      read every typed module back,
##                                               and check it prints the same
##   nim r tools/jsgencheck.nim gen CASES ORACLE [NAME]
##                                               generate the JavaScript of
##                                               every typed module and compare
##                                               it with upstream's
##   nim r tools/jsgencheck.nim snap CASES ORACLE the snapshots of upstream's
##                                               JavaScript tests, from the
##                                               same cases
##   nim r tools/jsgencheck.nim ts ORACLE [NAME]  the same for the TypeScript
##                                               declarations
##
## CASES is what `tools/erlcases.nim --js` writes, ORACLE what the oracle
## prints for it. The typed tree is read as for the Erlang generator
## (tools/erlgencheck.nim).
import std/[sets, strutils, tables]
import gleam_in_nim/[ast, exhaustiveness, javascript, rust_debug, src_span, typ]
import gleam_in_nim/typ/module_interface
import debugread, erlgencheck
import ../tests/exhaustiveness_oracle

export erlgencheck.readSources

type GeneratorInput* = object
  ## What the generator reads of a typed module (the driver's struct).
  name*: string
  documentation*: seq[string]
  package*: string
  srcPath*: string
  isInternal*: bool
  accessors*: Table[string, AccessorsMap]
  unusedDefinitionPositions*: seq[uint32]
  definitions*: TypedDefinitions

type JsCase* = object
  name*: string
  ok*: bool
  module*: string
  javascript*: string
  typescript*: string

proc finish(c: var JsCase) =
  ## The oracle writes each text with `writeln!`: one newline more than the
  ## text has.
  for text in [addr c.javascript, addr c.typescript]:
    if text[].endsWith("\n"): text[].setLen(text[].len - 1)

proc readJsOracle*(path: string): seq[JsCase] =
  var current: JsCase
  var section = ""
  var started = false
  for line in lines(path):
    if line.startsWith("== "):
      if started:
        current.finish
        result.add current
      current = JsCase(name: line[3 .. ^1])
      started = true
      section = ""
    elif section == "" and line == "ok":
      current.ok = true
    elif line in ["-- module", "-- javascript", "-- typescript"]:
      section = line[3 .. ^1]
    elif section == "module":
      current.module.add line & "\n"
    elif section == "javascript":
      current.javascript.add line & "\n"
    elif section == "typescript":
      current.typescript.add line & "\n"
  if started:
    current.finish
    result.add current

proc readInput*(c: JsCase): GeneratorInput =
  readDebug[GeneratorInput](normalise(c.module.strip(leading = false)))

proc typedModule*(input: GeneratorInput): Module[ModuleInterface, TypedDefinitions] =
  var positions: HashSet[int]
  for p in input.unusedDefinitionPositions: positions.incl int(p)
  Module[ModuleInterface, TypedDefinitions](
    name: input.name,
    documentation: input.documentation,
    typeInfo: ModuleInterface(package: input.package, srcPath: input.srcPath,
      isInternal: input.isInternal, accessors: input.accessors),
    definitions: input.definitions,
    unusedDefinitionPositions: positions)

proc generateJs*(c: JsCase, source: string, stdlib = spPresent): string =
  ## Reads the typed module of an oracle case, and generates its JavaScript
  ## with the port, configured as the oracle configures upstream's.
  let config = ModuleConfig(module: typedModule(readInput(c)),
    lineNumbers: initLineNumbers(source), src: "", typescript: tsNone, sourceMap: false,
    stdlibPackage: stdlib, path: "src/module.gleam", projectRoot: "project/root")
  module(config)[0]

proc generateTs*(c: JsCase): string =
  ## The TypeScript declarations of an oracle case, made by the port.
  tsDeclaration(typedModule(readInput(c)))

proc firstDifference*(a, b: string): string =
  ## The first line where two texts differ, for a report.
  let la = a.splitLines
  let lb = b.splitLines
  for i in 0 ..< max(la.len, lb.len):
    let x = if i < la.len: la[i] else: "<end>"
    let y = if i < lb.len: lb[i] else: "<end>"
    if x != y:
      return "line " & $(i + 1) & ": upstream " & x.escape & ", port " & y.escape
  ""

when isMainModule:
  import std/os
  import common, snapshots, lexdump
  let args = commandLineParams()
  if args.len == 2 and args[0] == "read":
    var good, bad = 0
    for c in readJsOracle(args[1]):
      if not c.ok: continue
      let text = normalise(c.module.strip(leading = false))
      try:
        let again = normalise(debugRepr(readInput(c)))
        if again == text:
          inc good
        else:
          inc bad
          if bad <= 100: echo "ERROR ", c.name, ": prints differently"
          if bad <= 1:
            createDir("build/javascript")
            writeFile("build/javascript/a.txt", text)
            writeFile("build/javascript/b.txt", again)
      except DebugReadError as e:
        inc bad
        if bad <= 100: echo "ERROR ", c.name, ": ", e.msg
    echo "read: ", good, " typed modules read and printed back identical, ", bad, " not"
  elif args.len in 2 .. 3 and args[0] == "ts":
    var good, bad, crashed = 0
    for c in readJsOracle(args[1]):
      if not c.ok: continue
      if args.len == 3 and c.name != args[2]: continue
      try:
        let ts = generateTs(c)
        if ts == c.typescript:
          inc good
        else:
          inc bad
          if bad <= 60: echo "ERROR ", c.name, ": ", firstDifference(c.typescript, ts)
          if args.len == 3:
            createDir("build/javascript")
            writeFile("build/javascript/upstream.d.mts", c.typescript)
            writeFile("build/javascript/port.d.mts", ts)
      except CatchableError, Defect:
        inc crashed
        if crashed <= 30:
          echo "ERROR ", c.name, ": crashed: ", getCurrentExceptionMsg().splitLines[0]
    echo "ts: ", good, " declaration files identical, ", bad, " different, ", crashed, " crashed"
  elif args.len in 3 .. 4 and args[0] == "gen":
    let sources = readSources(args[1])
    var good, bad, crashed = 0
    for c in readJsOracle(args[2]):
      if not c.ok: continue
      if args.len == 4 and c.name != args[3]: continue
      try:
        let js = generateJs(c, sources[c.name])
        if js == c.javascript:
          inc good
        else:
          inc bad
          if bad <= 60: echo "ERROR ", c.name, ": ", firstDifference(c.javascript, js)
          if args.len == 4:
            createDir("build/javascript")
            writeFile("build/javascript/upstream.mjs", c.javascript)
            writeFile("build/javascript/port.mjs", js)
      except CatchableError, Defect:
        inc crashed
        if crashed <= 30:
          echo "ERROR ", c.name, ": crashed: ", getCurrentExceptionMsg().splitLines[0]
    echo "gen: ", good, " modules identical, ", bad, " different, ", crashed, " crashed"
  elif args.len == 3 and args[0] == "snap":
    # What `assert_js!` and `assert_ts_def!` snapshot: the JavaScript, with
    # the echo helpers replaced by a line (`compile_js` in javascript/tests.rs),
    # or the TypeScript declarations.
    let sources = readSources(args[1])
    var jsByName, tsByName, jsBySource, tsBySource: Table[string, string]
    for c in readJsOracle(args[2]):
      if c.ok:
        let js = generateJs(c, sources[c.name]).replace(ECHO_TEMPLATE,
          "// ...omitted code from `templates/echo.mjs`...")
        let ts = generateTs(c)
        jsByName[c.name] = js
        tsByName[c.name] = ts
        jsBySource[sources[c.name].strip] = js
        tsBySource[sources[c.name].strip] = ts
    var good, bad, missing = 0
    for snap in snaps(refDirFrom(""), "compiler-core/src/javascript"):
      let title =
        if snap.has("COMPILED JAVASCRIPT"): "COMPILED JAVASCRIPT"
        elif snap.has("TYPESCRIPT DEFINITIONS"): "TYPESCRIPT DEFINITIONS"
        else: ""
      # Source maps are tests/test_source_maps.nim's; errors are not ours.
      if title.len == 0 or snap.has("SOURCE MAP"): continue
      var source = snap.section("SOURCE CODE").strip
      # With dependencies, the snapshot lists each module: `-- NAME.gleam`.
      let main = source.find("-- main.gleam\n")
      if source.startsWith("-- ") and main >= 0:
        source = source[main + "-- main.gleam\n".len .. ^1].strip
      # The case of the snapshot: `gleam_core__javascript__tests__FILE__TEST-N.snap`
      # is the case `FILE:TEST#N`.
      var name = snap.path.extractFilename.changeFileExt("").split("__")[3 .. ^1].join(":")
      let dash = name.rfind('-')
      if dash > 0 and name[dash + 1 .. ^1].allCharsInSet(Digits):
        name = name[0 ..< dash] & "#" & name[dash + 1 .. ^1]
      let (byName, bySource) =
        if title == "COMPILED JAVASCRIPT": (jsByName, jsBySource) else: (tsByName, tsBySource)
      let generated =
        if name in byName and sources[name].strip == source: byName[name]
        elif source in bySource: bySource[source]
        else: "\0missing"
      if generated == "\0missing":
        inc missing
        echo "ERROR ", snap.path, ": no case with this source"
        continue
      if generated.strip == snap.section(title).strip:
        inc good
      else:
        inc bad
        if bad <= 20: echo "ERROR ", snap.path, ": different output"
    echo "snap: ", good, " snapshots reproduced, ", bad, " different, ", missing, " without a case"
  elif args.len in 6 .. 7 and args[0] == "golden":
    # Record the cases of at most MAXBYTES (and the NAMES) in DIR/PREFIX.txt and
    # .expected, for tests/test_javascript.nim.
    let maxBytes = parseInt(args[3])
    let also = if args.len == 7: args[6].split(',') else: @[]
    var keep: seq[string]
    var oracleText = ""
    var current: seq[string]
    var name = ""
    proc flush() =
      if name.len > 0:
        let text = current.join("\n") & "\n"
        if "\nok\n" in "\n" & text and (text.len <= maxBytes or name in also):
          keep.add name
          oracleText.add text
      current = @[]
    for line in lines(args[2]):
      if line.startsWith("== "):
        flush()
        name = line[3 .. ^1]
      current.add line
    flush()
    var casesText = ""
    let wanted = keep.toHashSet
    for line in lines(args[1]):
      if line.len > 0 and unescapeBytes(line.split('\t')[0]) in wanted:
        casesText.add line & "\n"
    writeFile(args[4] / args[5] & ".txt", casesText)
    writeFile(args[4] / args[5] & ".expected", oracleText)
    echo "golden: ", keep.len, " cases recorded in ", args[4] / args[5], ".{txt,expected}"
  else:
    quit "usage: jsgencheck read ORACLE | gen CASES ORACLE [NAME] | ts ORACLE [NAME] | " &
      "snap CASES ORACLE | golden CASES ORACLE MAXBYTES DIR PREFIX [NAMES]", 1
