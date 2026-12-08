## devlog: 8 Dec 2026 Q | Reading gleam.toml | The port reads a package's gleam.toml into the compiler's own PackageConfig, with three small Rust crates ported on the way: SPDX licence names, URIs and globs. Identical to the reference on every gleam.toml of the corpus and on a hundred thousand mutated copies, most of them broken.
## kind: port
import std/[json, options, os, strutils, tables]
import nimib
import ../blocks, ../site
import ../../src/gleam_in_nim/[build, config, spdx, toml]
import ../../src/gleam_in_nim/hexpm/version

nbInit
nb.usePost()

let
  root = docsDir.parentDir
  data = parseFile(docsDir / "devlog" / "data" / "reading_gleam_toml" / "checks.json")
  goldens = readFile(root / "tests" / "golden" / "config" / "config_cases.txt").strip.splitLines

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

[Reading manifest.toml](../reading-manifest/) taught the port the part of serde that Gleam's
types need. This step uses it for the other file every Gleam package has, `gleam.toml`: the
package's name and version, its licences, its dependencies, where its code lives, which of its
modules are internal, and how to run it on Erlang or JavaScript. In Rust that is
`PackageConfig`, read by `toml::from_str::<PackageConfig>`.

- **Ported:** `PackageConfig` and everything under it, with the helpers the build uses
  (`dependencies_for`, `is_internal_module`, `tag_for_version`, `check_gleam_compatibility`),
  in """ & codeLines(["config.nim"]).thousands & """ lines of Nim.
- **Three small crates on the way**, because three fields are checked by them: `spdx` for the
  licence names (""" & $Licenses.len & """ of them, in """ & codeLines(["spdx.nim"]).thousands &
  """ lines that are almost all the list), `http` for the URIs of links (""" &
  codeLines(["http_uri.nim"]).thousands & """ lines) and `globset` for `internal_modules` (""" &
  codeLines(["globset.nim"]).thousands & """ lines).
- **Checked against the compiler itself**, as for the manifest: the same value or the same
  error, byte for byte, on all """ & data["corpus"]["documents"].getInt.thousands &
  """ `gleam.toml` files of the corpus, on """ & fuzzed.thousands & """ mutated copies of
  Gleam's own (most of them broken), and on """ & data["targeted"]["documents"].getInt.thousands & """ documents
  that put odd strings where a licence, a URI or a glob is read.

## A gleam.toml, read

Here is a made up package, read by the port while this page is built:
"""

nbCode:
  let text = """
name = "lucciola"
version = "1.2.0"
licences = ["Apache-2.0"]
gleam = ">= 1.14.0"
repository = { type = "codeberg", user = "someone", repo = "lucciola", tag-prefix = "lucciola-" }
links = [{ title = "Home", href = "https://example.com/lucciola" }]
internal_modules = ["lucciola/internal/**", "lucciola/debug"]

[dependencies]
gleam_stdlib = ">= 0.44.0 and < 2.0.0"

[dev-dependencies]
gleeunit = ">= 1.0.0 and < 2.0.0"
"""
  let c = parsePackageConfig(text).value
  echo c.name, " ", c.version, ", for gleam ", c.gleamVersion.get.range
  echo "this compiler fits: ", c.checkGleamCompatibility.isNone
  for name, _ in c.dependenciesFor(mdProd): echo "to ship:     ", name
  for name, _ in c.dependenciesFor(mdDev): echo "to develop:  ", name
  for m in ["lucciola", "lucciola/debug", "lucciola/internal/a/b"]:
    echo m, " is internal: ", c.isInternalModule(m)
  echo "release tag: ", c.tagForVersion(c.version)

nbText: """
A few things the Rust does quietly, and the port with it: `dev-dependencies` is an alias of
`dev_dependencies` (as `tag-prefix` is of `tag_prefix`); `target` defaults to Erlang and
`runtime` to Node; a package without `internal_modules` hides `<name>/internal` and what is
under it; and a package that asks for a newer Gleam than the compiler gets
`IncompatibleCompilerVersion` from the build, which the package compiler will now ask this
file for.

## Three crates, three kinds of mistake

Most fields of `gleam.toml` are checked by serde alone. Three are checked by a crate, and the
crate's message is what a person sees. The port has each of those crates' parsers, small and
faithful to their error messages:
"""

nbCode:
  for (key, value) in [("licences", "[\"Apache 2.0\"]"),
                       ("links", "[{ title = \"Home\", href = \"example.com\" }]"),
                       ("internal_modules", "[\"lucciola/{a,b\"]")]:
    echo $parsePackageConfig("name = \"lucciola\"\n" & key & " = " & value & "\n").error

nbText: """
The licence message is Gleam's own, with a *did you mean* from the list of SPDX identifiers
that the crate `spdx` carries (the port keeps the list and the lookup, not the crate's
expression parser, which Gleam does not use). The URI message is the crate `http`'s, and only
its `Display`: "uri without scheme", with nothing about what a scheme is. The glob message is
`globset`'s, which, kindly, suggests how to escape the brace.
"""

nbNote("""`globset` turns a glob into a regular expression and lets the crate `regex` match it.
The port does not bring a regex engine for one field: it keeps the glob's tokens and matches
them with a small backtracking walk, that accepts what the crate's regex accepts with Gleam's
options (`*` crosses `/`, `**` is recursive only between slashes). Globs only ever match
module names, which are short.

