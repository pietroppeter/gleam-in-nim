## devlog: 2 Dec 2026 J | How tidy is real Gleam? | A side quest after milestone M1: the port's formatter run over 75 real projects, to see who formats, what the untidy files have in common, and which files Gleam 1.19.2 cannot read at all.
## kind: side
import std/[algorithm, json, os, strformat, strutils, tables]
import nimib
import tabelline, tabelline/nimib
import ../blocks
import gleam_in_nim/format

nbInit
nb.usePost()

const docsDir = currentSourcePath.parentDir.parentDir
let data = parseJson(readFile(docsDir / "devlog" / "data" / "how_tidy_is_gleam" / "tidy.json"))

proc thousands(n: int): string = insertSep($n, ',')
proc percent(a, b: int): string = formatFloat(100 * a / b, ffDecimal, 1) & "%"

let files = data["files"].getInt
let tidy = data["tidy"].getInt
let refused = data["refused"].getInt
let untidy = files - tidy - refused
var hunksTotal = 0
for c, n in data["hunks"]: hunksTotal += n.getInt
var tidyRepos = 0
for r in data["repos"]:
  if r["files"].getInt == r["tidy"].getInt + r["refused"].getInt: inc tidyRepos
let repos = data["repos"].len
var untidyFiles: seq[JsonNode]
for f in data["untidy_files"]: untidyFiles.add f
untidyFiles.sort(proc (a, b: JsonNode): int = cmp(b["hunks"].getInt, a["hunks"].getInt))
let topTwo = untidyFiles[0]["hunks"].getInt + untidyFiles[1]["hunks"].getInt

proc isTidy(source: string): bool =
  ## What `gleam format --check` asks: would formatting change this file?
  var output = ""
  pretty(output, source).isOk and output == source

nbText: fmt"""
## The short version

The formatter matched gleam on every file of the corpus, which is what
[the formatter post](../the-formatter/) checked. This side quest asks a different question
of the same files: **how many of them are already formatted?** The answer comes from the port
alone; it is the same as gleam's, because the two agree byte for byte.

- **{percent(tidy, files)} of {thousands(files)} files are tidy**: `gleam format` would not
  change a byte. {tidyRepos} of the {repos} projects are tidy throughout.
- **{untidy} files are not**, with {hunksTotal} changed places between them. Two files hold
  {topTwo} of those places. One says at the top that a tool wrote it.
- **{refused} files are refused**: gleam 1.19.2 cannot even parse them. Most come from two
  projects that teach Gleam new *targets*, C and Nix, which this compiler has never heard of.
- **What it taught the port**: one tool and one roadmap note, at the end.
"""

nbText: """
## Tidy, as a function

Gleam has one layout and a formatter that enforces it, and `gleam format --check` fails a CI
job when a file is not in that layout. So "tidy" has a precise meaning: formatting the file
changes nothing. With the port, that is two lines:
"""

nbCode:
  echo isTidy("pub fn main() {\n  1 + 2\n}\n")
  echo isTidy("pub fn main() { 1 + 2 }\n")

nbText: fmt"""
`tidy.json` in this post's data folder is that function, run on every `.gleam` file of
[the corpus](../a-corpus-of-real-gleam/) by `count.nim` beside it (the corpus is not in CI, so
the page reads the numbers it wrote). For each untidy file it also asks `diff` where the
formatted text differs, and sorts each changed place into one of five kinds.
"""

block:
  type Row = object
    kind, meaning: string
    places: int
  let meaning = {
    "trailing": "spaces at the end of a line",
    "blank": "empty lines added or removed",
    "indent": "the same lines, indented differently",
    "breaks": "the same text, broken over lines differently",
    "other": "anything else: a comma, brackets, a comment moved",
  }.toTable
  var rows: seq[Row]
  for c, n in data["hunks"]:
    rows.add Row(kind: c, meaning: meaning[c], places: n.getInt)
  let t = tabella(rows, rownameCol = "kind"):
    tabHeader "What the formatter changes in the untidy files", "kind"
    colsLabel {"places": "changed places"}
    fmtInteger ["places"]
    grandSummaryRows {"total": agg.sum}, columns = ["places"]
    optCssTheme()
  nbTable t

nbText: """
Almost nobody leaves trailing spaces or wrong indentation (my guess: editors that format on
save). What is left is where lines break, and small things like a trailing
comma. My guess at the usual story: a file edited after the last run of the formatter, or formatted by a
different version of gleam.
"""

nbText: fmt"""
## Where the untidy files are

Untidiness is not spread evenly. The eight files with the most changed places:
"""

block:
  type Row = object
    file: string
    lines, places: int
  var rows: seq[Row]
  for f in untidyFiles[0 ..< 8]:
    rows.add Row(file: "`" & f["file"].getStr.replace("__", "/") & "`",
                 lines: f["lines"].getInt, places: f["hunks"].getInt)
  let t = tabella(rows, rownameCol = "file"):
    tabHeader "The untidy files with the most changed places", "file"
    colsLabel {"places": "changed places"}
    fmtInteger ["lines", "places"]
    fmtMarkdown ["file"]
    optCssTheme()
  nbTable t

