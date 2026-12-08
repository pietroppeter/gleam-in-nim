## port-part-of: tar 0.4.46 src/archive.rs (reading and `unpack`), src/entry.rs (`unpack_in`), src/header.rs (reading), src/pax.rs (reading)
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: Alex Crichton and the tar-rs contributors
#
# Ported to Nim from the Rust crate tar 0.4.46 (MIT OR Apache-2.0, taken here
# under Apache-2.0), the version gleam v1.19.2 locks in its Cargo.lock:
# https://github.com/alexcrichton/tar-rs/tree/0.4.46
#
# Not a file of the Gleam repository: the Hex client of Gleam reads package
# tarballs with this crate (compiler-core/src/hex.rs, `Untar` in
# compiler-cli/src/dependencies.rs), so its behaviour is part of the
# specification, error messages included.

## Reading tar archives and unpacking them into a directory: a Hex package is
## a tar file holding `contents.tar.gz`, a gzipped tar of the package's files.
##
## How this differs from the Rust:
##
## - The archive is read from bytes in memory (`Source`), not from a `Read`.
##   A gzipped archive is decoded by `flate.gunzipPrefix`: the bytes decoded
##   before a problem, and the problem, raised by the read that reaches it, as
##   flate2's lazy `GzDecoder` raises it to the reader.
## - An `io::Error` is the exception `TarError`; its `msg` is what the Rust
##   error prints. A `TarError::new(desc, err)` prints `desc` only, as there.
## - Only what reading and `Archive::unpack` use is here, with the defaults
##   that Gleam keeps: no mask, permissions not preserved (mode & 0o777),
##   ownerships not preserved, mtimes preserved, overwrite on, no xattrs.
## - Unix only, as the rest of the port's file system code.
import std/[algorithm, options, os, posix, strutils, unicode]

type
  TarError* = object of CatchableError
    ## An `io::Error` of the tar crate; `msg` is its `Display`.

  Source* = ref object
    ## The bytes an archive reads, and the problem a read at their end meets
    ## (empty: a plain end of file).
    data*: seq[byte]
    pos*: int
    failure*: string

  Header* = array[512, byte]

  EntryType* = enum
    etRegular, etLink, etSymlink, etChar, etBlock, etDirectory, etFifo,
    etContinuous, etXHeader, etXGlobalHeader, etGnuLongName, etGnuLongLink,
    etGnuSparse, etOther

  EntryIoKind = enum eiData, eiPad
  EntryIo = object
    kind: EntryIoKind
    remaining: uint64  ## what is left of `take(len)` or `repeat(0).take(len)`

  Archive* = ref object
    source: Source
    nextHeader: uint64  ## where the next header starts
    done: bool

  Entry* = ref object
    archive: Archive
    header*: Header
    size*: uint64
    longPathname, longLinkname, paxExtensions: Option[seq[byte]]
    data: seq[EntryIo]

const blockSize = 512'u64

proc futimens(fd: cint, times: ptr Timespec): cint {.importc, header: "<sys/stat.h>".}
proc utimensat(dirfd: cint, path: cstring, times: ptr Timespec, flags: cint): cint {.
  importc, header: "<sys/stat.h>".}
var atFdcwd {.importc: "AT_FDCWD", header: "<fcntl.h>".}: cint
var atSymlinkNofollow {.importc: "AT_SYMLINK_NOFOLLOW", header: "<fcntl.h>".}: cint
proc cfree(p: pointer) {.importc: "free", header: "<stdlib.h>".}

func octText(n: uint32): string =
  ## Rust's `{:o}`
  if n == 0: return "0"
  var m = n
  while m > 0:
    result.insert($char(ord('0') + int(m and 7)), 0)
    m = m shr 3

func cmpBytes(a, b: seq[byte]): int =
  for i in 0 ..< min(a.len, b.len):
    if a[i] != b[i]: return cmp(a[i], b[i])
  cmp(a.len, b.len)

