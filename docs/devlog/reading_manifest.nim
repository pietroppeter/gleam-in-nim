## devlog: 2 Dec 2026 N | Reading manifest.toml | The port reads Gleam's lock file into the compiler's own types, and when a manifest is broken it says what serde says, with the caret where toml puts it: identical to the reference on 330,000 documents.
## kind: port
import std/[json, os, strutils]
import nimib
import ../blocks, ../site
import ../../src/gleam_in_nim/[manifest, toml]
import ../../src/gleam_in_nim/hexpm/version

nbInit
nb.usePost()

let
  root = docsDir.parentDir
  data = parseFile(docsDir / "devlog" / "data" / "reading_manifest" / "checks.json")
  goldens = readFile(root / "tests" / "golden" / "config" / "manifest_cases.txt").strip.splitLines

proc codeLines(files: openArray[string]): int =
  ## The lines of code: no comments, no blank lines.
  for name in files:
    for line in lines(root / "src" / "gleam_in_nim" / name):
      let s = line.strip
      if s.len > 0 and not s.startsWith("#"): inc result

var fuzzed = 0
for run in data["fuzz"]: fuzzed += run["documents"].getInt

nbText: """
## The short version

[The top half of reading TOML](../reading-toml-tables/) turned a document into tables. A
compiler wants more than tables: it wants a `Manifest`, a list of packages with names, versions
and checksums. In Rust, Gleam gets one from `toml::from_str::<Manifest>(text)`, and the work in
between is done by serde, the library almost every Rust program uses to read data into its
types. This step ports that work for `manifest.toml`:

- **Ported:** `Manifest`, `ManifestPackage`, `Requirement` and the readers they share with
  `gleam.toml`, plus the part of serde they need, in """ &
  codeLines(["toml_de.nim", "manifest.nim", "requirement.nim", "config.nim", "io.nim"]).thousands &
  """ lines of Nim.
- **Checked against the compiler itself:** a small Rust program built on the reference
  compiler's own code reads each document and prints what it got, value or error. The port
  prints the same, byte for byte, on all """ & data["corpus"]["documents"].getInt.thousands &
  """ `manifest.toml` files of the corpus and on """ & fuzzed.thousands & """ broken ones made
  from them.

## A manifest, read

A `manifest.toml` is written by `gleam` and rarely by hand. Here is a small one, read by the port
while this page is built:
"""

nbCode:
  let text = """
requirements = { lustre = { version = "~> 5.2" } }

[[packages]]
name = "lustre"
version = "5.2.1"
build_tools = ["gleam"]
requirements = ["gleam_stdlib"]
source = "hex"
outer_checksum = "DCB0"
"""
  let result = parseManifest(text)
  let m = result.value
  for name, r in m.requirements: echo "wants ", name, " ", r.vHex.version
  for p in m.packages:
    echo "locked ", p.name, " ", p.version, " from Hex, checksum bytes ",
      p.source.vHex.outerChecksum.bytes

nbText: """
## When a manifest is broken

Most of what a person sees when a file is broken comes from serde, not from Gleam, and it comes
in two parts: the words and the place. Here are four broken copies of the manifest above, and what
the port says about each. Each message is the one the reference compiler gives:
"""

nbCode:
  for (change, into) in [("\"5.2.1\"", "\"5.2\""), ("\"DCB0\"", "\"DCB\""),
                         ("\"hex\"", "\"svn\""), ("build_tools = [\"gleam\"]\n", "")]:
    echo $parseManifest(text.replace(change, into)).error

nbText: """
The words are serde's (`missing field`, `unknown variant ..., expected one of ...`) or the
type's own (`missing patch version` comes from the Hex version parser, the checksum message from
the crate `base16`). The place is toml's: an error that has no place of its own takes the span
of the value being read when it happened.

That is why the first message points at `"5.2"` and the second at the whole `[[packages]]`
table, though both are a bad string in the same table. A version is read directly from its
value. A checksum is not: `ManifestPackage` has a *flattened* field (`#[serde(flatten)] source`),
which makes serde copy the rest of the table into a buffer of its own, called `Content`, and
read the source from there. A value read from the buffer has no span, so its errors land on the
table. The same happens to `missing field`, which is about a table and not a value.

## Swallowed errors

A requirement can be written three ways: a version range, a path, or a git repository. In
Rust it is an *untagged* enum: serde tries each variant in turn, and if none fits it says so,
and only so:
"""

nbCode:
  for doc in ["packages = []\n[requirements]\nlustre = \"~> 5\"\n",
              "packages = []\n[requirements]\nwisp = { version = \"~> 2\", path = \"../wisp\" }\n"]:
    echo $parseManifest(doc).error

