## devlog: 8 Dec 2026 ZW | Git, add, remove and a tree | The port now handles the rest of Gleam's dependency commands: git dependencies, `gleam add` and `gleam remove` (which edit `gleam.toml` without touching your comments), and `gleam deps list`, `tree` and `outdated`. All of them give the same result as Gleam.
## kind: port
import std/[json, options, os, strformat, strutils]
import nimib
import tabelline, tabelline/nimib
import ../blocks, ../site
import ../../src/gleam_in_nim/manifest
import ../../src/gleam_in_nim/cli/[dependencies, toml_edit]
import ../../src/gleam_in_nim/hexpm/version

nbInit
nb.usePost()

let
  root = docsDir.parentDir
  dataDir = docsDir / "devlog" / "data" / "git_add_remove_and_a_tree"
  check = parseFile(dataDir / "depscheck.json")
  steps = check["steps"].getInt
  identical = check["identical"].getInt
  scenarioCount = check["scenarios"].len

proc codeLines(path: string): int =
  for line in readFile(path).splitLines:
    let t = line.strip
    if t.len > 0 and not t.startsWith("#"): inc result

proc output(scenario: string, step: int): string =
  for s in check["scenarios"]:
    if s["scenario"].getStr == scenario:
      # the tool's placeholders, in words: nimib does not escape `<` in outputs
      return s["output"][step].getStr.strip(leading = false)
        .replace("<repository>", "(the repository)").replace("<time>", "(time)")
        .replace("<project>", "(the project)")

var newStories, newSteps: int
for s in check["scenarios"]:
  let name = s["scenario"].getStr
  if name.startsWith("git") or name.startsWith("add") or name.startsWith("remove") or
     name.startsWith("list"):
    inc newStories
    newSteps += s["steps"].getInt

let
  editLines = codeLines(root / "src" / "gleam_in_nim" / "cli" / "toml_edit.nim")

nbText: fmt"""
## The short version

- **What**: the last part of the dependency commands. The post before this one,
  [Downloading the dependencies](../downloading-the-dependencies/), taught the port to fetch
  packages from Hex and from folders on disk. This step adds the third kind of source, a
  **git repository**, and the commands people run by hand: `gleam add`, `gleam remove`,
  `gleam deps list`, `gleam deps tree` and `gleam deps outdated`.
- **Checked against Gleam**: `tools/depscheck.nim` now has {newStories} more stories
  ({newSteps} more commands). The tool builds a real git repository with packages at its root
  and in subfolders, then runs `gleam` and the port side by side on the same projects. It now
  also compares `gleam.toml`, because `add` and `remove` change it. **{identical} of {steps}
  commands give the same result** across all {scenarioCount} stories.
- **The fun part**: `gleam add` and `gleam remove` edit a file you wrote yourself. Gleam leaves
  your comments and blank lines alone, using a Rust crate called toml_edit. The port does the
  same with {editLines} lines that make only the four edits these commands need.

## Git dependencies

A git dependency names a repository and a *ref*, meaning a branch, a tag or a commit:

```toml
[dependencies]
rootlib = {{ git = "https://example.com/monorepo.git", ref = "v1" }}
one = {{ git = "https://example.com/monorepo.git", ref = "main", path = "libs/one" }}
```

Gleam fetches it in one of two ways, and the port follows both, command for command:

- **When the package is at the root of the repository**, Gleam clones it straight into
  `build/packages/rootlib`. The steps are `git init`, add the remote, `git fetch`,
  `git checkout <ref>`, and then `git rev-parse HEAD` to learn the exact commit.
- **When the package is in a subfolder**, Gleam makes a *bare* clone (one with no working
  files) in `build/git`. It turns the ref into a commit, checks that commit out into a
  temporary "staging" folder, and hard-links the subfolder into `build/packages/one`. A
  subfolder package can need its neighbours by path, here `one = {{ path = "../two" }}`, and
  those neighbours exist only in the staging folder. A neighbour is recorded in the manifest as
  a git package at its own path, so the manifest does not point into `build/`.

The manifest records the commit, not the ref, so the next build gets the same code even if
`main` has moved on. The bare clone gets a folder name from the repository's name plus a hash
of its URL:
"""

nbCode:
  echo gitRepoDirName("https://github.com/someone/monorepo.git")
  echo gitRepoDirName("git@example.com:team/monorepo")

nbText: """
Here is the git story from the check, as both compilers printed it. The steps are: a first
download, a second one that has nothing to do, a new commit pushed to the repository (nothing
changes, because the manifest locks the old commit), and finally `gleam update later`, which
moves to the new commit:
"""

nbCode:
  for i in 0 ..< 4:
    let text = output("git", i)
    if text.len > 0: echo text
    else: echo "(nothing printed)"

nbText: """
Errors come out the same too: a path that isn't in the repository, a ref that doesn't exist (as
git reports it, or as Gleam reports it for a subfolder package), and a path dependency that tries
to step outside the repository:
"""

nbCode:
  echo output("git-path-missing", 0)
  echo ""
  echo output("git-escape", 0)

nbNote("""Gleam runs `git fetch` with `-c protocol.ext.allow=never`. Git's `ext::` remotes can
run any shell command, so a malicious URL in a `gleam.toml` could otherwise do damage. Git has
turned this off by default since 2015, and Gleam turns it off again anyway. The port passes the
same flag.""", nkGleam, "Belt and braces")

