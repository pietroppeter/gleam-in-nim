## The Nim side of the differential test of reading Hex's registry (run.sh):
## the same input and the same text as src/main.rs.
import std/os
import gleam_in_nim/hexpm
import ./describe

let key = readFile(paramStr(1))
for path in stdin.lines:
  let body = cast[seq[byte]](readFile(path))
  try:
    stdout.write describe(repositoryV2GetPackageResponse(HttpResponse(status: 200, body: body), key))
  except ApiError as error:
    let name = $error.kind
    stdout.write "error " & (if error.kind in {aeJson .. aeIncorrectChecksum}: name[2 .. ^1] else: "Other") & "\n"
  except Defect:
    stdout.write "panic\n"
