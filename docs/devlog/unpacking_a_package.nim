## devlog: 8 Dec 2026 ZP | Unpacking a Hex package | A Hex package is a tar file with a gzipped tar inside. The port now downloads it into Gleam's cache and unpacks it as Gleam does, with a port of Rust's tar crate, and leaves the same files on disk on 306 real packages, 600 broken ones and 27 crafted to misbehave.
## kind: port
import std/[json, os, strformat, strutils, tables, tempfiles]
import nimib
import tabelline, tabelline/nimib
import ../blocks, ../site
import ../../src/gleam_in_nim/[flate, tar]

nbInit
nb.usePost()

let
  root = docsDir.parentDir
  dataDir = docsDir / "devlog" / "data" / "unpacking_a_package"
  data = parseFile(dataDir / "differential.json")
  mutants = parseFile(dataDir / "mutants.json")
  fixture = root / "tests" / "golden" / "hexpm" / "gleam_stdlib-0.14.0.tar"

proc codeLines(path: string): int =
  for line in readFile(path).splitLines:
    let t = line.strip
    if t.len > 0 and not t.startsWith("#"): inc result

proc count(group: string, field = "cases"): int = data[field]{group}.getInt

let
  tarLines = codeLines(root / "src" / "gleam_in_nim" / "tar.nim")
  hexLines = codeLines(root / "src" / "gleam_in_nim" / "hex.nim")
  total = count("real") + count("broken") + count("crafted")
  identical = count("real", "identical") + count("broken", "identical") +
    count("crafted", "identical")
  caught = mutants["caught"].getInt
  first = mutants["first_round"]
  second = mutants["second_round"]
  firstCaught = first["caught"].getInt
  firstPlanted = firstCaught + first["survived"].getInt
  planted = caught + mutants["survived"].getInt

nbText: fmt"""
## The short version

- **What**: the second half of getting a package from Hex. After
  [reading the registry](../reading-the-hex-registry/), Gleam downloads a release's tarball
  into a cache shared by all projects, checks it against the checksum in `manifest.toml`, and
  unpacks the package's files into `build/packages/<name>`. That is `Downloader` in
  `compiler-core/src/hex.rs`, now `hex.nim` ({hexLines} lines).
- **The hard part is tar**. Gleam reads tar files with the Rust crate `tar`, and what that
  crate does is what a user sees: which files are written, their modes and dates, which entries
  are refused as unsafe, and the error text when an archive is broken. Nim's standard library
  has no tar reader, so the reading half of the crate is ported: `tar.nim`, {tarLines} lines
  ([decision 0020](../../decisions/#0020-tar-archives-are-read-by-a-port-of-the-tar-crate)).
- **Checked against Gleam itself**: {total} packages unpacked by gleam-core's `Downloader` and
  by the port's, one after the other into the same place, then compared file by file (type,
  mode, bytes, date, link target) and by what `gleam` prints: **{identical} of {total}
  identical**. Of them {count("real")} are real packages from Hex, {count("broken")} are real
  packages with bytes changed or cut, and {count("crafted")} are made to misbehave.
- **Is the test sharp?** {planted} small bugs planted one at a time in the port; the test
  caught {caught}.

## A tar file, from the beginning

A tar file is a row of 512-byte blocks. Each file in it is one header block, then the file's
bytes, padded to a whole block. The header is plain text in fixed places: the name in the first
100 bytes, then the mode, owner, size and date as octal numbers written in ASCII, a checksum
(the sum of the header's bytes), and a type: a file, a directory, a link. Two blocks of zeros
end the archive. That is all of the 1979 format; later ones bolt on longer names (a `prefix`
field in *ustar*, a fake entry holding the next entry's name in GNU tar, `key=value` records in
*pax*).

A Hex tarball is two tar files, one inside the other. Here is the one in upstream's test
files, read by the port:
"""

let outerBytes = cast[seq[byte]](readFile(fixture))
var contents: seq[byte]

nbCode:
  let outer = newArchive(outerBytes)
  while true:
    let entry = outer.next
    if entry.isNone: break
    let e = entry.get
    echo e.path.alignLeft(16), " ", ($e.header.entryType)[2 .. ^1].toLowerAscii, ", ", e.size, " bytes"
    if e.path == "contents.tar.gz": contents = e.readAll

