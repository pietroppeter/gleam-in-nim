## devlog: 8 Dec 2026 W | What a package offers | The port writes a package's public face as JSON, as `gleam export package-interface` does, and checks it against the reference on every package of the corpus; then it checks the warnings and errors of whole builds, and finds two bugs on the way.
## kind: port
import std/[os, sequtils, strutils, tables]
import nimib
import tabelline, tabelline/nimib
import ../blocks
import gleam_in_nim/[error, warning]
import ../../tools/pkginterface

nbInit
nb.usePost()

const here = currentSourcePath().parentDir
const data = here / "data" / "package_interface"

type Outcome = object
  ## One line of interface.txt or build.txt (see regenerate.sh):
  ## exit code, the tool's summary line, the golden's folder.
  code: int
  summary, package: string

proc readOutcomes(file: string): seq[Outcome] =
  for line in readFile(data / file).strip.splitLines:
    let words = line.splitWhitespace
    result.add Outcome(code: parseInt(words[0]), summary: words[1 .. ^2].join(" "),
                       package: words[^1])

proc numberAfter(summary, word: string): int =
  ## `identical: 19 modules, ...`: the number before `word`.
  let words = summary.replace(",", "").splitWhitespace
  for i in 1 ..< words.len:
    if words[i] == word: return parseInt(words[i - 1])

proc thousands(n: int): string = insertSep($n, ',')

let interfaces = readOutcomes("interface.txt")
let identicalInterfaces = interfaces.filterIt(it.summary.startsWith("identical"))
let moduleCount = identicalInterfaces.mapIt(it.summary.numberAfter("modules")).foldl(a + b, 0)
let byteCount = identicalInterfaces.mapIt(it.summary.numberAfter("bytes")).foldl(a + b, 0)
let stdlib = interfaces.filterIt(it.package == "gleam-lang__stdlib/_root")[0]

let builds = readOutcomes("build.txt")
let identicalBuilds = builds.filterIt(it.summary.startsWith("identical"))
let skippedBuilds = builds.filterIt(it.summary.startsWith("skipped"))
let differentBuilds = builds.filterIt(it.summary.startsWith("different"))
let warningCount = identicalBuilds.mapIt(it.summary.numberAfter("warnings")).foldl(a + b, 0)
let snapshots = toSeq(walkFiles(here.parentDir.parentDir / "tests/golden/package_interface/*.snap")).len

nbText: """
## The short version

- A Gleam package can describe what it offers to the world: every public module, type,
  constructor, constant and function, with its type, its documentation and whether it is
  deprecated, in one JSON file. `gleam export package-interface` writes it, and
  `gleam docs build` writes it beside the documentation.
- The port now writes the same file. This step ports upstream's `package_interface.rs` and
  builds a tool on top of the port's package compiler that does what the command does.
- It is **identical, byte for byte**, to the reference's on all """ & $snapshots &
  """ of upstream's tests, on the standard library (""" & $stdlib.summary.numberAfter("modules") &
  """ modules, """ & thousands(stdlib.summary.numberAfter("bytes")) & """ bytes of JSON),
  and on **every one of the """ & $interfaces.len & """ corpus packages** the reference could
  export: """ & thousands(moduleCount) & """ modules, """ & thousands(byteCount) & """ bytes.
- The same tool then builds a package the way `gleam build` does, dependencies first, and prints
  every warning and error. On """ & $identicalBuilds.len & """ of the """ & $builds.len &
  """ corpus packages the output is the reference's, byte for byte (""" &
  thousands(warningCount) & """ warnings and the errors of the packages that do not compile);
  """ & $skippedBuilds.len & """ never reached the compiler in the reference run, and """ &
  $differentBuilds.len & (if differentBuilds.len == 1: " differs, for a reason" else: " differ, for reasons") & """ told below. On the way it found two bugs in the
  port: a sort that put error messages in the wrong order, and a warning that was never given.

## What a package offers

Take a small package, `lamp`, with two modules. One is public, with a type, a deprecated
function, a generic one and a private one; the other is internal, declared so in `gleam.toml`
(`internal_modules = ["lamp/wiring"]`): code the package uses but does not promise to anyone.
"""

nbCode:
  let lamp = here / "data" / "package_interface" / "lamp"
  echo readFile(lamp / "src" / "lamp.gleam")

nbText: """
The port compiles it as the reference command does: in production mode, without generating
any code, dependencies first. Then it keeps only what the outside world can see.
"""

nbCode:
  let (json, errors, warnings) = exportPackageInterface(lamp)
  doAssert errors.len == 0
  echo json.splitLines.len, " lines of JSON, ", warnings.len, " warning"
  echo warnings[0].toPrettyString

