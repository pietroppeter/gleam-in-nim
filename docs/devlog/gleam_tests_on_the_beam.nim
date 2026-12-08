## devlog: 8 Dec 2026 ZA | Gleam's own tests, on the BEAM | Milestone M4: the port builds upstream's language tests and the standard library for Erlang, all the way to .beam files, and they pass on the BEAM; every file of the build, the .beam files included, is the reference's, byte for byte.
## kind: tooling
import std/[os, strutils]
import nimib
import ../blocks

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "gleam_tests_on_the_beam"

type Run = object
  suite, runtime, report: string
  passed, files, different, exitCode: int

proc readRuns(): seq[Run] =
  ## The summary lines of tools/porttests.nim with --compare:
  ## `language on erl: 491 passed, no failures (exit 0), 176 generated files identical ..., 0 different`
  for line in readFile(data / "porttests.txt").strip.splitLines:
    let head = line.split(": ", 1)[0].splitWhitespace
    let rest = line.split(": ", 1)[1]
    let words = rest.replace(",", "").replace("(", "").replace(")", "").splitWhitespace
    result.add Run(suite: head[0], runtime: head[2], report: rest.split(" (")[0],
      passed: parseInt(words[0]), exitCode: parseInt(words[words.find("exit") + 1]),
      files: parseInt(words[words.find("generated") - 1]), different: parseInt(words[^2]))

let runs = readRuns()
proc find(suite, runtime: string): Run =
  for run in runs:
    if run.suite == suite and run.runtime == runtime: return run
  raiseAssert "no run of " & suite & " on " & runtime
let language = find("language", "erl")
let stdlib = find("stdlib", "erl")
for run in runs: doAssert run.exitCode == 0 and run.different == 0

nbText: """
## The short version

- [Two steps ago](../gleam-tests-on-node/) the port compiled Gleam's own test suites to
  JavaScript and Node ran them. Now the same suites go the other way, to Erlang, and run on
  the BEAM: upstream's `test/language` reports **""" & language.report & """**, the standard
  library's tests **""" & stdlib.report & """**.
- This time the port does the whole `gleam build`: its project compiler (ported by the thread
  that did the package compiler, and used here before it is merged) compiles the three
  packages, writes the `.app` files and the entry module, and hands the Erlang to the same
  small Erlang program the reference uses to make `.beam` files.
- Every file of both builds is **byte for byte** the reference's: """ &
  $(language.files + stdlib.files) & """ files, the `.beam` files included, once both are
  built in the same folder.
- That is milestone **M4, it runs on the BEAM**. Both suites, on both targets, now run on
  every pull request.

## From Gleam to a .beam file

Since 1.19, Gleam's Erlang back end does not hand Erlang *source* to the Erlang compiler: it
writes the module's **abstract format**, the syntax tree the Erlang compiler itself works on,
as a binary Erlang term (`.abstr`; see [the Erlang builder](../the-erlang-builder/)). Something
still has to turn that into bytecode, and only Erlang can: the Erlang compiler is an Erlang
library.

So the build tool starts one Erlang program, an *escript* that upstream ships inside its binary
(`gleam@@compile.erl`), and talks to it through a pipe. For each package it writes one line,
an Erlang term naming the library folder, the output folder and the modules:

```erlang
{"build/dev/erlang", "build/dev/erlang/language/ebin", ["build/dev/erlang/language/_gleam_artefacts/language@int_test.abstr", ...]}.
```

The escript starts one worker per scheduler, each calls `compile:forms/2` on its `.abstr`
files (or `compile:file/2` on a hand-written `.erl`), and it answers with one line,
`gleam-compile-result-ok` or `gleam-compile-result-error`. One BEAM is started per build, not
one per module, which is why the Rust side keeps it alive between packages.
"""

nbNote("""
The port's side of this (`cli/beam_compiler.nim`, a port of `beam_compiler.rs`) is the work of
the thread that ports the project compiler; this step found it ready on that thread's branch
and built on it rather than porting it twice. The escript is upstream's, copied unchanged, as
the prelude was for JavaScript.
""", nkNim, "Not ported twice")

nbText: """
Then running the tests is one command, as `gleam test` builds it: every package's `ebin` on
the code path, and the entry module that the build wrote for the package.
"""

nbCode:
  let package = "language"
  echo "erl -pa build/dev/erlang/gleam_stdlib/ebin -pa build/dev/erlang/gleeunit/ebin ",
    "-pa build/dev/erlang/" & package & "/ebin -eval \"" & package & "@@main:run(" & package &
    "_test)\" -noshell -extra"

nbText: """
## Comparing .beam files

The first comparison was not clean: the `.abstr` and `.app` files were identical, the
`.beam` files were not. With the debug information stripped (`beam_lib:strip/1`) the
modules compiled from Gleam's `.abstr` files matched; the six compiled from Erlang source
(five hand-written, and the entry module the build writes) still did not. A `.beam` keeps where it was built: the options it was compiled with (the output folder
among them) and, for an `.erl` file, the path of its source. The port's build and the
reference's lived in two different folders.

`tools/porttests.nim` now builds both in the same folder: the port's first, moved aside, then
the reference's. With the same paths, every `.beam` file is identical, byte for byte, debug information
and all: given the same input in the same place, the Erlang compiler wrote the same bytes, and
the input the port gives it is the reference's.
"""

nbCode:
  echo readFile(data / "porttests.txt")

nbText: """
The table above also shows the JavaScript runs of the [previous step](../gleam-tests-on-node/),
from the same harness. Erlang and JavaScript count slightly different numbers of tests: some
tests of both suites are written for one target only.

## What this changes for the port

- `tools/porttests.nim` gains `--target erlang`: it builds the suite with the port's project
  compiler and runs it on the BEAM (Erlang/OTP 27 or newer on the PATH; the escript uses
  `maybe`). With `--compare` the reference builds in the same folder and every generated
  file, caches aside, is compared byte for byte.
- `.github/workflows/smoke.yml` runs it on every pull request, after the JavaScript runs, with
  the OTP 28 the workflow already installs.
- The roadmap step *Milestone M4: run it on the BEAM* is **done**, once the project compiler
  this step builds on is on `main`.

## Sources

- [`compiler-cli/src/beam_compiler.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-cli/src/beam_compiler.rs)
  and its escript
  [`gleam@@compile.erl`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-cli/templates/gleam@@compile.erl);
  `run_erlang_command` in
  [`compiler-cli/src/run.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-cli/src/run.rs);
  [`test/language`](https://github.com/gleam-lang/gleam/tree/v1.19.2/test/language). Gleam v1.19.2.
- Erlang's [`compile`](https://www.erlang.org/doc/apps/compiler/compile.html) module, which
  could not be read from this sandbox (erlang.org is blocked); what is said of it here is what
  the escript calls.
- The numbers above are in `docs/devlog/data/gleam_tests_on_the_beam/porttests.txt`, the
  output of `tools/porttests.nim all --target erlang --compare` and `tools/porttests.nim all
  --compare`.
"""

nbSave
