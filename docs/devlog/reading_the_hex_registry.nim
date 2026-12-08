## devlog: 8 Dec 2026 G | Reading the Hex registry | Before Gleam downloads a package, it reads what Hex says about it: a gzipped, signed protobuf record. The port now reads it too, with gzip, SHA-2 and RSA written in Nim, and agrees with Gleam's own client on 1,510 real records and 3,020 broken ones.
## kind: port
import std/[json, os, strformat, strutils, tables]
import nimib
import ../blocks, ../site
import ../../src/gleam_in_nim/[flate, hexpm]
import ../../src/gleam_in_nim/crypto/sha2

nbInit
nb.usePost()

let
  root = docsDir.parentDir
  data = parseFile(docsDir / "devlog" / "data" / "reading_the_hex_registry" / "differential.json")
  golden = root / "tests" / "golden" / "hexpm"

proc thousands(n: int): string = insertSep($n, ',')

proc codeLines(path: string): int =
  for line in readFile(path).splitLines:
    let t = line.strip
    if t.len > 0 and not t.startsWith("#"): inc result

let
  primitives = codeLines(root / "src" / "gleam_in_nim" / "flate.nim") +
    codeLines(root / "src" / "gleam_in_nim" / "crypto" / "sha2.nim") +
    codeLines(root / "src" / "gleam_in_nim" / "crypto" / "rsa.nim")
  protoLines = codeLines(root / "src" / "gleam_in_nim" / "hexpm" / "proto.nim")
  broken = data["broken"]["broken"]
  resigned = data["broken"]["resigned"]
  brokenIo = broken["Io"].getInt
  brokenParsed = broken["parsed"].getInt
  resignedProtobuf = resigned["InvalidProtobuf"].getInt
  resignedVersion = resigned["InvalidVersionFormat"].getInt
  resignedParsed = resigned["parsed"].getInt
  resignedPanic = resigned["panic"].getInt
var upstreamTests = 0
for line in readFile(root / "tests" / "test_hexpm_registry.nim").splitLines:
  if line.strip.startsWith("test \""): inc upstreamTests

nbText: fmt"""
## The short version

- **What**: the part of Gleam's Hex client that reads the package registry. Ask
  `repo.hex.pm` about a package and it answers with a record: every release, what each one
  requires, which are retired, and the checksum of each tarball. The record is gzipped,
  protobuf, and signed by Hex. The port now reads it, checks the signature, and turns it into
  the `Package` that [the resolver](../why-no-version-fits/) asks questions of.
- **Written here**: gzip, SHA-256, SHA-512 and RSA signature checks, {primitives} lines of Nim
  from the standards that define them, plus {protoLines} lines that decode the registry's
  protobuf messages. Upstream uses four Rust crates for this; Nim's standard library has none of
  it ([decision 0018](../../decisions/#0018-the-hex-client-s-hashes-signatures-and-gzip-are-written-here-only-tls-comes-from-the-system)).
- **Checked**: {thousands(data["records"].getInt)} real records downloaded from Hex
  ({thousands(data["releases"].getInt)} releases, {thousands(data["dependencies"].getInt)}
  requirements), read by upstream's hexpm crate and by the port:
  **{(if data["identical"].getBool: "identical" else: "different")}**. Then each record broken
  twice over, in two different ways, and both clients fail the same way every time.
- **Upstream's tests**: the {upstreamTests} tests of the crate for this part pass, translated,
  on the crate's own test files.

## What a registry record is

Hex keeps one record per package at `https://repo.hex.pm/packages/NAME`. Here is the one in
upstream's test files, for a small package called `exfmt`, taken apart one layer at a time:
"""

let record = cast[seq[byte]](readFile(golden / "package_exfmt"))
let unzipped = gunzip(record)
let publicKey = readFile(golden / "public_key")
let package = repositoryV2PackageParseBody(unzipped, publicKey)

nbCode:
  echo "on the wire:   ", record.len, " bytes, starting ", record[0].toHex, " ", record[1].toHex, " (gzip)"
  echo "unzipped:      ", unzipped.len, " bytes of protobuf: a payload and a signature"
  echo "package:       ", package.name, " in ", package.repository, ", ", package.releases.len, " releases"
  for release in package.releases[0 .. 2]:
    var checksum = ""
    for b in release.outerChecksum[0 .. 7]: checksum.add b.toHex.toLowerAscii
    echo "  ", release.version, "  sha256 of the tarball: ", checksum, "..."

nbText: """
Three layers, and each one has a job:

1. **gzip** makes it small. The port has its own inflate, the decompression half of DEFLATE
   (RFC 1951): Huffman codes, back-references up to 32 KB behind, and the gzip frame around it
   with a CRC-32 at the end (RFC 1952).
2. **protobuf** is the format: a message `Signed` with two fields, the `payload` (another
   protobuf message, the `Package`) and its `signature`. Protobuf is a list of numbered fields,
   each a variable-length integer or a run of bytes, and the reader has to know which number
   means what. Upstream generates that knowledge from `.proto` files with prost; here it is
   written out, a few lines per message.
3. **the signature** says that Hex wrote this record and nobody changed it on the way. It is
   RSA over the SHA-512 digest of the payload. Checking it means computing
   `signature ^ 65537 mod n` with 2048-bit numbers, and comparing the result with the digest
   wrapped in a fixed padding (RFC 8017).
"""