nbFold("The whole JSON of lamp"):
  nbCode:
    echo json

nbText: """
A few things to notice in it, each a rule of upstream's file:

- **Only what is public.** The private `unused` is not there, and neither is the module
  `lamp/wiring`: an internal module is left out whole, even though `toggle` uses it.
- **Types are written out in full.** `Int` is a `named` type of the module `gleam` in the
  package `""` (the prelude belongs to no package), `Lamp` is `named` in package `lamp`.
  `switch` has no annotations in the source, but its parameter is a `Lamp` in the JSON: what
  is exported is what the type checker found, not what was written.
- **Type variables are numbered again for every definition.** Inside the compiler a type
  variable has a global id, a counter shared by the whole build; in the JSON, the `a` and `b`
  of `first` are `0` and `1`, numbered in the order they appear. Two builds that type modules
  in another order still write the same file.
- **Documentation keeps its spaces and newlines.** `" Flip the switch.\n"`: the text after
  `///`, line by line, as written.
- **Every function says where it can run**: `can-run-on-erlang`, `can-run-on-javascript`, and
  whether it uses externals of each target. That is how a tool can tell that a package works
  on JavaScript without building it.
"""

nbNote("""
Upstream writes the file with `serde_json`, deriving the shape from Rust types, and its maps
are `BTreeMap`s, so the keys come out sorted. The port has no serde: it builds a small JSON tree
by hand, in the order of upstream's struct fields, sorts the map keys byte by byte as
`BTreeMap` does, and prints it with `serde_json`'s pretty printer rules (two spaces, `[]` and
`{}` when empty, the same string escapes). The file of the standard library is half a megabyte;
one stray space anywhere would show.
""", nkNim, "JSON without serde")

nbText: """
## How it was checked

Three times, from the smallest to the largest:

1. **Upstream's tests.** The 18 snapshot tests of `package_interface/tests.rs` compile a module
   or two and compare the JSON with a `.snap` file. They are replayed in
   `tests/test_package_interface.nim`, which reads the same files: all """ & $snapshots &
   """ identical.
2. **The standard library.** `nim r -d:release tools/pkginterface.nim DIR GOLDEN` compiles the
   package in DIR with the port and compares the JSON with GOLDEN. Without arguments for
   GOLDEN it takes the reference's export of `gleam_stdlib`, made by `tools/golden.nim`.
3. **The corpus.** Every package of the corpus that the reference could build and export,
   each with its own dependencies: the Hex packages the reference build downloaded, the path
   dependencies of monorepos (`lustre`'s examples build against `lustre` three folders up),
   and nothing for the packages Gleam does not build (an Erlang library compiled with
   `rebar3` has no Gleam types to export). The manifest the reference wrote says which is which.
"""

nbCode:
  var interfaceRows: seq[tuple[outcome: string, packages: int]]
  for kind in ["identical", "different"]:
    interfaceRows.add (kind, interfaces.countIt(it.summary.startsWith(kind)))
  interfaceRows.add ("did not compile", interfaces.countIt(it.code != 0 and
    not it.summary.startsWith("different")))
  let t = tabella(interfaceRows, rownameCol = "outcome"):
    tabHeader "Package interface, the port against the reference", "corpus packages"
    fmtInteger()
    optCssTheme()
  nbTable t

nbText: """
The first run of the corpus was less tidy: 47 packages failed before comparing anything,
because the tool looked for every dependency in `build/packages` and expected a `gleam.toml`
there. The fix was to read the manifest, as the build tool does. Not one interface differed.

## Warnings and errors, a whole build at a time

Milestone M2 asks for more than types: *zero differences in diagnostics*. So the tool has a
second mode, `--build`, that does what `gleam build --target erlang` does up to the code
generator, and prints what it would print:

- the dependencies in the order `order_packages` gives (the manifest's packages sorted by
  name, then topologically), each in production mode, then the package itself in development
  mode, with `test/` and `dev/`;
- every warning, as it is emitted, including those of dependencies (a fresh build shows them,
  and the corpus goldens were fresh builds);
- the error that stops the build, if any, with every failing module's errors.

The paths in messages are the ones the build tool prints: `src/...` for the package,
`build/packages/<name>/src/...` for a Hex dependency, the full path for a path dependency.
The tool compares the result with `build-erlang.txt`, the reference's output that
`tools/golden.nim` keeps without its progress lines.
"""

nbCode:
  var buildRows: seq[tuple[outcome: string, packages: int]]
  buildRows.add ("identical", identicalBuilds.len)
  buildRows.add ("different", differentBuilds.len)
  buildRows.add ("the reference stopped before compiling", skippedBuilds.len)
  let b = tabella(buildRows, rownameCol = "outcome"):
    tabHeader "gleam build, warnings and errors, the port against the reference", "corpus packages"
    fmtInteger()
    optCssTheme()
  nbTable b

