## devlog: 8 Dec 2026 ZV | Shipping a program | The last of the everyday commands: the port now packs a Gleam program into an escript or an Erlang shipment, passes all of upstream's command tests, and builds a project whose dependencies need rebar3 and mix, with the reference's BEAM files.
## kind: port
import std/[os, strutils]
import nimib
import ../blocks
import gleam_in_nim/zip_writer

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "shipping_a_program"

let testLines = readFile(data / "test_commands.txt").strip.splitLines
var passed = 0
for line in testLines:
  if line.startsWith("[OK] "): inc passed
doAssert passed == testLines.len

type Escript = tuple[project, who: string, size: int, output: string]
var escripts: seq[Escript]
for line in readFile(data / "escripts.txt").strip.splitLines:
  let parts = line.split(" ", 3)
  let rest = parts[3].split("bytes, runs: ", 1)
  escripts.add (parts[0], parts[1], parseInt(parts[2]), rest[1].strip)
proc find(project, who: string): Escript =
  for e in escripts:
    if e.project == project and e.who == who: return e
for project in ["hello_joe", "mixed"]:
  doAssert find(project, "reference").output == find(project, "port").output
proc larger(project: string): int =
  int((find(project, "port").size / find(project, "reference").size - 1) * 100 + 0.5)

let mixLines = readFile(data / "rebar_and_mix.txt").strip.splitLines
doAssert "run: same" in mixLines
var differing: seq[string]
var inDiff = false
var fileCount = ""
for line in mixLines:
  if line.startsWith("== build/dev files that differ"): inDiff = true
  elif line.startsWith("files: "): (inDiff = false; fileCount = line.split(" ")[1])
  elif inDiff: differing.add line.split(" ")[0]

proc html(text: string): string =
  ## nimib puts the output in the page as it is.
  text.multiReplace(("&", "&amp;"), ("<", "&lt;"), (">", "&gt;"))

nbText: """
## The short version

- `gleam export escript` packs a program and every package it uses into **one file** that
  Erlang's `escript` runs. `gleam export erlang-shipment` makes a folder of compiled packages
  with two start scripts, for a server. The port now does both, and `package-information`,
  the last `export` target that needs no Hex tarball.
- Upstream checks the export commands with a small crate, **test-commands**: escripts that
  must run, with and without a dependency, two that must fail with the right message, the
  preludes, the package's JSON, `compile-package` with and without BEAM files, and `docs build`
  refusing a page that points outside the package. **""" & $passed & """ of """ &
  $testLines.len & """ pass** in the port (`tests/test_commands.nim`).
- `compile-package` now writes BEAM files too, through the BEAM compiler bridge ported for
  `gleam build`; until today it stopped with "not ported" without `--no-beam`.
- The roadmap asked for one more thing: a build with dependencies that are not Gleam. A
  project using **thoas** (Erlang, built by rebar3) and **decimal** (Elixir, built by mix)
  builds and runs with the port: the same output as the reference, and """ & fileCount &
  """ files in `build/dev`, every BEAM file byte for byte the reference's.
- One difference, written down: the port's escript **stores** its files where the reference
  deflates them. It runs the same, and is """ & $larger("hello_joe") & """% larger for a
  small program. A DEFLATE compressor is now a step of its own on the roadmap.

## What an escript is

An escript is a text header, a few lines for the shell and for Erlang, followed by a ZIP
archive of `.beam` and `.app` files. Gleam's header tells `escript` to start the program's
generated entry module, `<package>@@main`, which calls `main`:

```sh
#!/usr/bin/env escript
%%
%%!-escript main hello_joe@@main
```

Everything after it is the archive. A ZIP file is simple to write: for each file a small
header (name, size, CRC-32 checksum) and its bytes, then a *central directory* listing them all
again with their positions, then a 22-byte end record. The port's writer
(`src/gleam_in_nim/zip_writer.nim`) is about a hundred lines. Here it packs one file:
"""

nbCode:
  var zip = ZipWriter()
  zip.addFile("hello.txt", cast[seq[byte]]("Hello, Joe!\n"))
  let archive = zip.finish()
  var hex: seq[string]
  for b in archive: hex.add b.toHex
  echo archive.len, " bytes"
  for row in countup(0, hex.high, 16):
    echo hex[row .. min(row + 15, hex.high)].join(" ")

nbText: """
`50 4B 03 04` opens the file's header (`PK`, after Phil Katz, who made the format); the
text sits in the middle as it is, because it is **stored**; `50 4B 01 02` opens the central
directory and `50 4B 05 06` the end record.

## Stored, not deflated

Upstream writes the archive with the Rust crate zip, whose default is to **deflate** each file:
the compression of gzip and PNG. The port's standard library can inflate (the Hex client
already reads gzip) but has no compressor, and writing one that gives the *same bytes* as
Gleam's is a port of its own: the result depends on every choice the compressor makes. So the
port stores the files. Erlang does not mind:
"""

