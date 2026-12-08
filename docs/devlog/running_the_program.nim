## devlog: 8 Dec 2026 ZM | Running the program | The first of the everyday commands: the port now does `gleam run`, `gleam test` and `gleam dev`, and upstream's own output tests, twenty small programs that print with `echo` or crash, give the snapshot's output byte for byte on the BEAM and on Node.
## kind: port
import std/[os, strutils]
import nimib
import ../blocks

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "running_the_program"

proc withoutColour(text: string): string =
  ## The terminal colour codes (ESC [ ... m) the programs print, left out.
  var i = 0
  while i < text.len:
    if text[i] == '\e':
      while i < text.len and text[i] != 'm': inc i
    else:
      result.add text[i]
    inc i

proc withoutTiming(text: string): string =
  ## The line `Compiled in 0.31s` differs run to run.
  for line in text.splitLines:
    if "Compiled in" notin line: result.add line & "\n"

let lines = readFile(data / "test_output.txt").strip.splitLines
var passed, failed: seq[string]
var skippedLine = ""
for line in lines:
  let l = line.strip
  if l.startsWith("[OK] "): passed.add l[5 .. ^1]
  elif l.startsWith("[FAILED] "): failed.add l[9 .. ^1]
  elif l.startsWith("skipped"): skippedLine = l
let cases = passed.len + failed.len - 2  # the two tests of module names are not cases
doAssert failed.len == 0

var same = true
for name in ["", "-main"]:
  let port = readFile(data / ("port" & name & ".txt")).withoutTiming
  let reference = readFile(data / ("reference" & name & ".txt")).withoutTiming
  same = same and port == reference
doAssert same
let panicRun = readFile(data / "port-main.txt").withoutColour
let missingRun = readFile(data / "port.txt").withoutColour

nbText: """
## The short version

- `gleam build` was ported [two milestones ago](../building-a-project/); this step adds the
  commands that build *and then run*: `gleam run`, `gleam test` and `gleam dev`. They are one
  upstream file, `compiler-cli/src/run.rs`, now `cli/run.nim`.
- Upstream checks them with **test-output**, a test crate of """ & $cases & """ tiny projects
  whose `main` prints values with `echo` or crashes on purpose. The test runs each one and
  compares what the program writes to stderr with a snapshot. The port runs the same projects:
  **""" & $cases & """ of """ & $cases & """ give the snapshot's output**, on the BEAM and on Node.
- Upstream also runs them on Deno and Bun. Those are not installed in this sandbox, so here
  they were skipped; the Smoke workflow now installs both and runs every case on all four.
- On the same project, `gleamc run` and the reference's `gleam run` print the same thing,
  build lines and error messages included, apart from how many seconds the build took.

## What `gleam run` does

Three things, in order. First, **build**, exactly as `gleam build` does, for the target the
module needs. Then **check the module**: it must exist and have a `main` function that is
public, takes no arguments, and can run on this target. Each failure is its own error, with
its own hint:
"""

nbCode:
  echo missingRun

nbText: """
That was `gleam run` in a project whose package is called `panic_stack_trace` but whose
module is `main`: by default `run` looks for the module named after the package, `test` for
`<package>_test` and `dev` for `<package>_dev`. `--module` picks another one, even one from a
dependency, and then upstream builds only the dependencies.

Last, **start the runtime**, a different program for each target:

- On Erlang, `erl` with every package's `ebin` folder on the code path, told to evaluate
  `<package>@@main:run(<module>)`: the small entry module that the build writes for every
  package, which calls `main` and turns a crash into Gleam's error report.
- On JavaScript, the build directory gets one more file, `gleam@@private_main_v1.19.2.mjs`,
  two lines long: import `main` from the module, call it. Node and Bun run that file; Deno runs
  it with the permissions `gleam.toml` grants it (`--allow-read`, `--allow-net` and the rest).

The same project with `--module main`, which panics three calls deep:
"""

nbCode:
  echo panicRun

nbNote("""
The error report and the stack trace come from the program itself, not from the compiler: on
Erlang the entry module catches the crash and prints it. That they match the snapshot says that the port
wrote the same Erlang and the same JavaScript as the reference, down to the line numbers.
""", nkDone, "Same output, both runtimes")

nbFold("Upstream's output tests, as the port ran them"):
  nbCode:
    for line in lines: echo line.strip

nbText: """
## What the port does differently

- **Dependencies are not downloaded yet.** Before building, upstream resolves the dependencies
  and downloads them from Hex (`download_dependencies`, in `dependencies.rs`), which is the
  roadmap step *hex-client*, under way in another thread. Until it lands, `cli/build.nim`
  has a stand-in: it reads `manifest.toml` and expects the packages already in
  `build/packages`. A project with no dependencies and no manifest gets the empty manifest
  upstream writes, and the same *Resolving versions* line.
- One test case, `echo_dict`, depends on the standard library, which upstream's test fetches
  from Hex (the newest that fits). The port's test pins the version the reference chose when it
  was copied and fetches that tarball with `tools/hexfetch.nim`, the small Hex fetcher that
  `tools/porttests.nim` already had, now a module of its own.
- Upstream ignores Ctrl-C while the program runs, so that the Erlang shell gets it. The port
  does not install a handler; the child program has the terminal either way.
- Upstream checks a module name with a regular expression. The compiler of the port uses no
  regex library, so it checks the same rule by hand: lowercase parts that start with a
  letter, joined by `/`. Upstream's two unit tests of that rule pass.
- `gleam test` takes no `--no-print-progress` upstream, and neither does the port's.

## What this changes for the port

- `tools/gleamc.nim` takes `run`, `test` and `dev`, and finds the project root in the parent
  directories as upstream does. The next part of this step ports the dispatch of all the
  commands (`compiler-cli/src/lib.rs`) into `src/gleam_in_nim/cli/`, and the rest of the
  everyday commands: `check`, `clean`, `format` and `export`, with upstream's test-commands.
- Eight errors are new in `error.nim` (an invalid module name, a missing module, the four ways a
  `main` can be unfit, an invalid runtime, a missing project root), rendered as upstream does.
- `tests/test_output.nim` is not in `tests/all.nim`, because it needs the runtimes; the Smoke
  workflow runs it with OTP 28, Node, Deno and Bun, and there a skipped run fails the job.

## Sources

- Upstream, at the pin: `compiler-cli/src/run.rs`, `compiler-cli/src/config.rs`
  (`find_package_config_for_module`), `compiler-cli/src/lib.rs` (the commands `run`, `test`
  and `dev`), `compiler-core/src/type_.rs` (`get_main_function`,
  `assert_suitable_main_function`), `compiler-core/src/build/project_compiler.rs`
  (`Built::get_main_function`), `compiler-core/src/error.rs`, and the test crate
  `test-output` (`src/tests/output.rs`, its cases and snapshots).
- In this repository: `src/gleam_in_nim/cli/run.nim`, `cli/config.nim`, `cli/build.nim`
  (`downloadDependencies`), `typ/main_function.nim`, `tools/gleamc.nim`, `tools/hexfetch.nim`,
  `tests/test_output.nim` with `tests/golden/test_output/`, and the data and script in
  `docs/devlog/data/running_the_program/`.
"""

nbSave
