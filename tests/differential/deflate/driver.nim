# The Nim half: for each input file, the port's gzip of it, as FILE.nim.gz.
import std/os
import gleam_in_nim/deflate

for path in commandLineParams():
  let data = readFile(path)
  var bytes = newSeq[byte](data.len)
  if data.len > 0: copyMem(addr bytes[0], unsafeAddr data[0], data.len)
  let gz = gzipEncode(bytes)
  var text = newString(gz.len)
  if gz.len > 0: copyMem(addr text[0], unsafeAddr gz[0], gz.len)
  writeFile(path & ".nim.gz", text)
