## port-part-of: tar 0.4.46 src/builder.rs (`Builder`: `append_data`, `append_path_with_name`, `finish`), src/header.rs (writing a GNU header)
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: Alex Crichton and the tar-rs contributors
#
# Ported to Nim from the Rust crate tar 0.4.46 (MIT OR Apache-2.0, taken here
# under Apache-2.0), the version gleam v1.19.2 locks in its Cargo.lock:
# https://github.com/alexcrichton/tar-rs/tree/0.4.46
#
# Not a file of the Gleam repository: `gleam publish` and `gleam export
# hex-tarball` write the Hex package with this crate
# (compiler-cli/src/publish.rs), so the bytes it writes are part of the
# specification.

## Writing tar archives as the tar crate's `Builder` does, with its defaults:
## GNU headers, `HeaderMode::Complete` (the file's mtime, uid, gid and mode),
## symbolic links followed, absolute paths refused, sparse files looked for.
##
## The bytes go to `write`, in the pieces the crate writes them: a header,
## the data in pieces of 8 KiB (what `std::io::copy` reads at a time), the
## padding, and 1024 zero bytes at the end. The pieces matter when the
## archive is compressed (`gz_encoder.nim`).
##
## How this differs from the Rust:
##
## - A file with holes (a sparse file) is refused with a `TarError`, where
##   the crate writes a GNU sparse entry: no package holds one.
## - Only what Gleam uses is here: no `append_dir_all`, links, special files
##   (refused with a `TarError`) or `HeaderMode::Deterministic`.
## - Unix only, as the rest of the port's file system code.

import std/[os, posix, strutils]
import ./tar

type
  Builder* = object
    write: proc (data: openArray[byte])
    finished: bool

const
  blockSize = 512
  copyPiece = 8192
    ## `DEFAULT_BUF_SIZE` of the Rust standard library, the buffer of `io::copy`.

proc newBuilder*(write: proc (data: openArray[byte])): Builder =
  ## `Builder::new(obj)`: `write` is the `Write` the archive goes to.
  Builder(write: write)

# -- header.rs ------------------------------------------------------------------------

proc octalInto(h: var Header, first, last: int, value: uint64) =
  ## `octal_into`: a NUL last, then the octal digits right to left, then zeros.
  let digits = toOct(BiggestInt(value), 22).strip(trailing = false, chars = {'0'})
  let octal = if digits.len == 0: "0" else: digits
  var slot = last
  h[slot] = 0
  dec slot
  var d = octal.high
  while slot >= first:
    h[slot] = if d >= 0: byte(octal[d]) else: byte('0')
    dec slot
    dec d

proc numFieldInto(h: var Header, first, last: int, value: uint64) =
  ## `num_field_wrapper_into`: octal, or the binary extension of GNU tar for
  ## a value that octal cannot hold.
  let len = last - first + 1
  if value >= 8589934592'u64 or (value >= 2097152'u64 and len == 8):
    for i in first .. last: h[i] = 0
    for k in 0 ..< 8: h[last - k] = byte((value shr (8 * k)) and 0xff)
    h[first] = h[first] or 0x80
  else:
    h.octalInto(first, last, value)

proc newGnuHeader*(): Header =
  ## `Header::new_gnu`: zeros, the magic and version of GNU tar, mtime 0.
  for i, c in "ustar ": result[257 + i] = byte(c)
  result[263] = byte(' ')
  result[264] = 0
  result.numFieldInto(136, 147, 0)

proc setMode*(h: var Header, mode: uint32) = h.octalInto(100, 107, uint64(mode))
proc setUid*(h: var Header, uid: uint64) = h.numFieldInto(108, 115, uid)
proc setGid*(h: var Header, gid: uint64) = h.numFieldInto(116, 123, gid)
proc setSize*(h: var Header, size: uint64) = h.numFieldInto(124, 135, size)
proc setMtime*(h: var Header, mtime: uint64) = h.numFieldInto(136, 147, mtime)
proc setEntryType*(h: var Header, typeflag: char) = h[156] = byte(typeflag)

proc setCksum*(h: var Header) =
  ## `set_cksum`: the sum of the bytes, with the checksum field as spaces.
  var sum = 0'u32
  for i, b in h:
    sum += (if i in 148 .. 155: uint32(' ') else: uint32(b))
  h.octalInto(148, 155, uint64(sum))

