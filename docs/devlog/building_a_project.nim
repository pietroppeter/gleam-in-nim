## devlog: 8 Dec 2026 ZF | gleam build, by the port | The project compiler is ported: the port builds a whole project, every dependency first and then the root package, and its build directory is the reference's, file for file, on every project of the corpus, for Erlang and for JavaScript.
## kind: port
import std/[os, strutils]
import nimib
import ../blocks

nbInit
nb.usePost()

const root = currentSourcePath().parentDir.parentDir.parentDir
const data = currentSourcePath().parentDir / "data" / "building_a_project"

proc numbers(line: string): seq[float] =
  for word in line.replace(",", " ").replace("/", " ").replace(";", " ").splitWhitespace:
    try: result.add parseFloat(word.strip(chars = {'s', ':'}))
    except ValueError: discard

# The last lines of `nim r -d:release tools/projectcheck.nim` (see regenerate.sh).
let output = readFile(data / "projectcheck.txt").strip.splitLines
let summary = numbers(output[^1])
let (identical, total, different) = (int(summary[0]), int(summary[1]), int(summary[2]))
let differences = readFile(data / "differences.txt").strip.splitLines
let (refSeconds, portSeconds) = (summary[3], summary[4])
let slower = int(portSeconds / refSeconds + 0.5)
var slowest: seq[string]
for line in output:
  if line.startsWith("slowest: "): slowest.add line["slowest: ".len .. ^1]

proc snapshotTests(): int =
  for kind, path in walkDir(root / "tests" / "golden" / "project_compiler"):
    if path.endsWith(".snap"): inc result

nbText: """
## The short version

- `gleam build` now has a port. The project compiler (`project_compiler.rs`) takes a
  project, orders its dependencies so that each package comes after the packages it needs,
  compiles them one by one with [the package compiler](../compiling-a-package/), then
  compiles the root package. Upstream's """ & $snapshotTests() & """ snapshot tests of it
  pass.
- Around it came what `gleam build` needs to run for real: the lock of the build directory,
  the lines it prints (`Compiling gleam_stdlib`), the bridge to the Erlang compiler (an
  `escript` the build talks to), and Elixir's libraries for dependencies written in Elixir.
  `gleamc build` is the port's command.
- Checked on the corpus, **""" & $identical & " of " & $total & """ builds** (every project,
  once for Erlang and once for JavaScript) leave a build directory identical to the
  reference's and print the same lines. Every build directory is identical; the """ &
  $different & """ other builds printed one warning less than the reference, which prints
  that warning only on some runs.
- The port is about **""" & $slower & """ times slower** than the reference on these builds.
  That is the next step.
"""

nbText: """
## From one package to a project

[Compiling a package](../compiling-a-package/) ended with a function that compiles one
package, given the interfaces of the modules it may import. A project is a tree of such
packages: the root package, the packages it depends on, theirs, and so on, as
`manifest.toml` lists them. The project compiler is the loop around that function:

1. **Check the build directory.** A file named `fingerprint` in `build/dev/erlang` (or
   `javascript`) holds the compiler version and two flags (TypeScript declarations and source
   maps). If it does not match, the whole directory goes, so that no file of an older
   compiler or another configuration survives.
2. **Write the prelude** for JavaScript: `prelude.mjs`, the module every generated module
   imports, and its TypeScript declarations if asked for.
3. **Order the packages.** A topological sort of the manifest: a package comes after the
   packages it requires. The names are sorted first, so the order is the same on every run.
4. **Compile each dependency** with the tool it was written for. A Gleam package goes to the
   package compiler, in production mode and without enforcing that every function exists for
   the target. An Erlang package goes to `rebar3`, an Elixir one to `mix`.
5. **Compile the root package** last, in the mode asked for, with its warnings counted (and
   refused, with `--warnings-as-errors`).

All the packages share one table of module interfaces: when `gleam_json` is typed, the
interfaces of `gleam_stdlib` are already in it.
"""

nbNote("""
Upstream's test cases of the project compiler (`test-project-compiler`) build six small
projects in each mode, dev, prod and lsp. They run on an in-memory file system whose files
sit under paths relative to the case while the project root is absolute, so the compiler
finds no source files and what they check is the frame of a build: the fingerprint, the
preludes, the Erlang entry point and the `.app` file. All """ & $snapshotTests() &
""" snapshots match. The real check is the next section.
""", nkDone, "Upstream's tests")

nbText: """
## How it was checked

`tools/projectcheck.nim` takes every package of the corpus that has goldens (the ones
[A corpus of real Gleam](../a-corpus-of-real-gleam/) pinned and the reference has built
once, so their Hex dependencies are already in `build/packages`). For each package and each
target it copies the repository without its build output and runs, in that one copy, first
the reference `gleam build --target T`, then the port's `gleamc build --target T`, keeping
each `build/dev/T`. Then it compares them:

- every file and symlink must exist in both, with the same bytes;
- the exit code and every line printed must be the same, once the timings are taken out;
- a `.cache` file (a module's interface) is compared by meaning, by the reference's own
  decoder, because Rust writes its hash maps in a random order: two runs of the reference
  itself do not give the same bytes. The same holds for `.cache_meta`, which the port's
  reader (checked against Rust in [Loading a module](../loading-a-module/)) decodes.

As in the goldens, no Erlang is installed: a stand-in `escript` answers every request to
compile BEAM files with "ok", and stand-ins for `rebar3`, `mix` and `elixir` do nothing.
Both compilers meet the same stand-ins, so both stop at the same place.
"""

