## devlog: 2 Dec 2026 A | The formatter | gleam format in Nim: 4,560 lines of Rust translated without running them, then compared with the real one on 14,107 sources.
## kind: port
import std/[json, os, strformat, strutils]
import nimib
import tabelline, tabelline/nimib
import ../blocks
import gleam_in_nim/[format, pretty]

nbInit
nb.usePost()

const docsDir = currentSourcePath.parentDir.parentDir
let results = parseJson(readFile(docsDir / "devlog" / "data" / "the_formatter" / "differential.json"))

proc thousands(n: int): string = insertSep($n, ',')

var cases, same, refused, different = 0
for group in results["groups"]:
  cases += group["cases"].getInt
  same += group["same"].getInt
  refused += group["refused_by_both"].getInt
  different += group["different"].getInt

proc gleamFormat(source: string): string =
  ## The port's `pretty`: parse, then format.
  if not pretty(result, source).isOk:
    result = "(does not parse)"

nbText: fmt"""
## The short version

- **What**: `format/src/lib.rs`, the whole of `gleam format`, is now
  `src/gleam_in_nim/format.nim`. It is the first program of the port a person could use: source
  in, tidy source out.
- **Checked how**: the Nim parser and this formatter, side by side with gleam 1.19.2, on
  {thousands(cases)} sources. {thousands(same)} come out the same, byte for byte.
  {thousands(refused)} are refused by both, because they are not valid Gleam. **{different}
  differences** in formatted output.
- **The surprise**: there were {results["first_run_differences"].getInt} differences on the first
  run too. The {thousands(results["rust_lines"].getInt)} lines were translated without a parser
  to try them on, they needed {results["compile_errors_fixed"].getInt} fixes to compile, and then
  they simply agreed. The last section says why I think that happened, and why it is not a
  reason to skip the comparison.
- **Not done here**: the text of a syntax error (`gleam format` prints one when it refuses a
  file). That is the step `parse-errors`.

## What a formatter does

A formatter does not edit your text. It **throws your layout away and prints the program again**
from its syntax tree, the same way every time. That is why two people who disagree about
indentation get the same file out of `gleam format`.
"""

nbCode:
  let messy = """
import gleam/io
pub fn main(){let total=add(1,
    2)
  io.println( "total" )
        total}
fn add(a,b){a+b}
"""
  echo gleamFormat(messy)

nbText: """
That ran the port, in this page. Three stages, all three now in the repository:

1. The **parser** turns the text into a tree (a function, with a body of three statements, the
   first a `let`...). It landed on its own branch from the parser thread while this step was
   paused, and this step is its first customer.
2. The **formatter**, this post, turns the tree into a *document*: text with marks where a line
   *may* break, and groups that break together or not at all.
3. The **pretty printer**, [an earlier post](../the-pretty-printer/), decides which marks become
   line breaks so that everything fits in 80 columns.

So the formatter never counts columns. It only says things like "a function call is its name,
an open bracket, the arguments separated by breakable commas, a close bracket, and if this
group breaks, indent the arguments by two".
"""

nbCode:
  let call = docvec(
    "add",
    "(",
    docvec(breakDoc("", ""), "1", breakDoc(",", ", "), "2").nest(2),
    breakDoc(",", ""),
    ")",
  ).group
  echo call.toPrettyString(80)
  echo call.toPrettyString(6)

nbText: """
The same document, printed in 80 columns and in 6. Notice the comma after the `2` in the narrow
one: a break is a pair of texts, one for when it breaks (`,` and a new line) and one for when it
does not (nothing). That is where Gleam's trailing commas come from.

## Comments are not in the tree

Here is the part that makes a formatter harder than a printer. The parser drops comments: a
comment can sit anywhere, and a tree with a slot for a comment between any two tokens would be
unusable. But a formatter that deletes comments would be a disaster.

Gleam's answer is a side table. While lexing, it writes down the **position of every comment**,
of every empty line and of every trailing comma. The formatter walks the tree, and before it
prints a node that starts at byte 120, it asks the table: any comments before 120 that I have
not printed yet? It takes them out of the table ("pops" them), prints them, then prints the node.
"""

nbCode:
  echo gleamFormat("""
pub fn main() {
  // first we add
  let x = 1 + 2


  // then we are done

  x  // the answer
}
""")

nbText: """
The comments are back, each before the node it preceded. The three empty lines became one,
because the table of empty lines says "there was at least one here" and the formatter keeps
exactly one. The comment after `x` moved to its own line, after it: the formatter knows a
position, not which line a comment shared.
"""

