## devlog: 8 Dec 2026 ZU | gleam new and gleam fix | Two small commands are ported: the one that starts every Gleam project, and the one that raises the Gleam version a project asks for when its code needs a newer one. Both are checked against the reference on cases recorded from it, files and output byte for byte.
## kind: port
import std/[algorithm, json, os, options, strutils]
import nimib
import ../blocks
import gleam_in_nim/error
import gleam_in_nim/cli/[new, fix]
import ../../tests/new_cases

nbInit
nb.usePost()

const fixCases = currentSourcePath().parentDir.parentDir.parentDir / "tests" / "golden" / "fix" / "cases.jsonl"

nbText: """
## The short version

- `gleam new` and `gleam fix` are ported (`new.rs` and `fix.rs` of the command line crate,
  about six hundred lines together), as `gleamc new` and `gleamc fix`.
- Upstream tests `gleam new` with sixteen tests and four snapshots. The snapshots and the
  tests of names run here as they are; the rest (skipping git, existing files) became
  recorded cases. Thirty-four cases were recorded on the reference `gleam new`: good names, bad names
  answered *yes* or *no*, both templates, `--skip-git`, files that are already there. The port
  writes the same files and prints the same words on all of them.
- `gleam fix` has no tests upstream, so eighteen cases were recorded on the reference: the
  same file comes out of both, down to a dropped comment and the line endings.
- Two small bugs turned up in parts ported before: a missing blank line in the message for a
  missing `escript`, and a raw error object where Gleam shows a TOML parse error.

## gleam new

`gleam new my_project` makes a folder with a `gleam.toml`, a `README.md`, a module that says
hello, a test, a `.gitignore`, a GitHub workflow, and a git repository. Here is the port doing
it, in a temporary folder:
"""

nbCode:
  let tmp = tempDir()
  let creator = newCreator(NewOptions(projectRoot: tmp / "my_project", temp: tJavaScript,
                                      skipGit: true), "1.19.2")
  creator.run()
  var paths: seq[string]
  for path in walkDirRec(tmp / "my_project", relative = true): paths.add path
  for path in paths.sorted: echo path
  echo ""
  echo readFile(tmp / "my_project" / "gleam.toml")
  removeDir(tmp)

nbText: """
All of it is fixed text with the project's name in a few places; the template only adds
`target = "javascript"`. The interesting part is the name. A project's name becomes the name
of an Erlang application and of modules, so not every word will do. `gleam new` says why a
name is refused, suggests a better one when it can, and asks:
"""

nbCode:
  for name in ["my-project", "MyProject", "gleam_thing", "receive", "lists", "assert",
               "gleam", "_project", "-------"]:
    try:
      validateName(name)
      echo name, ": fine"
    except CompileFailure as failure:
      let reason = failure.error.vInvalidProjectName.reason
      let suggestion = suggestValidName(name, reason)
      echo name, ": ", reason, ", suggested ", (if suggestion.isSome: suggestion.get else: "nothing")

nbText: """
A `gleam_` prefix is kept for the official packages; `receive` is an Erlang keyword and
`lists` an Erlang module, so both would clash on the BEAM; `assert` is a Gleam keyword. When
the user answers *yes*, the folder takes the suggested name too: `gleam new gleam_thing`
makes a folder `thing`.

### Checked against the reference

`tests/differential/new/record.py` runs the reference `gleam new` on thirty-four cases, each in
a fresh folder: the options, an answer on standard input, and sometimes files made first. It
records the exit code, what was printed, and every file written. The port plays every case in
process:
"""

nbCode:
  let cases = readCases()
  var same = 0
  for c in cases:
    if replay(c): inc same
  echo same, " of ", cases.len, " cases identical"
  for c in cases[0 ..< 4]: echo "  ", c["label"].getStr

nbNote("""
Every case gives the same files with the same bytes, the same output and the same error, and
so does the compiled `gleamc new` when the script runs it instead of the reference. One case
is a name of dashes only: clap reads `-------` as an option, so the script passes `--` first,
and the port's own reading of the command line accepts it as clap does.
""", nkDone, "Identical")

