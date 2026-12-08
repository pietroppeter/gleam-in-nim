# The Nim half: for each spec, the archive written by tar_builder.nim (over
# gz_encoder.nim for `gzip`), as SPEC.nim.out. See src/main.rs for the specs.
import std/[os, strutils]
import gleam_in_nim/[gz_encoder, tar, tar_builder]

proc run(spec: string): seq[byte] =
  var lines: seq[string]
  for line in spec.splitLines:
    if line.len > 0: lines.add line
  let gzip = lines.len > 0 and lines[0] == "gzip"
  var encoder = newGzEncoder()
  var plain: seq[byte]
  var builder = newBuilder(proc (data: openArray[byte]) =
    if gzip: encoder.write(data) else: plain.add data)
  for line in lines:
    let fields = line.split('\t')
    case fields[0]
    of "file":
      builder.appendPathWithName(fields[1], fields[2])
    of "data":
      let data = readFile(fields[2])
      var header = newGnuHeader()
      header.setMode(0o600)
      header.setSize(uint64(data.len))
      header.setCksum()
      builder.appendData(header, fields[1], data)
  builder.finish()
  if gzip: encoder.finish() else: plain

for path in commandLineParams():
  let output =
    try:
      let bytes = run(readFile(path))
      var text = newString(bytes.len)
      if bytes.len > 0: copyMem(addr text[0], unsafeAddr bytes[0], bytes.len)
      text
    except TarError as e:
      "ERROR " & e.msg & "\n"
  writeFile(path & ".nim.out", output)
