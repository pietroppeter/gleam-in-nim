# The Nim half: for each input file, the port's gzip of it, as FILE.nim.gz,
# with the input cut into writes as src/main.rs cuts it.
import std/[os, sequtils, strutils]
import gleam_in_nim/gz_encoder

proc tarPieces(data: string): seq[(int, int)] =
  ## A 512-byte header, the data in pieces of 8 KiB, the padding, for each
  ## entry; then the rest (the two zero blocks of `finish`).
  var pos = 0
  while pos + 1024 < data.len and data[pos ..< pos + 512].anyIt(it != '\0'):
    var text = ""
    for c in data[pos + 124 ..< pos + 136]:
      if c == '\0' or c == ' ': break
      text.add c
    let size = if text.len > 0: parseOctInt(text) else: 0
    result.add (pos, pos + 512)
    pos += 512
    var left = size
    while left > 0:
      let n = min(left, 8192)
      result.add (pos, pos + n)
      pos += n
      left -= n
    let pad = (512 - size mod 512) mod 512
    if pad > 0:
      result.add (pos, pos + pad)
      pos += pad
  result.add (pos, data.len)

for path in commandLineParams():
  let data = readFile(path)
  var e = newGzEncoder()
  if path.endsWith(".tar"):
    for (a, b) in tarPieces(data):
      e.write(data.toOpenArrayByte(a, b - 1))
  elif path.endsWith(".cut"):
    var x = 1'u64
    var pos = 0
    while pos < data.len:
      x = (x * 1103515245'u64 + 12345'u64) mod (1'u64 shl 31)
      let stop = min(data.len, pos + 1 + int(x mod 20000))
      e.write(data.toOpenArrayByte(pos, stop - 1))
      pos = stop
  else:
    var pos = 0
    var piece = 512
    while pos < data.len:
      let stop = min(data.len, pos + piece)
      e.write(data.toOpenArrayByte(pos, stop - 1))
      pos = stop
      piece = if piece == 512: 7919 else: 512
  let gz = e.finish()
  var text = newString(gz.len)
  if gz.len > 0: copyMem(addr text[0], unsafeAddr gz[0], gz.len)
  writeFile(path & ".nim.gz", text)