nbText: """
`VERSION`, `CHECKSUM` and `metadata.config` describe the release; the files are in
`contents.tar.gz`. Gleam looks only for that one, gunzips it on the fly, and unpacks what is
inside:
"""

nbCode:
  let inner = newArchive(gunzip(contents))
  var shown = 0
  while shown < 5:
    let e = inner.next.get
    echo e.path.alignLeft(28), " mode ", toOct(int(e.header.mode), 3), "  mtime ", e.header.mtime
    inc shown

nbText: """
Mode `666` and the date `946684800`, which is 1 January 2000: the tool that built this
package wrote every file the same way, so that the same sources always make the same tarball.
Gleam keeps both on disk (a mode keeps only its permission bits, and the crate refuses to give
a file the date 0, making it 1).

## Four things the crate does that a port must do too

**It writes nothing outside the package's directory.** An entry named `../x` is skipped
without a word. A link entry may point anywhere, but writing *through* it is refused:
before each file, the crate resolves the directory it would land in and checks that it is
still inside. A hard link must point inside too. These are old attacks on tar (the crate's
source cites four CVEs from 2001 to 2007), and the crafted packages below try them.

**It unpacks directories last, deepest first.** A directory entry may say "read only"; if it
were made first, the files inside could not be written. So files go first (their directories
made as needed), and the directory entries come at the end, sorted so that `a/b` gets its mode
before `a`.

**A broken file stops it where it is.** Files unpacked before the problem stay on disk. Gleam
then deletes the whole package directory, so that the next build does not take half a package
for a whole one, and prints the error.

**It reads gzip lazily, and stops early.** This one surprised me. The tar reader stops at the
first block of zeros, and the gzip reader only checks its checksum (the CRC-32 in the last
eight bytes) when someone reads past the end of the data. Nobody does: a package whose
`contents.tar.gz` has a wrong CRC is unpacked by Gleam without a complaint. The port's gzip
reader checked the CRC first, so it refused packages that Gleam accepts. The fix is
`gunzipPrefix`: decode what can be decoded, keep the problem aside, and raise it only to a
read that gets there.
"""

nbCode:
  var broken = contents
  broken[^5] = broken[^5] xor 0xff  # a wrong CRC-32
  try:
    discard gunzip(broken)
  except FlateError as error:
    echo "gunzip:       ", error.msg
  let (decoded, failure) = gunzipPrefix(broken)
  let dir = createTempDir("gleam_in_nim_", "_unpack")
  newArchive(Source(data: decoded, failure: failure)).unpack(dir)
  echo "gunzipPrefix: unpacked ", decoded.len, " bytes; the problem, never read: ", failure
  removeDir(dir)

nbNote("""The broken cases of the test include this one (`gzip-trailer`): Gleam and the port both
unpack the package and say nothing. The CRC does count when the inner tar has no end blocks: then
the tar reader reads to the end of the gzip data, meets the bad CRC, and the package fails (the
crafted case `no-end-bad-crc`). A package from Hex cannot arrive with a bad CRC anyway: the
SHA-256 of the whole tarball is checked when it is downloaded.""", nkGleam, "A gzip error that rarely surfaces")

type CraftedRow = object
  craftedCase, gleamSays: string
  filesOnDisk: int
var craftedRows: seq[CraftedRow]
for name, row in data["crafted"]:
  craftedRows.add CraftedRow(craftedCase: name, gleamSays: row["result"].getStr,
    filesOnDisk: row["files"].getInt)
let crafted = tabella(craftedRows, rownameCol = "craftedCase"):
  tabHeader "The crafted packages", "what Gleam and the port do with each"
  tabSourceNote "`ok true`: unpacked. Otherwise the title of the error printed. Links are not counted as files."
  optCssTheme()

nbText: fmt"""
## The packages made to misbehave

Each is a Hex tarball written by `tests/differential/tar/cases.py` with Python's `tarfile`,
whose inner tar holds what real packages rarely do. Both sides do the same thing on all
{count("crafted")}; here is what that is:
"""

nbTable crafted

