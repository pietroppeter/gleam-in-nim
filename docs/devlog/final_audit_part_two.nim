## devlog: 8 Dec 2026 ZZA | The audit, part two | The ledger of upstream's tests learns to read the port's own test names, and finds ninety-six tests no one had counted. Fifty-three small tests are ported, and one of them finds a bug: a path that lost its `..`.
## kind: research
import std/[algorithm, json, os, sequtils, strutils, tables]
import nimib
import tabelline, tabelline/nimib
import ../blocks

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "final_audit"
const repo = currentSourcePath().parentDir.parentDir.parentDir

let before = parseFile(data / "ledger.json")
let after = parseFile(data / "ledger_part_two.json")
proc thousands(n: int): string = insertSep($n, ',')
proc pct(a, b: int): string = $int(a / b * 100 + 0.5) & "%"

# The test files this step added, and the Rust files they port.
const newTests = ["test_beam_compiler", "test_build_lock", "test_requirement", "test_cli_config",
                  "test_build_units", "test_codegen", "test_manifest_errors", "test_error_units"]
var portedBy: Table[string, string]
for t in newTests:
  for line in readFile(repo / "tests" / (t & ".nim")).splitLines:
    if line.startsWith("## port-part-of: "):
      portedBy[line["## port-part-of: ".len .. ^1].strip] = "tests/" & t & ".nim"

var old: Table[string, JsonNode]
for f in before["files"]: old[f["file"].getStr] = f

type Change = object
  file: string
  tests: int
  was: int
  now: int
  how: string
var changes: seq[Change]
var newlyPorted, newlyFound = 0
for f in after["files"]:
  let file = f["file"].getStr
  let was = if file in old: old[file]["replayed"].getInt else: 0
  let now = f["replayed"].getInt
  if now != was:
    let how = if file in portedBy: "ported now, " & portedBy[file] else: "already replayed, now found"
    changes.add Change(file: file, tests: f["tests"].getInt, was: was, now: now, how: how)
    if file in portedBy: newlyPorted += now - was else: newlyFound += now - was

var windowsOnly: seq[string]
for f in after["files"]:
  for n in f["windows"]: windowsOnly.add f["file"].getStr & ": `" & n.getStr & "`"

let macroTests = after["tests"].getInt - before["tests"].getInt
let missing = after["tests"].getInt - after["replayed"].getInt - after["windows"].getInt

nbText: """
## The short version

- [Part one](../final-audit-part-one/) counted """ & thousands(before["replayed"].getInt) &
  """ of upstream's """ & thousands(before["tests"].getInt) & """ tests as replayed. The count
  is now **""" & thousands(after["replayed"].getInt) & """ of """ & thousands(after["tests"].getInt) &
  """ (""" & pct(after["replayed"].getInt, after["tests"].getInt) & """)**.
- The ledger was undercounting both sides. It now reads the names of the port's own tests
  (`block byteIndex:` is upstream's `byte_index`), and it counts the **""" & $macroTests &
  """ tests that upstream writes with a macro** (`parse_range_test!(leading_space, ...)`), which
  a search for `#[test]` cannot see. """ & $windowsOnly.len & """ tests that upstream runs only
  on Windows are now set apart: the port runs on Unix.
- **""" & $newlyPorted & """ tests are ported** in """ & $newTests.len & """ small test files,
  and """ & $newlyFound & """ more were already replayed and are now found.
- One of the ported tests found a bug. A local dependency at `../wibble` was looked for at
  `/wibble`, not at `/app/../wibble`: Nim's `/` for paths folds `..` away, and Rust's
  `Utf8Path::join` does not. It is fixed in two places, and the porting guide lists it as a trap.
- """ & $missing & """ tests remain, listed at the end. About a quarter wait for the commands
  still being ported (publishing and the Hex API); the rest are part three.

## What the ledger missed

A ledger that says "not replayed" must be right about it, or it sends someone to port a test
that is already there. Three kinds of mistake showed up when the list was read test by test.

**Names written the Nim way.** A test file of the port that replays a Rust file says so in its
header (`## port-of: src-span/src/tests.rs`), and names its tests the way Nim names things:
`block byteIndexWithMultibyteCharacters:`. Upstream calls it `byte_index_with_multibyte_characters`.
Part one only matched names written the same way. Now, inside the test file that ports a given
Rust file (and only there, so a common word like `paths` cannot match by chance), a name in
camel case counts as the same name in snake case, and so does a name in a table of cases:

```nim
for (name, path) in [("invalid_module_name", "/src/One.gleam"),
                     ("invalid_nested_module_name", "/src/1/one.gleam")]:
```

**Tests written by a macro.** The Hex client's version tests are a hundred lines like this:

```rust
parse_range_test!(leading_space, " 1.2.3", PubgrubRange::singleton(v(1, 2, 3)));
```

The macro writes the `#[test] fn leading_space()`, so there is no `#[test]` before the name in
the file. Part one saw one `#[test]` inside the macro, took the next `fn` it found as a test (a
helper called `v`), and missed the """ & $macroTests & """ others. Now each use of a macro that
writes a test counts as a test, named by its first argument. The port had replayed all of them
from the start (`tests/golden/hexpm_version/`).

**Tests for Windows.** `#[cfg(windows)]` before a test means Rust compiles it only on Windows.
The port, like its build lock and its file system, is for Unix, so these """ & $windowsOnly.len &
""" tests are listed apart, not as missing.
"""