nbNote("""
Gleam's client never trusts a record without its signature. If even one bit of the payload
changes, the digest changes completely, and the check fails with *The payload signature does
not match the downloaded payload*. The key it checks against is compiled into Gleam
(`HEXPM_PUBLIC_KEY` in `compiler-core/src/hex.rs`).
""", nkGleam, "Why the signature matters")

nbText: """
## Checking the primitives

The new primitives are each small and follow one standard, and they still have to be right
down to the last bit. Each one was checked against something that already exists:

| Piece | Checked against |
| --- | --- |
| SHA-256, SHA-512 | Python's `hashlib` on 301 messages of 0 to 5,000 bytes, and the test vectors of the standard |
| gzip | Python's `gzip` on 400 files: random bytes, text, long repeats, every compression level |
| RSA | signatures made by OpenSSL, and the same signature with one bit flipped |
| all of it | the hexpm crate, on real records (below) |

The first three checks were run once, while writing. The last one stays in the repository as
a test that can run again.
"""

nbCode:
  let digest = sha256(cast[seq[byte]]("abc"))
  var shown = ""
  for b in digest: shown.add b.toHex.toLowerAscii
  echo "sha256(\"abc\") = ", shown

nbText: fmt"""
## The judge, with real records

`tests/differential/hexpm/fetch.sh` downloads Hex's list of every package and picks
{thousands(data["records"].getInt)} of them with a fixed seed (plus a few that Gleam
projects use every day), then downloads each one's record. `run.sh` hands every record to
a small Rust program over upstream's hexpm crate and to the port, and compares what they print:
every release, checksum, retirement, advisory and requirement. They are identical.

A judge that only sees good records proves half of it. So each record is also broken, in two
ways:

- **broken**: a few bytes of the downloaded file changed. Almost always the gzip check catches
  it: {brokenIo} times both clients fail while reading the gzip, and
  {brokenParsed} times the change hit a byte of the gzip header that nothing checks (its date,
  a few flags) and both read the record fine.
- **resigned**: a few bytes of the *payload* changed, then signed again with a key made for the
  test, which both clients are given. Now the broken protobuf gets through to the decoder:
  {resignedProtobuf} times both refuse it as protobuf,
  {resignedVersion} times as a requirement they cannot read,
  {resignedParsed} times both still read a (different) package, and
  {resignedPanic} times both stop: a release whose version is not a version, or that
  points at an advisory that is not there, is a bug in Hex as far as Gleam is concerned, and
  it panics rather than guess.
"""

nbNote(fmt"""
- {thousands(data["records"].getInt)} real Hex records, read the same by the crate and the port.
- The same records broken in two ways, {thousands(2 * data["records"].getInt)} in all: the same
  answer every time, failure by failure.
- The {upstreamTests} registry tests of the crate pass, translated, on its own test files.

Not checked: the API side of the client (publishing, owners, keys and logging in), which is not
ported yet; sending requests over HTTPS, which comes with the dependency commands; the exact
words of a gzip or protobuf error message (both are compared by kind: the messages come from
flate2 and prost, which the port does not copy).
""", nkDone, "What was verified")

nbText: """
## What this changes for the port

- `hexpm.nim` now holds the repository side of Hex's client: requests for a package, the list
  of versions and a tarball, and reading the answers. The API side follows when publishing is
  ported.
- New: `flate.nim`, `crypto/sha2.nim`, `crypto/rsa.nim`, `hexpm/proto.nim`, under
  [decision 0018](../../decisions/#0018-the-hex-client-s-hashes-signatures-and-gzip-are-written-here-only-tls-comes-from-the-system).
- Next in this step: unpacking a package (a tar file with a gzipped tar inside), sending the
  requests, and the commands `gleam deps download`, `add`, `remove` and `update`.

## Sources

- `hexpm/src/lib.rs`, `hexpm/src/proto.rs`, `hexpm/proto/*.proto` and `hexpm/src/tests.rs` in
  [gleam-lang/gleam v1.19.2](https://github.com/gleam-lang/gleam/tree/v1.19.2/hexpm).
- [Hex's registry specification](https://github.com/hexpm/specifications/blob/main/registry-v2.md).
- RFC 1951 (DEFLATE), RFC 1952 (gzip), FIPS 180-4 (SHA-2), RFC 8017 (RSA PKCS #1 v2.2), and the
  [protobuf encoding](https://protobuf.dev/programming-guides/encoding/). Written from the
  standards; no implementation was read.
- In this repository: `src/gleam_in_nim/hexpm.nim`, `hexpm/proto.nim`, `flate.nim`,
  `crypto/`, `tests/test_hexpm_registry.nim`, `tests/test_crypto.nim`,
  `tests/differential/hexpm/`.
"""

nbSave