proc other(message: string): ref TarError =
  ## The crate's `other`: `io::Error::new(ErrorKind::Other, msg)`.
  (ref TarError)(msg: message)

proc osText(code: OSErrorCode): string =
  ## How Rust prints an `io::Error` from the operating system.
  osErrorMsg(code) & " (os error " & $int(code) & ")"

# -- Bytes and text ---------------------------------------------------------------

proc toStr(bytes: openArray[byte]): string =
  result = newString(bytes.len)
  if bytes.len > 0: copyMem(addr result[0], unsafeAddr bytes[0], bytes.len)

proc lossy*(bytes: openArray[byte]): string =
  ## `String::from_utf8_lossy`: each maximal invalid sequence becomes U+FFFD.
  var i = 0
  while i < bytes.len:
    let b = bytes[i]
    if b < 0x80:
      result.add char(b); inc i; continue
    var need = 0
    var lo = 0x80'u8
    var hi = 0xbf'u8
    if b in 0xc2'u8 .. 0xdf'u8: need = 1
    elif b == 0xe0: need = 2; lo = 0xa0
    elif b in 0xe1'u8 .. 0xec'u8 or b in 0xee'u8 .. 0xef'u8: need = 2
    elif b == 0xed: need = 2; hi = 0x9f
    elif b == 0xf0: need = 3; lo = 0x90
    elif b in 0xf1'u8 .. 0xf3'u8: need = 3
    elif b == 0xf4: need = 3; hi = 0x8f
    else:
      result.add "\u{FFFD}"; inc i; continue
    var j = i + 1
    var ok = true
    for k in 0 ..< need:
      let (l, h) = if k == 0: (lo, hi) else: (0x80'u8, 0xbf'u8)
      if j >= bytes.len or bytes[j] notin l .. h:
        ok = false; break
      inc j
    if ok:
      for k in i ..< j: result.add char(bytes[k])
    else:
      result.add "\u{FFFD}"
    i = j

func truncate(slice: openArray[byte]): seq[byte] =
  for b in slice:
    if b == 0: break
    result.add b

# -- Reading the source -------------------------------------------------------------

proc read(source: Source, into: var openArray[byte], at, len: int): int =
  ## Fill `into[at ..< at + len]` with what is next, as `Read::read`: 0 at the
  ## end, or the stored problem.
  let left = source.data.len - source.pos
  if left <= 0:
    if source.failure.len > 0: raise other(source.failure)
    return 0
  let n = min(len, left)
  if n > 0: copyMem(addr into[at], addr source.data[source.pos], n)
  source.pos += n
  n

proc tryReadAll(source: Source, buf: var openArray[byte]): bool =
  ## `try_read_all`: false when the source ends before the first byte.
  var read = 0
  while read < buf.len:
    let n = source.read(buf, read, buf.len - read)
    if n == 0:
      if read == 0: return false
      raise other("failed to read entire block")
    read += n
  true

# -- Headers ------------------------------------------------------------------------

func entryType*(h: Header): EntryType =
  case char(h[156])
  of '\0', '0': etRegular
  of '1': etLink
  of '2': etSymlink
  of '3': etChar
  of '4': etBlock
  of '5': etDirectory
  of '6': etFifo
  of '7': etContinuous
  of 'x': etXHeader
  of 'g': etXGlobalHeader
  of 'L': etGnuLongName
  of 'K': etGnuLongLink
  of 'S': etGnuSparse
  else: etOther

func isUstar*(h: Header): bool =
  h.toOpenArray(257, 262) == "ustar\0".toOpenArrayByte(0, 5) and
    h[263] == byte('0') and h[264] == byte('0')

func isGnu*(h: Header): bool =
  h.toOpenArray(257, 262) == "ustar ".toOpenArrayByte(0, 5) and
    h[263] == byte(' ') and h[264] == 0

