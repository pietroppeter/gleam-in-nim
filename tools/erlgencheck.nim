## The port's Erlang code generator against upstream's, on upstream's typed
## modules (the Erlang oracle, tests/differential/erlang).
##
##   nim r tools/erlgencheck.nim read ORACLE    read every typed module back,
##                                              and check it prints the same
import std/[os, strutils]
import gleam_in_nim/[ast, exhaustiveness, rust_debug, typ]
import debugread
import ../tests/exhaustiveness_oracle

type GeneratorInput* = object
  ## What the generator reads of a typed module (the driver's struct).
  name*: string
  documentation*: seq[string]
  isInternal*: bool
  srcPath*: string
  unusedDefinitionPositions*: seq[uint32]
  definitions*: TypedDefinitions

proc rustReadHook*(d: DValue, x: var IntBits) =
  ## `Ok(BitVec [..])` or `Err(..)`: see `rustDebugHook` in the exhaustiveness oracle.
  if d.kind == dkTuple and d.name == "Ok" and d.items.len == 1 and d.items[0].kind == dkList:
    x = IntBits(ok: true)
    for bit in d.items[0].items:
      x.bits.add bit.name == "1"
  elif d.kind == dkTuple and d.name == "Err" and d.items.len == 1:
    x = IntBits(ok: false)
    fromDebug(d.items[0], x.error)
  else:
    raise newException(DebugReadError, "expected Ok(BitVec [..]) or Err(..)")

type OracleCase* = object
  name*: string
  ok*: bool
  module*: string
  erlang*: string

proc readOracle*(path: string): seq[OracleCase] =
  var current: OracleCase
  var section = ""
  var started = false
  for line in lines(path):
    if line.startsWith("== "):
      if started: result.add current
      current = OracleCase(name: line[3 .. ^1])
      started = true
      section = ""
    elif section == "" and line == "ok":
      current.ok = true
    elif line == "-- module" or line == "-- erlang":
      section = line[3 .. ^1]
    elif section == "module":
      current.module.add line & "\n"
    elif section == "erlang":
      current.erlang.add line & "\n"
  if started: result.add current

when isMainModule:
  let args = commandLineParams()
  if args.len == 2 and args[0] == "read":
    var good, bad = 0
    for c in readOracle(args[1]):
      if not c.ok: continue
      let text = normalise(c.module.strip(leading = false))
      try:
        let input = readDebug[GeneratorInput](text)
        let again = normalise(debugRepr(input))
        if again == text:
          inc good
        else:
          inc bad
          if bad <= 100:
            echo "ERROR ", c.name, ": prints differently"
          if bad <= 1:
            echo "ERROR ", c.name, ": prints differently"
            writeFile("build/erlang/a.txt", text)
            writeFile("build/erlang/b.txt", again)
      except DebugReadError as e:
        inc bad
        if bad <= 100: echo "ERROR ", c.name, ": ", e.msg
    echo "read: ", good, " typed modules read and printed back identical, ", bad, " not"
  else:
    quit "usage: erlgencheck read ORACLE", 1