nbNote("""
Two differences from Rust were easy to miss. Rust's `Path::join` with an absolute path gives
that path, while Nim's `/` appends it: `getCurrentDir() / "/tmp/x"` is not `/tmp/x`. And
`git init` runs only when the folder is not already inside a git work tree, which upstream
asks `git rev-parse`; without git installed, both just skip it.
""", nkNim, "Paths and git")

nbText: """
## gleam fix

Gleam's features arrive in versions, and a package can say which compilers it supports:
`gleam = ">= 1.0.0"` in its `gleam.toml`. When the code uses something newer (`assert` on a
Bool needs 1.11, string concatenation in a guard 1.15), the type checker warns. `gleam fix`
builds the project with those warnings kept aside, takes the highest version they ask for,
and writes it into `gleam.toml`:

```sh
$ gleam fix
  Resolving versions
   Checking p
   Compiled in 0.01s
- Set required Gleam version to ">= 1.15.0"
Done!
```

Upstream edits the file with the Rust crate toml_edit, which keeps a document's formatting
while changing one value. The port has no toml_edit, but it has the TOML parser it ported for
reading `gleam.toml` ([Reading TOML](../reading-toml/)), whose events carry their place in the
text. So the port finds the top-level `gleam` key and replaces what follows its `=`, and the
recorded cases say exactly what toml_edit does around it:
"""

nbCode:
  echo setGleamRequirement("name = \"p\"\ngleam=\"~> 1.0\" # old\nversion = \"1.0.0\"\n", ">= 1.15.0")

nbText: """
The key keeps its spacing (`gleam=`), the new value gets toml_edit's default single space, and
the old value's comment goes with it. One more thing came out of the recordings: toml_edit
writes every line back with a plain `\n`, so a file written on Windows comes back with Unix
line endings, and a missing newline at the end is added. Over the recorded cases where the
file changed, the port's text is the reference's:
"""

nbCode:
  var changed, matching = 0
  for line in lines(fixCases):
    let c = parseJson(line)
    let before = c["before"].getStr
    let after = c["toml"].getStr
    if before == after: continue
    inc changed
    # What the reference printed: `- Set required Gleam version to ">= X"`.
    let requirement = c["stdout"].getStr.split("Gleam version to \"")[1].split('"')[0]
    if setGleamRequirement(before, requirement) == after: inc matching
  echo matching, " of ", changed, " rewritten files identical"

nbText: """
`tests/test_fix.nim` plays every case as `gleam fix` does, building the project in process,
and `record.py check build/gleamc` compares the output of the compiled command too: all
eighteen cases are identical, including a project with a type error, a broken `gleam.toml`,
and an Erlang project on a machine without Erlang.

## Two old bugs

Those last two cases found two small bugs in parts ported before:

- Without `escript`, Gleam says how to install Erlang after a blank line; the port had lost
  the blank line. Rust's string started with a newline, and a Nim `\"\"\"` string drops the
  newline right after its opening quotes. The same happened in the messages for the other
  missing programs.
- A broken `gleam.toml` showed a debug dump of the port's TOML error instead of the error as
  the toml crate prints it: the build did not import the `$` of the TOML module, so Nim used
  its generic one for objects.

## What this changes for the port

- The roadmap step *gleam new and gleam fix* is done, and the coverage map's command line row
  lists both.
- `shell`, `publish` and the remaining commands stay in *remaining-commands*; downloading
  dependencies belongs to the Hex client step.

## Sources

- Upstream, at the pin: `compiler-cli/src/new.rs`, `compiler-cli/src/new/tests.rs` and its
  snapshots, `compiler-cli/src/fix.rs`, `compiler-cli/src/lib.rs` (`NewOptions`, the `fix`
  command), `compiler-core/src/error.rs` (`InvalidProjectName`, `OutputFilesAlreadyExist`,
  `ShellProgramNotFound`), `compiler-core/src/type_/error.rs` (`FeatureKind`).
- [toml_edit](https://docs.rs/toml_edit/), which upstream uses to write `gleam.toml`.
- In this repository: `src/gleam_in_nim/cli/new.nim`, `src/gleam_in_nim/cli/fix.nim`,
  `tests/test_new.nim`, `tests/test_fix.nim`, and the recorders in
  `tests/differential/new/` and `tests/differential/fix/`.
"""

nbSave