nbText: """
The first, a module of SQL queries in kirakira, starts with `//// Code generated by parrot. DO
NOT EDIT.`: a tool wrote it, and the tool does not run the formatter afterwards. The second, in
betamine, is a 13,000 line table of Minecraft block states; it does not say how it was made,
so I will not guess. Generated code is the honest exception to a formatting rule, and a hint
for whoever writes generators: piping the output through `gleam format` is one line.

Two other groups are worth a look:

- **The compiler's own test projects.** `gleam-lang/gleam` has untidy files under
  `test-package-compiler/cases/`: mostly empty lines left at the end of a module, and once a
  module comment (`////`) below the imports, which the formatter moves to the top. These
  projects test the compiler, not the formatter, so nobody needs them tidy.
- **The standard library**, pinned at a commit of 11 November 2026, has three untidy files
  under 1.19.2. One is a `case` clause that 1.19.2 keeps on a line of 81 characters, one more
  than its limit of 80, where the stdlib breaks it in two. The stdlib is formatted by whatever
  gleam its authors run; when that is not 1.19.2, such differences are expected. The port
  reproduces 1.19.2, column 81 included.
"""

nbText: fmt"""
## The {refused} files gleam cannot read
"""

block:
  type Row = object
    project: string
    files: int
    why: string
  var byRepo = initOrderedTable[string, int]()
  for f in data["refused_files"]:
    let repo = f["file"].getStr.split('/')[0].replace("__", "/")
    byRepo[repo] = byRepo.getOrDefault(repo) + 1
  let why = {
    "schurhammer/gig": "a Gleam compiler written in Gleam, with a C target: `@external(c, ...)`",
    "Glistix/glistix": "a fork of the compiler with a Nix target: `@external(nix, ...)`",
    "gleam-lang/tree-sitter-gleam": "highlighting tests: fragments such as an expression at the top level",
  }.toTable
  var rows: seq[Row]
  for repo, n in byRepo:
    rows.add Row(project: repo, files: n, why: why.getOrDefault(repo, ""))
  let t = tabella(rows, rownameCol = "project"):
    tabHeader "Files of the corpus that gleam 1.19.2 refuses", "project"
    fmtInteger ["files"]
    fmtMarkdown ["why"]
    optCssTheme()
  nbTable t

nbText: """
This is my favourite finding. Gleam has two targets, Erlang and JavaScript, and the parser
checks the name in `@target` and `@external`. Two projects in the corpus extend Gleam with a
third: gig compiles Gleam to C, Glistix compiles it to Nix. Their files are perfectly good
Gleam *for their compilers*, and the port says what gleam says about them:
"""

nbCode:
  var output = ""
  let parsed = pretty(output, "@external(nix, \"./ffi.nix\", \"log\")\npub fn log(x: String) -> Nil\n")
  echo parsed.isOk

nbText: """
The rest are tree-sitter-gleam's highlighting tests. They are fragments, not modules: a bare
`case` or `<<3>>` at the top level, or a reserved word alone. The highlighter is happy to colour
them; the compiler expects a definition there.

## What this taught the port

- **`gleam format --check` is now a tool away.** `isTidy` above is the whole of its logic for
  one file. The real command (walking a project, `--check`, `--stdin`) is part of the step
  *everyday commands*; this post adds a note there that the comparison with gleam should
  include an untidy project and the exit code of `--check`. Done in this pull request, on the
  roadmap.
- **The corpus has files the compiler must refuse.** That is useful: every later stage of the
  port should agree with gleam on refusing them too. `count.nim` writes the list of refused
  files into `tidy.json`, so a later difftest can use it. Nothing else to change.
- **A different version of gleam is a different formatter.** The column 81 case is a reminder
  that "the formatter's output" is only defined at a pin. The port follows 1.19.2 (decision
  0003); nothing to change, said plainly.

### Next side quests

- **What real Gleam is made of**: the lexer over the corpus, counting tokens, names and the
  longest string; a playful look at the language people actually write.
- **How other formatters decide where to break**: the Wadler and Lindig papers behind Gleam's
  pretty printer, and what Prettier and gofmt do instead.
- **gig, a Gleam compiler in Gleam**: what a third compiler of the same language looks like
  next to the Rust one and this port.

## Sources

- The corpus: `corpus/corpus.json`, 75 repositories pinned with their licences; see
  [a corpus of real Gleam](../a-corpus-of-real-gleam/). Nothing of their code is copied here
  beyond the short lines quoted above.
- The numbers: `docs/devlog/data/how_tidy_is_gleam/tidy.json`, written by `count.nim` in the
  same folder on 2 December 2026, with the port's formatter (identical to gleam 1.19.2 on these
  files, see [the formatter](../the-formatter/) and [syntax errors](../syntax-errors/)).
- [gig](https://github.com/schurhammer/gig), [Glistix](https://github.com/Glistix/glistix),
  [kirakira](https://github.com/dinkelspiel/kirakira), [betamine](https://github.com/zwubs/betamine),
  [tree-sitter-gleam](https://github.com/gleam-lang/tree-sitter-gleam),
  [the standard library](https://github.com/gleam-lang/stdlib). Thanks to their authors for
  writing in public.
"""

nbSave
