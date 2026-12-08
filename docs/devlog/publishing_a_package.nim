## devlog: 8 Dec 2026 ZZ | Publishing a package: the tarball | Before gleam publish talks to Hex, it packs the package into a tarball with a checksum. The port now packs the same bytes, which meant finding out which compressor Gleam really uses (not the one we guessed) and copying how it is fed, piece by piece.
## kind: port
import std/[json, os, sequtils, strformat, strutils]
import nimib
import tabelline, tabelline/nimib
import ../blocks, ../site
import ../../src/gleam_in_nim/[flate, gz_encoder, tar_builder]
import ../../src/gleam_in_nim/crypto/sha2

nbInit
nb.usePost()

let
  root = docsDir.parentDir
  dataDir = docsDir / "devlog" / "data" / "publishing_a_package"
  deflateData = parseFile(dataDir / "deflate.json")
  tarData = parseFile(dataDir / "tarwrite.json")
  zipData = parseFile(dataDir / "zip.json")
  hexData = parseFile(dataDir / "hex.json")
  corpusData = parseFile(dataDir / "corpus.json")
  fiveRuns = parseFile(dataDir / "five_runs.json")

proc codeLines(path: string): int =
  for line in readFile(path).splitLines:
    let t = line.strip
    if t.len > 0 and not t.startsWith("#"): inc result

proc n(data: JsonNode, key: string): int = data[key].getInt

let
  deflateLines = codeLines(root / "src" / "gleam_in_nim" / "zlib_rs" / "deflate.nim")
  tarLines = codeLines(root / "src" / "gleam_in_nim" / "tar_builder.nim")
  publishLines = codeLines(root / "src" / "gleam_in_nim" / "cli" / "publish.nim")
  built = hexData.n("identical") + hexData.n("requirementOrder") +
    corpusData.n("identical") + corpusData.n("requirementOrder")
  sameBytes = hexData.n("identical") + corpusData.n("identical")
  packages = hexData.n("packages") + corpusData.n("packages")
  sameError = hexData.n("sameError") + corpusData.n("sameError")
  different = hexData.n("different") + corpusData.n("different")
  checksums = fiveRuns["checksums"]

nbText: fmt"""
## The short version

- **What**: the first part of `gleam publish`. Before it asks Hex for anything, Gleam checks
  the package (a README, no `todo`, a licence, a real version...), builds it, and packs it into
  a *tarball*: a tar file holding the package's files and a checksum over all of it. That is
  most of `compiler-cli/src/publish.rs`, now `cli/publish.nim` ({publishLines} lines), and
  `gleam export hex-tarball` writes that tarball to `build/` without publishing.
- **The bytes must be Gleam's**, or the checksum is not. That needs the same tar writer (the
  crate `tar`, now `tar_builder.nim`, {tarLines} lines) and the same compressor. The
  compressor turned out to be zlib-rs, a Rust port of zlib-ng, and not the one Rust's flate2
  uses by default: `zlib_rs/deflate.nim`, {deflateLines} lines
  ([decision 0022](../../decisions/#0022-gleam-compresses-with-zlib-rs-and-so-does-the-port)).
- **Checked**: each piece against the Rust crates themselves, and the whole tarball against
  the reference `gleam` on {packages} real packages and projects. Every tarball both sides
  built ({built}) has the same files, the same metadata and the same compressed bytes;
  {sameBytes} are identical to the last byte, and the others differ only in the order of
  their requirements, which is random in Gleam itself: five runs of the reference on one
  package gave {checksums.len} different checksums. The other {sameError} stop with the
  same error on both sides; {different} differ.
- **And escripts**: `gleam export escript` writes a zip of deflated files. The port stored
  them, uncompressed; it now deflates them through the same compressor, and the archive is the
  one the crate `zip` writes ({zipData.n("identical")} of {zipData.n("specs")} archives
  identical).
- **Not checked live**: nothing here talks to Hex. Uploading, signing in and the account
  commands are the next part, tested against recorded answers only.

## What a Hex package is

A Hex package is a tar file (an archive format older than most of us: a 512-byte header per
file, then the file, padded to 512 bytes) with four files in it
([Hex's specification](https://github.com/hexpm/specifications/blob/main/package_tarball.md)):

- `VERSION`: the text `3`.
- `metadata.config`: the name, version, description, licences, links, requirements and the
  list of files, written as Erlang terms (a format Hex reads with Erlang's `file:consult`).
- `contents.tar.gz`: the package's files, a tar compressed with gzip.
- `CHECKSUM`: the SHA-256 of the three above, one after the other, in upper-case hex.

Hex stores the checksum, and every `manifest.toml` that locks this version stores it too. So a
tarball with other bytes is, as far as Hex and every project are concerned, another package.
For the port that sets the bar: not "a tarball that unpacks to the same files", but the same
bytes. Here is the smallest one, made by the port's tar writer and gzip encoder:
"""

