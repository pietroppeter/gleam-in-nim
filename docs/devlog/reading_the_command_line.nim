## devlog: 8 Dec 2026 ZR | Reading the command line | The port now reads the whole `gleam` command line as the reference does: every command's help, every error for a wrong command line, the same text byte for byte, and `format`, `check`, `clean` and `export` behind it.
## kind: port
import std/[algorithm, os, sets, strutils, tables]
import nimib
import ../blocks
import gleam_in_nim/clap
import gleam_in_nim/cli/lib

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "reading_the_command_line"

let checkLines = readFile(data / "clicheck.txt").strip.splitLines
var okPlain, okProject, failedLines: int
for line in checkLines:
  if line.startsWith("OK (in a project)"): inc okProject
  elif line.startsWith("OK "): inc okPlain
  elif line.startsWith("ERROR"): inc failedLines
doAssert failedLines == 0
let summary = checkLines[^1]
doAssert summary.startsWith($(okPlain + okProject) & " of " & $(okPlain + okProject))

let gleam = gleamCommand()
var commandCount = 0
proc countCommands(cmd: Cmd) =
  for sub in cmd.subcommands:
    if sub.name != "help": inc commandCount
    countCommands(sub)
countCommands(gleam)

proc html(text: string): string =
  ## nimib puts the output in the page as it is, so `<COMMAND>` must be
  ## written as HTML.
  text.multiReplace(("&", "&amp;"), ("<", "&lt;"), (">", "&gt;"))

proc show(argv: seq[string]) =
  ## What the parser makes of a command line: the command and its
  ## arguments, or what clap would print.
  echo "$ gleam ", argv.join(" ")
  try:
    let m = gleamCommand().parse(argv)
    var given: seq[string]
    for id, values in m.values: given.add id & " = " & values.join(" ")
    for id in m.flags: given.add id
    given.sort()
    echo "command: ", m.path.join(" "), (if given.len > 0: "\n  " & given.join("\n  ") else: "")
  except ClapError as e:
    echo "(exit ", e.exitCode, (if e.toStdout: ", stdout" else: ", stderr"), ")"
    echo html(e.output.strip(leading = false))
  echo ""

nbText: """
## The short version

- Until now the port's `gleam` (`tools/gleamc.nim`) read its command line by hand, one
  command at a time. Upstream declares its command line with **clap**, a Rust library: an
  `enum` of commands, a doc comment on each, and clap writes the parser, the help and the
  error messages from that. Nim has no clap, so this step wrote the part of it Gleam uses,
  `src/gleam_in_nim/clap.nim`, and declared the """ & $commandCount & """ commands and
  subcommands of `compiler-cli/src/lib.rs` with it, from the same doc comments.
- Upstream's own test of the help, one snapshot with the long help of `gleam` and of each
  command, passes. A new tool, `tools/clicheck.nim`, runs the port and the reference on
  **""" & $okPlain & """ command lines** (`-h`, `--help` and `gleam help` for every command,
  and a list of wrong ones) and compares standard output, standard error and exit code:
  **all the same, byte for byte**.
- Behind the command line: `gleam format` (with `--check` and `--stdin`), `gleam check`,
  `gleam clean` and three of the seven `gleam export` targets. The same tool runs
  **""" & $okProject & """ steps on a small, untidy project** with both binaries, comparing
  the output and the files after each step: all the same too.

## What a command-line parser does

A program gets its command line as a list of words. `gleam build --target js` is three
words, and the program has to work out that `build` is a command, `--target` an option and
`js` its value (an alias of `javascript`). Some words are **flags** (`--warnings-as-errors`,
there or not), some are **options** with a value (`--target js`, `--target=js`, `-tjs`), some
are **positionals** (the files of `gleam format`), and some are **subcommands**, which have
their own arguments (`gleam deps tree --invert wibble`).

The port's parser, on a few command lines, with the reference's declaration:
"""

nbCode:
  show(@["build", "--target", "js"])
  show(@["format", "--check", "src", "test"])
  show(@["run", "--module", "app/cli", "--", "--verbose", "now"])
  show(@["buidl"])

nbText: """
Everything after `--` is the program's own (`gleam run` passes it on). `buidl` is not a
command, so clap looks for one that is close and suggests it, with a usage line and a pointer
to `--help`, and exits with 2 instead of 1, as clap always does for a wrong command line.

## The help, written for you

A doc comment is all clap needs for the help: the first paragraph is the short text, all of it
the long one. `-h` gives the short help, aligned in columns; `--help` the long one, each text on
its own line:
"""

nbCode:
  echo html(gleam.findSubcommand("format").renderHelp("gleam format", useLong = false))

nbText: """
Small rules decide the details, and each had to be found in clap's source and checked
against the reference:

- **The first paragraph loses its final period**, unless the command asks for its doc comment
  to be kept verbatim. That is why `gleam hex revert` ends its line with a period and
  `gleam hex authenticate` does not.
- **`--help` is long only when there is something long to say.** `gleam deps tree --help`
  prints the same short help as `-h`, because nothing in it has a long text; upstream's
  snapshot test renders the long help regardless, so the two differ, and the port does both.
- **The help line of `-h` itself** reads *Print help (see more with '--help')* only where the
  long help has more.
- **The usage line of an error is not the usage line of the help.** The help says
  `gleam build [OPTIONS]`; an error names the arguments given so far and the required ones:
"""