nbText: """
| builds | identical | different |
|---|---|---|
| """ & $total & " | " & $identical & " | " & $different & """ |

The """ & $different & """ differences of that run, as `tools/projectcheck.nim` prints them:
"""

nbCode:
  for line in differences: echo line

nbText: """
Both are a warning *Unreachable pattern* that the reference printed and the port did not,
just before `Compiling gbor`: the place where, in the first run, the reference warned about
`Finite(0.0), ... | Finite(-0.0), ...` in the package `ieee_float`, which these projects
depend on. The reference decides that warning at random, see the note below.
"""

nbNote("""
The first full run had 271 builds whose printed output differed, and no build directory that
differed. 264 of them were the warning *Incompatible gleam version range*: a package that
says `gleam = ">= 0.32.0"` but uses a feature of 1.3. The type checker never received the
package's range, so it never warned; the thread of milestone M2 found and fixed the same gap
at the same time, comparing warnings on the corpus. Four more were type errors in several
modules, printed in another order: the order of paths is component by component in Rust
(`crypto/subtle.gleam` before `crypto.gleam`), which that fix also brought. The last three
were the reference's own randomness, already met in the exhaustiveness post: whether a
pattern that matches `0.0` makes a later `-0.0` unreachable changes from run to run, so the
reference sometimes warns and sometimes does not. With main merged, a rerun of those
builds matched, every one; the final run below met the same coin twice more.
""", nkGleam, "What the first run found")

nbText: """
## The bridge to Erlang

To turn Erlang into BEAM files Gleam does not start the Erlang compiler once per module.
It starts one `escript` for the whole build, running a small Erlang program
(`gleam@@compile.erl`), and writes to it one line per package, an Erlang term:

```erlang
{"build/dev/erlang", "build/dev/erlang/wibble/ebin", ["build/dev/erlang/wibble/_gleam_artefacts/wibble.erl"]}.
```

then reads lines back until it says `gleam-compile-result-ok` or
`gleam-compile-result-error`. The port starts it with `posix_spawnp` so that stdin and
stdout are pipes and stderr goes straight to the terminal, as Rust's `Command` does.
The thread of milestone M4 has already used this bridge to build `test/language` and
gleam_stdlib and run their tests on the BEAM.
"""

nbText: """
## Speed

On the builds that matched, the reference took """ & formatFloat(refSeconds, ffDecimal, 1) &
""" seconds in all and the port """ & formatFloat(portSeconds, ffDecimal, 1) & """: about
""" & $slower & """ times slower, worse than on a single package. These numbers
include the speed-ups of the side quest [Where the time goes](../where-the-time-goes/). The
slowest builds:
"""

nbCode:
  for line in slowest: echo line

nbText: """
The reason is the one the last post named, grown: each module's analysis copies the table
of every interface typed so far, and in a project that table holds the interfaces of all
the dependencies, not just of one package. Upstream shares one persistent map. The side
quest measured that copy as the largest cost left; sharing the table is this step's next
pull request.
"""

nbText: """
## What this changes for the port

- The roadmap step *Project compiler* has its port and its check; it stays open for the
  speed fix, which is part of its definition.
- `gleamc build` builds a project whose dependencies are already downloaded. Resolving and
  downloading them is the step *Hex client*.
- The BEAM bridge is here, so milestone M4 (running the tests on the BEAM) can build on it.
- `tools/projectcheck.nim` joins the differential tools: run it after a change to the build.

## Sources

- Upstream, at the pin: `compiler-core/src/build/project_compiler.rs`,
  `compiler-core/src/build/elixir_libraries.rs`, `compiler-cli/src/build.rs`,
  `compiler-cli/src/build_lock.rs`, `compiler-cli/src/beam_compiler.rs`,
  `compiler-cli/src/cli.rs` (the progress lines), `test-project-compiler/`.
- In this repository: `src/gleam_in_nim/build/project_compiler.nim`,
  `src/gleam_in_nim/build/elixir_libraries.nim`, `src/gleam_in_nim/cli/build.nim`,
  `src/gleam_in_nim/cli/build_lock.nim`, `src/gleam_in_nim/cli/beam_compiler.nim`,
  `src/gleam_in_nim/cli/cli.nim`, `tests/test_project_compiler.nim`,
  `tools/projectcheck.nim`, `tools/gleamc.nim`; the numbers in
  `docs/devlog/data/building_a_project/`.
"""

nbSave