nbCode:
  # contents.tar.gz: one file, written from memory as Gleam writes generated files
  var contents: seq[byte]
  var encoder = newGzEncoder()
  var tarball = newBuilder(proc (data: openArray[byte]) = encoder.write(data))
  var header = newGnuHeader()
  header.setMode(0o600)
  let source = "pub fn main() { echo 1 }\n"
  header.setSize(uint64(source.len))
  header.setCksum()
  tarball.appendData(header, "src/tiny.gleam", source)
  tarball.finish()
  contents = encoder.finish()
  echo "contents.tar.gz: ", contents.len, " bytes, starting ",
    contents[0 ..< 10].mapIt(it.toHex(2)).join(" ")
  echo "unpacked again:  ", gunzip(contents).len, " bytes of tar (header, data, padding, end)"

nbText: """
The ten bytes at the start are the gzip header as flate2 writes it: the magic `1f 8b`,
method 8 (DEFLATE), no flags, a modification time of zero, and `ff` for "unknown operating
system". After them comes the DEFLATE stream, and that is where the trouble started.

## Which DEFLATE?

DEFLATE (RFC 1951) describes the format of compressed data, not how to compress. A compressor
looks for repeats ("the next 12 bytes are the same as the ones 300 bytes back") and then
writes the literals and the repeats with Huffman codes. How hard it looks for repeats, which
of two overlapping ones it takes, and where it ends a block are its own choices. Two
compressors give two valid streams that unpack to the same bytes, and two different checksums.

So the first question was which compressor Gleam uses. Its `Cargo.toml` asks for `flate2`,
whose default backend is miniz_oxide, a Rust port of miniz. The first attempt translated that,
and wrote valid gzip that was not Gleam's. The answer was in a different crate: Gleam also
depends on `zip` (for escripts) with its `deflate` feature, and that feature turns on flate2's
`zlib-rs` backend. Cargo builds a crate once per program with the union of the features asked
for, so every flate2 in the `gleam` binary compresses with zlib-rs 0.6.7, a Rust port of
zlib-ng. A feature asked for by one dependency changes the bytes written by another.
"""

nbNote("""The way to know was to build it: a Rust program with flate2 1.1.9 with and without
the `zlib-rs` feature, compared with what `gleam export hex-tarball` writes. With it, the
same bytes; without it, not. The version numbers come from Gleam's `Cargo.lock`, and the
differential tests pin them (`tests/differential/deflate/Cargo.toml`).""", nkGleam,
  "How we found out")

nbText: """
## The cuts matter

Translating zlib-rs's level 6 (zlib-ng's `deflate_medium`, its hash, its trees) was not the
end. The first comparisons fed the whole input at once and matched; feeding it as Gleam does
did not. zlib-ng's output depends on how its input arrives:

- It finds repeats through a hash of the next four bytes. Near the end of what it has been
  given so far, some of those four bytes are not there yet, and the hash reads whatever the
  window held before. Give it the same data in other pieces and some hashes differ.
- `deflate_medium` looks one match ahead, and forgets that match when a call ends.

So the port keeps the calls of the Rust. tar's `Builder` writes a header (512 bytes), the
file through `io::copy` (pieces of 8 KiB), then the padding; flate2's writer hands each piece
to the compressor with 32 KiB of room for output. Here is one input, compressed in one piece
and in the pieces a tar writer would make:
"""

nbCode:
  var text = ""
  for i in 0 ..< 3000: text.add "line " & $(i * 7 mod 1000) & " of a Gleam module\n"
  let whole = gzipEncode(text.toOpenArrayByte(0, text.high))
  var pieces = newGzEncoder()
  var at = 0
  while at < text.len:
    let size = if at == 0: 512 else: 8192
    pieces.write(text[at ..< min(at + size, text.len)])
    at += size
  let cut = pieces.finish()
  proc short(data: seq[byte]): string = sha256(data)[0 ..< 8].mapIt(it.toHex(2)).join
  echo "one piece:   ", whole.len, " bytes, sha256 ", short(whole), "..."
  echo "tar's cuts:  ", cut.len, " bytes, sha256 ", short(cut), "..."
  echo "same text after gunzip: ", gunzip(whole) == gunzip(cut)