proc pathLossy(h: Header): string =
  for b in h.toOpenArray(0, 99):
    if b == 0: break
    result.add char(b)

proc copyPathInto(h: var Header, path: string, isTruncatedGnuLongPath: bool) =
  ## `copy_path_into_inner` for the name of a header, a path that is not a
  ## link name and must be relative. `Path::components` drops empty and `.`
  ## components (but a lone `.`), and a `/` at the end comes back at the end.
  var parts: seq[string]
  let raw = path.split('/')
  if path.startsWith('/'):
    raise newException(TarError, "paths in archives must be relative")
  for i, part in raw:
    if part.len == 0: continue
    if part == "." and not (i == 0 and raw.len == 1): continue
    parts.add part
  var slot = 0
  proc copy(h: var Header, bytes: string, slot: var int) =
    if bytes.len > 100 - slot:
      raise newException(TarError, "provided value is too long")
    if '\0' in bytes:
      raise newException(TarError, "provided value contains a nul byte")
    for i, c in bytes: h[slot + i] = byte(c)
    if slot + bytes.len < 100: h[slot + bytes.len] = 0
    slot += bytes.len
  var emitted = false
  var needsSlash = false
  for i, part in parts:
    if part == ".." and (not isTruncatedGnuLongPath or i < parts.high):
      raise newException(TarError, "paths in archives must not have `..`")
    if needsSlash: h.copy("/", slot)
    h.copy(part, slot)
    needsSlash = true
    emitted = true
  if not emitted:
    raise newException(TarError, "paths in archives must have at least one component")
  if path.endsWith('/'): h.copy("/", slot)

proc setPath*(h: var Header, path: string) =
  ## `Header::set_path` of a GNU header.
  try:
    h.copyPathInto(path, false)
  except TarError as e:
    raise newException(TarError, e.msg & " when setting path for " & h.pathLossy)

# -- builder.rs -----------------------------------------------------------------------

proc copyData(b: Builder, data: openArray[byte]): int =
  ## `io::copy` from a reader that gives at most 8 KiB a read.
  var pos = 0
  while pos < data.len:
    let stop = min(data.len, pos + copyPiece)
    b.write(data.toOpenArray(pos, stop - 1))
    pos = stop
  data.len

proc padZeroes(b: Builder, len: int) =
  let remaining = blockSize - len mod blockSize
  if remaining < blockSize:
    var zeros: array[blockSize, byte]
    b.write(zeros.toOpenArray(0, remaining - 1))

proc append*(b: Builder, header: Header, data: openArray[byte]) =
  ## `Builder::append`: the header as it is, then the data and padding.
  b.write(header)
  b.padZeroes(b.copyData(data))

proc longLinkHeader(size: int, entryType: char): Header =
  ## `prepare_header`: the header of a `././@LongLink` entry.
  result = newGnuHeader()
  for i, c in "././@LongLink": result[i] = byte(c)
  result.setMode(0o644)
  result.setUid(0)
  result.setGid(0)
  result.setMtime(0)
  result.setSize(uint64(size + 1))
  result.setEntryType(entryType)
  result.setCksum()

