## devlog: 8 Dec 2026 S | The standard library, compiled by the port | Milestone M3: the port's `gleam compile-package` writes the same files as the reference, byte for byte, for gleam_stdlib and every package of the corpus, in Erlang and in JavaScript.
## kind: port
import std/[os, sequtils, strutils]
import nimib
import ../blocks

nbInit
nb.usePost()

const root = currentSourcePath().parentDir.parentDir.parentDir
const data = currentSourcePath().parentDir / "data" / "compiling_the_corpus"

proc numbers(line: string): seq[float] =
  for word in line.replace(",", " ").replace("s", " ").splitWhitespace:
    try: result.add parseFloat(word)
    except ValueError: discard

# The output of tools/difftest.nim and a count of the files compared (see
# regenerate.sh in the data folder).
let lines = readFile(data / "difftest.out.txt").strip.splitLines
let erl = numbers(lines[0])
let js = numbers(lines[1])
let erlCount = numbers(lines[2])
let jsCount = numbers(lines[3])
let (erlCases, erlSame) = (int(erl[0]), int(erl[1]))
let (jsCases, jsSame) = (int(js[0]), int(js[1]))
let (erlRepos, erlFiles) = (int(erlCount[1]), int(erlCount[2]))
let (jsRepos, jsFiles) = (int(jsCount[1]), int(jsCount[2]))
# Three runs each on gleam_stdlib, in seconds, on a four-core sandbox.
let timing = readFile(data / "timing.txt").strip.splitWhitespace
let portTimes = timing[1 .. 3].mapIt(parseFloat(it))
let refTimes = timing[5 .. 7].mapIt(parseFloat(it))
let slower = int(portTimes.foldl(a + b) / refTimes.foldl(a + b) + 0.5)

proc copierTests(): int =
  readFile(root / "tests" / "test_native_file_copier.nim").count("  test \"")

nbText: """
## The short version

- **Milestone M3 is reached.** `gleam compile-package` is the command other build tools
  (rebar3, mix) call to compile one Gleam package whose dependencies are already compiled.
  The port now has it. Run over **""" & $erlCases & """ packages** of the corpus
  (""" & $erlRepos & """ repositories, gleam_stdlib among them), it writes **""" &
  $erlSame & " of " & $erlCases & """** output folders identical to the reference's, byte for
  byte: """ & $erlFiles & """ files of Erlang, record headers and copied native code, plus
  the same stdout, stderr and exit code.
- The same run for JavaScript: **""" & $jsSame & " of " & $jsCases & """** packages
  (""" & $jsFiles & """ files) identical. That is half of milestone M5; the other half is
  running the language tests on Node.
- What it took after [the package compiler](../compiling-a-package/): the real file system,
  the copier of native files (""" & $copierTests() & """ upstream tests, all passing), the
  command itself, and a small binary, `gleamc`, that takes the reference's command line.
- The first full run matched. Nothing had to be fixed on the way, which says more about the
  steps before this one than about this one: each stage had already been checked against
  upstream on its own.
"""

nbText: """
## What compile-package is

`gleam build` does everything: it resolves versions, downloads packages, and compiles them
in order. Underneath, it compiles one package at a time. `compile-package` exposes that one
step, so a build tool written for Erlang or Elixir can drive Gleam:

```sh
gleam compile-package --target erlang --no-beam \
  --package . --out build/out --lib build/dev/erlang
```

It reads the `.cache` files of every package in `--lib` (the interfaces of the
dependencies, decoded by the port since [The cache of a module](../the-cache-of-a-module/)),
then runs the package compiler on `--package`, writing to `--out`. With `--no-beam` the
Erlang comes out as source text, `.erl`, instead of the abstract format, so no Erlang
installation is needed and the result is easy to compare.
"""