func pathBytes*(h: Header): seq[byte] =
  ## `Header::path_bytes`: a ustar header joins its prefix and name.
  if h.isUstar and (h[345] != 0 or byte('\\') in h.toOpenArray(0, 99)):
    let prefix = truncate(h.toOpenArray(345, 499))
    if prefix.len > 0:
      result.add prefix
      result.add byte('/')
    result.add truncate(h.toOpenArray(0, 99))
  else:
    result = truncate(h.toOpenArray(0, 99))

func pathLossy(h: Header): string = lossy(h.pathBytes)

func linkNameBytes*(h: Header): Option[seq[byte]] =
  if h[157] != 0: some(truncate(h.toOpenArray(157, 256))) else: none(seq[byte])

proc octalFrom(slice: openArray[byte]): uint64 =
  let trun = truncate(slice)
  let text = trun.toStr
  if validateUtf8(text) != -1:
    raise other("numeric field did not have utf-8 text: " & lossy(trun))
  var digits = unicode.strip(text)
  if digits.startsWith('+'): digits = digits[1 .. ^1]  # `from_str_radix` takes a `+`
  if digits.len == 0: raise other("numeric field was not a number: " & text)
  var n = 0'u64
  for c in digits:
    if c notin '0' .. '7' or n > (high(uint64) shr 3):
      raise other("numeric field was not a number: " & text)
    n = (n shl 3) or uint64(ord(c) - ord('0'))
  n

func numericExtendedFrom(src: openArray[byte]): uint64 =
  var skip = 1
  if src.len == 8: result = uint64(src[0] xor 0x80)
  else: skip = src.len - 8
  for i in skip ..< src.len:
    result = (result shl 8) or uint64(src[i])

proc numField(src: openArray[byte]): uint64 =
  ## `num_field_wrapper_from`: binary when the high bit is set, else octal.
  if (src[0] and 0x80) != 0: numericExtendedFrom(src) else: octalFrom(src)

template field(h: Header, name: string, body: untyped): untyped =
  try:
    body
  except TarError as err:
    raise other(err.msg & " when getting " & name & " for " & h.pathLossy)

