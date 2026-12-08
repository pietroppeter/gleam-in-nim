## devlog: 8 Dec 2026 Y | Gleam's own tests, on Node | Milestone M5: upstream's language tests and the standard library's tests, compiled by the port to JavaScript and run on Node, pass, and every file the port writes for them is the reference's, byte for byte. Now on every pull request.
## kind: tooling
import std/[os, strutils]
import nimib
import ../blocks
import gleam_in_nim/javascript

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "gleam_tests_on_node"

type Suite = object
  name, report: string
  passed, files, different, exitCode: int

proc readSuites(): seq[Suite] =
  ## The summary lines of tools/porttests.nim, `all --compare`:
  ## `language: 489 passed, no failures (node exit 0), 106 generated files identical ..., 0 different`
  for line in readFile(data / "porttests.txt").strip.splitLines:
    let (name, rest) = (line.split(": ", 1)[0], line.split(": ", 1)[1])
    let words = rest.replace(",", "").replace("(", "").replace(")", "").splitWhitespace
    result.add Suite(name: name, report: rest.split(" (")[0], passed: parseInt(words[0]),
      exitCode: parseInt(words[words.find("exit") + 1]),
      files: parseInt(words[words.find("generated") - 1]),
      different: parseInt(words[^2]))

let suites = readSuites()
let language = suites[0]
let stdlib = suites[1]
doAssert language.name == "language" and stdlib.name == "stdlib"
doAssert language.exitCode == 0 and stdlib.exitCode == 0

nbText: """
## The short version

- Gleam's repository has a project whose only job is to be compiled and run: `test/language`,
  """ & $language.passed & """ small tests of the language itself (integers, floats, bit
  arrays, guards, records, pipes, imports...). Its `Makefile` runs it on Erlang, Node, Deno
  and Bun.
- The port now compiles it to JavaScript, with its two dependencies from Hex, and Node runs it:
  **""" & language.report & """**. The standard library's own tests, compiled the same way:
  **""" & stdlib.report & """**.
- Every file the port writes for them (""" & $(language.files + stdlib.files) &
  """ JavaScript modules and copied native files) is **byte for byte** what the reference
  writes for `gleam test --target javascript`: """ & $(language.different + stdlib.different) &
  """ differ.
- That is milestone **M5, JavaScript parity**: the corpus half was already there (every corpus
  package compiles to the same JavaScript); this is the half that runs. It is now a step of the
  *Smoke* workflow, so every pull request runs both suites on Node.

## What `gleam test` does on Node

There is less to it than one might think. For a package and its dependencies the build tool:

1. compiles every dependency (here `gleam_stdlib` and `gleeunit`, downloaded from Hex at the
   versions of `manifest.toml`), then the package with its `test/` folder, each into
   `build/dev/javascript/<package>/`;
2. writes the **prelude**, `build/dev/javascript/prelude.mjs`, the module every generated
   module imports for what Gleam needs at runtime: lists, custom types, bit arrays, `Ok` and
   `Error`, structural equality, integer division that does not crash on zero;
3. writes a two-line entry module and hands it to `node`:
"""

nbCode:
  let testModule = "language_test"
  echo "import { main } from \"./" & testModule & ".mjs\";\nmain();"

nbText: """
The rest is gleeunit, a Gleam library: its `main`, written in JavaScript, walks the `test/`
folder, imports the compiled module of every `.gleam` file, and calls each exported function
whose name ends in `_test`. A test fails by throwing, which is what a failed `assert` does.
"""

nbNote("""
The prelude is not generated: it is a hand-written file of upstream's
(`compiler-core/templates/prelude.mjs`) that the compiler carries inside its binary. The port
does the same, with Nim's `staticRead`: `PRELUDE` in `javascript.nim`, """ &
  $PRELUDE.countLines & """ lines, copied unchanged.
""", nkNim, "The prelude, in the binary")

nbText: """
## The harness

`nim r -d:release tools/porttests.nim [language|stdlib|all] [--compare]` does the three steps
above with the port: the compiler is the port's `compile-package`, called once per package as
the build tool calls it, and the entry module and the prelude are written as upstream writes
them. A suite passes when Node exits with 0.

With `--compare` it also runs the reference `gleam test` on a second copy, and checks that
both report the same numbers and that every generated file outside `_gleam_artefacts` (the
caches, which hold timestamps) is identical. Tarballs from Hex are checked against the
`outer_checksum` of the manifest before they are unpacked.
"""

nbCode:
  echo readFile(data / "porttests.txt")

nbText: """
Nothing needed fixing. The JavaScript generator was checked byte for byte on the corpus two
steps ago, the type checker on every corpus package before that, and these suites use no
feature the corpus did not. What this step adds is the proof that the bytes also **do** the
right thing: """ & $(language.passed + stdlib.passed) & """ tests that execute the port's
output and compare values at runtime.

## What this changes for the port

- New: `tools/porttests.nim`, and a step in `.github/workflows/smoke.yml` that runs it on
  every pull request, with `--compare` against the pinned reference binary.
- New: `PRELUDE` and `PRELUDE_TS_DEF` in `javascript.nim`, upstream's two templates in
  `src/gleam_in_nim/templates/`.
- The roadmap step *Milestone M5: JavaScript parity* is **done**. Next for this thread is M4,
  the same on the BEAM, which needs the bridge that turns Erlang into `.beam` files
  (`beam_compiler.rs`) and OTP 28, which the *Smoke* workflow already installs.

## Sources

- Upstream's [`test/language`](https://github.com/gleam-lang/gleam/tree/v1.19.2/test/language),
  its [`Makefile`](https://github.com/gleam-lang/gleam/blob/v1.19.2/test/language/Makefile)
  (Erlang, Node, Deno and Bun), and `write_javascript_entrypoint` in
  [`compiler-cli/src/run.rs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-cli/src/run.rs),
  Gleam v1.19.2.
- The prelude: [`compiler-core/templates/prelude.mjs`](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/templates/prelude.mjs).
- [gleeunit](https://github.com/lpil/gleeunit) 1.11.0 and
  [gleam_stdlib](https://github.com/gleam-lang/stdlib) 1.0.5 from Hex; the standard library's
  tests at the corpus commit (`corpus/corpus.json`).
- The numbers above are in `docs/devlog/data/gleam_tests_on_node/porttests.txt`, the output of
  `tools/porttests.nim all --compare`.
"""

nbSave