nbText: fmt"""
Both are correct gzip of the same text, with different bytes. Only the second is what Gleam
would write.

## The tarball

With the compressor in place, the rest is careful copying of `publish.rs` and of the crate
`tar`:

- **The checks** come first, as upstream's: a README that is not missing, empty or the one
  `gleam new` writes; a name not squatting another package; no default `main` left from the
  template; no two top-level modules; a description and a licence. Upstream's ten tests of
  these run on the port (`tests/test_publish.nim`).
- **The files**: the modules and native files of `src` (in the order the file system lists
  them, as upstream's walk does, respecting `.gitignore`), `priv`, the README, `gleam.toml`
  and the licence files, then the Erlang that the build generated. Generated files are written
  from memory with mode `0600` and a time of zero; files from disk keep their mode, owner and
  modification time, all in GNU headers, as tar 0.4.46 writes them by default.
- **metadata.config** in Erlang terms, and the checksum.

The comparison runs both compilers' `gleam export hex-tarball` in the same directories (so
the same modification times go in), with stand-ins for the Erlang tools so that no BEAM is
needed (`tools/hextarballcheck.nim`). Two sets of packages: {hexData.n("packages")} Gleam
packages downloaded from Hex and unpacked, and {corpusData.n("packages")} projects from the
repositories of [the corpus](../a-corpus-of-real-gleam/), each in a fresh copy of its
repository (so `.gitignore` files and the git root count as in a real publish). Most corpus
projects are not meant for Hex and have no description or licence; the tool adds both, or
they would stop at the first check.
"""

type ResultRow = object
  packages: string
  tried, identical, onlyRequirementOrder, sameError, different: int

let rows = @[
  ResultRow(packages: "Hex packages", tried: hexData.n("packages"),
    identical: hexData.n("identical"), onlyRequirementOrder: hexData.n("requirementOrder"),
    sameError: hexData.n("sameError"), different: hexData.n("different")),
  ResultRow(packages: "Corpus projects", tried: corpusData.n("packages"),
    identical: corpusData.n("identical"), onlyRequirementOrder: corpusData.n("requirementOrder"),
    sameError: corpusData.n("sameError"), different: corpusData.n("different"))]
let results = tabella(rows, rownameCol = "packages"):
  tabHeader "gleam export hex-tarball, the port against the reference",
    "tools/hextarballcheck.nim, 8 Dec 2026"
  tabSourceNote "`onlyRequirementOrder`: the same tarball once the requirements of metadata.config are sorted. `sameError`: both stop, printing the same error (a dependency that does not compile with today's versions, a `todo` left in the code, a dependency that is not on Hex...)."
  optCssTheme()

nbTable results

nbText: fmt"""
The errors are as useful as the tarballs: they run the checks, and most of the build, on real
code. They found two bugs in code the port already had, both in every command:

- An invalid `gleam.toml` printed its error as a raw Nim object
  (`(message: "...", input: some(...), keys: ...)`) where Gleam shows the line with a caret.
  The formatter was there, in `toml.nim`; the files reading the config did not import it, so
  Nim's generic `$` for objects stepped in, without a word.
- A path dependency written `../support/package_a` that did not exist was named in the error
  as `.../cases/support/package_a`, where Gleam says `.../with_dep/../support/package_a`.
  Nim's `/` folds `..` away; Rust's `Path::join` keeps it.

## Random, upstream

The requirements in `metadata.config` come from the project's dependencies, which Gleam keeps
in a `HashMap`. Rust gives each `HashMap` a random seed, so the order changes from one run to
the next, and with it the checksum. Running the reference {checksums.len} times on
{fiveRuns["package"].getStr}, changing nothing:
"""

nbCode:
  for checksum in fiveRuns["checksums"]: echo checksum.getStr

nbText: fmt"""
The port writes the requirements in the order of `gleam.toml`, a choice that keeps one answer
per project, and `docs/divergences.md` says so. The same order decides which dependency is
named when one is not on Hex. Nobody can check a Gleam package's checksum by building it
again, today; a fixed order would make that possible, and would be a small change upstream.

## And escripts

`gleam export escript` packs the compiled BEAM files into a ZIP, with the crate `zip` 8.6,
which deflates each file through flate2 and zlib-rs too: the same compressor, fed by
`io::copy` in 8 KiB pieces. The port's `zip_writer.nim` stored its files, uncompressed (the
escripts ran the same and were 20 to 40% larger, as [Shipping a
program](../shipping-a-program/) measured). It now deflates them, and
`tests/differential/zip` compares it with the crate: {zipData.n("identical")} of
{zipData.n("specs")} archives identical, one of them the error for a name used twice, which
zip refuses and so does the port now.

An escript cannot be compared whole between two projects: each BEAM file records the path of
its source, and `tools/clicheck.nim` builds its two projects in two folders. So clicheck now
reads the archive of the reference's escript, writes it again with the port's zip writer from
the files inside, and asks for the same bytes; it runs in CI, where Erlang is installed (it is
not in the sandbox this was written in).

## How sure

Each layer is compared with the Rust it translates, built from the versions of Gleam's
`Cargo.lock`, before the whole is compared with `gleam`:
"""

