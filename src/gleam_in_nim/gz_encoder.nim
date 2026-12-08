# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: Alex Crichton and the flate2 contributors
#
# Translated to Nim from the Rust crate flate2 1.1.9 (MIT OR Apache-2.0, taken
# here under Apache-2.0), the version of the reference compiler's Cargo.lock:
# `GzEncoder` of src/gz/write.rs, `GzBuilder::into_header` of src/gz/mod.rs,
# `DeflateEncoder` of src/deflate/write.rs, and `zio::Writer` of src/zio.rs. Not a port of a Gleam file (decision 0022).
# https://github.com/rust-lang/flate2-rs/tree/1.1.9

## Writing gzip as Gleam's `GzEncoder::new(w, Compression::default())` does,
## over the zlib-rs compressor (`zlib_rs/deflate.nim`): the backend that
## flate2 is built with in the reference compiler, because the crate `zip`
## asks for flate2's `zlib-rs` feature.
##
## The output depends on how the input is cut into writes, so `write` takes
## the pieces one by one, as `Write::write_all` hands them to the encoder, and
## each call to the compressor gets the 32 KiB of output room that flate2's
## buffer has.
##
## How this differs from the Rust: the output goes to a `seq[byte]` that the
## caller takes with `finish`, not to a `Write`.

import ./flate
import ./zlib_rs/deflate as zdeflate

const outputRoom = 32 * 1024
  ## The capacity of `zio::Writer`'s buffer, emptied before each call.

type
  DeflateEncoder* = object
    ## flate2's `write::DeflateEncoder`: raw DEFLATE, no header or trailer.
    ## What the crate `zip` writes a deflated file with.
    deflate: Deflate
    output: seq[byte]

  GzEncoder* = object
    deflate: Deflate
    output: seq[byte]
    headerWritten: bool
    crc: uint32
    amount: uint32

proc newGzEncoder*(): GzEncoder =
  ## `GzEncoder::new(Vec::new(), Compression::default())`.
  GzEncoder(deflate: newDeflate(6))

proc newDeflateEncoder*(): DeflateEncoder =
  ## `DeflateEncoder::new(Vec::new(), Compression::default())`.
  DeflateEncoder(deflate: newDeflate(6))

proc writeWithStatus(d: var Deflate, output: var seq[byte], buf: openArray[byte]): int =
  ## `zio::Writer::write_with_status`: how much of `buf` the compressor took.
  while true:
    let before = d.totalIn
    let ret = d.compress(buf, output, outputRoom, NoFlush)
    let written = d.totalIn - before
    if buf.len > 0 and written == 0 and ret != StreamEnd:
      continue
    return written

proc finishStream(d: var Deflate, output: var seq[byte]) =
  ## `zio::Writer::finish`: compress with `Finish` until nothing more comes.
  while true:
    let before = d.totalOut
    discard d.compress([], output, outputRoom, Finish)
    if before == d.totalOut: break

proc write*(e: var DeflateEncoder, data: openArray[byte]) =
  ## `write_all(data)`, as for `GzEncoder`.
  var pos = 0
  while pos < data.len:
    pos += writeWithStatus(e.deflate, e.output, data.toOpenArray(pos, data.high))

proc finish*(e: var DeflateEncoder): seq[byte] =
  ## `DeflateEncoder::finish`: the end of the stream; returns all of it.
  finishStream(e.deflate, e.output)
  move e.output

proc writeHeader(e: var GzEncoder) =
  if not e.headerWritten:
    # No extra field, name or comment, mtime 0, XFL 0 for level 6, OS 255.
    e.output.add [0x1f'u8, 0x8b, 8, 0, 0, 0, 0, 0, 0, 255]
    e.headerWritten = true

proc write*(e: var GzEncoder, data: openArray[byte]) =
  ## `write_all(data)`: one write of the caller, taken in as many calls to
  ## `GzEncoder::write` as the compressor needs.
  e.writeHeader()
  var pos = 0
  while pos < data.len:
    let n = writeWithStatus(e.deflate, e.output, data.toOpenArray(pos, data.high))
    e.crc = crc32(e.crc, data.toOpenArray(pos, pos + n - 1))
    e.amount += uint32(n and 0xffffffff)
    pos += n

proc write*(e: var GzEncoder, data: string) =
  e.write(data.toOpenArrayByte(0, data.high))

proc finish*(e: var GzEncoder): seq[byte] =
  ## `GzEncoder::finish`: the end of the stream and the trailer (CRC-32 and
  ## length, little-endian); returns the whole gzip.
  e.writeHeader()
  finishStream(e.deflate, e.output)
  for value in [e.crc, e.amount]:
    for i in 0 ..< 4: e.output.add byte((value shr (8 * i)) and 0xff)
  move e.output

proc gzipEncode*(data: openArray[byte]): seq[byte] =
  ## The gzip of `data` given in a single write.
  var e = newGzEncoder()
  e.write(data)
  e.finish()