nbFold "The tests that run on Windows only":
  nbText: windowsOnly.mapIt("- " & it).join("\n")

nbText: """
## The tests ported now

Each of them is small: the build lock can be taken, a path is escaped for an Erlang string, a
requirement with a `..` in its path is refused with the right message, every file IO error
reads as upstream's snapshot says. They are Rust unit tests of a helper, which is why the steps
that ported those helpers, busy with the output of whole stages, left them behind. Where a test
is a table of inputs, the input is read from upstream's Rust file, not retyped: the manifests
with a wrong name, and the path and cause of each file IO error.
"""

block:
  type Row = object
    file: string
    tests: int
    before: int
    after: int
    how: string
  var rows: seq[Row]
  for c in changes.sortedByIt(it.file):
    rows.add Row(file: c.file, tests: c.tests, before: c.was, after: c.now, how: c.how)
  let t = tabella(rows, rownameCol = "file"):
    tabHeader "Where the count changed", "Rust test files, part one against part two"
    colsLabel {"tests": "tests", "before": "replayed, part one", "after": "replayed, now", "how": "how"}
    tabSourceNote "Data: docs/devlog/data/final_audit/ledger.json and ledger_part_two.json."
    optCssTheme()
  nbTable t

nbText: """
## A path that lost its `..`

The tests of `package_root` give a dependency's root folder for each kind of source. For a
local one at `../wibble`, in a project at `/app`, upstream answers `/app/../wibble`. The port
answered `/wibble`.
"""

nbCode:
  import std/os
  echo "/app" / "../wibble"

nbText: """
Nim's `/` (and `joinPath`) normalise the result and fold `..` into its parent. Rust's
`Utf8Path::join` only glues the two. On a disk both names lead to the same folder, so a build
works either way, which is why nothing had noticed; but the paths the port prints and stores were
different, and a `..` that follows a symbolic link does not always lead where the folded path
does. The port already had the right join, `io.joinPath`, written for this reason. Two places
used `/` instead: `cli/config.nim`, which finds the configuration of a dependency's module for
the language server, and `cli/dependencies.nim`, whose own `join` said it was `Utf8Path::join`
and was not. Both now use `io.joinPath`. `tools/depscheck.nim` still finds all its steps
identical to the reference, and the [porting guide](../../porting/) lists the trap.

## What is left
"""

block:
  var groups: OrderedTable[string, int]
  for f in after["files"]:
    let n = f["missing"].len
    if n == 0: continue
    let file = f["file"].getStr
    let g =
      if file in ["hexpm/src/tests.rs", "compiler-cli/src/publish.rs", "compiler-cli/src/hex/auth.rs"]:
        "the Hex API and publishing (remaining-commands)"
      elif file == "compiler-core/src/tests.rs": "upstream's repository, not the compiler"
      elif file.startsWith("compiler-core/src/type_/"): "the type checker, tests with several modules"
      elif file == "compiler-core/src/ast/tests.rs": "find_node on small expressions"
      elif file.startsWith("compiler-cli/"): "the commands: new, fs, dependencies"
      else: "the rest: code generators, parser, formatter, docs, language server"
    groups.mgetOrPut(g, 0) += n
  type Row = object
    group: string
    tests: int
  var rows: seq[Row]
  for g, n in groups: rows.add Row(group: g, tests: n)
  let t = tabella(rows, rownameCol = "group"):
    tabHeader "The " & $missing & " tests without evidence", "by kind"
    optCssTheme()
  nbTable t

nbFold "The " & $missing & " tests, by file":
  var text = ""
  for f in after["files"]:
    if f["missing"].len > 0:
      text.add "- `" & f["file"].getStr & "` (" & $f["missing"].len & " of " & $f["tests"].getInt &
        "): " & f["missing"].mapIt("`" & it.getStr & "`").join(", ") & "\n"
  nbText: text

nbText: """
The biggest group is the type checker's tests that need more than one module: a module that
imports another, a function for one target used from the other. The port's type checker passes
the reference's answers on each single module of upstream's tests; these need a test harness
that compiles several modules together, which part three will write.

## What this changes for the port

- **The ledger counts better**, and `AGENTS.md` already says how to run it. A ported test file
  names its tests after upstream's, in either case, and says which Rust file it ports in its
  header: that is how the ledger finds it.
- **A trap in the porting guide**: join paths with `io.joinPath`, never with std/os's `/`, when
  porting `Utf8Path::join`.
- **Part three** replays the type checker's tests with several modules, `find_node`, and the
  commands' unit tests.

## Sources

- The reference: Gleam 1.19.2 at the pinned commit (`reference/`), its tests and snapshots.
- [The audit, part one](../final-audit-part-one/), and `docs/data/roadmap.json` (step
  *final-audit*).
- [Rust's `Path::join`](https://doc.rust-lang.org/std/path/struct.Path.html#method.join) (which
  camino's `Utf8Path::join` wraps) and Nim's
  [`os./`](https://nim-lang.org/docs/os.html#%2F%2Cstring%2Cstring).
"""

nbSave