type CheckRow = object
  what: string
  cases, identical: int
  against: string

let checks = tabella(@[
  CheckRow(what: "deflate", cases: deflateData.n("files"), identical: deflateData.n("identical"),
    against: "flate2 1.1.9 over zlib-rs 0.6.7, cut three ways"),
  CheckRow(what: "tar writer and gzip", cases: tarData.n("specs"),
    identical: tarData.n("identical"), against: "tar 0.4.46 over flate2"),
  CheckRow(what: "zip", cases: zipData.n("specs"), identical: zipData.n("identical"),
    against: "zip 8.6.0 over flate2"),
  CheckRow(what: "the whole tarball", cases: packages, identical: built + sameError,
    against: "gleam 1.19.2: the same tarball (requirements sorted) or the same error")], rownameCol = "what"):
  tabHeader "Byte for byte", "tests/differential/{deflate,tarwrite,zip}, tools/hextarballcheck.nim"
  tabSourceNote "The deflate cases are files of the repository and of the corpus, cut as tar cuts them, at random sizes, and in alternating 512 and 7,919 bytes. The tar cases include long names, bad names, directories and links."
  optCssTheme()

nbTable checks

nbNote(fmt"""- Nothing is sent to Hex: `gleam publish` stops here in the port. Asking for an API
key, uploading, and what Hex answers are the next part of this step, against recorded
answers, never the real service.
- Only level 6 of zlib-rs is translated (with levels 3 to 5, which share its algorithm);
Gleam asks for no other.
- Sparse files, FIFOs and device files in `src` or `priv`: the crate tar writes them, the
port refuses them with an error ({tarData.n("errors")} of the tar cases are errors, the same
on both sides). No package carries one.
- The escript check runs in CI only, on the project of clicheck.""", nkQuestion,
  "What was not checked")

nbText: """
## What this changes for the port

- New: `zlib_rs/deflate.nim` (under the zlib licence, in its own file, with `LICENSES/` and
  `NOTICE`), `gz_encoder.nim` (flate2's encoders), `tar_builder.nim` (the writing half of
  tar), `cli/publish.nim` (the tarball part of `publish.rs`), the errors of publishing in
  `error.nim`, and `gleam export hex-tarball`.
- `zip_writer.nim` deflates; the divergence "The archive of an escript is stored" is gone,
  and two are new: the order of requirements, and the special files that the tar writer
  refuses.
- [Decision 0022](../../decisions/#0022-gleam-compresses-with-zlib-rs-and-so-does-the-port):
  the compressor is a translation of zlib-rs, checked against the crate.
- The roadmap step *deflate* is done. *remaining-commands* goes on: part 2 is the Hex API
  side of `gleam publish` and the account commands (`hex retire`, `unretire`, `revert`,
  `owner`, `docs publish` and `remove`), then `gleam shell` and the rest.
- A lesson for every port of a Rust program: look at the features Cargo turns on for the whole
  program, not at one crate's `Cargo.toml`.

## Sources

- `compiler-cli/src/publish.rs`, `compiler-cli/src/export.rs`, `compiler-cli/src/fs.rs`
  (`ZipArchive`) and `Cargo.lock` in
  [gleam-lang/gleam v1.19.2](https://github.com/gleam-lang/gleam/tree/v1.19.2).
- [zlib-rs 0.6.7](https://docs.rs/zlib-rs/0.6.7) by the
  Trifecta Tech Foundation, a port of [zlib-ng](https://github.com/zlib-ng/zlib-ng).
- [flate2 1.1.9](https://github.com/rust-lang/flate2-rs/tree/1.1.9),
  [tar 0.4.46](https://github.com/alexcrichton/tar-rs/tree/0.4.46) and
  [zip 8.6.0](https://docs.rs/zip/8.6.0) (from [zip-rs/zip2](https://github.com/zip-rs/zip2)).
- [RFC 1951](https://www.rfc-editor.org/rfc/rfc1951) (DEFLATE) and
  [RFC 1952](https://www.rfc-editor.org/rfc/rfc1952) (gzip).
- [Hex's tarball specification](https://github.com/hexpm/specifications/blob/main/package_tarball.md).
- In this repository: `tests/differential/deflate/`, `tests/differential/tarwrite/`,
  `tests/differential/zip/`, `tools/hextarballcheck.nim`, `tests/test_publish.nim`.
"""

nbSave