proc entrySize*(h: Header): uint64 = h.field("size"): numField(h.toOpenArray(124, 135))
proc mode*(h: Header): uint32 = h.field("mode"): uint32(octalFrom(h.toOpenArray(100, 107)) and 0xffffffff'u64)
proc mtime*(h: Header): uint64 = h.field("mtime"): numField(h.toOpenArray(136, 147))
proc cksum*(h: Header): uint32 = h.field("cksum"): uint32(octalFrom(h.toOpenArray(148, 155)) and 0xffffffff'u64)

proc setNumField(h: var Header, first, last: int, value: uint64) =
  ## `num_field_wrapper_into`, for the uid and gid a pax header overrides.
  let len = last - first + 1
  if value >= 8589934592'u64 or (value >= 2097152'u64 and len == 8):
    for i in first .. last: h[i] = 0
    for k in 0 ..< 8: h[last - k] = byte((value shr (8 * k)) and 0xff)
    h[first] = h[first] or 0x80
  else:
    let digits = toOct(BiggestInt(value), 22).strip(trailing = false, chars = {'0'})
    var octal = if digits.len == 0: "0" else: digits
    # `octal_into`: a NUL last, then the digits right to left, then zeros.
    var slot = last
    h[slot] = 0; dec slot
    var d = octal.high
    while slot >= first:
      h[slot] = if d >= 0: byte(octal[d]) else: byte('0')
      dec slot; dec d

# -- pax extensions -------------------------------------------------------------------

iterator paxExtensions(data: seq[byte]): Option[(seq[byte], seq[byte])] =
  ## `PaxExtensions`: one record per line, `<len> <key>=<value>`; none for a
  ## malformed one. An empty line ends them.
  var start = 0
  while start <= data.len:
    var stop = start
    while stop < data.len and data[stop] != byte('\n'): inc stop
    let line = data[start ..< stop]
    if line.len == 0: break
    var parsed = none((seq[byte], seq[byte]))
    let space = line.find(byte(' '))
    if space >= 0:
      let lenText = line[0 ..< space].toStr
      var reported = -1
      let lenDigits = if lenText.startsWith('+'): lenText[1 .. ^1] else: lenText
      if lenDigits.len > 0 and lenDigits.allCharsInSet(Digits):
        try: reported = parseInt(lenDigits) except ValueError: discard
      if reported >= 0 and line.len + 1 == reported:
        let kv = line[space + 1 .. ^1]
        let equals = kv.find(byte('='))
        if equals >= 0:
          parsed = some((kv[0 ..< equals], kv[equals + 1 .. ^1]))
    yield parsed
    start = stop + 1

proc paxValue(data: seq[byte], key: string): Option[uint64] =
  ## `pax_extensions_value`: the first record with the key, as a number.
  for ext in paxExtensions(data):
    if ext.isNone: return none(uint64)
    let (k, v) = ext.get
    let keyText = k.toStr
    if validateUtf8(keyText) != -1 or keyText != key: continue
    let text = v.toStr
    if validateUtf8(text) != -1: return none(uint64)
    var digits = text
    if digits.startsWith('+'): digits = digits[1 .. ^1]
    if digits.len == 0 or not digits.allCharsInSet(Digits): return none(uint64)
    try: return some(parseBiggestUInt(digits).uint64)
    except ValueError: return none(uint64)
  none(uint64)

proc paxBytes(data: seq[byte], key: string): Option[seq[byte]] =
  for ext in paxExtensions(data):
    if ext.isSome and ext.get[0] == @(key.toOpenArrayByte(0, key.high)):
      return some(ext.get[1])
  none(seq[byte])

# -- Entries ---------------------------------------------------------------------------

proc newArchive*(source: Source): Archive = Archive(source: source)

proc newArchive*(data: seq[byte]): Archive = Archive(source: Source(data: data))

proc position*(self: Archive): int = self.source.pos

proc read*(self: Entry, into: var openArray[byte], at, len: int): int =
  ## `Read for EntryFields`: the data blocks in turn, zeros for padding.
  while self.data.len > 0:
    let io = self.data[0]
    if io.remaining == 0:
      self.data.delete(0); continue
    let want = int(min(uint64(len), io.remaining))
    var n = 0
    case io.kind
    of eiData: n = self.archive.source.read(into, at, want)
    of eiPad:
      for i in 0 ..< want: into[at + i] = 0
      n = want
    if n == 0:
      self.data.delete(0); continue
    self.data[0].remaining -= uint64(n)
    return n
  0

proc readAll*(self: Entry): seq[byte] =
  ## `read_to_end`: what the entry's data gives, short if the archive ends.
  var buf = newSeq[byte](8192)
  while true:
    let n = self.read(buf, 0, buf.len)
    if n == 0: break
    result.add buf.toOpenArray(0, n - 1)

proc skip(self: Archive, amount: uint64) =
  var amt = amount
  var buf = newSeq[byte](4096 * 8)
  while amt > 0:
    let n = self.source.read(buf, 0, int(min(amt, uint64(buf.len))))
    if n == 0: raise other("unexpected EOF during skip")
    amt -= uint64(n)

proc nextEntryRaw(self: Archive, pax: Option[seq[byte]]): Option[Entry] =
  var header: Header
  while true:
    self.skip(self.nextHeader - uint64(self.source.pos))
    if not self.source.tryReadAll(header): return none(Entry)
    var zeros = true
    for b in header:
      if b != 0: zeros = false; break
    if not zeros:
      self.nextHeader += blockSize
      break
    return none(Entry)  # `ignore_zeros` is off

  var sum = 8'u32 * 32
  for i in 0 ..< 148: sum += uint32(header[i])
  for i in 156 ..< 512: sum += uint32(header[i])
  if sum != header.cksum: raise other("archive header checksum mismatch")

  let kind = header.entryType
  let isExtension = kind in {etGnuLongName, etGnuLongLink, etXHeader, etXGlobalHeader}
  var paxSize = none(uint64)
  if pax.isSome and not isExtension:
    paxSize = paxValue(pax.get, "size")
    let uid = paxValue(pax.get, "uid")
    if uid.isSome: header.setNumField(108, 115, uid.get)
    let gid = paxValue(pax.get, "gid")
    if gid.isSome: header.setNumField(116, 123, gid.get)

  var size = header.entrySize
  if paxSize.isSome: size = paxSize.get
  result = some(Entry(archive: self, header: header, size: size,
    data: @[EntryIo(kind: eiData, remaining: size)]))
  if size > high(uint64) - (blockSize - 1): raise other("size overflow")
  let rounded = (size + blockSize - 1) and not (blockSize - 1)
  if self.nextHeader > high(uint64) - rounded: raise other("size overflow")
  self.nextHeader += rounded

proc parseSparseHeader(self: Archive, entry: Entry) =
  if entry.header.entryType != etGnuSparse: return
  if not entry.header.isGnu: raise other("sparse entry type listed but not GNU header")
  entry.data.setLen(0)
  var cur = 0'u64
  var remaining = entry.size
  let size = entry.size
  proc addBlock(blk: openArray[byte]) =
    # a `GnuSparseHeader`: offset[12], numbytes[12]
    if blk[0] == 0 or blk[12] == 0: return
    var off, len: uint64
    try: off = numField(blk.toOpenArray(0, 11))
    except TarError as err: raise other(err.msg & " when getting offset from sparse header")
    try: len = numField(blk.toOpenArray(12, 23))
    except TarError as err: raise other(err.msg & " when getting length from sparse header")
    if len != 0 and (size - remaining) mod blockSize != 0:
      raise other("previous block in sparse file was not aligned to 512-byte boundary")
    elif off < cur:
      raise other("out of order or overlapping sparse blocks")
    elif cur < off:
      entry.data.add EntryIo(kind: eiPad, remaining: off - cur)
    if off > high(uint64) - len:
      raise other("more bytes listed in sparse file than u64 can hold")
    cur = off + len
    if len > remaining:
      raise other("sparse file consumed more data than the header listed")
    remaining -= len
    entry.data.add EntryIo(kind: eiData, remaining: len)
  let h = entry.header
  for i in 0 ..< 4: addBlock(h.toOpenArray(386 + 24 * i, 386 + 24 * i + 23))
  if h[482] == 1:
    var ext: Header
    ext[504] = 1
    while ext[504] == 1:
      if not self.source.tryReadAll(ext): raise other("failed to read extension")
      self.nextHeader += blockSize
      for i in 0 ..< 21: addBlock(ext.toOpenArray(24 * i, 24 * i + 23))
  var realSize: uint64
  try: realSize = numField(h.toOpenArray(483, 494))
  except TarError as err:
    # `GnuHeader::fullname_lossy`: the ustar-style prefix is not used by GNU
    raise other(err.msg & " when getting real_size for " & lossy(truncate(h.toOpenArray(0, 99))))
  if cur != realSize: raise other("mismatch in sparse file chunks and size in header")
  entry.size = cur
  if remaining > 0: raise other("mismatch in sparse file chunks and entry size in header")

proc nextEntry(self: Archive): Option[Entry] =
  var longName, longLink, pax: Option[seq[byte]]
  var processed = 0
  while true:
    inc processed
    let raw = self.nextEntryRaw(pax)
    if raw.isNone:
      if processed > 1:
        raise other("members found describing a future member but no future member found")
      return none(Entry)
    let entry = raw.get
    let recognised = entry.header.isGnu or entry.header.isUstar
    let kind = entry.header.entryType
    if recognised and kind == etGnuLongName:
      if longName.isSome: raise other("two long name entries describing the same member")
      longName = some(entry.readAll); continue
    if recognised and kind == etGnuLongLink:
      if longLink.isSome: raise other("two long name entries describing the same member")
      longLink = some(entry.readAll); continue
    if recognised and kind == etXHeader:
      if pax.isSome: raise other("two pax extensions entries describing the same member")
      pax = some(entry.readAll); continue
    entry.longPathname = longName
    entry.longLinkname = longLink
    entry.paxExtensions = pax
    self.parseSparseHeader(entry)
    return some(entry)

proc next*(self: Archive): Option[Entry] =
  ## The next entry, none at the end; raises `TarError`. After a problem the
  ## archive is done, as the crate's iterator.
  if self.done: return none(Entry)
  try:
    result = self.nextEntry()
  except TarError:
    self.done = true
    raise
  if result.isNone: self.done = true

proc entries*(self: Archive): Archive =
  ## `Archive::entries`: only from the start of the archive.
  if self.source.pos != 0:
    raise other("cannot call entries unless archive is at position 0")
  self

func dropTrailingNul(bytes: seq[byte]): seq[byte] =
  if bytes.len > 0 and bytes[^1] == 0: bytes[0 ..< ^1] else: bytes

func pathBytes*(self: Entry): seq[byte] =
  ## `EntryFields::path_bytes`: a GNU long name, a pax `path`, or the header's.
  if self.longPathname.isSome: return dropTrailingNul(self.longPathname.get)
  if self.paxExtensions.isSome:
    for ext in paxExtensions(self.paxExtensions.get):
      if ext.isSome and ext.get[0] == @("path".toOpenArrayByte(0, 3)):
        return ext.get[1]
  self.header.pathBytes

func path*(self: Entry): string = self.pathBytes.toStr
  ## On Unix a path is its bytes (`bytes2path` cannot fail).

proc linkNameBytes*(self: Entry): Option[seq[byte]] =
  if self.longLinkname.isSome: return some(dropTrailingNul(self.longLinkname.get))
  if self.paxExtensions.isSome:
    let value = paxBytes(self.paxExtensions.get, "linkpath")
    if value.isSome: return value
  self.header.linkNameBytes

# -- Unpacking ----------------------------------------------------------------------------

proc lexists(path: string): bool =
  ## `symlink_metadata().is_ok()`
  var st: Stat
  lstat(path.cstring, st) == 0

func rustComponents(path: string): seq[string] =
  ## `Path::components` on Unix: "/" for the root, "." only when it leads,
  ## no empty parts.
  if path.startsWith('/'): result.add "/"
  let parts = path.split('/')
  for i, part in parts:
    if part.len == 0: continue
    if part == "." and not (i == 0 and not path.startsWith('/')): continue
    result.add part

func samePath*(a, b: string): bool =
  ## `Path == Path`: equal components.
  rustComponents(a) == rustComponents(b)

proc components(path: string): seq[string] =
  ## `Path::components` on Unix, without the root and `.` parts it yields.
  for part in path.split('/'):
    if part.len > 0 and part != ".": result.add part

func startsWithPath(path, base: string): bool =
  ## `Path::starts_with`: by whole components.
  let a = components(path)
  let b = components(base)
  if b.len > a.len or (base.startsWith('/') != path.startsWith('/')): return false
  for i in 0 ..< b.len:
    if a[i] != b[i]: return false
  true

proc canonicalize(path: string): string =
  ## `fs::canonicalize`, raising Rust's text for the error.
  let resolved = realpath(path.cstring, nil)
  if resolved == nil: raise other(osText(osLastError()))
  result = $resolved
  cfree(resolved)

proc createDirAll(path: string) =
  ## `fs::create_dir_all`
  if path.len == 0 or dirExists(path): return
  let parent = path.parentDir
  if parent.len > 0 and parent != path: createDirAll(parent)
  if mkdir(path.cstring, 0o777) != 0:
    let code = osLastError()
    if not dirExists(path): raise other(osText(code))

proc validateInsideDst(dst, fileDst: string): string =
  var canonParent, canonTarget: string
  try: canonParent = canonicalize(fileDst)
  except TarError as err: raise other(err.msg & " while canonicalizing " & fileDst)
  try: canonTarget = canonicalize(dst)
  except TarError as err: raise other(err.msg & " while canonicalizing " & dst)
  if not canonParent.startsWithPath(canonTarget):
    raise other("trying to unpack outside of destination path: " & canonTarget)
  canonTarget

proc parentPath(path: string): Option[string] =
  ## `Path::parent`
  var p = path
  while p.len > 1 and p.endsWith('/'): p.setLen(p.len - 1)
  if p.len == 0 or p == "/": return none(string)
  let slash = p.rfind('/')
  if slash < 0: some("")
  elif slash == 0: some("/")
  else: some(p[0 ..< slash])

proc ensureDirCreated(dst, dir: string) =
  var ancestor = dir
  var toCreate: seq[string]
  while not lexists(ancestor):
    toCreate.add ancestor
    let parent = parentPath(ancestor)
    if parent.isNone or parent.get.len == 0: break
    ancestor = parent.get
  for i in countdown(toCreate.high, 0):
    let parent = parentPath(toCreate[i])
    if parent.isSome: discard validateInsideDst(dst, parent.get)
    createDirAll(toCreate[i])

proc unpackDir(dst: string) =
  if mkdir(dst.cstring, 0o777) != 0:
    let code = osLastError()
    var st: Stat
    if code == OSErrorCode(EEXIST) and lstat(dst.cstring, st) == 0 and S_ISDIR(st.st_mode):
      return
    raise other(osText(code) & " when creating dir " & dst)

proc setPerms(dst: string, fd: cint, mode: uint32) =
  let m = Mode(mode and 0o777)
  let failed = if fd >= 0: fchmod(fd, m) != 0 else: chmod(dst.cstring, m) != 0
  if failed: raise other("failed to set permissions to " & octText(mode) & " for `" & dst & "`")

proc setPermsFromHeader(dst: string, fd: cint, h: Header) =
  ## `set_perms_ownerships`: a broken mode field is skipped.
  var mode: uint32
  try: mode = h.mode
  except TarError: return
  setPerms(dst, fd, mode)

proc fileMtime(h: Header): Option[int64] =
  ## `get_mtime`: none for a broken field, and 1 for a 0 mtime.
  try:
    var m = h.mtime
    if m == 0: m = 1
    some(cast[int64](m))
  except TarError: none(int64)

proc times(mtime: int64): array[2, Timespec] =
  result[0].tv_sec = posix.Time(mtime)
  result[1] = result[0]

proc unpackFile(self: Entry, targetBase: string, dst: string) =
  ## `EntryFields::unpack`
  let kind = self.header.entryType
  if kind == etDirectory:
    unpackDir(dst)
    setPermsFromHeader(dst, -1, self.header)
    return
  elif kind in {etLink, etSymlink}:
    let src = self.linkNameBytes
    if src.isNone:
      raise other("hard link listed for " & lossy(self.header) & " but no link name found")
    let source = src.get.toStr
    if source.len == 0:
      raise other("symlink destination for " & lossy(self.header) & " is empty")
    if kind == etLink:
      let linkSrc = if source.startsWith('/'): source else: targetBase / source
      discard validateInsideDst(targetBase, linkSrc)
      if link(linkSrc.cstring, dst.cstring) != 0:
        raise other(osText(osLastError()) & " when hard linking " & linkSrc & " to " & dst)
    else:
      if symlink(source.cstring, dst.cstring) != 0:
        var code = osLastError()
        if code == OSErrorCode(EEXIST):
          if unlink(dst.cstring) != 0 or symlink(source.cstring, dst.cstring) != 0:
            code = osLastError()
          else: code = OSErrorCode(0)
        if int(code) != 0:
          raise other(osText(code) & " when symlinking " & source & " to " & dst)
      let mtime = self.header.fileMtime
      if mtime.isSome:
        var t = times(mtime.get)
        if utimensat(atFdcwd, dst.cstring, addr t[0], atSymlinkNofollow) != 0:
          raise other("failed to set mtime for `" & dst & "`")
    return
  elif kind in {etXGlobalHeader, etXHeader, etGnuLongName, etGnuLongLink}:
    return

  if not self.header.isUstar and self.pathBytes.len > 0 and self.pathBytes[^1] == byte('/'):
    unpackDir(dst)
    setPermsFromHeader(dst, -1, self.header)
    return

  # Any other type is a regular file (POSIX).
  var fd: cint = -1
  try:
    fd = open(dst.cstring, O_WRONLY or O_CREAT or O_EXCL or O_CLOEXEC, 0o666)
    if fd < 0:
      let code = osLastError()
      if code != OSErrorCode(EEXIST): raise other(osText(code))
      if unlink(dst.cstring) != 0 and osLastError() != OSErrorCode(ENOENT):
        raise other(osText(osLastError()))
      fd = open(dst.cstring, O_WRONLY or O_CREAT or O_EXCL or O_CLOEXEC, 0o666)
      if fd < 0: raise other(osText(osLastError()))
    var buf = newSeq[byte](8192)
    while self.data.len > 0:
      let io = self.data[0]
      self.data.delete(0)
      case io.kind
      of eiData:
        var left = io.remaining
        var copied = 0'u64
        while left > 0:
          let n = self.archive.source.read(buf, 0, int(min(left, uint64(buf.len))))
          if n == 0: break
          var written = 0
          while written < n:
            let w = posix.write(fd, addr buf[written], n - written)
            if w < 0: raise other(osText(osLastError()))
            written += w
          left -= uint64(n); copied += uint64(n)
        if copied != io.remaining: raise other("failed to write entire file")
      of eiPad:
        let size = lseek(fd, Off(io.remaining), SEEK_CUR)
        if size < 0 or ftruncate(fd, size) != 0: raise other(osText(osLastError()))
  except TarError, OSError:
    if fd >= 0: discard close(fd)
    raise other("failed to unpack `" & lossy(self.header.pathBytes) & "` into `" & dst & "`")
  try:
    let mtime = self.header.fileMtime
    if mtime.isSome:
      var t = times(mtime.get)
      if futimens(fd, addr t[0]) != 0:
        raise other("failed to set mtime for `" & dst & "`")
    setPermsFromHeader(dst, fd, self.header)
  finally:
    discard close(fd)

proc unpackIn*(self: Entry, dst: string): bool =
  ## `Entry::unpack_in`: false when the entry is skipped (a `..` part, or no
  ## parent).
  var fileDst = dst
  for part in self.path.split('/'):
    if part.len == 0 or part == ".": continue
    if part == "..": return false
    fileDst = fileDst / part
  if fileDst == dst: return true
  let parent = parentPath(fileDst)
  if parent.isNone: return false
  try: ensureDirCreated(dst, parent.get)
  except TarError, OSError: raise other("failed to create `" & parent.get & "`")
  let canonTarget = validateInsideDst(dst, parent.get)
  try: self.unpackFile(canonTarget, fileDst)
  except TarError, OSError: raise other("failed to unpack `" & fileDst & "`")
  true

proc unpack*(self: Archive, destination: string) =
  ## `Archive::unpack`: every entry under `destination`, directories last,
  ## deepest first.
  if not lexists(destination):
    try: createDirAll(destination)
    except TarError, OSError: raise other("failed to create `" & destination & "`")
  var dst = destination
  try: dst = canonicalize(destination) except TarError: discard
  var directories: seq[Entry]
  let entries = self.entries
  while true:
    var entry: Option[Entry]
    try: entry = entries.next
    except TarError: raise other("failed to iterate over archive")
    if entry.isNone: break
    if entry.get.header.entryType == etDirectory: directories.add entry.get
    else: discard entry.get.unpackIn(dst)
  directories.sort(proc (a, b: Entry): int = cmpBytes(b.pathBytes, a.pathBytes))
  for dir in directories: discard dir.unpackIn(dst)
