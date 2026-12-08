## devlog: 8 Dec 2026 ZZF | The audit, part four | The tests that only a hand could port: what `find_node` answers inside small expressions, `gleam new` in a dozen folders, the file helpers, git dependencies inside a repository. All pass, and the ledger is past ninety-eight percent.
## kind: research
import std/[algorithm, json, os, sequtils, strutils, tables]
import nimib
import tabelline, tabelline/nimib
import ../blocks

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "final_audit"

let before = parseFile(data / "ledger_part_three.json")
let after = parseFile(data / "ledger_part_four.json")
proc thousands(n: int): string = insertSep($n, ',')
proc pct(a, b: int): string = formatFloat(a / b * 100, ffDecimal, 1) & "%"

var old: Table[string, JsonNode]
for f in before["files"]: old[f["file"].getStr] = f

type Change = object
  file: string
  tests: int
  was: int
  now: int
var changes: seq[Change]
for f in after["files"]:
  let file = f["file"].getStr
  let was = if file in old: old[file]["replayed"].getInt else: 0
  if f["replayed"].getInt != was:
    changes.add Change(file: file, tests: f["tests"].getInt, was: was, now: f["replayed"].getInt)
proc gainOf(file: string): int =
  for c in changes:
    if c.file == file: return c.now - c.was
let gained = after["replayed"].getInt - before["replayed"].getInt
let missing = after["tests"].getInt - after["replayed"].getInt - after["windows"].getInt

nbText: """
## The short version

- The ledger now counts **""" & thousands(after["replayed"].getInt) & """ of """ &
  thousands(after["tests"].getInt) & """ (""" & pct(after["replayed"].getInt, after["tests"].getInt) &
  """)** of upstream's tests as replayed, """ & $gained & """ more than [part
  three](../final-audit-part-three/). Every one passes; no bug this time.
- **`find_node`** (""" & $gainOf("compiler-core/src/ast/tests.rs") & """ tests): the test reads
  upstream's Rust file and asks the port the same questions, byte by byte.
- **The commands**: `gleam new` (""" & $gainOf("compiler-cli/src/new/tests.rs") & """), the
  file helpers (""" & $gainOf("compiler-cli/src/fs/tests.rs") & """) and git dependencies (""" &
  $gainOf("compiler-cli/src/dependencies/tests.rs") & """), written out one by one, as in Rust.
- **""" & $(gainOf("compiler-core/src/erlang/tests/external_fn.rs") +
  gainOf("compiler-core/src/javascript/tests/bit_arrays.rs") +
  gainOf("compiler-core/src/javascript/tests/externals.rs") +
  gainOf("compiler-core/src/javascript/tests/numbers.rs")) & """ more type checker tests** sat in the code generators' test files, written with
  the type checker's macros. The errors oracle now reads those files too, and the reference
  agrees with the port on every one.
- **""" & $(before["tests"].getInt - after["tests"].getInt) & """ upstream tests never run**:
  they sit inside block comments (`/* TODO: ... */`), waiting for work upstream has not
  done yet. The language server thread spotted the first four; the ledger now leaves out a `#[test]`
  inside a comment that starts a line, so the total is """ & thousands(after["tests"].getInt) & """.
- Two small functions came out of the code where upstream has them as functions:
  `extract_distro_id` and `pretty_print_version_updates`.
- """ & $missing & """ tests remain. The language server thread is taking the parser, formatter,
  docs and language server ones; the Hex API ones wait for the step that ports it.

## `find_node`, read from the Rust

When the language server needs to know what is under the cursor, it asks the typed tree:
`find_node(byte)` walks down to the smallest thing that holds the byte. The port's version is
already checked against the reference at every byte of every module of upstream's tests
([What is under the cursor](../under-the-cursor/)). Upstream also has twenty-two small tests of it, each one
a tiny expression and a list of questions:

```rust
let statement = compile_expression("fn(_, _) { 1 }(1, 2)");
let expr = get_bare_expression(&statement);
let arg1 = TypedExpr::Int { location: SrcSpan { start: 15, end: 16 }, .. };
assert_eq!(
    expr.find_node(16),
    Some(Located::Expression {
        expression: &arg1,
        position: ExpressionPosition::ArgumentOrLabel { called_function, function_arguments }
    })
);
```

Retyping a thousand lines of those would be a chance for typos, so `tests/test_find_node.nim`
reads them. For each `find_node(N)` it takes what Rust expects: `None`, `is_some()`, or a
located expression that the test named earlier with its kind and location (`arg1` above, an
`Int` from byte 15 to 16), and the position. Then it asks the port's `findNode` for byte N and
compares. A named expression is compared by its kind and its location, which is what tells the
pieces of a test apart. The two tests that do not fit that shape (a module select built by
hand, and the check that `1 - 2 - 3` is `(1 - 2) - 3`) are written out.

The tests need upstream's helper `compile_expression`, which types the statements with a record
`Cat(name: String, age: Int)` already in scope. The port's version puts the same record, with
its accessors, into the environment before typing.
"""

