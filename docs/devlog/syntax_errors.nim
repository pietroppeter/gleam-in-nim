## devlog: 2 Dec 2026 H | Syntax errors, word for word | Every message the Gleam parser can give, ported, and printed like gleam prints it: milestone M1, gleam format matched on 14,107 sources, mistakes included.
## kind: port
import std/[json, os, sets, strformat, strutils]
import nimib
import tabelline, tabelline/nimib
import ../blocks
import gleam_in_nim/[error, parse]
import gleam_in_nim/parse/error as parse_error
import ../../tools/lexdump

nbInit
nb.usePost()

const docsDir = currentSourcePath.parentDir.parentDir
const repoDir = docsDir.parentDir
let results = parseJson(readFile(docsDir / "devlog" / "data" / "syntax_errors" / "differential.json"))

proc thousands(n: int): string = insertSep($n, ',')

var cases, refused, sameError, different = 0
for group in results["groups"]:
  cases += group["cases"].getInt
  refused += group["refused_by_both"].getInt
  sameError += group["same_error"].getInt
  different += group["different"].getInt

# Upstream's error snapshots, as recorded for tests/test_parse_errors.nim: mode, source, error.
var snapLines = readFile(repoDir / "tests" / "golden" / "parse_errors" / "cases.txt").split('\n')
if snapLines[^1] == "": snapLines.setLen(snapLines.len - 1)
let snapshots = snapLines.len div 3
var kindsSeen: HashSet[ParseErrorTypeKind]
for i in countup(0, snapLines.len - 1, 3):
  let src = unescapeBytes(snapLines[i + 1])
  if snapLines[i] == "module":
    var warnings: ParserWarnings
    let parsed = parseModule(src, warnings)
    if not parsed.isOk: kindsSeen.incl parsed.error.error.kind
  else:
    let parsed = parseStatementSequence(src)
    if not parsed.isOk: kindsSeen.incl parsed.error.error.kind
let kinds = ParseErrorTypeKind.high.ord + 1

proc gleamSays(src: string): string =
  ## What `gleam format` prints for a source it refuses (the path is made up).
  var warnings: ParserWarnings
  let parsed = parseModule(src, warnings)
  if parsed.isOk: "(this parses)"
  else: prettyParseErrorString("src/app.gleam", src, parsed.error)

nbText: fmt"""
## The short version

- **What**: the words of every syntax error. `ParseErrorType::details` in
  `compiler-core/src/parse/error.rs` ({results["rust_details_lines"].getInt} lines of Rust: one
  message, label and hint for each of the {kinds} kinds of parse error), and the part of
  `error.rs` that turns a parse error into the box you see in the terminal.
- **Checked how**: upstream's own {snapshots} syntax error snapshots, replayed in CI, all
  identical. And `gleam format` side by side with the port on the same {thousands(cases)} sources
  as [the formatter](../the-formatter/): the {refused} that both refuse now get **the same error,
  byte for byte**. **{different} differences**, on output, exit code or error.
- **So milestone M1 is reached**: the port formats the corpus (the standard library included)
  exactly like gleam, and fails exactly like it too.
- **One design choice** to make Nim happy: Rust lets modules import each other in a circle, Nim
  does not. Decision 0014 says how the port cuts such circles.
"""

nbText: """
## What the port says now

Here is a program with a mistake in it, given to the port, in this page:
"""

nbCode:
  echo gleamSays("""
pub fn main() {
  let total = add(1, 2
  io.println("done")
}
""")

nbText: """
Until this step the port only said `error: Syntax error`. The rest is three things, and this step
is the second one:

1. **Where**: the parser decides which bytes are wrong. Here, the `io` that comes where a `)`
   should be. That was already in [the parser](../the-parser/), checked tree for tree.
2. **What**: a *label* under the bytes (`I was not expecting this`), a *text* below
   (`Found a name, expected one of: ...`), sometimes a *hint*. Which ones, and their exact wording, is
   `details`: a long `match` with one arm per kind of error. This is the new part.
3. **How it looks**: the box, the line numbers, the carets, the wrapping at 80 columns. That is
   [the error renderer](../the-error-renderer/), ported a few weeks ago and checked on 80,000
   random errors, waiting for something to render.

Some messages are friendlier than others. Gleam is known for errors that teach, and the parser
has hints for the habits people bring from other languages:
"""

nbCode:
  echo gleamSays("import gleam.io\n")
  echo gleamSays("pub fn main() {\n  [..xs]\n}\n")

nbText: fmt"""
## The {kinds} kinds, and which ones the tests reach

A syntax error in the Gleam compiler is a value of `ParseErrorType`, an enum with {kinds}
variants. The port has them all, in the shape every enum of the port has (decision 0010), and
`details` has an arm for each, translated line by line.

Upstream tests them with snapshots: a source, and the whole printed error under it. Recorded
once from the Gleam checkout, they are replayed by `tests/test_parse_errors.nim` on every CI
run. This page parses them again while it is built and counts what they cover:
"""

nbCode:
  echo snapshots, " snapshots reach ", kindsSeen.len, " of the ", kinds, " kinds of parse error"

