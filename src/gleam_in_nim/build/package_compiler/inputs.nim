## port-part-of: compiler-core/src/build/package_compiler.rs
## (what the loaders share with the compiler: `CacheMetadata`, `Input`, `UncompiledModule`, `CachedModule`, `Loaded`, `CachedWarnings`)
#
# SPDX-License-Identifier: Apache-2.0
# SPDX-FileCopyrightText: 2021 The Gleam contributors
# Ported to Nim from gleam-lang/gleam v1.19.2 (commit ed41eace),
# compiler-core/src/build/package_compiler.rs.

## What the package loader hands to the package compiler: each module either
## new (its source parsed) or cached, and the `.cache_meta` file that decides
## which.
##
## A leaf module (decision 0014, module cycles): upstream the loaders use these
## types of package_compiler.rs and package_compiler.rs uses the loaders.
##
## The `.cache_meta` file of a module is what the package loader needs to
## decide, without reading the module's interface, whether the cache can be
## used. It is written with bitcode's serde serializer (`bitcode.nim`); this
## module walks the struct in the order serde does, so the buffers come out in
## bitcode's order.

import std/[algorithm, tables, times]
import ../../[ast, bitcode, build, src_span]
import ../../parse/extra
import ../../typ/module_interface

type
  UncompiledModule* = object
    path*: string
    name*: string
    code*: string
    mtime*: Time
    origin*: Origin
    package*: string
    dependencies*: seq[(string, SrcSpan)]
    ast*: UntypedModule
    extra*: ModuleExtra

  CachedModule* = object
    name*: string
    origin*: Origin
    dependencies*: seq[(string, SrcSpan)]
    sourcePath*: string

  InputKind* = enum
    inNew
    inCached

  Input* = object
    case kind*: InputKind
    of inNew: vNew*: ref UncompiledModule ## its `module`
    of inCached: vCached*: CachedModule ## its `module`

  Loaded* = object
    toCompile*: seq[UncompiledModule]
    cached*: seq[ModuleInterface]

  CachedWarnings* = enum
    cwUse
    cwIgnore

func name*(self: Input): string =
  case self.kind
  of inNew: self.vNew.name
  of inCached: self.vCached.name

func sourcePath*(self: Input): string =
  case self.kind
  of inNew: self.vNew.path
  of inCached: self.vCached.sourcePath

func dependencies*(self: Input): seq[string] =
  case self.kind
  of inNew:
    for (name, _) in self.vNew.dependencies: result.add name
  of inCached:
    for (name, _) in self.vCached.dependencies: result.add name

func shouldUse*(self: CachedWarnings): bool = self == cwUse

type CacheMetadata* = object
  mtime*: Time
  codegenPerformed*: bool
  dependencies*: seq[(string, SrcSpan)]
  fingerprint*: SourceFingerprint
  lineNumbers*: LineNumbers

func toBinary*(self: CacheMetadata): seq[uint8] =
  ## `CacheMetadata::to_binary`. The fields of a struct are a tuple to bitcode,
  ## so each scalar field is a buffer of one value; the elements of a list
  ## share the buffers of their type's fields, which exist only when the list
  ## has elements. `SystemTime` is a struct of seconds and nanoseconds since
  ## the epoch; `SourceFingerprint` is a newtype, so just its `u64`.
  var w: Writer
  w.packInts([uint64(self.mtime.toUnix)], 64)
  w.packInts([uint64(self.mtime.nanosecond)], 32)
  w.packBools([self.codegenPerformed])
  w.packLengths([self.dependencies.len])
  if self.dependencies.len > 0:
    var names: seq[string]
    var starts, ends: seq[uint64]
    for (name, span) in self.dependencies:
      names.add name
      starts.add uint64(span.start)
      ends.add uint64(span.stop)
    w.packStrs(names)
    w.packInts(starts, 32)
    w.packInts(ends, 32)
  w.packInts([self.fingerprint.value], 64)
  let lines = self.lineNumbers
  w.packLengths([lines.lineStarts.len])
  if lines.lineStarts.len > 0:
    var starts: seq[uint64]
    for s in lines.lineStarts: starts.add uint64(s)
    w.packInts(starts, 32)
  w.packInts([uint64(lines.length)], 32)
  w.packLengths([lines.mapping.len])
  if lines.mapping.len > 0:
    # Upstream's map is a `HashMap`, written in its own random order; the port
    # writes it by offset (decision 0012). The size is the same either way.
    var offsets: seq[int]
    for offset in lines.mapping.keys: offsets.add offset
    offsets.sort()
    var keys, utf8, utf16: seq[uint64]
    for offset in offsets:
      keys.add uint64(offset)
      utf8.add uint64(lines.mapping[offset].lengthUtf8)
      utf16.add uint64(lines.mapping[offset].lengthUtf16)
    w.packInts(keys, 64)
    w.packInts(utf8, 8)
    w.packInts(utf16, 8)
  w.bytes

proc fromBinary*(bytes: openArray[uint8]): CacheMetadata =
  ## `CacheMetadata::from_binary`. Raises `BitcodeError` when the bytes are not
  ## a `CacheMetadata` (upstream returns `Err(())`).
  var r = initReader(bytes)
  let secs = r.unpackInts(1, 64)[0]
  let nanos = r.unpackInts(1, 32)[0]
  if nanos >= 1_000_000_000'u64 or secs > uint64(high(int64)):
    raise newException(BitcodeError, "invalid SystemTime")
  result.mtime = initTime(int64(secs), int(nanos))
  result.codegenPerformed = r.unpackBools(1)[0]
  let deps = r.unpackLengths(1)[0]
  if deps > 0:
    let names = r.unpackStrs(deps)
    let starts = r.unpackInts(deps, 32)
    let ends = r.unpackInts(deps, 32)
    for i in 0 ..< deps:
      result.dependencies.add (names[i], SrcSpan(start: int(starts[i]), stop: int(ends[i])))
  result.fingerprint = SourceFingerprint(value: r.unpackInts(1, 64)[0])
  let lines = r.unpackLengths(1)[0]
  if lines > 0:
    for s in r.unpackInts(lines, 32): result.lineNumbers.lineStarts.add int(s)
  result.lineNumbers.length = int(r.unpackInts(1, 32)[0])
  let mapped = r.unpackLengths(1)[0]
  if mapped > 0:
    let keys = r.unpackInts(mapped, 64)
    let utf8 = r.unpackInts(mapped, 8)
    let utf16 = r.unpackInts(mapped, 8)
    for i in 0 ..< mapped:
      result.lineNumbers.mapping[int(keys[i])] =
        Character(lengthUtf8: uint8(utf8[i]), lengthUtf16: uint8(utf16[i]))
  r.expectEof()
