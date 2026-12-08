# SPDX-License-Identifier: Apache-2.0
#
# Not a port of a Gleam file. Upstream writes the archive of an escript with
# the Rust crate zip 8 (`ZipArchive` in compiler-cli/src/fs.rs, default file
# options); this is the part of the ZIP format (PKWARE's APPNOTE) that needs.

## A ZIP archive in memory, as zip 8.6 writes one with its default file
## options: each file deflated at level 6 by flate2 over zlib-rs
## (`gz_encoder.nim`), given to the compressor in the 8 KiB pieces of
## `io::copy` (the output depends on the cuts), the timestamp of 1980-01-01
## 00:00 (zip without its `time` feature), Unix permissions 0644, names in
## UTF-8. Checked byte for byte against zip 8.6 by tests/differential/zip.

import ./flate  # crc32
import ./gz_encoder

type
  ZipError* = object of CatchableError
    ## What zip's `start_file` refuses: a name already in the archive. The
    ## message is zip's `ZipError` as displayed.

  ZipEntry = object
    name: string
    crc: uint32
    size: uint32
    compressed: uint32
    offset: uint32
  ZipWriter* = object
    data*: seq[byte]
    entries: seq[ZipEntry]

const
  dosTime = 0'u16
  dosDate = (0'u16 shl 9) or (1'u16 shl 5) or 1'u16  ## 1980-01-01
  versionNeeded = 20'u16                             ## deflated
  deflated = 8'u16
  copyPiece = 8 * 1024                               ## `io::copy`'s buffer

proc u16(output: var seq[byte], v: uint16) =
  output.add byte(v and 0xff)
  output.add byte(v shr 8)

proc u32(output: var seq[byte], v: uint32) =
  for i in 0 ..< 4: output.add byte((v shr (8 * i)) and 0xff)

proc isAscii(s: string): bool =
  for c in s:
    if ord(c) > 127: return false
  true

proc flags(name: string): uint16 =
  if name.isAscii: 0'u16 else: 0x800'u16  ## bit 11: the name is UTF-8

proc addFile*(zip: var ZipWriter, name: string, content: openArray[byte]) =
  ## `start_file` then `io::copy` of a file holding `content`. Raises
  ## `ZipError` when the archive already has a file of that name.
  for e in zip.entries:
    if e.name == name:
      raise newException(ZipError, "invalid Zip archive: Duplicate filename: " & name)
  var encoder = newDeflateEncoder()
  var pos = 0
  while pos < content.len:
    let n = min(copyPiece, content.len - pos)
    encoder.write(content.toOpenArray(pos, pos + n - 1))
    pos += n
  let compressed = encoder.finish()
  let entry = ZipEntry(name: name, crc: crc32(content), size: uint32(content.len),
                       compressed: uint32(compressed.len), offset: uint32(zip.data.len))
  zip.data.u32 0x04034b50'u32
  zip.data.u16 versionNeeded
  zip.data.u16 flags(name)
  zip.data.u16 deflated
  zip.data.u16 dosTime
  zip.data.u16 dosDate
  zip.data.u32 entry.crc
  zip.data.u32 entry.compressed
  zip.data.u32 entry.size
  zip.data.u16 uint16(name.len)
  zip.data.u16 0                   # no extra field
  for c in name: zip.data.add byte(c)
  zip.data.add compressed
  zip.entries.add entry

proc finish*(zip: var ZipWriter): seq[byte] =
  ## The archive: the files, then the central directory.
  let start = uint32(zip.data.len)
  for e in zip.entries:
    zip.data.u32 0x02014b50'u32
    zip.data.u16 (3'u16 shl 8) or 20'u16  # made by: Unix, version 2.0
    zip.data.u16 versionNeeded
    zip.data.u16 flags(e.name)
    zip.data.u16 deflated
    zip.data.u16 dosTime
    zip.data.u16 dosDate
    zip.data.u32 e.crc
    zip.data.u32 e.compressed
    zip.data.u32 e.size
    zip.data.u16 uint16(e.name.len)
    zip.data.u16 0                 # extra
    zip.data.u16 0                 # comment
    zip.data.u16 0                 # disk
    zip.data.u16 0                 # internal attributes
    zip.data.u32 (0o100644'u32 shl 16)
    zip.data.u32 e.offset
    for c in e.name: zip.data.add byte(c)
  let size = uint32(zip.data.len) - start
  zip.data.u32 0x06054b50'u32
  zip.data.u16 0
  zip.data.u16 0
  zip.data.u16 uint16(zip.entries.len)
  zip.data.u16 uint16(zip.entries.len)
  zip.data.u32 size
  zip.data.u32 start
  zip.data.u16 0
  zip.data