nbCode:
  for e in escripts:
    echo e.project.alignLeft(10), e.who.alignLeft(10), ($e.size).align(9), " bytes  runs: ",
      e.output

nbText: """
BEAM files are already compressed inside, so storing them costs less than one would guess:
the port's escript is """ & $larger("hello_joe") & """% larger for `hello_joe` and """ & $larger("mixed") & """% larger for
`mixed`, whose escript carries Elixir's own libraries (a package built by mix needs them at
run time, so Gleam copies them into the build).
"""

nbNote("""
The difference is in `docs/divergences.md`, and the roadmap has a new step, *deflate*: port the
compressor that Gleam's zip and tar.gz writers use, so that escripts, and later the tarballs
`gleam publish` uploads to Hex (whose checksum is part of the package), come out byte for byte.
""", nkNim, "A known difference, and a step for it")

nbText: """
## rebar3 and mix

Gleam builds Gleam packages itself, but a package from Hex can be written in Erlang or Elixir
and built with their tools: Gleam runs `rebar3 bare compile` or `mix compile` in the
package's folder and copies the result into `build`. That code was ported with the project
compiler and had never run, because neither tool was installed here. This step installed both
(rebar3 3.25 and Elixir 1.19 on OTP 28) and built `mixed`, a project that encodes a list with
thoas and formats a decimal with decimal, with each compiler in turn, in the same folder:
"""

nbFold("The two builds, and what differs in build/dev"):
  nbCode:
    for line in mixLines: echo html(line)

nbText: """
Two files differ, and both differ between two runs of the reference too: """ &
differing.join(" and ") & """. The first is Gleam's cache of the module, which holds a map
whose order Rust randomises (the port's caches are compared field by field elsewhere); the
second is rebar3's own record of the build, with times in it. Every `.beam` and `.app` is the
same.

Two things the sandbox needed, worth knowing: mix asks to install Hex before building a
package with dependencies in its `mix.exs` (decimal lists its documentation tools), and the
question waits for an answer on a build that has no terminal, so `mix local.hex --force`
comes first; and Elixir wants a UTF-8 locale.

## Upstream's command tests
"""

nbCode:
  for line in testLines: echo line

nbText: """
The tests are upstream's, translated: the same packages (copied unchanged to
`tests/golden/test_commands/`, the link to a file outside the package included), the same
snapshots for the error messages and the JSON. The escript tests run the escript with Erlang's
`escript` and check that it exits with 0. Like the output tests of `gleam run`, they need
Erlang, so they run in the Smoke workflow and not in `tests/all.nim`.

The command-line comparison of the last post (`tools/clicheck.nim`) grew four steps on its
small project: `export package-information` (to standard output and to a file), `export
escript`, whose header is compared and whose archive is not, and `export erlang-shipment`, whose
folder is compared file by file. All the same as the reference.

## What the port does differently

- **The escript's archive is stored**, as above.
- **No `.cmd` wrapper.** On Windows upstream also writes `<package>.cmd`, so the escript can be
  started by name; the port runs on Unix and writes none, as upstream does there.
- **Dependencies are still not downloaded** by the port (the step hex-client is doing it): the
  tests fetch `argv`, the one dependency, with `tools/hexfetch.nim`, and the rebar3 and mix
  comparison lets the reference download first.

## What this changes for the port

- The step *everyday-commands* is done: `build`, `check`, `run`, `test`, `dev`, `clean`,
  `format` and `export` (all but `hex-tarball`) reproduce the reference on upstream's tests and
  on the comparisons of these three posts.
- `export hex-tarball` belongs with `gleam publish` (step *remaining-commands*); both need the
  new step *deflate*.
- `tests/test_commands.nim` runs in the Smoke workflow. `rebar_and_mix.sh` and `escripts.sh`
  in this post's data folder repeat today's comparisons on a machine with rebar3 and Elixir.

## Sources

- Upstream, at the pin: `compiler-cli/src/export.rs`, `compiler-cli/src/fs.rs`
  (`ZipArchive`, `make_executable`), `compiler-cli/src/compile_package.rs`,
  `compiler-cli/templates/erlang-shipment-entrypoint.sh` and `.ps1`,
  `test-commands/src/tests.rs`, its snapshots and packages.
- The zip crate 8.6 (in upstream's `Cargo.lock`), for the default options.
- [The ZIP file format specification](https://pkware.cachefly.net/webdocs/casestudies/APPNOTE.TXT),
  PKWARE's APPNOTE.
- [escript](https://www.erlang.org/doc/apps/erts/escript_cmd.html) in Erlang's documentation
  (not readable from this sandbox; the behaviour was checked by running the escripts).
- The data: `docs/devlog/data/shipping_a_program/` (`regenerate.sh` there).
"""

nbSave