nbText: """
## What was missing

Three small pieces sat between the package compiler and a command:

1. **The real file system.** Until now every test ran on upstream's in-memory file system.
   `cli/fs.nim` ports `ProjectIO` of `compiler-cli/src/fs.rs`: reading, writing, copying and
   linking files on disk, with each failure turned into upstream's `Error::FileIo`, the same
   kind, action and path.
2. **The native file copier.** A package can ship Erlang or JavaScript of its own (the FFI
   files of gleam_stdlib, `gleam_stdlib.erl` and `gleam_stdlib.mjs`, are the best known).
   The copier puts them next to the generated code and refuses clashes: two Erlang modules of
   one name anywhere in the tree, or a Gleam module and a native file that would write the
   same module. Its """ & $copierTests() & """ upstream tests were translated by a script,
   `tools/copiertests.py`, rather than by hand, and all pass.
3. **The command and a binary.** `cli/compile_package.nim` ports the command, and
   `tools/gleamc.nim` parses the same flags as the reference and prints errors the same
   way, so the existing differential tester can run it in place of `gleam`.
"""

nbNote("""
Upstream compiles Erlang to BEAM through a long-lived `escript` it talks to over stdin. The
port does not have that yet, so `gleamc` asks for `--no-beam` on Erlang. Running the port's
output on the BEAM is the next milestone, M4.
""", nkNim, "Only --no-beam for now")

nbText: """
## How it was checked

The corpus is """ & $erlRepos & """ repositories of real Gleam pinned at exact commits (see
[A corpus of real Gleam](../a-corpus-of-real-gleam/)). For each package, `tools/golden.nim`
has the reference binary build it, which also downloads and compiles its Hex dependencies,
and then run `compile-package` for each target, keeping the output folder, stdout, stderr and
the exit code. `tools/difftest.nim` then runs the candidate, here `gleamc`, the same way in
the same folder, and compares everything byte for byte except the `.cache` files, whose maps
Rust writes in random order (they were compared by meaning in
[The cache of a module](../the-cache-of-a-module/)).
"""

nbText: """
| target | packages | identical | files compared |
|---|---|---|---|
| Erlang, `--no-beam` | """ & $erlCases & " | " & $erlSame & " | " & $erlFiles & """ |
| JavaScript | """ & $jsCases & " | " & $jsSame & " | " & $jsFiles & """ |

Fewer packages are compared for JavaScript because many corpus packages only build for
Erlang (they use Erlang-only libraries such as OTP), and a package the reference cannot
build has no golden to compare with.
"""

nbNote("""
The one failure of the first attempt was on the very first package, gleam_stdlib, and it was
not in the compiler: the stand-in that read `gleam.toml` stopped on the `gleam = ">= ..."`
requirement, which it did not check yet. With the check written, everything matched. The
thread porting `config.rs` has since replaced the stand-in with the real `PackageConfig`.
""", nkDone, "The only fix")

nbText: """
## Speed

The port is correct, not yet fast. On gleam_stdlib, three runs each in this sandbox: the
port took """ & portTimes.mapIt(formatFloat(it, ffDecimal, 2)).join(", ") & """ seconds,
the reference """ & refTimes.mapIt(formatFloat(it, ffDecimal, 2)).join(", ") & """: about
**""" & $slower & """ times slower**. One cause is known: the port's type checker takes the
table of module interfaces by value, so each module analysis copies every interface typed
so far, where upstream shares one persistent map. That fix is on the
[roadmap](../../roadmap/) under the project compiler; the final audit will compare speed
properly.
"""

nbText: """
## What this changes for the port

- Milestone **M3** is reached: the [roadmap](../../roadmap/) marks it done.
- Milestone **M5** has its first half: byte identical JavaScript on the corpus. Running
  `test/language` on Node is what remains.
- The port can now be used where Gleam's own `compile-package` is: next to rebar3 or mix,
  with `--no-beam`.
- Next: **M4**, running the output on the BEAM, which needs the BEAM compiler bridge of
  `beam_compiler.rs`; and the project compiler, which turns many `compile-package` steps
  into `gleam build`.

## Sources

- Upstream, at the pin: `compiler-cli/src/compile_package.rs`, `compiler-cli/src/fs.rs`,
  `compiler-cli/src/config.rs` (`read`), `compiler-core/src/build/native_file_copier.rs` and
  its tests.
- In this repository: `src/gleam_in_nim/cli/compile_package.nim`,
  `src/gleam_in_nim/cli/fs.nim`, `src/gleam_in_nim/build/native_file_copier.nim`,
  `tests/test_native_file_copier.nim`, `tools/copiertests.py`, `tools/gleamc.nim`,
  `tools/golden.nim`, `tools/difftest.nim`; the numbers in
  `docs/devlog/data/compiling_the_corpus/`.
"""

nbSave
