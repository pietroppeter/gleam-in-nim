# The port's side of tests/differential/tar (src/main.rs is the reference's):
# for each line of stdin, `CHECKSUM<TAB>PROJECT_ROOT<TAB>PACKAGE`, unpack the
# cached tarball with hex.nim's `Downloader` and print `ok true|false`, or
# `error` and the error as `gleam` prints it, escaped as Rust's
# `escape_default`.
import std/[options, strutils, unicode]
import gleam_in_nim/[error, hex, hexpm, io, manifest, paths]
import gleam_in_nim/cli/[fs, dependencies]

proc escapeDefault(s: string): string =
  for r in s.runes:
    case int(r)
    of 9: result.add "\\t"
    of 13: result.add "\\r"
    of 10: result.add "\\n"
    of 0x27: result.add "\\'"
    of 0x22: result.add "\\\""
    of 0x5c: result.add "\\\\"
    of 0x20 .. 0x21, 0x23 .. 0x26, 0x28 .. 0x5b, 0x5d .. 0x7e: result.add char(int(r))
    else: result.add "\\u{" & toHex(int(r)).strip(trailing = false, chars = {'0'}).toLowerAscii & "}"

proc unhex(s: string): seq[byte] =
  for i in countup(0, s.len - 2, 2): result.add byte(parseHexInt(s[i .. i + 1]))

for line in stdin.lines:
  let parts = line.split('\t')
  let downloader = newDownloader(newProjectIO(), newProjectIO(), HttpClient(), newUntar(),
    none(Credentials), newProjectPaths(parts[1]))
  let package = ManifestPackage(name: parts[2], buildTools: @["gleam"],
    source: ManifestPackageSource(kind: mpsHex,
      vHex: ManifestPackageSourceHex(outerChecksum: Base16Checksum(bytes: unhex(parts[0])))))
  try:
    echo "ok ", downloader.extractPackageFromCache(package)
  except CompileFailure as failure:
    echo "error ", escapeDefault(failure.error.prettyString)
  except FileIoFailure as failure:
    echo "error ", escapeDefault(Error(kind: ekFileIo, vFileIo: failure.error).prettyString)
