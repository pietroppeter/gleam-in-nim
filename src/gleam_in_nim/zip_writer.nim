# SPDX-License-Identifier: Apache-2.0
#
# Not a port of a Gleam file. Upstream writes the archive of an escript with
# the Rust crate zip 8 (`ZipArchive` in compiler-cli/src/fs.rs, default file
# options); this is the part of the ZIP format (PKWARE's APPNOTE) that needs.

## A ZIP archive in memory, its files stored without compression. Upstream's
## files are deflated (zip's default); the port has no DEFLATE compressor
## yet, so its archives are larger and not byte for byte the reference's, and
## run the same (`docs/divergences.md`). The rest is as zip 8 writes it: the
## timestamp of 1980-01-01 00:00 (zip without its `time` feature), Unix
## permissions 0644, names in UTF-8.

import ./flate  # crc32

type
  ZipEntry = object
    name: string
    crc: uint32
    size: uint32
    offset: uint32
  ZipWriter* = object
    data*: seq[byte]
    entries: seq[ZipEntry]

const
  dosTime = 0'u16
  dosDate = (0'u16 shl 9) or (1'u16 shl 5) or 1'u16  ## 1980-01-01
  versionNeeded = 10'u16                             ## stored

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
  let entry = ZipEntry(name: name, crc: crc32(content), size: uint32(content.len),
                       offset: uint32(zip.data.len))
  zip.data.u32 0x04034b50'u32
  zip.data.u16 versionNeeded
  zip.data.u16 flags(name)
  zip.data.u16 0                   # stored
  zip.data.u16 dosTime
  zip.data.u16 dosDate
  zip.data.u32 entry.crc
  zip.data.u32 entry.size
  zip.data.u32 entry.size
  zip.data.u16 uint16(name.len)
  zip.data.u16 0                   # no extra field
  for c in name: zip.data.add byte(c)
  zip.data.add content
  zip.entries.add entry

proc finish*(zip: var ZipWriter): seq[byte] =
  ## The archive: the files, then the central directory.
  let start = uint32(zip.data.len)
  for e in zip.entries:
    zip.data.u32 0x02014b50'u32
    zip.data.u16 (3'u16 shl 8) or 20'u16  # made by: Unix, version 2.0
    zip.data.u16 versionNeeded
    zip.data.u16 flags(e.name)
    zip.data.u16 0
    zip.data.u16 dosTime
    zip.data.u16 dosDate
    zip.data.u32 e.crc
    zip.data.u32 e.size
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
