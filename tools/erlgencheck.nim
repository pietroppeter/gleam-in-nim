## The port's Erlang code generator against upstream's, on upstream's typed
## modules (the Erlang oracle, tests/differential/erlang).
##
##   nim r tools/erlgencheck.nim read ORACLE    read every typed module back,
##                                              and check it prints the same
##   nim r tools/erlgencheck.nim gen CASES ORACLE [NAME]
##                                              generate the Erlang of every
##                                              typed module (source, binary
##                                              and record headers), and
##                                              compare it with upstream's
##   nim r tools/erlgencheck.nim snap CASES ORACLE
##                                              generate the Erlang of the
##                                              source of every snapshot of
##                                              `compiler-core/src/erlang`, and
##                                              compare it with the snapshot
##   nim r tools/erlgencheck.nim golden CASES ORACLE MAXBYTES DIR PREFIX [NAMES]
##                                              record the cases whose oracle
##                                              output is at most MAXBYTES (and
##                                              the cases NAMES, separated by
##                                              commas) in
##                                              DIR/PREFIX.txt and .expected,
##                                              for tests/test_erlang.nim
##
## CASES is what tools/erlcases.nim writes, ORACLE what the oracle prints for
## it.
import std/[options, sets, strutils, tables]
import gleam_in_nim/[ast, erlang, exhaustiveness, rust_debug, src_span, typ]
import gleam_in_nim/typ/module_interface
import debugread
import lexdump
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
  abstr*: string
  records*: string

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
    elif line in ["-- module", "-- erlang", "-- abstr", "-- records"]:
      section = line[3 .. ^1]
    elif section == "module":
      current.module.add line & "\n"
    elif section == "erlang":
      current.erlang.add line & "\n"
    elif section == "abstr":
      current.abstr.add line & "\n"
    elif section == "records":
      current.records.add line & "\n"
  if started: result.add current

type Generated* = object
  ## What the port makes of one case, as the oracle prints it.
  erlang*: string
  abstr*: string
  records*: string

proc readSources*(path: string): Table[string, string] =
  ## The sources of a file of cases, by case name.
  for line in lines(path):
    if line.len == 0: continue
    let fields = line.split('\t')
    result[unescapeBytes(fields[0])] = unescapeBytes(fields[1])

proc generate*(c: OracleCase, source: string): Generated =
  ## Reads the typed module of an oracle case, and generates its Erlang with
  ## both builders and its record headers.
  try:
    let input = readDebug[GeneratorInput](normalise(c.module.strip(leading = false)))
    var positions: HashSet[int]
    for p in input.unusedDefinitionPositions: positions.incl int(p)
    let typed = Module[ModuleInterface, TypedDefinitions](
      name: input.name,
      documentation: input.documentation,
      typeInfo: ModuleInterface(isInternal: input.isInternal, srcPath: input.srcPath),
      definitions: input.definitions,
      unusedDefinitionPositions: positions)
    let lineNumbers = initLineNumbers(source)
    result.erlang = erlang.module(ErlangSourceBuilder(), typed, lineNumbers, "/root")
    result.erlang = result.erlang.strip(leading = false)
    let bytes = erlang.module(newErlangBinaryBuilder(some(lineNumbers)), typed,
      lineNumbers, "/root")
    for i, b in bytes:
      if i > 0 and i mod 64 == 0: result.abstr.add "\n"
      result.abstr.add toHex(b, 2).toLowerAscii
    var headers: seq[string]
    for (name, text) in records(typed): headers.add "-- record " & name & "\n" & text
    result.records = headers.join("\n").strip(leading = false)
  except CatchableError, Defect:
    result.erlang = "EXCEPTION " & getCurrentExceptionMsg()

proc differences*(c: OracleCase, generated: Generated): seq[string] =
  ## What the port generates differently from upstream for this case.
  if generated.erlang != c.erlang.strip(leading = false): result.add "Erlang source"
  if generated.abstr != c.abstr.strip(leading = false): result.add "binary output"
  if generated.records != c.records.strip(leading = false): result.add "record headers"

