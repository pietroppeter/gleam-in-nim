## The port's error and warning messages against upstream's, on the errors
## oracle (tests/differential/errors): every error and warning value
## upstream's type checker tests raise, read back with tools/debugread.nim,
## printed by the port and compared byte for byte with what the reference
## prints for it.
##
##   nim r -d:release tools/errorcheck.nim ORACLE [NAME]
##
## ORACLE is what tests/differential/errors/target/release/errors-driver
## prints (see tools/errorcheck.sh). With NAME, only the cases whose name
## contains it, and the differences shown in full.
import std/[json, re, strutils, tables]
import gleam_in_nim/[error, src_span, warning]
import gleam_in_nim/typ/[error as typerror, printer]
import debugread
import ../tests/exhaustiveness_oracle

proc readNames*(dump: string): Names =
  ## The names an error is printed with, from `Names::oracle_dump`.
  result = initNames()
  for line in dump.splitLines:
    let f = line.split(' ')
    case f[0]
    of "type": result.localTypes[(f[1], f[2])] = f[3]
    of "module":
      result.importedModules[f[1]] = (f[2], SrcSpan(start: parseInt(f[3]), stop: parseInt(f[4])))
    of "variable": result.typeVariables[parseBiggestUInt(f[1]).uint64] = f[2]
    of "value": result.localValueConstructors[(f[1], f[2])] = f[3]
    of "reexport": result.reexportAliases[(f[1], f[2])] = (f[3], f[4])
    of "": discard
    else: raise newException(ValueError, "unknown names line: " & line)

proc printErrors*(case0: JsonNode): string =
  ## What the port prints for the errors of one oracle case.
  let errors = readDebug[seq[typerror.Error]](normalise(case0["errors"].getStr))
  let names = readNames(case0["names"].getStr)
  prettyTypeErrorString(@[FailedModule(path: "/src/one/two.gleam",
    src: case0{"src"}.getStr, errors: errors, names: names)])

proc readWarning*(debug: string): warning.Warning =
  ## A warning as the oracle prints it. The `Names` of a `Todo` warning hold
  ## two `BiMap`s, which Rust prints as maps whose keys and values are
  ## separated by `<>`: they are read as maps.
  readDebug[warning.Warning](normalise(debug.replacef(re"(?m)^(\s*)\) <> ", "$1): ")))

proc printWarning*(debug: string): string =
  ## What the port prints for one warning of an oracle case.
  readWarning(debug).toPrettyString

when isMainModule:
  import std/os

  if paramCount() < 2:
    quit "usage: errorcheck CASES ORACLE [NAME]"
  var sources: Table[string, string]
  for line in lines(paramStr(1)):
    if line.len > 0:
      let c = parseJson(line)
      sources[c["name"].getStr] = c["src"].getStr
  let only = if paramCount() >= 3: paramStr(3) else: ""
  var total, same, failed = 0
  var warnings, sameWarnings = 0
  for line in lines(paramStr(2)):
    if line.len == 0: continue
    let c = parseJson(line)
    let name = c["name"].getStr
    if only.len > 0 and only notin name: continue
    for w in c["warnings"]:
      inc warnings
      var printed = ""
      try:
        printed = printWarning(w[0].getStr)
      except CatchableError as e:
        echo "ERROR ", name, ": a warning: ", e.msg.splitLines[0]
        continue
      if printed == w[1].getStr:
        inc sameWarnings
      else:
        echo "ERROR ", name, ": a warning differs"
        if only.len > 0:
          echo "--- upstream\n", w[1].getStr, "\n--- port\n", printed
    if not c.hasKey("errors"): continue
    inc total
    c["src"] = %sources[name]
    var printed = ""
    try:
      printed = printErrors(c)
    except CatchableError as e:
      inc failed
      echo "ERROR ", name, ": ", e.msg.splitLines[0]
      continue
    if printed == c["pretty"].getStr:
      inc same
    else:
      inc failed
      echo "ERROR ", name, ": the message differs"
      if only.len > 0:
        echo "--- upstream\n", c["pretty"].getStr, "\n--- port\n", printed
  echo "errorcheck: ", total, " cases with errors, ", same, " identical, ", failed, " different"
  echo "errorcheck: ", warnings, " warnings, ", sameWarnings, " identical, ",
    warnings - sameWarnings, " different"
  if failed > 0 or sameWarnings < warnings: quit 1