nbText: """
The first requirement is a plain string, which Gleam reads with its own visitor, so the version
parser's complaint reaches the user. The second is a table: it goes to the untagged enum, the
`Hex` variant refuses the extra `path`, the `Path` variant refuses the extra `version`, and
what each variant had to say is thrown away.

## serde, in a few procs

serde is generic: every type has a `Deserialize` implementation, often written by a macro, that
talks to a `Deserializer` through visitors. Porting that machinery would be most of serde for a
handful of types. [Decision 0016](../../decisions/#0016-what-serde-does-for-gleam-s-config-types-is-a-few-shared-procs)
does the other thing: `toml_de.nim` holds what serde and toml do for *any* type, as a few
procs, and each Gleam type gets a plain reader that calls them.
"""

nbNote("""- A value is read either **directly**, as toml's `ValueDeserializer` does (an error takes
  the value's span, then the key of every table it leaves), or **from the buffer**, as serde's
  `ContentDeserializer` does (no span, no keys).
- A struct is a `StructSpec`: its fields in order, their aliases, and what a missing one does
  (an error, a default, or `None`). One proc reads it from a table, as
  `#[derive(Deserialize)]` does: fields in the order of the document, a field given twice is
  `duplicate field`, unknown ones are skipped. Another reads it from an array, since serde
  accepts `[name, version, ...]` for a struct too.
- Numbers follow toml to the letter: an integer is tried as `i64`, `u64`, `i128`, `u128`, and
  each gives another message (`integer `99999999999999999999` as i128`), or `integer number
  overflowed`.
- A Rust `Err` is a Nim exception inside `toml_de` and the readers, caught once by `fromStr`,
  as the porting guide does for parsers.""", nkNim, "How the port does it")

nbText: """
## How it was checked

Until now the reference for a TOML question was the crate `toml`. Here it is the compiler: the
driver in `tests/differential/config` depends on `gleam-core` at the pinned commit and prints
`toml::from_str::<Manifest>` for each document, the value as serde_json writes it or the error
as toml renders it. The Nim driver prints the same line from the port.
"""

nbText: """
| Documents | How many | Different |
| --- | ---: | ---: |
| The corpus's `manifest.toml` files | """ & data["corpus"]["documents"].getInt.thousands & """ | """ & $data["corpus"]["different"].getInt & """ |
""" & (block:
  var rows = ""
  for run in data["fuzz"]:
    rows.add "| " & run["from"].getStr.capitalizeAscii & ", seed " & $run["seed"].getInt & " | " &
      run["documents"].getInt.thousands & " | " & $run["different"].getInt & " |\n"
  rows) & """
| Committed goldens (Gleam's own manifests and mutations) | """ & goldens.len.thousands & """ | 0 |

The mutations swap a value for one of another kind, rename, drop or add a key, add a line, or
add or remove a byte. Of the """ & data["fuzz"][1]["documents"].getInt.thousands & """ documents
of seed """ & $data["fuzz"][1]["seed"].getInt & """, """ & data["fuzz"][1]["errors"].getInt.thousands &
""" are broken, with """ & $data["fuzz"][1]["error_kinds"].getInt & """ different kinds of
message once names and numbers are blanked out.
"""

nbNote("""Rust 1.97, the one in this sandbox, treats `Option::map_or_default` as unstable, and
`config.rs` calls it, so the reference driver builds a copy of the compiler's source with that
one call written as `map_or(String::new(), ..)`, which does the same. Nothing else is changed.""",
  nkInfo, "One line changed in the reference")

nbText: """
## What this changes for the port

- `src/gleam_in_nim/manifest.nim` reads a `manifest.toml` as the reference compiler does, and
  says the same thing when it cannot. `requirement.nim` and `config.nim` hold what it shares
  with `gleam.toml`; `toml_de.nim` holds serde's part, for every type to come.
- `tests/test_manifest.nim` replays """ & goldens.len.thousands & """ documents recorded from the
  reference, and `tests/differential/config/run.sh` compares the port with it again on fresh
  documents or on any directory of manifests.
- Next in the step `toml` ([Roadmap](../../roadmap/)): `gleam.toml`, that is `PackageConfig`.
  It needs three small crates more: `http` for the links' URIs, `globset` for
  `internal_modules`, and `spdx` for the licence names, with Gleam's *did you mean*.

## Sources

- `compiler-core/src/manifest.rs`, `requirement.rs`, `config.rs` and `io.rs` of Gleam v1.19.2.
- The crates `toml` 1.1.4 (`src/de/deserializer/`), `serde` and `serde_core` 1.0.229
  (`src/private/de.rs`, `src/de/mod.rs`) and `base16` 0.2.1, from crates.io, all MIT OR
  Apache-2.0.
- The outputs of the reference compiler's own code, built and run in this sandbox.
"""

nbSave