nbNote("""
The table is consumed in order, like a queue. So **the order in which the formatter visits the
tree is part of its behaviour**: visit two arguments in the wrong order and a comment is
attached to the wrong one. Upstream is written with lazy iterators (`arguments.iter().map(...)`
builds the documents only when someone asks for them), so the order of visits is not the order
of the lines of code. Getting that order right was the main thing to be careful about in the
translation.
""", nkGleam, "Order matters")

nbText: """
## The table also remembers what you meant

The positions are used for more than comments. A list is printed on one line if it fits. But if
**you** broke it and left a trailing comma, the formatter takes that as a wish:
"""

nbCode:
  let numbers = "100, 200, 300, 400, 500, 600, 700, 800, 900, 1000, 1100, 1200, 1300, 1400, 1500, 1600, 1700"
  echo gleamFormat("pub const a = [1, 2, 3]\n")
  echo gleamFormat("pub const b = [\n  1,\n  2,\n  3,\n]\n")
  echo gleamFormat("pub const c = [" & numbers & "]\n")
  echo gleamFormat("pub const d = [\n  100, 200,\n  " & numbers[10 .. ^1] & ",\n]\n")

nbText: """
`a` fits and has no trailing comma: one line. `b` is the same list, and it would fit too, but
it was written one item per line with a comma after the last: it stays that way. `c` is too
long for a line and gets one item per line. `d` is the same long list, written several items
per line with a trailing comma: the formatter packs as many per line as fit. (It only does that
for lists of simple things like numbers.)

The trees of `a` and `b` are identical, and so are those of `c` and `d`. Only the side table
tells them apart, with the positions of the commas and of the new lines.

This is most of what the 4,560 lines are: one small function per kind of node, and in each a
few rules like this, found over years of people saying "it would look better if".

## How it was ported

One Rust file, one Nim file, same functions under the same names. What changes:
"""

block:
  type Row = object
    rust, nim, why: string
  let rows = @[
    Row(rust: "`&mut self` passed into closures", nim: "`Formatter` is a `ref object`",
        why: "a Nim closure cannot capture a `var` parameter"),
    Row(rust: "`self.comments = rest` (a slice that shrinks)", nim: "a `seq` and the index where the rest begins",
        why: "no copying, same meaning"),
    Row(rust: "lazy iterators of documents", nim: "a `seq`, filled in the same order",
        why: "the order of visits must stay the same (see above)"),
    Row(rust: "methods defined in any order", nim: "every signature declared first",
        why: "Nim reads top down, and the methods call each other in every direction"),
    Row(rust: "`int`, `string`, `block`, `case`, `tuple`...", nim: "`intDoc`, `stringDoc`, `blockDoc`, `caseDoc`, `tupleDoc`...",
        why: "keywords or common names in Nim; the list is in the porting guide"),
    Row(rust: "three copies of `*_call_arg_formatting`", nim: "one generic function, three names",
        why: "the copies differ only in a type"),
  ]
  let t = tabella(rows):
    tabHeader "Rust on the left, what it became on the right"
    colsLabel {"rust": "upstream", "nim": "the port", "why": "why"}
    fmtMarkdown ["rust", "nim"]
    optCssTheme()
  nbTable t

nbNote("""
There is no arena. Upstream allocates documents in a `DocumentArena` and passes it to every
call, for speed; the port lets Nim's memory management own the documents, as the pretty printer
already does. Every `arena` argument is simply gone, which makes the Nim a little shorter than
the Rust.
""", nkNim, "One thing left out on purpose")

nbText: fmt"""
## How it was checked

The reference is the real `gleam` binary at the pinned version. `tools/difftest.nim format`
gives the same source to `gleam format --stdin` and to a candidate, and compares what comes out:
the formatted text, the exit code, the errors. The candidate is new in this step:
`tools/gleamfmt.nim`, the Nim parser and the Nim formatter behind gleam's command line.

Three kinds of source went through both:

- **upstream's tests**: the sources inside upstream's snapshots and `assert_format` tests;
- **real programs**: every `.gleam` file of the corpus;
- **real programs, made untidy**: copies of those, changed at random (more below).
"""

block:
  type Row = object
    sources: string
    cases, same, refused, different: int
  var rows: seq[Row]
  for group in results["groups"]:
    rows.add Row(
      sources: group["name"].getStr, cases: group["cases"].getInt,
      same: group["same"].getInt, refused: group["refused_by_both"].getInt,
      different: group["different"].getInt,
    )
  let t = tabella(rows, rownameCol = "sources"):
    tabHeader "The Nim formatter against gleam 1.19.2", "sources given to both"
    colsLabel {"refused": "refused by both"}
    fmtInteger ["cases", "same", "refused", "different"]
    grandSummaryRows {"total": agg.sum}, columns = ["cases", "same", "refused", "different"]
    optCssTheme()
  nbTable t

