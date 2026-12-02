## The port's JavaScript code generator against upstream's, on upstream's typed
## modules (the JavaScript oracle, tests/differential/javascript).
##
##   nim r tools/jsgencheck.nim read ORACLE      read every typed module back,
##                                               and check it prints the same
##   nim r tools/jsgencheck.nim gen CASES ORACLE [NAME]
##                                               generate the JavaScript of
##                                               every typed module and compare
##                                               it with upstream's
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

proc generateJs*(c: JsCase, source: string): string =
  ## Reads the typed module of an oracle case, and generates its JavaScript
  ## with the port, configured as the oracle configures upstream's.
  let config = ModuleConfig(module: typedModule(readInput(c)),
    lineNumbers: initLineNumbers(source), src: "", typescript: tsNone, sourceMap: false,
    stdlibPackage: spPresent, path: "src/module.gleam", projectRoot: "project/root")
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
  else:
    quit "usage: jsgencheck read ORACLE | gen CASES ORACLE [NAME] | ts ORACLE [NAME]", 1
