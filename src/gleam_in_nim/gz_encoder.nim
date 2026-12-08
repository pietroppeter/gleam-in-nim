# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: Alex Crichton and the flate2 contributors
#
# Translated to Nim from the Rust crate flate2 1.1.9 (MIT OR Apache-2.0, taken
# here under Apache-2.0), the version of the reference compiler's Cargo.lock:
# `GzEncoder` of src/gz/write.rs, `GzBuilder::into_header` of src/gz/mod.rs,
# and `zio::Writer` of src/zio.rs. Not a port of a Gleam file (decision 0021).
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
  GzEncoder* = object
    deflate: Deflate
    output: seq[byte]
    headerWritten: bool
    crc: uint32
    amount: uint32

proc newGzEncoder*(): GzEncoder =
  ## `GzEncoder::new(Vec::new(), Compression::default())`.
  GzEncoder(deflate: newDeflate(6))

proc writeHeader(e: var GzEncoder) =
  if not e.headerWritten:
    # No extra field, name or comment, mtime 0, XFL 0 for level 6, OS 255.
    e.output.add [0x1f'u8, 0x8b, 8, 0, 0, 0, 0, 0, 0, 255]
    e.headerWritten = true

proc writeWithStatus(e: var GzEncoder, buf: openArray[byte]): int =
  ## `zio::Writer::write_with_status`: how much of `buf` the compressor took.
  while true:
    let before = e.deflate.totalIn
    let ret = e.deflate.compress(buf, e.output, outputRoom, NoFlush)
    let written = e.deflate.totalIn - before
    if buf.len > 0 and written == 0 and ret != StreamEnd:
      continue
    return written

proc write*(e: var GzEncoder, data: openArray[byte]) =
  ## `write_all(data)`: one write of the caller, taken in as many calls to
  ## `GzEncoder::write` as the compressor needs.
  e.writeHeader()
  var pos = 0
  while pos < data.len:
    let n = e.writeWithStatus(data.toOpenArray(pos, data.high))
    e.crc = crc32(e.crc, data.toOpenArray(pos, pos + n - 1))
    e.amount += uint32(n and 0xffffffff)
    pos += n

proc write*(e: var GzEncoder, data: string) =
  e.write(data.toOpenArrayByte(0, data.high))

proc finish*(e: var GzEncoder): seq[byte] =
  ## `GzEncoder::finish`: the end of the stream and the trailer (CRC-32 and
  ## length, little-endian); returns the whole gzip.
  e.writeHeader()
  while true:
    let before = e.deflate.totalOut
    discard e.deflate.compress([], e.output, outputRoom, Finish)
    if before == e.deflate.totalOut: break
  for value in [e.crc, e.amount]:
    for i in 0 ..< 4: e.output.add byte((value shr (8 * i)) and 0xff)
  move e.output

proc gzipEncode*(data: openArray[byte]): seq[byte] =
  ## The gzip of `data` given in a single write.
  var e = newGzEncoder()
  e.write(data)
  e.finish()