nbText: """
The packages *stopped before compiling* are those where the reference run never reached the
compiler: Hex refused to answer (rate limits, on a run that downloads three hundred
packages), a committed `manifest.toml` disagreed with `gleam.toml`, or `gleam.toml` itself
was invalid. That is the territory of the steps on dependencies and on `gleam.toml`, which
check it their own way.

### The wrong order

One of the first packages compared, `plinth`, did not match. Same bytes, same 18 warnings, same
errors; but two of them in another order. Its build fails with `Unsupported target` errors
in two modules, `plinth/browser/crypto` and `plinth/browser/crypto/subtle`, and the reference
prints `subtle` first.

Upstream sorts the failed modules by path before printing them, and a path in Rust is not a
string: `Utf8PathBuf` compares **component by component**. `crypto` is a prefix of
`crypto.gleam`, so `src/plinth/browser/crypto/subtle.gleam` comes first. The port sorted the
paths as strings, where the `/` after `crypto` (byte 47) loses to the `.` (byte 46).
"""

nbCode:
  let paths = @["src/plinth/browser/crypto.gleam", "src/plinth/browser/crypto/subtle.gleam"]
  echo "as strings: ", paths[0] < paths[1]
  echo "as paths:   ", cmpUtf8Path(paths[0], paths[1]) < 0

nbNote("""
`error.nim` now sorts the failed modules with `cmpUtf8Path`, which compares the parts between
slashes. Upstream's tests never have two failing modules where one's name is a prefix of
the other's folder, which is why they did not catch it; one package of the corpus did.
""", nkDone, "Fixed")

nbText: """
### The missing warning

The second finding came from `pprint`. The reference warns about a line of a dependency,
`glam`:

```gleam
    _ if current_width > max_width -> False
```

Arithmetic and comparisons of numbers in a `case` guard arrived in Gleam 1.3.0, and `glam`
says in its `gleam.toml` that it works with `gleam >= 0.33.0`. So the compiler warns: a
user on 0.33 could not compile this. The port's type checker has the same check, word for
word, and upstream's tests of it pass; but in a real build it never fired. The package
compiler, ported two steps ago, handed the analyser the package's name and internal modules
and forgot its `gleam` version range, so the checker always believed any version was fine.
"""

nbNote("""
The package compiler now passes the range (`GleamVersion::as_pubgrub` in upstream) to the
analyser. The type checker's tests could not catch this, because they set the range
themselves; only a whole build, from `gleam.toml` to the warning, could.
""", nkDone, "Fixed")

nbText: """
### What is still different

""" & (if differentBuilds.len == 0: "Nothing." else: differentBuilds.mapIt("- `" & it.package & "`: " & it.summary).join("\n")) & """

""" & readFile(data / "differences.md") & """

## What this changes for the port

- New: `src/gleam_in_nim/package_interface.nim`, the whole of upstream's
  `package_interface.rs`, and `tests/test_package_interface.nim` with its 18 snapshots in
  `tests/golden/package_interface/`.
- New: `tools/pkginterface.nim`, the harness of milestone M2. `DIR [GOLDEN]` checks the
  package interface; `--build DIR GOLDEN` checks the warnings and errors of a whole build.
  `docs/devlog/data/package_interface/regenerate.sh` runs both over the corpus (it needs the
  corpus and its goldens, like `tools/wildtypes.nim`).
- Fixed: the order of the errors of failed modules (`cmpUtf8Path` in `error.nim`), and the
  `gleam` version range that `build/package_compiler.nim` did not pass to the analyser.
- The roadmap step *Package interface and milestone M2* is **done**, and with it milestone
  **M2, check parity**: the type checker's errors and warnings matched upstream's tests in the
  earlier steps, and the package interface now matches on the standard library and the whole
  corpus. Whole builds agree too, but for one answer the reference gives at random.

## Sources

- [`package_interface.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/package_interface.rs)
  and its [tests](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/package_interface/tests.rs);
  [`export.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-cli/src/export.rs) for
  the command; `order_packages` and `compile_gleam_package` in
  [`build/project_compiler.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/build/project_compiler.rs);
  `Error::Type` in [`error.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/error.rs).
  Gleam v1.19.2.
- Gleam's changelog for [v1.1](https://github.com/gleam-lang/gleam/blob/v1.19.2/changelog/v1.1.md),
  where the export and the file next to the docs arrived.
- The numbers above are in `docs/devlog/data/package_interface/`, with `regenerate.sh`.
"""

nbSave