nbCode:
  show(@["build", "-t", "erlang", "--wat"])
  show(@["new"])

nbText: """
- **Suggestions use the Jaro similarity** (from the crate strsim): every candidate scoring
  more than 0.7 is offered, best last. Jaro counts the letters two words share near the same
  place, so a short typo can look like a long, unrelated word:
"""

nbCode:
  for name in ["escript", "javascript-prelude", "erlang-shipment", "hex-tarball"]:
    echo name.alignLeft(20), formatFloat(jaro("escrpt", name), ffDecimal, 3)
  show(@["export", "escrpt"])

nbNote("""
The reference prints the same two suggestions for `gleam export escrpt`, `javascript-prelude`
first: the port's Jaro is strsim's, step for step.
""", nkDone, "Same quirk, both binaries")

nbText: """
## The commands behind it

`lib.rs` maps each command to a function in another file; this step ports the map and these:

| Command | Upstream | What it does |
|---|---|---|
| `gleam format` | `format.rs` | formats files or standard input; `--check` changes nothing and fails with the list of untidy files |
| `gleam check` | `lib.rs` | a build that type checks and writes no code for the root package |
| `gleam clean` | `lib.rs` | deletes `build` |
| `gleam export javascript-prelude`, `typescript-prelude` | `export.rs` | prints or writes the prelude |
| `gleam export package-interface` | `export.rs` | the JSON description of the package's modules |

`gleam build`, `run`, `test`, `dev`, `compile-package` and `lsp` were ported before and now
go through the same command line. A command that is not ported yet says so:
"""

nbCode:
  echo "ported: ", portedCommands.join(", ")

nbText: """
The roadmap asked for one comparison in particular: `gleam format --check` on an untidy
project, exit code included. It is the first of the project steps: the reference and the
port list the same files (sorted), skip the same ones (`Invalid.gleam` is not a module name,
`build` is not looked into), stop at the same syntax error, and exit with 1. After `gleam
format`, the files are the same, byte for byte.
"""

nbFold("Every command line compared, and its exit code"):
  nbCode:
    for line in checkLines: echo html(line)

nbText: """
## What the port does differently

- **No colours.** Upstream asks clap for yellow headings and green flag names on a terminal.
  The port prints the help as clap does for a pipe or a file, which is what the comparison
  sees.
- **Only the part of clap that Gleam uses**: no environment variables, groups or wrapping at
  the terminal's width (upstream does not turn wrapping on either; clap then assumes 100
  columns, and so does the port).
- **`gleam format` on a folder walks it in sorted order.** Upstream walks in the order the file
  system gives, so it may stop at a different syntax error on another machine; the list of
  untidy files it prints is sorted in both.
- **Lock files.** Before building, upstream's `download_dependencies` makes `build/packages`
  and a lock file for every mode and target. The port's stand-in (`cli/build.nim`) does not
  yet; the comparison leaves those files out until the step hex-client ports it.

## What this changes for the port

- `tools/gleamc.nim` is now three lines: it calls `main` of `src/gleam_in_nim/cli/lib.nim`,
  the port of `lib.rs`. A new command is a branch in `run` there and a name in
  `portedCommands`; its declaration is already in place. `gleam fix` and `gleam new` are next,
  in the language server's thread.
- `nim r tools/clicheck.nim` runs in the Smoke workflow, against the pinned reference binary.
  Run it after any change to `clap.nim` or to the declaration.
- Two new errors in `error.nim`, `Format` and `StandardIo`, rendered as upstream does.
- Next in this step: `gleam export escript` and `erlang-shipment`, which need a zip writer,
  with upstream's test-commands, and a build with a dependency that needs rebar3 or mix.

## Sources

- Upstream, at the pin: `compiler-cli/src/lib.rs` (the declaration, `Command::run`, `main`,
  the test `command_help_text` and its snapshot), `compiler-cli/src/format.rs`,
  `compiler-cli/src/export.rs`, `compiler-cli/src/fs.rs` (`gleam_files`),
  `compiler-core/src/error.rs` (`Error::Format`, `Error::StandardIo`).
- clap 4.6, the version in upstream's `Cargo.lock`: `clap_builder` (`output/help_template.rs`,
  `output/usage.rs`, `parser/parser.rs`, `parser/validator.rs`, `error/format.rs`) and
  `clap_derive` (`utils/doc_comments.rs`), read in the cargo registry of this sandbox;
  [clap's documentation](https://docs.rs/clap/4.6.0/clap/).
- [strsim](https://docs.rs/strsim/latest/strsim/fn.jaro.html), the Jaro similarity clap uses for
  suggestions.
- The data: `docs/devlog/data/reading_the_command_line/clicheck.txt`, written by
  `regenerate.sh` there with the reference `gleam` 1.19.2.
"""

nbSave
