# The Nim half: for each spec (lines `PATH<TAB>NAME`), the archive that
# src/gleam_in_nim/zip_writer.nim writes, as SPEC.nim.out. See src/main.rs.
import std/[os, strutils]
import gleam_in_nim/zip_writer

proc run(spec: string): string =
  var zip = ZipWriter()
  for line in spec.splitLines:
    if line.len == 0: continue
    let fields = line.split('\t')
    let content = readFile(fields[0])
    try:
      zip.addFile(fields[1], content.toOpenArrayByte(0, content.high))
    except ZipError as e:
      return "ERROR " & e.msg & "\n"
  let bytes = zip.finish()
  result = newString(bytes.len)
  if bytes.len > 0: copyMem(addr result[0], unsafeAddr bytes[0], bytes.len)

for path in commandLineParams():
  writeFile(path & ".nim.out", run(readFile(path)))
