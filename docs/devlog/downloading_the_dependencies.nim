## devlog: 8 Dec 2026 ZT | Downloading the dependencies | `gleam build` on a fresh project now works in the port from nothing but gleam.toml: it picks a version of every package, asks Hex about them over HTTPS, downloads and unpacks them, and writes manifest.toml, the same as Gleam on every step of 17 small projects.
## kind: port
import std/[json, options, os, strformat, strutils, tables]
import nimib
import tabelline, tabelline/nimib
import ../blocks, ../site
import ../../src/gleam_in_nim/[config, manifest, requirement]
import ../../src/gleam_in_nim/config/stale_package_remover
import ../../src/gleam_in_nim/cli/dependencies
import ../../src/gleam_in_nim/hexpm/version

nbInit
nb.usePost()

let
  root = docsDir.parentDir
  dataDir = docsDir / "devlog" / "data" / "downloading_the_dependencies"
  check = parseFile(dataDir / "depscheck.json")
  steps = check["steps"].getInt
  identical = check["identical"].getInt
  scenarioCount = check["scenarios"].len

proc codeLines(path: string): int =
  for line in readFile(path).splitLines:
    let t = line.strip
    if t.len > 0 and not t.startsWith("#") and not t.startsWith("##"): inc result

proc testCount(path: string): int =
  for line in readFile(path).splitLines:
    if line.strip.startsWith("test \""): inc result

let
  depsLines = codeLines(root / "src" / "gleam_in_nim" / "cli" / "dependencies.nim")
  upstreamTests = testCount(root / "tests" / "test_dependencies.nim") +
    testCount(root / "tests" / "test_manifest_writing.nim") +
    testCount(root / "tests" / "test_hex_release.nim")

proc output(scenario: string, step: int): string =
  for s in check["scenarios"]:
    if s["scenario"].getStr == scenario: return s["output"][step].getStr.strip(leading = false)

nbText: fmt"""
## The short version

- **What**: the step that makes `gleam build` work on a project fresh from `git clone`. Before
  it, the port could build a project only once the reference `gleam` had downloaded its
  packages. Now the port reads `gleam.toml`, chooses a version of every package the project
  needs, downloads the Hex ones, and writes down what it chose: `manifest.toml`. That is
  `compiler-cli/src/dependencies.rs` and its dependency manager, now
  `cli/dependencies.nim` ({depsLines} lines), with the writing half of `manifest.rs` and a real
  HTTPS client.
- **The commands**: `gleamc build`, `gleamc lsp`, `gleamc deps download` and `gleamc update`
  resolve and download as `gleam` does. Hex dependencies and path dependencies (a package in
  a folder next to yours) work; git dependencies come next.
- **Checked against Gleam itself**: a new tool, `tools/depscheck.nim`, plays {scenarioCount}
  small stories ({steps} commands in all) on real projects that ask the real Hex, once with
  `gleam` and once with the port. After every command it compares what was printed, the exit
  code, `manifest.toml`, and every file under `build/packages`: **{identical} of {steps}
  identical**. Upstream's own tests for these files are replayed too: {upstreamTests} of them.
- **This finishes the roadmap step *Hex client***: a project with Hex dependencies builds from
  scratch. What is left of the dependency commands (git, `add`, `remove`, `deps list`, `tree`,
  `outdated`) is a new step.

## What happens when you type `gleam build`

Before compiling anything, Gleam makes sure the packages are there. This is the whole walk,
in the order `resolve_and_download_versions` does it:

1. Fail early if there is no `gleam.toml`, and take the lock of `build/packages` (two `gleam`
   processes must not download into the same folder at once).
2. **Resolve**: choose a version of every package. If `manifest.toml` exists, the requirements
   in it are the same as in `gleam.toml`, and no path dependency's own `gleam.toml` changed,
   there is nothing to choose: the manifest is the answer. Otherwise the resolver runs, the
   one from [*Why no version fits*](../why-no-version-fits/), with as many versions *locked*
   as possible (more on that below).
3. For every Hex package it chose, ask the Hex API for two facts the signed registry does not
   carry: the name of its OTP application and its build tools (`gleam`, `rebar3`, `mix`).
4. Delete the packages in `build/packages` the project no longer needs.
5. Download and unpack the missing ones, as in [*Unpacking a Hex package*](../unpacking-a-package/).
6. Write `manifest.toml` if anything changed, and always `build/packages/packages.toml`: the
   list of what is on the disk, which is how step 5 knows next time what is missing.
7. Print what changed: `Added`, `Changed`, `Removed`.

Here it is on a new project, as both compilers print it (the two outputs are identical, byte
for byte, once the timing is taken out):
"""

