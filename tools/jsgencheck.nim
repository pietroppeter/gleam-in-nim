## The port's JavaScript code generator against upstream's, on upstream's typed
## modules (the JavaScript oracle, tests/differential/javascript).
##
##   nim r tools/jsgencheck.nim read ORACLE      read every typed module back,
##                                               and check it prints the same
##   nim r tools/jsgencheck.nim gen CASES ORACLE [NAME]
##                                               generate the JavaScript of
##                                               every typed module and compare
##                                               it with upstream's
##
## CASES is what `tools/erlcases.nim --js` writes, ORACLE what the oracle
## prints for it. The typed tree is read as for the Erlang generator
## (tools/erlgencheck.nim).
import std/[sets, strutils, tables]
import gleam_in_nim/[ast, exhaustiveness, rust_debug, src_span, typ]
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

proc readJsOracle*(path: string): seq[JsCase] =
  var current: JsCase
  var section = ""
  var started = false
  for line in lines(path):
    if line.startsWith("== "):
      if started: result.add current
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
  if started: result.add current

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
  else:
    quit "usage: jsgencheck read ORACLE | gen CASES ORACLE [NAME]", 1