nbText: fmt"""
`dot-dot`, `absolute`, `symlink-out` and the `hardlink-out` cases are the safety rules at work:
the `..` entries are skipped, the absolute ones land inside, and a file written through a link
that leaves the directory, or a hard link to a file outside it, is refused, which fails the
package. `ro-dir-empty-child` is why directories come last and deepest first. `odd-types` shows
a rule from POSIX: an entry of a type the crate does not unpack (a device, a FIFO, an unknown
letter) is written as a plain file. `v7-trailing-slash` is the oldest rule in the crate: in a
pre-POSIX header, a name ending in `/` is a directory.

## How the test works

`tests/differential/tar/run.sh` builds a Rust driver over gleam-core of the pinned snapshot
(`Downloader::extract_package_from_cache`, gleam-cli's file system, and `Untar` copied from
gleam-cli, whose module is private) and a Nim driver over the port. Both read the same
packages from a cache directory and unpack each one into the same project, one side after the
other; Python lists what is on disk after each side. The broken packages change bytes in the
outer tar, in the gzip file, or in the inner tar (in a header, with its checksum fixed or
not), or cut one of them short, with a fixed seed. Seeds 1, 2 and 3 all give
{identical} of {total}.

`mutants.sh` plants each bug of `mutants.txt` in turn (a wrong permission mask, directories in
the wrong order, `..` followed, pax names ignored, error texts changed, the cleanup after a
failure dropped, the lazy gzip made strict, and so on) and runs the test again.

The first round caught {firstCaught} of {firstPlanted}. Each survivor was a blind spot of the
test, and each now has a case: directories in the wrong order cannot fail as root, which is
who runs the test in the sandbox, so the drivers now run as the user `nobody`
(`ro-dir-empty-child`); a GNU long name keeps a NUL at its end that the operating system
ignores but an error message shows (`long-gnu-clash`); the hard link out of the directory
pointed at a file that did not exist (`hardlink-out-exists`); no case had a number in base 256
(`base256-mtime`), or an outer name equal to `contents.tar.gz` only as a path
(`contents-trailing-slash`); and the gzip CRC counts only when the tar reader gets to the end
(`no-end-bad-crc`). One survivor was no bug at all (what `unpackIn` returns, which nobody
reads) and was dropped.

The second round caught {second["caught"].getInt} of {planted}. The one left was the base-256
date, and this time the bug was in the test: the date, 9,000,000,000 seconds after 1970 (the
year 2255), was later than the start of the run, and the test reads any such date as "the file
was just written", which is what a broken date field leaves. Now only the hour after the start
counts as just written, and """ & (if mutants["survivors"].len == 0:
  fmt"all {planted} are caught." else:
  fmt"{caught} of {planted} are caught; the survivors are listed in `mutants.txt`, with why.")

nbText: """
## What this changes for the port

- New: `tar.nim` (the reading side of the tar crate), `hex.nim` (`Downloader`),
  `io/tar_http.nim` (the traits `HttpClient` and `TarUnpacker`), `cli/dependencies.nim` (its
  `Untar`), and the errors `ExpandTar`, `DownloadPackageError` and `Http` in `error.nim`.
  `flate.nim` gains `gunzipPrefix`; the file systems gain `reader`.
- [Decision 0020](../../decisions/#0020-tar-archives-are-read-by-a-port-of-the-tar-crate):
  tar is ported from the crate, not taken from a package or the `tar` command.
- Next in this step: sending requests for real (HTTPS through the system's OpenSSL), then
  `dependencies.rs`: resolving, writing `manifest.toml`, downloading, and the commands
  `gleam deps download`, `add`, `remove` and `update`.

## Sources

- `compiler-core/src/hex.rs`, `compiler-core/src/io.rs` and `compiler-cli/src/dependencies.rs`
  in [gleam-lang/gleam v1.19.2](https://github.com/gleam-lang/gleam/tree/v1.19.2).
- The crate [tar 0.4.46](https://github.com/alexcrichton/tar-rs/tree/0.4.46) by Alex Crichton
  and contributors: `src/archive.rs`, `src/entry.rs`, `src/header.rs`, `src/pax.rs`.
- [Hex's tarball specification](https://github.com/hexpm/specifications/blob/main/package_tarball.md).
- In this repository: `src/gleam_in_nim/tar.nim`, `hex.nim`, `tests/test_hex_downloader.nim`,
  `tests/differential/tar/`.
"""

nbSave