nbNote("""The first version of the test ran its loop at the top level of the module, with a
closure per test. Some answers came back empty, and the release build crashed. The same code
moved into a procedure works and finds nothing wrong with the port. Variables at the top level
of a Nim module are globals, which the closures share; we did not chase the exact cause
further.""", nkNim, "Closures at the top level")

nbText: """
## The commands, one test at a time

Upstream's tests of the commands make folders, run a command and look at what is there. These
were written out by hand:

- `gleam new` (`tests/test_new.nim`): the project made with and without git and GitHub files,
  in an empty folder, a folder with a file of its own, a folder where `README.md` is already
  there (which must fail with the list of files), an invalid folder name and an invalid
  project name. The port's test of `gleam new` already compared thirty-four runs with the
  reference's, so these mostly confirm; they are named after upstream's so the ledger sees
  them.
- The file helpers (`tests/test_cli_fs.nim`): `git init` inside and outside a repository,
  which `.gleam` and `.erl` files a project has (a `build` folder only counts when it is the
  project's own), hard-linking a folder without following links out of it, and reading the
  Linux distribution out of `/etc/os-release`. That last one was written inline in the port;
  it is now its own `extractDistroId`, so that its eleven cases can run.
- Git dependencies (`tests/test_dependencies.nim`): a dependency by path inside a git
  dependency must stay inside the repository (a `..` or a symbolic link out of it is an
  error), is named by its path in the repository (none at its root), and the staging folder of
  a checkout is removed afterwards.

One test of `fs/tests.rs` waits: `create_tar_archive` packs the documentation that `gleam
publish` sends to Hex, which the Hex thread is porting.
"""

nbText: """
## Type checker tests in other files

The errors oracle of the type checker read every test under `compiler-core/src/type_/`. Some
tests of the code generators use the same macros (`assert_module_error!`,
`assert_js_warnings_with_gleam_version!`) to check that, say, an external function with a hole
in its type is refused, or that a bit array pattern warns when the declared Gleam version is
too old for JavaScript. `tools/errorcases.nim` now takes those four files too, and the two
macros that check there is no warning. The oracle ran on them and agreed with the port on all:
"""

block:
  let checks = readFile(currentSourcePath().parentDir.parentDir.parentDir / "tests/golden/errors/oracle.jsonl").splitLines.filterIt(it.len > 0)
  var errors, warnings = 0
  for line in checks:
    let c = parseJson(line)
    if c.hasKey("errors"): inc errors
    if c["warnings"].len > 0: inc warnings
  nbText: "The golden file CI checks holds **" & $checks.len & " cases**: " & $errors &
    " with errors and " & $warnings & " with warnings."

block:
  type Row = object
    file: string
    tests: int
    before: int
    after: int
  var rows: seq[Row]
  for c in changes.sortedByIt(it.file):
    rows.add Row(file: c.file, tests: c.tests, before: c.was, after: c.now)
  let t = tabella(rows, rownameCol = "file"):
    tabHeader "Where the count changed", "Rust test files, part three against part four"
    colsLabel {"tests": "tests", "before": "replayed, part three", "after": "replayed, now"}
    tabSourceNote "Data: docs/devlog/data/final_audit/ledger_part_three.json and ledger_part_four.json."
    optCssTheme()
  nbTable t

nbText: """
## What is left
"""

nbFold "The " & $missing & " tests, by file":
  var text = ""
  for f in after["files"]:
    if f["missing"].len > 0:
      text.add "- `" & f["file"].getStr & "` (" & $f["missing"].len & " of " & $f["tests"].getInt &
        "): " & f["missing"].mapIt("`" & it.getStr & "`").join(", ") & "\n"
  nbText: text

nbText: """
- **The Hex API** (`hexpm/src/tests.rs` and the account commands): the remaining part of
  *remaining-commands*, in the Hex thread.
- **Parser, formatter, docs and the language server**: the language server thread took them,
  in its post *Eighteen tests left*.
- **The type checker with several modules**: a module that imports another one's values and
  types, a constant record from another module, an import from a package that is not a direct
  dependency. These need a harness that types several modules of several packages, which the
  last part writes.
- **Upstream's own repository** (three tests that check its licence files and its security
  advisories): nothing to port.

## What this changes for the port

- **The tests are named after upstream's.** The ledger finds a ported test by its name in the
  file that names the Rust file in its header; the new tests follow that.
- **Code where upstream has a function, the port has one too.** `extract_distro_id` and
  `pretty_print_version_updates` were folded into their callers, and their tests could not run
  until they came out.
- **The last part** writes the harness for several modules, runs every tool again, and closes
  the step once the remaining commands are ported.

## Sources

- The reference: Gleam 1.19.2 at the pinned commit (`reference/`), its tests:
  `compiler-core/src/ast/tests.rs`, `compiler-cli/src/new/tests.rs`,
  `compiler-cli/src/fs/tests.rs`, `compiler-cli/src/dependencies/tests.rs`, and the code
  generators' tests named above.
- [The audit, part three](../final-audit-part-three/), and `docs/data/roadmap.json` (step
  *final-audit*).
"""

nbSave