nbText: fmt"""
## Editing a file someone wrote

`gleam add gleam_json` resolves and downloads as usual. Then it writes a requirement into
`gleam.toml`: at least the version it picked, and below the next major version. The file being
changed is one a person wrote, with comments, blank lines and their own order, and Gleam keeps
all of that. Upstream gets this from toml_edit, a crate that remembers every space and comment
when it parses TOML (it calls them *decor*) and writes them back unchanged.

Porting toml_edit would be a large job for four small edits. So `cli/toml_edit.nim` reuses the
port's TOML parser to find where each key and table starts and ends, and makes those edits the
way toml_edit would. I learned the rules by running `gleam add` and `gleam remove` on a file
full of comments:
"""

let sample = "name = \"app\"\n\n[dependencies]\n# the stdlib\n" &
  "gleam_stdlib = \">= 0.44.0 and < 2.0.0\" # trailing\n\n# comment after\n\n" &
  "[dev-dependencies]\ngleeunit = \">= 1.0.0 and < 2.0.0\"\n"

nbCode:
  echo sample.setValue("dependencies", "gleam_stdlib", ">= 0.71.0 and < 1.0.0")
    .setValue("dependencies", "gleam_json", ">= 3.1.0 and < 4.0.0")

nbText: """
Three rules show up in that output. A replaced value loses its trailing comment, because in
toml_edit the comment belongs to the old value. A new key goes straight after the table's last
key, before the blank line and the `# comment after` (that comment belongs to the next table).
The deprecated `[dev-dependencies]` spelling is kept as it is. A removed key takes the comments
above it along with it:
"""

nbCode:
  echo sample.removeKey("dependencies", "gleam_stdlib").get

nbNote("""A dependency table written inline (`dependencies = { a = "1" }`) or with dotted keys
is not edited by the port. `gleam remove` then says the package is not there. The `gleam.toml` that
`gleam new` writes uses plain tables, and the difference is listed in `docs/divergences.md`.""",
  nkNim, "Only what the commands need")

nbText: """
## A tree of dependencies

`gleam deps list` prints the manifest as a table. `gleam deps tree` draws it as a tree, and can
start from any package (`--package`) or turn upside down to show who depends on a package
(`--invert`). Both are short functions, ported line by line, and upstream's five tests of them
pass. Here they are on the project from the check:
"""

nbCode:
  echo output("list-tree", 2)
  echo ""
  echo output("list-tree", 4)

nbText: """
`gleam deps outdated` asks Hex for the newest version of every Hex package in the manifest and
lists the ones that are behind:
"""

nbCode:
  echo output("list-tree", 6)

type ScenarioRow = object
  scenario, whatHappens: string
  commands, identical: int
var rows: seq[ScenarioRow]
for s in check["scenarios"]:
  rows.add ScenarioRow(scenario: s["scenario"].getStr, whatHappens: s["about"].getStr,
    commands: s["steps"].getInt, identical: s["identical"].getInt)
let scenarioTable = tabella(rows, rownameCol = "scenario"):
  tabHeader "The stories of tools/depscheck.nim", "each played by gleam and by the port"
  tabSourceNote "A command is identical when the output, the exit code, gleam.toml, manifest.toml, packages.toml and every file under build/packages are the same (git's own files under .git aside)."
  optCssTheme()

nbText: fmt"""
## How it was checked

Every story runs twice from the same starting files, once with `gleam` 1.19.2 and once with the
port, and the results are compared after each command. The git stories use a repository that the
tool creates and commits to while it runs, so both compilers see the same commits. All
{identical} of {steps} commands match:
"""

nbTable scenarioTable

nbText: """
One comparison is looser than the rest. `build/packages/packages.toml` now has `[git.NAME]`
tables, and Gleam writes those from a `HashMap` too, in a random order. The tool compares the
tables as a set, and the port sorts them. Git's internal files under `.git` are skipped too,
because they contain timestamps.

Along the way, CI found something to fix in the previous step. The output tests (`gleam run` on
upstream's test projects) now go through the real download, which uses HTTPS. They are now built
with TLS, and the small stand-in fetcher they used before is no longer needed.

## What this changes for the port

- The roadmap step *Git dependencies and the other dependency commands* is done. With it, every
  dependency command of `gleam` is in the port: `deps download`, `deps update`, `update`, `add`,
  `remove`, `deps list`, `deps tree` and `deps outdated`, with Hex, path and git sources.
- `docs/divergences.md`: the temporary entry for git dependencies is gone. A new entry covers
  editing `gleam.toml`, and the entry on the order of `packages.toml` now mentions the git tables.
- `cli/toml_edit.nim` is the place for any later command that edits `gleam.toml` (`gleam fix`
  makes its own edit in `cli/fix.nim`, and the two could share code).
- Run `tools/depscheck.nim` after any change to the dependency code. It needs the network and
  `git`, so it runs by hand, not in CI.

## Sources

- `compiler-cli/src/dependencies.rs`, `compiler-cli/src/dependencies/dependency_manager.rs`,
  `compiler-cli/src/dependencies/tests.rs`, `compiler-cli/src/add.rs`,
  `compiler-cli/src/remove.rs` and `compiler-cli/src/fs.rs` (`hardlink_dir`) in
  [gleam-lang/gleam v1.19.2](https://github.com/gleam-lang/gleam/tree/v1.19.2).
- [toml_edit](https://docs.rs/toml_edit/), whose decor rules `cli/toml_edit.nim` follows.
  They were learned from the reference's output, not from the crate's code.
- [git's protocol.allow setting](https://git-scm.com/docs/git-config#Documentation/git-config.txt-protocolallow),
  which covers `ext`.
- In this repository: `src/gleam_in_nim/cli/dependencies.nim`, `cli/add.nim`, `cli/remove.nim`,
  `cli/toml_edit.nim`, `tools/depscheck.nim`, `tests/test_add.nim`,
  `tests/test_dependencies.nim`.
"""

nbSave
