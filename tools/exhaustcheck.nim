## Compares the port's case compiler with the reference one, on what the
## exhaustiveness oracle recorded (tests/differential/exhaustiveness).
##
##   nim r tools/exhaustcheck.nim [FILE]
##
## FILE is the oracle's output, one JSON line per module (default
## build/exhaustiveness/oracle.jsonl). One `ERROR` line per case that differs;
## the details of every difference in build/exhaustiveness/differences.txt.
import std/[json, os, strutils]
import common
import ../tests/exhaustiveness_oracle

when isMainModule:
  let file = if paramCount() >= 1: paramStr(1) else: repoDir / "build" / "exhaustiveness" / "oracle.jsonl"
  var details = ""
  var cases, failed, crashed = 0
  for line in lines(file):
    if line.strip.len == 0: continue
    let module = parseJson(line)
    if module.hasKey("error"): continue
    for index, record in module["records"].elems:
      inc cases
      let name = module["name"].getStr & " #" & $index
      try:
        let mismatches = checkRecord(record)
        if mismatches.len > 0:
          inc failed
          echo "ERROR ", name, ": ", mismatches[0].what, " differs"
          details.add "== " & name & "\n"
          for m in mismatches:
            details.add "-- " & m.what & " expected\n" & m.expected & "\n-- got\n" & m.got & "\n"
      except CatchableError, Defect:
        inc crashed
        echo "ERROR ", name, ": ", getCurrentExceptionMsg().splitLines[0]
        details.add "== " & name & "\n-- crashed\n" & getCurrentExceptionMsg() & "\n" &
          getCurrentException().getStackTrace & "\n"
  createDir(repoDir / "build" / "exhaustiveness")
  writeFile(repoDir / "build" / "exhaustiveness" / "differences.txt", details)
  echo "exhaustcheck: ", cases, " cases, ", cases - failed - crashed, " identical, ",
    failed, " different, ", crashed, " crashed"
