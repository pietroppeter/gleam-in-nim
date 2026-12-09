## devlog: 9 Dec 2026 N | Odds and ends: a shell, a browser and a crash | The last commands of gleam: gleam shell, gleam docs build --open, and the message Gleam prints when it crashes. With them, every command of the command line is in the port.
## kind: port
import std/[json, os, sequtils, strformat, strutils]
import nimib
import tabelline, tabelline/nimib
import ../blocks, ../site
import ../../src/gleam_in_nim/termcolor
import ../../src/gleam_in_nim/cli/panic

nbInit
nb.usePost()

let
  dataDir = docsDir / "devlog" / "data" / "odds_and_ends"
  cases = parseFile(dataDir / "cases.json")
  crash = toSeq(cases["cases"]).filterIt(it["case"].getStr == "a compiler bug")[0]
  noErl = toSeq(cases["cases"]).filterIt(it["case"].getStr == "shell, no erl")[0]

nbText: fmt"""
## The short version

- **What**: the third and last part of the step *shell, publish and the rest*. Three small
  things were left in `compiler-cli`: `gleam shell` (`shell.rs`), opening the
  documentation in a browser after `gleam docs build --open` (the crate opener), and the
  message Gleam prints when it crashes (`panic.rs`). With them, every command of `gleam` is in
  the port.
- **Checked**: {cases["same"].getInt} of {cases["total"].getInt} cases give the same output,
  exit code and side effects with both compilers (`tests/differential/oddsends`), on Erlang/OTP
  28: the shell, the shell without `erl`, `--open` with and without `xdg-open`, and a real crash.
- **And** the last test the audit was missing from this part, `manifest_toml` of the `hexpm`
  crate.
"""

nbText: """
## gleam shell

`gleam shell` builds the project for Erlang and starts `erl`, the Erlang shell, with the
`ebin` directory of every package on its code path, so the project's modules can be called
by hand:

```sh
$ gleam shell
...
1> shelltest:answer().
42
```

Two details are worth copying exactly. Erlang prints a list of small integers as a string
(`[104,105]` is `"hi"`), which confuses Gleam users, so Gleam passes `-stdlib shell_strings
false`. And Ctrl+C belongs to the Erlang shell (it opens its break menu), so the compiler
ignores Ctrl+C while `erl` runs instead of dying with it. The Rust uses the crate ctrlc with
a handler that does nothing; Nim has the same thing built in, `setControlCHook`.
"""

nbText: fmt"""
When `erl` is not installed, both compilers say so in the same, slightly surprising, words:

```
{noErl["stderr"].getStr.strip}
```

"Could not find the stdio stream" is how Gleam describes Rust's `NotFound` error kind; the
port copied that table long ago, for the BEAM compiler, and here it is again.
"""

nbText: """
## Opening the documentation

`gleam docs build --open` renders the documentation and opens `index.html`. Gleam asks the crate
opener (version 0.8.5) to do it, which on Linux starts `xdg-open` and does not wait for it. The
port now has `opener.nim`, a translation of the part of the crate Gleam uses: `open` for the
documentation, `open_browser` for signing in to Hex ([Talking to Hex](../talking-to-hex/)), which
tries `$BROWSER` first.

When `xdg-open` is missing, the crate runs a copy of the xdg-open script that it carries. The
port does not carry it: it gives up silently, which is also what the crate does in the end
when the script finds nothing to open with, since nobody waits for it. The comparison puts a
stand-in `xdg-open` on the `PATH` that writes down what it is asked to open: both compilers ask
for the same file.
"""

nbText: """
## When Gleam crashes

A Rust program that hits a bug *panics*. Gleam installs a panic hook that turns the panic into
a polite message, asking for a bug report. It is easy to see it: a four-line doc comment that
makes the Markdown parser panic, found while [porting the documentation
pages](../the-documentation-pages/), does it. In the port, a bug is a Nim exception: a
`Defect` (an index out of range, a value out of range...) or any exception nothing else
catches. `main` now catches those last and prints the same message, with the same exit code,
101. The message, as the port writes it:
"""

nbCode:
  let buffer = Buffer.noColor
  compilerBugMessage(buffer, "", "byte range starts at 7 but ends at 6")
  echo buffer.asString

nbText: fmt"""
On the real crash, the two compilers print the same lines except one: where the panic
happened and what it said. Gleam names the line of pulldown-cmark's Rust source; the port's
translation of pulldown-cmark fails in the same place, and Nim says `value out of range`. A
release build of Nim keeps no stack trace, so the port leaves the location out, as Gleam
does for a panic without one. Exit code {crash["exit"].getInt} on both sides.
"""

let rows = toSeq(cases["cases"]).mapIt((
  case_name: it["case"].getStr,
  command: "gleam " & toSeq(it["args"]).mapIt(it.getStr).join(" "),
  exit: it["exit"].getInt,
  same: (if it["same"].getBool: "✓" else: "✗")))

nbText: "## The cases"

let t = tabella(rows):
  optCssTheme()
nbTable t

nbText: """
## What this changes for the port

- Every command of `gleam` 1.19.2 is ported; the step *shell, publish and the rest* is done,
  and the [coverage map](../../coverage/) says so for `compiler-cli`.
- `tests/differential/oddsends/run.py REFERENCE PORT` repeats these comparisons; it needs
  Erlang/OTP 27 or later.
- Two new entries in the divergences: the xdg-open script, and the location of a crash.

## Sources

- The Gleam source at v1.19.2:
  [compiler-cli/src/shell.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-cli/src/shell.rs),
  [compiler-cli/src/panic.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-cli/src/panic.rs),
  [compiler-cli/src/docs.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-cli/src/docs.rs),
  [hexpm/src/version/tests.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/hexpm/src/version/tests.rs).
- The crate [opener 0.8.5](https://docs.rs/opener/0.8.5/opener/), read from crates.io.
- The port: `src/gleam_in_nim/cli/shell.nim`, `cli/panic.nim`, `opener.nim`, `cli/docs.nim`,
  and the tests `tests/test_panic.nim`, `tests/differential/oddsends`.
"""

nbSave