nbCode:
  echo output("fresh", 0)

nbText: """
And the same command again prints nothing at all: step 2 finds the manifest up to date and no
request goes to Hex.

## The manifest is written by hand

`manifest.toml` is a TOML file, but Gleam does not write it with a TOML library. It writes it
line by line, one package per line, sorted by name, because one line per package makes merge
conflicts small and easy to fix. The port does the same, character for character
(`Manifest.toToml`), and upstream's test of the format passes. A small one:
"""

nbCode:
  var demo = Manifest(requirements: {"gleam_stdlib": Requirement.hex(">= 0.44.0 and < 2.0.0").get,
                                     "my_lib": Requirement.path("../my_lib")}.toOrderedTable)
  demo.packages.add ManifestPackage(name: "gleam_stdlib", version: Version.new(1, 3, 1),
    buildTools: @["gleam"], otpApp: some("gleam_stdlib"),
    source: ManifestPackageSource(kind: mpsHex, vHex: ManifestPackageSourceHex(
      outerChecksum: Base16Checksum(bytes: @[0x69'u8, 0xD9, 0x02, 0xD3]))))
  demo.packages.add ManifestPackage(name: "my_lib", version: Version.new(0, 1, 0),
    buildTools: @["gleam"], requirements: @["gleam_stdlib"],
    source: ManifestPackageSource(kind: mpsLocal,
      vLocal: ManifestPackageSourceLocal(path: "/home/me/my_lib")))
  echo demo.toToml("/home/me/app")

nbText: """
Two details show up here. A path dependency is stored relative to the project
(`/home/me/my_lib` becomes `../my_lib`), so the manifest works on another machine. And the
checksum is the SHA-256 of the tarball, which is what the download is checked against
(shortened here to four bytes).

## Locked versions, and a surprise

When `gleam.toml` changes, Gleam resolves again, but it tries not to move packages you did not
touch. The versions in the manifest are *locked*: the resolver must keep them. Which ones?
`StalePackageRemover` (in `config/stale_package_remover.rs`) answers: every package whose
requirement in `gleam.toml` did not change is *fresh*, and so is everything it depends on,
recursively. Fresh packages stay locked; the rest are free to move.

That rule has a consequence that surprised me while writing the test scenarios. Take a project
that asks for `gleam_stdlib` below 0.45 and for `gleam_json`, and then widens the
`gleam_stdlib` requirement to allow 1.x:
"""

nbCode:
  proc pkg(name, version: string, requirements: seq[string] = @[]): ManifestPackage =
    ManifestPackage(name: name, version: Version.parse(version).value,
      requirements: requirements, source: ManifestPackageSource(kind: mpsHex))

  let before = Manifest(
    requirements: {"gleam_stdlib": Requirement.hex(">= 0.44.0 and < 0.45.0").get,
                   "gleam_json": Requirement.hex(">= 1.0.0 and < 4.0.0").get}.toOrderedTable,
    packages: @[pkg("gleam_stdlib", "0.44.0"), pkg("gleam_json", "2.1.0", @["gleam_stdlib"])])

  var widened = defaultPackageConfig()
  widened.dependencies = {"gleam_stdlib": Requirement.hex(">= 0.44.0 and < 2.0.0").get,
                          "gleam_json": Requirement.hex(">= 1.0.0 and < 4.0.0").get}.toOrderedTable
  for name, version in widened.locked(some(before)):
    echo name, " stays at ", version

nbText: fmt"""
`gleam_stdlib` changed, yet it stays locked: `gleam_json` did not change, so it is fresh, and
so is everything it depends on, `gleam_stdlib` included. Widening a requirement does not
upgrade the package; `gleam update` does. Both compilers agree on this (the scenario `locked`
below), and that is the point of the exercise: the port does not have to find Gleam's choices
sensible, only the same. (They are sensible, by the way: the manifest moves only when you ask.)

`gleam update gleam_json` then tries to move `gleam_json` alone, and cannot: `gleam_json` 3
needs a newer `gleam_stdlib`, which is still locked as a direct requirement. Gleam says so,
listing the major versions it could not reach:

"""

nbCode:
  echo output("locked", 2)

nbText: """
## Asking Hex over HTTPS

So far the port read Hex through recorded files. Step 3 above needs live answers, so the port
now has a real HTTP client (`cli/http.nim`). Upstream uses reqwest with rustls; the port uses
Nim's `std/httpclient`, which speaks TLS through the system's OpenSSL
([decision 0018](../../decisions/#0018-the-hex-client-s-hashes-signatures-and-gzip-are-written-here-only-tls-comes-from-the-system)
said the transport would be the one thing not written here). Like reqwest it trusts the
system's certificates, adds the one named by `GLEAM_CACERTS_PATH`, and goes through the proxy
of `HTTPS_PROXY` unless `NO_PROXY` names the host. `tools/gleamc.nims` builds the command line
with `-d:ssl`; a build without it says plainly that it cannot download.

The Hex API answers in JSON, which serde reads upstream. The port reads it with `std/json` and a
few procs that give serde's messages for the mistakes Hex could make (a missing field, a wrong
type, an invalid package name), upstream's two tests of `get_package_release` included.
"""

nbNote("""serde_json ends its messages with where in the text the problem is (`at line 1 column
42`); `std/json`'s tree does not know positions, so the port's messages stop before. Hex has not
sent a broken answer in any run, and the difference is listed in `docs/divergences.md`.""",
  nkNim, "One message is shorter")

type ScenarioRow = object
  scenario, whatHappens: string
  commands, identical: int
var rows: seq[ScenarioRow]
for s in check["scenarios"]:
  rows.add ScenarioRow(scenario: s["scenario"].getStr, whatHappens: s["about"].getStr,
    commands: s["steps"].getInt, identical: s["identical"].getInt)
let scenarioTable = tabella(rows, rownameCol = "scenario"):
  tabHeader "The stories of tools/depscheck.nim", "each played by gleam and by the port"
  tabSourceNote "A command is identical when the output, the exit code, manifest.toml, packages.toml and every file under build/packages are the same."
  optCssTheme()

nbText: fmt"""
## How it was checked

Unit tests check pieces; the question that matters is whether a person sees the same thing.
`tools/depscheck.nim` sets up a project, runs one command with `gleam` in one copy and with the
port in another, changes something (a requirement, a path dependency's `gleam.toml`, a deleted
file), runs the next command, and so on. Both talk to the real Hex and share Gleam's package
cache, so a package is downloaded once. The stories cover the happy paths and the errors:
"""

nbTable scenarioTable

nbText: """
Every error a person can meet here prints the same text. Two of them, as both print them:
"""

nbCode:
  echo output("conflict", 0)
  echo ""
  echo output("path-cycle", 0)

nbFold "Every output of the run, as the reference printed it":
  nbCode:
    for s in check["scenarios"]:
      echo "== ", s["scenario"].getStr
      for i in 0 ..< s["commands"].len:
        echo "$ gleam ", s["commands"][i].getStr
        let text = s["output"][i].getStr.strip(leading = false)
        if text.len > 0: echo text

nbText: """
One thing had to be compared loosely: `build/packages/packages.toml`. Gleam writes it with the
toml crate from a `HashMap`, so its lines come in an order that changes from run to run (two
runs of the reference disagreed in the first try of the tool). The port writes them sorted, and
the tool compares the lines of each table as a set.

## What this changes for the port

- The roadmap step *Hex client and the dependency commands* is done: a project with Hex
  dependencies builds from scratch with the port alone. What is left of it is the new step
  *Git dependencies and the other dependency commands* (`deps-commands`).
- `gleamc build`, `gleamc lsp`, `gleamc deps download` and `gleamc update` call the real
  download. The stand-ins that read `manifest.toml` as it was are gone, from the build and from
  the language server.
- `manifest.rs` and `requirement.rs` are ported whole; `config.rs` gained `locked` and its
  stale package remover.
- Two wanted differences are new in `docs/divergences.md` (the order of `packages.toml`, the
  JSON message), and one is temporary (git dependencies fail with a message that says so).
- `tools/depscheck.nim` needs the network, so it is run by hand, not in CI. Run it after a
  change to the dependency code.

## Sources

- `compiler-cli/src/dependencies.rs`, `compiler-cli/src/dependencies/dependency_manager.rs`,
  `compiler-cli/src/dependencies/tests.rs`, `compiler-cli/src/http.rs`,
  `compiler-cli/src/text_layout.rs`, `compiler-core/src/manifest.rs`,
  `compiler-core/src/requirement.rs`, `compiler-core/src/config/stale_package_remover.rs`,
  `compiler-core/src/hex.rs` and `hexpm/src/lib.rs` in
  [gleam-lang/gleam v1.19.2](https://github.com/gleam-lang/gleam/tree/v1.19.2).
- [The Hex HTTP API](https://github.com/hexpm/specifications/blob/main/http_api.md), for the
  release endpoint.
- In this repository: `src/gleam_in_nim/cli/dependencies.nim`, `cli/http.nim`, `manifest.nim`,
  `config/stale_package_remover.nim`, `tools/depscheck.nim`, `tests/test_dependencies.nim`.
"""

nbSave