block:
  type Row = object
    kind: string
    reached: string
  var rows: seq[Row]
  for k in ParseErrorTypeKind:
    if k notin kindsSeen:
      rows.add Row(kind: "`" & ($k)[2 .. ^1] & "`", reached: "no snapshot")
  nbFold("The kinds no snapshot reaches"):
    let t = tabella(rows):
      tabHeader "Kinds of parse error without a snapshot upstream"
      colsLabel {"kind": "kind (Rust name)", "reached": "upstream's snapshots"}
      fmtMarkdown ["kind"]
      optCssTheme()
    nbTable t

nbText: """
The sources of the next section may reach some of them; I did not count which. For a kind that
nothing reaches, the translation is all there is: it was read against the Rust, arm by arm, and
that is all I can say for it.
"""

nbText: """
## How it was checked

Same tool, same three groups of sources as the formatter: `tools/difftest.nim format` gives one
source to `gleam format --stdin` and to `tools/gleamfmt.nim`, the port behind the same command
line, and compares standard output, standard error and the exit code. What changed is that
standard error now holds the whole message, so for refused sources the comparison is about the
error.
"""

block:
  type Row = object
    sources: string
    cases, refused, same, different: int
  var rows: seq[Row]
  for group in results["groups"]:
    rows.add Row(
      sources: group["name"].getStr, cases: group["cases"].getInt,
      refused: group["refused_by_both"].getInt, same: group["same_error"].getInt,
      different: group["different"].getInt,
    )
  let t = tabella(rows, rownameCol = "sources"):
    tabHeader "Syntax errors of the port against gleam 1.19.2", "sources given to both"
    colsLabel {"refused": "refused by both", "same": "same error"}
    fmtInteger ["cases", "refused", "same", "different"]
    grandSummaryRows {"total": agg.sum}, columns = ["cases", "refused", "same", "different"]
    optCssTheme()
  nbTable t

nbNote(fmt"""
**Checked**: on {thousands(cases)} sources, formatted output, exit code and error text are
identical; {sameError} of them are errors. Upstream's {snapshots} syntax error snapshots match,
in CI, without Rust or a Gleam binary.

**Not checked**: colours. gleam prints the error in colour on a terminal; both sides here
write to a pipe, so neither colours. The renderer's colours were checked in its own step. The
kinds that nothing reaches are checked only by reading.
""", nkDone, "What was verified, and what was not")

nbText: """
## A circle Rust allows and Nim does not

The one part of this step that was not plain translation. Three Rust files use each other:
"""

nbText: """
```rust
// compiler-core/src/error.rs
use crate::diagnostic::{Diagnostic, ExtraLabel, Label, Location};
use crate::parse::error::ParseErrorDetails;
pub fn wrap(text: &str) -> String { /* ... */ }

// compiler-core/src/parse/error.rs
use crate::error::{wrap, wrap_format};   // for the hints

// compiler-core/src/diagnostic.rs
use crate::error::wrap;                  // for "Hint: ..." 
```
"""

nbNote("""
Rust compiles a whole crate at once, so modules may use each other in any direction. In Nim a
module is compiled before the modules that import it, so `error` cannot import `parse/error`
while `parse/error` imports `error`.

The port moves what the others need of `error.rs` (`wrap` and the helpers under it) into a module
of its own, `error/wrap.nim`, that imports nothing of the circle. `error.nim` exports it again,
so code that imports `error` still sees `wrap`, as in Rust. Nothing is renamed or rewritten; only
the address changes. [Decision 0014](../../decisions/) makes this the rule for the next circle
(the type checker's errors are likely to bring one).
""", nkNim, "How the port cuts it")

nbText: """
## What this changes for the port

- **Milestone M1 is done.** `gleam format` is matched on the corpus, mistakes included. The
  lexer, the parser, the formatter, the pretty printer and the error renderer are all on `main`,
  each compared with upstream on its own and now together.
- **The parser is complete as a user sees it**, message included. What is left of it on the
  coverage map is replaying upstream's tree snapshots, the parser thread's next check.
- **`error.nim` exists now** and has one of the hundred variants of `Error`. The others come with
  the stages that raise them, the type checker's first.
- **Module circles have a rule** (decision 0014), so the next one costs no discussion.

## Sources

- The messages: [compiler-core/src/parse/error.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/parse/error.rs),
  `impl ParseErrorType`. Apache-2.0, by the Gleam contributors.
- The `Error::Parse` arm and `pretty_string`: [compiler-core/src/error.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/error.rs).
- The snapshots: `compiler-core/src/parse/snapshots/` and the `assert_error!` and
  `assert_module_error!` calls of [compiler-core/src/parse/tests.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/parse/tests.rs).
- The numbers: `docs/devlog/data/syntax_errors/differential.json`, from the runs of
  `tools/difftest.nim format` on 2 December 2026.
- Earlier posts this one stands on: [the error renderer](../the-error-renderer/),
  [the parser, tree for tree](../the-parser/), [the formatter](../the-formatter/).
"""

nbSave