proc prepareHeaderPath(b: Builder, header: var Header, path: string) =
  ## `prepare_header_path`: a path longer than the name field is written
  ## whole in a GNU long name entry before the header, and cut in the header.
  try:
    header.setPath(path)
  except TarError:
    if path.len < 100: raise
    var cut = path[0 ..< 100]
    # `str::from_utf8` up to the last whole character.
    var valid = cut.len
    for i in countdown(cut.high, max(cut.len - 4, 0)):
      let c = byte(cut[i])
      if (c and 0xc0) == 0x80: continue
      let need = if c < 0x80: 1 elif (c and 0xe0) == 0xc0: 2 elif (c and 0xf0) == 0xe0: 3 else: 4
      if i + need > cut.len: valid = i
      break
    cut.setLen valid
    header.copyPathInto(cut, true)
    let header2 = longLinkHeader(path.len, 'L')
    b.write(header2)
    # `data.chain(io::repeat(0).take(1))`: the path, then one NUL, read apart.
    discard b.copyData(path.toOpenArrayByte(0, path.high))
    let nul = [0'u8]
    b.write(nul)
    b.padZeroes(path.len + 1)

proc appendData*(b: Builder, header: var Header, path: string, data: openArray[byte]) =
  ## `Builder::append_data`: the header gets the path and its checksum.
  b.prepareHeaderPath(header, path)
  header.setCksum()
  b.append(header, data)

proc appendData*(b: Builder, header: var Header, path: string, data: string) =
  b.appendData(header, path, data.toOpenArrayByte(0, data.high))

proc setMetadata(header: var Header, st: Stat) =
  ## `set_metadata_in_mode(meta, HeaderMode::Complete)` on Unix.
  header.setMtime(cast[uint64](int64(st.st_mtim.tv_sec)))
  header.setUid(uint64(st.st_uid))
  header.setGid(uint64(st.st_gid))
  header.setMode(uint32(st.st_mode))
  let kind = uint32(st.st_mode) and uint32(S_IFMT)
  header.setEntryType(
    if kind == uint32(S_IFREG): '0'
    elif kind == uint32(S_IFLNK): '2'
    elif kind == uint32(S_IFCHR): '3'
    elif kind == uint32(S_IFBLK): '4'
    elif kind == uint32(S_IFDIR): '5'
    elif kind == uint32(S_IFIFO): '6'
    else: ' ')
  header.setSize(if kind == uint32(S_IFDIR) or kind == uint32(S_IFLNK): 0'u64
                 else: uint64(st.st_size))
  header.octalInto(329, 336, 0)
  header.octalInto(337, 344, 0)

var SEEK_DATA {.importc, header: "<unistd.h>".}: cint
var SEEK_HOLE {.importc, header: "<unistd.h>".}: cint

proc isSparse(fd: cint, st: Stat): bool =
  ## `find_sparse_entries` answering `Some`.
  if st.st_blocks == 0: return st.st_size != 0
  if lseek(fd, 0, SEEK_HOLE) == -1: return false
  # Not sparse only when the data starts at 0 and the first hole is the end.
  if lseek(fd, 0, SEEK_DATA) != 0: return true
  let hole = lseek(fd, 0, SEEK_HOLE)
  discard lseek(fd, 0, SEEK_SET)
  hole != st.st_size

proc appendFile(b: Builder, path, name: string) =
  ## `append_file`.
  let fd = posix.open(cstring(path), O_RDONLY or O_CLOEXEC)
  if fd < 0: raise newException(TarError, osErrorMsg(osLastError()))
  defer: discard posix.close(fd)
  var st: Stat
  if fstat(fd, st) != 0: raise newException(TarError, osErrorMsg(osLastError()))
  var header = newGnuHeader()
  b.prepareHeaderPath(header, name)
  header.setMetadata(st)
  if isSparse(fd, st):
    raise newException(TarError, path & " is a sparse file, which the port does not archive")
  header.setCksum()
  b.write(header)
  var buffer = newSeq[byte](copyPiece)
  var len = 0
  while true:
    let n = posix.read(fd, addr buffer[0], copyPiece)
    if n < 0: raise newException(TarError, osErrorMsg(osLastError()))
    if n == 0: break
    b.write(buffer.toOpenArray(0, n - 1))
    len += n
  b.padZeroes(len)

proc appendDir(b: Builder, name: string, st: Stat) =
  ## `append_fs` for a directory.
  var header = newGnuHeader()
  b.prepareHeaderPath(header, name)
  header.setMetadata(st)
  header.setCksum()
  b.write(header)

proc appendPathWithName*(b: Builder, path, name: string) =
  ## `Builder::append_path_with_name`: the file or directory at `path`, named
  ## `name` in the archive. Symbolic links are followed (`follow` is on).
  var st: Stat
  if stat(cstring(path), st) != 0:
    raise newException(TarError, osErrorMsg(osLastError()) & " when getting metadata for " & path)
  if S_ISREG(st.st_mode): b.appendFile(path, name)
  elif S_ISDIR(st.st_mode): b.appendDir(name, st)
  else: raise newException(TarError, path & " is not a file or a directory, which the port does not archive")

proc finish*(b: var Builder) =
  ## `Builder::finish`: two zero blocks, once.
  if b.finished: return
  b.finished = true
  var zeros: array[1024, byte]
  b.write(zeros)