nbText: fmt"""
The third row is there because the first two are too polite. Upstream's tests are small, and
real programs are already formatted: a formatter that returned its input unchanged would pass
most of the second row. So `tests/differential/format/mutate.py` takes every real file and
makes it untidy at random: removes the indentation, joins lines, splits them after commas and
brackets, removes trailing commas, adds some, adds empty lines. Some copies stop being valid
Gleam. That is fine: both programs get the same text and must agree on it, and they agree on
refusing it too.

The corpus is the one [gathered earlier](../a-corpus-of-real-gleam/): 75 repositories,
{thousands(results["corpus_lines"].getInt)} lines of Gleam, from the standard library to web
frameworks.
"""

nbNote(fmt"""
**Checked**: formatted output and exit code, identical on all {thousands(cases)} sources.
`tests/test_format.nim` replays the {results["recorded_cases"].getInt} sources of upstream's
own formatter tests against recorded answers, so CI checks them without Rust or a Gleam binary.

**Not checked**: the message printed when a source is refused. Both say `error: Syntax error`;
gleam then shows where and why, and the port does not yet. Windows line endings in the corpus
were not looked at separately. Speed was not measured.
""", nkDone, "What was verified, and what was not")

nbText: """
### One thing the comparison found, in upstream

Formatting twice should change nothing the second time. Out of curiosity I gave gleam its own
output for the 873 test sources. Once, it changed its mind:
"""

nbCode:
  let once = gleamFormat("pub fn main() {\n  let a = 3\n  let b = --{a + 3}\n}\n")
  echo once
  echo gleamFormat(once)

nbText: """
The double negation is removed and the block stays on one line; given that result again, the
block is broken over three lines. The port does exactly the same, as it should: the Rust is the
specification, quirks included. It is not ours to report (the rule of this project is that
everything outside the repository is read only), so it is only noted here.

## Why zero on the first run, and what I make of it

The file was translated in four sittings before a Nim parser existed, so nothing could be run.
When the parser arrived, the formatter needed three small fixes to compile, and the first
comparison showed no difference in formatted output. Nothing was tuned afterwards because there
was nothing to tune.

I do not think the lesson is "translation is safe". I think three things were in its favour:

- **The formatter has no algorithm.** It is about a hundred small functions that each build a document from
  one node. A mistake stays local, and the Nim type checker catches most of them: with one
  object per variant of every enum, a wrong field does not compile.
- **The hard part was already done and tested.** Layout is the pretty printer's job, which was
  compared on its own, including its wrong-on-purpose widths. And the tree is the parser
  thread's, checked against upstream's parser separately.
- **The one real trap was known in advance.** The order of visits. Every lazy iterator was
  turned into a loop by hand, asking each time: when does upstream actually call this?

And the comparison is still what makes the claim. Without the 14,107 sources I would have a
file that compiles and a feeling. A translation that agrees is worth what its test is worth.

## What this changes for the port

- **Milestone M1 is close.** Its condition is formatting the corpus like gleam does. That holds
  today for output; what is missing is the syntax error text, and the parser and formatter being
  on `main` together.
- **The parser has a second oracle.** Its own test compares trees with upstream's parser. This
  one compares what a user would see. A parser bug that changes a position by one byte moves a
  comment, and shows up here.
- **`tools/gleamfmt.nim` is the first shape of the command line.** It answers to
  `format --stdin` only; the real `gleam format` (files, `--check`) comes with the commands.
- **Mutated real code is a cheap fuzzer** for any stage that takes source text. The script is
  not specific to the formatter.

## Sources

- The formatter at the pin: [format/src/lib.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/format/src/lib.rs),
  and its tests in `format/src/tests.rs` and `format/src/tests/`. Apache-2.0, by the Gleam
  contributors.
- The side table: [compiler-core/src/parse/extra.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/parse/extra.rs).
- The numbers: `docs/devlog/data/the_formatter/differential.json`, written from the runs of
  `tools/difftest.nim format` on 2 December 2026.
- Earlier posts this one stands on: [the pretty printer](../the-pretty-printer/),
  [the syntax tree](../the-syntax-tree/), [a corpus of real Gleam](../a-corpus-of-real-gleam/).
"""

nbSave