`globset` is MIT, not Apache-2.0, so it lives in its own file with its own SPDX header, and its
licence text is in `LICENSES/`, as [decision 0014](../../decisions/) says.""", nkNim,
  "How the port does it")

nbText: """
## Where the caret goes

A repository is an *internally tagged* enum: `type` says which variant, and the other keys are
that variant's fields. serde reads such a table twice, first to find the tag, then from a copy
in its buffer to read the fields, and the buffer has no spans. So the two mistakes below, in
the same kind of table, are pointed at differently:
"""

nbCode:
  for value in ["{ type = \"gitlab\", user = \"u\" }", "{ type = \"svn\" }"]:
    echo $parsePackageConfig("name = \"lucciola\"\nrepository = " & value & "\n").error

nbText: """
The unknown `svn` is found while the tag is read from the document, so it gets its own span.
The missing `repo` is found while the fields are read from the buffer, so the whole table is
underlined. The port does the same, because it reads the same way: the procs of `toml_de.nim`
from the previous step, `taggedContent` among them.

## How it was checked

The reference driver of the previous step learned a second mode, `config`: it reads each
document with `toml::from_str::<PackageConfig>` from the compiler at the pinned commit, and
prints the value as serde_json writes it, or the error as toml renders it. The Nim driver
prints the same line from the port.
"""

nbText: """
| Documents | How many | Different |
| --- | ---: | ---: |
| The corpus's `gleam.toml` files | """ & data["corpus"]["documents"].getInt.thousands & """ | """ & $data["corpus"]["different"].getInt & """ |
""" & (block:
  var rows = ""
  for run in data["fuzz"]:
    rows.add "| " & run["from"].getStr.capitalizeAscii & ", seed " & $run["seed"].getInt & " | " &
      run["documents"].getInt.thousands & " | " & $run["different"].getInt & " |\n"
  rows) & """| """ & data["targeted"]["from"].getStr.capitalizeAscii & """ | """ &
  data["targeted"]["documents"].getInt.thousands & """ | """ & $data["targeted"]["different"].getInt & """ |
| Committed goldens (Gleam's own files, targeted strings and mutations) | """ & goldens.len.thousands & """ | 0 |

The targeted documents take each of """ & $(data["targeted"]["documents"].getInt div 5) & """ strings (written by hand, then made at
random from the characters that matter to URIs and globs: `/ : @ [ ] { } * ? ! - . , % #` and
the backslash) and put it in each of the five places that read one: a licence, a link, an
internal module, Deno's `location` and a Gitea host. Between them they reach every kind of error
of the URI and glob parsers, and the licence hints.

`tests/test_config.nim` also replays upstream's own tests of `config.rs`: the snapshots of its
error messages and of its JSON export, and the asserts on internal modules. The `locked_*`
tests wait for the code that decides which dependencies to unlock, which is not part of
reading the file.
"""

nbText: """
## What this changes for the port

- `src/gleam_in_nim/config.nim` reads a `gleam.toml` as the reference compiler does. The package
  compiler, which used a stand-in with the few fields it needed, uses it now (all 41 of its
  upstream tests still pass), and a package that asks for another Gleam gets upstream's
  *Incompatible Gleam version* error.
- `spdx.nim`, `http_uri.nim` and `globset.nim` hold what Gleam uses of three Rust crates.
- `tests/test_config.nim` replays upstream's tests and """ & goldens.len.thousands &
  """ documents recorded from the reference; `tests/differential/config/run.sh` compares the
  port with it again on fresh documents or on any directory of packages.
- The step `toml` ([Roadmap](../../roadmap/)) is done. What is left of `config.rs` is
  `locked` (which dependencies to unlock when the manifest is stale) and writing the file back;
  both go with the steps that need them.

## Sources

- `compiler-core/src/config.rs` and its snapshots, Gleam v1.19.2.
- The crates `spdx` 0.13.5 (`src/identifiers.rs`), `http` 1.5.0 (`src/uri/`) and `globset`
  0.4.20 (`src/glob.rs`), the versions in the reference compiler's lock file, from crates.io.
- The outputs of the reference compiler's own code, built and run in this sandbox.
"""

nbSave