when isMainModule:
  import std/os
  import common, snapshots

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
            writeFile("build/erlang/a.txt", text)
            writeFile("build/erlang/b.txt", again)
      except DebugReadError as e:
        inc bad
        if bad <= 100: echo "ERROR ", c.name, ": ", e.msg
    echo "read: ", good, " typed modules read and printed back identical, ", bad, " not"
  elif args.len in 3 .. 4 and args[0] == "gen":
    let sources = readSources(args[1])
    var good, bad = 0
    for c in readOracle(args[2]):
      if not c.ok: continue
      if args.len == 4 and c.name != args[3]: continue
      let generated = generate(c, sources[c.name])
      let problems = differences(c, generated)
      if problems.len == 0:
        inc good
      else:
        inc bad
        if bad <= 100: echo "ERROR ", c.name, ": different ", problems.join(", ")
        if args.len == 4 or bad == 1:
          createDir("build/erlang")
          writeFile("build/erlang/expected.erl", c.erlang)
          writeFile("build/erlang/actual.erl", generated.erlang & "\n")
          writeFile("build/erlang/expected.abstr.hex", c.abstr)
          writeFile("build/erlang/actual.abstr.hex", generated.abstr & "\n")
          writeFile("build/erlang/expected.hrl", c.records)
          writeFile("build/erlang/actual.hrl", generated.records & "\n")
    echo "gen: ", good, " modules with Erlang, binary output and record headers identical to upstream, ", bad, " not"
  elif args.len == 3 and args[0] == "snap":
    # What `assert_erl!` snapshots: the source output, with the echo helpers
    # replaced by a line (`compile_test_project` in erlang/tests.rs).
    var helpers = ErlangSourceBuilder()
    echoWithHelpers(helpers)
    let echoCode = helpers.intoOutput()
    let sources = readSources(args[1])
    var byName, bySource: Table[string, string]
    for c in readOracle(args[2]):
      if c.ok:
        let erlang = generate(c, sources[c.name]).erlang
        byName[c.name] = erlang
        bySource[sources[c.name].strip] = erlang
    var good, bad, missing = 0
    for snap in snaps(refDirFrom(""), "compiler-core/src/erlang"):
      let plain = not snap.has("SOURCE CODE")
      if not plain and not snap.has("COMPILED ERLANG"): continue
      let source = if plain: "" else: snap.section("SOURCE CODE").strip
      # The case of the snapshot: `gleam_core__erlang__tests__FILE__TEST-N.snap`
      # is the case `FILE:TEST#N` (`tests` for erlang/tests.rs itself).
      var parts = snap.path.extractFilename.changeFileExt("").split("__")[3 .. ^1]
      if parts.len == 1: parts.insert("tests", 0)
      var name = parts.join(":")
      let dash = name.rfind('-')
      if dash > 0 and name[dash + 1 .. ^1].allCharsInSet(Digits):
        name = name[0 ..< dash] & "#" & name[dash + 1 .. ^1]
      # A snapshot without source is a unit test of a function (record
      # headers, the echo helpers: tests/test_erlang.nim), but for one.
      if plain and name notin byName: continue
      let generated =
        if name in byName and (plain or sources[name].strip == source): byName[name]
        elif source in bySource: bySource[source]
        else: ""
      if generated.len == 0:
        inc missing
        echo "ERROR ", snap.path, ": no case with this source"
        continue
      let actual = generated.replace(echoCode.strip(leading = false),
        "\n% ...omitted echo code...").strip
      let expected = if plain: snap.section("") else: snap.section("COMPILED ERLANG")
      if actual == expected.strip:
        inc good
      else:
        inc bad
        if bad <= 20: echo "ERROR ", snap.path, ": different Erlang"
    echo "snap: ", good, " snapshots reproduced, ", bad, " different, ", missing, " without a case"
  elif args.len in 6 .. 7 and args[0] == "golden":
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
    quit "usage: erlgencheck read ORACLE | gen CASES ORACLE [NAME] | snap CASES ORACLE | golden CASES ORACLE MAXBYTES DIR PREFIX [NAMES]", 1
