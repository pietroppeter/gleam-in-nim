## devlog: 2 Dec 2026 A | The parser, tree for tree | Gleam's whole parser in Nim: tokens in, syntax tree out, and the same tree as the Rust parser, byte for byte, on real programs and on a million broken ones.
## kind: port
import std/[strutils, strformat, tables, sequtils, options]
import nimib
import tabelline, tabelline/nimib
import ../blocks, ../site
import gleam_in_nim/[parse, rust_debug, ast]
import gleam_in_nim/parse/error

nbInit
nb.usePost()

let dataDir = docsDir / "devlog" / "data" / "the_parser"

proc linesOf(path: string): int = readFile(repoDir / path).splitLines.len

# The results of tools/parsecheck.sh, as it printed them: per name, the sources, how many
# parse, and the lines of output compared.
type Checked = object
  sources, parsed, lines: int
var checked: Table[string, Checked]
for line in readFile(dataDir / "parsecheck.log").splitLines:
  doAssert not line.startsWith("ERROR"), line
  if line.startsWith("ok: "):
    let name = line[4 .. ^1].split(", ")[0]
    let numbers = line.split({' ', '('}).filterIt(it.len > 0 and it.allCharsInSet(Digits)).map(parseInt)
    var c = checked.getOrDefault(name)
    c.sources += numbers[0]
    c.parsed += numbers[1]
    c.lines += numbers[3]
    checked[name] = c

proc total(prefix: string): Checked =
  for name, c in checked:
    if name.startsWith(prefix):
      result.sources += c.sources
      result.parsed += c.parsed
      result.lines += c.lines

let
  upstream = total("harvest")
  corpus = total("corpus")
  grammar = total("gen")
  mutated = total("mutate")
  everything = total("")

type Repo = object
  repo, commit: string
  files: int
var repos: seq[Repo]
for line in readFile(dataDir / "corpus.tsv").strip.splitLines[1 .. ^1]:
  let f = line.split('\t')
  repos.add Repo(repo: f[0], commit: f[1][0 ..< 7], files: parseInt(f[2]))

var errorsSeen: seq[(string, int)]
for line in readFile(dataDir / "errors.tsv").strip.splitLines:
  let f = line.split('\t')
  errorsSeen.add (f[0], parseInt(f[1]))
let errorKinds = ParseErrorTypeKind.high.ord + 1

# Two counts taken from upstream's parse.rs (the reference checkout is not there in CI):
# its lines, and how many times it says `self.token0.take()`.
var rustCounts: Table[string, int]
for line in readFile(dataDir / "rust_counts.tsv").strip.splitLines:
  let f = line.split('\t')
  rustCounts[f[0]] = parseInt(f[1])

let
  rustParser = rustCounts["lines"]
  nimParser = linesOf("src/gleam_in_nim/parse.nim")
  parserSource = readFile(repoDir / "src" / "gleam_in_nim" / "parse.nim")
  parseProcs = parserSource.splitLines.countIt(it.startsWith("proc parse"))
  rustTakes = rustCounts["token0_takes"]

nbText: &"""
The [lexer](../lexer/) cut the text into words. The parser reads the words and builds the
[tree](../the-syntax-tree/) that every later stage works on. If you have never met a parser,
[What a parser is](../what-a-parser-is/) builds a small one from nothing, and this post
leans on it: here is the real one, Gleam's, all {rustParser.thousands} lines of
`parse.rs`, now in Nim.

## The findings, first

- **The whole parser is in Nim**: modules, functions, types, constants, expressions, patterns,
  bit arrays, the lot. {nimParser.thousands} lines for upstream's {rustParser.thousands}
  (which include its tests of number literals), {parseProcs} procedures whose name starts
  with `parse`, one for each of upstream's.
- **It builds the same tree as the Rust parser, byte for byte.** Both parsers print their
  result, tree or error, in the same format, and a script compares the two texts. They agree on
  the {upstream.sources} inputs of upstream's own parser tests, on {corpus.sources} real files,
  and on {(grammar.sources + mutated.sources).thousands} sources made to be awkward,
  half of them wrong: {everything.lines.thousands} lines of output, no difference.
- **Being wrong the same way was the hard half.** About half of those sources do not parse,
  and then the *error* must be the same one, at the same place. All {errorKinds} kinds of error
  the parser can report were seen.
- **Printing the tree took a small port of its own**: a Nim module that prints any value the
  way Rust's `{{:#?}}` does. It needed Rust's exact rules for escaping a string and for the
  digits of a float, and Nim's differ on both.
- **A rule for the port was settled**: how Rust's `Result` and `?` are written in Nim. It is
  now in the [porting guide](../../porting/).
- **Not done here**: the wording of the error messages. The parser reports *which* error and
  *where*; the sentences shown to a person are the next step, `parse-errors`.

## The parser at work

The code below runs when this page is built. `parseStatementSequence` is one of the three
entry points of upstream's parser (the others take a whole module and a constant), and
`debugRepr` prints the result the way Rust would.
"""

nbCode:
  let parsed = parseStatementSequence("1 + 2 * 3")
  echo parsed.isOk
  echo debugRepr(parsed.value)

nbText: """
Read it from the outside in: a `BinOp` (a binary operation) that adds, whose left side is the
integer `1` and whose right side is another `BinOp`, the multiplication. Nobody wrote
parentheses, and yet `2 * 3` ended up together, below the addition: the tree *is* the order of
evaluation. Every node carries its `location`, two byte offsets into the source, which is how
an error message later knows what to underline.

A source that is not Gleam gives an error instead, as a value:
"""

nbCode:
  for source in ["1 +", "let x = ", "[1, ..]", "case x { [first, ..rest, last] -> 1 }"]:
    let r = parseStatementSequence(source)
    let where = r.error.location
    echo source.alignLeft(40), ($r.error.error.kind)[2 .. ^1], " at ", where.start, "..", where.stop

nbText: &"""
The names are upstream's (in Nim they have a prefix, `peOpNakedRight`, because enum values
share one namespace). `OpNakedRight` is an operator with nothing on its right. The last two are errors a grammar
alone would not give: Gleam's parser knows that people coming from other languages will try to
spread a list without a tail, or to match the *end* of a list, and it has an error ready for
each, with advice. There are {errorKinds} kinds of error in all, and many exist for a reason
like this one.

## How it is built

Upstream's parser is written by hand, with no generator. Three ideas hold it together.

**One procedure per rule.** There is a procedure for a function, one for a `case`, one for a
pattern, one for a type annotation, and they call each other the way the rules of the grammar
mention each other. This is *recursive descent*, the technique the
[explainer](../what-a-parser-is/) builds from scratch.

**Two tokens of lookahead.** The parser holds the next two tokens, `token0` and `token1`, and
decides what to do by looking at them. It never goes back. Two is enough for Gleam: for
instance `name:` (a label) and `name` (a variable) differ at the second token.

**Two stacks for operators.** `1 + 2 * 3` is not parsed by procedures calling each other. The
parser keeps a stack of operators and a stack of expressions; when an operator arrives that
binds less tightly than the one on top of the stack, the top is *reduced*: two expressions
and an operator leave, one `BinOp` comes back. The same small engine is used four times, with a
different reduce step: for expressions, for the guards of a `case`, for constants, and for the
sizes inside a bit array. In Rust it is a function generic over the kind of tree; in Nim too.
"""

nbCode:
  # The precedence table: a higher number binds tighter. `|>` is in the same table.
  for source in ["a || b && c", "a == b + c", "a + b |> f", "a <> b <> c"]:
    func show(e: UntypedExpr): string =
      case e.kind
      of ueVar: e.vVar.name
      of ueBinOp: "(" & show(e.vBinOp.left[]) & " " & e.vBinOp.operator.name & " " & show(e.vBinOp.right[]) & ")"
      of uePipeline: "pipe[" & e.vPipeline.expressions.map(show).join(", ") & "]"
      else: "?"
    echo source.alignLeft(14), show(parseStatementSequence(source).value[0].vExpression)

nbNote("""
One surprise in there: `a <> b <> c` groups to the left, `(a <> b) <> c`, like every binary
operator of Gleam. Upstream's comment says it in five words: "All operators are left
associative." A pipeline is not
a `BinOp`: the parser collects the whole chain `a |> f |> g` in one node, a list.
""", nkGleam, "How the original does it")

nbText: &"""
## The translation

The Nim is written to be read next to the Rust: same procedures, same order, same names
(in camelCase), same comments. Three things did not translate by themselves.

### `Result` and `?`

Almost every function of the Rust parser returns a `Result`: either a value or a `ParseError`.
And almost every call ends with `?`, which means "if this failed, I fail too, with the same
error". Nim has no `?`.
"""

nbText: """
```rust
fn parse_block(&mut self, start: u32) -> Result<UntypedExpr, ParseError> {
    let body = self.parse_statement_seq()?;
    let (_, end) = self.expect_one(&Token::RightBrace)?;
    // ...
}
```

In the port, a parsing procedure returns the value, and *raises* where Rust returns an error.
The `?` disappears: an exception already does what it says.

```nim
proc parseBlock(p: var Parser, start: int): UntypedExpr =
  let body = p.parseStatementSeq()
  let (_, stop) = p.expectOne(tkRightBrace)
  # ...
```

The exception never leaves the module. The three public entry points catch it and return a
value, `ParseResult[T]`, with `isOk`, `value` and `error`: the code you saw run above.
"""

nbNote("""
The other candidate was a `Result` type of our own with a template in place of `?`, and the
porting guide used to prefer it, because it keeps every early return visible. The parser
changed that: nearly every call can fail, and a Nim template cannot leave from the middle of an
expression as `?` does, so each nested call would have needed its own line. With the exception
there is one Nim line per Rust line. The price is that the early returns are invisible: reading
the Nim, any call to a parsing procedure may leave.
""", nkNim, "Why exceptions inside, values outside")

nbText: &"""
### What is left behind after an error

The price showed at once. In a few places upstream *catches* an error and carries on, usually
to try something else and give a better message. Then it matters what state the failed attempt
left behind. The Rust has this idiom {rustTakes} times:

```rust
match self.token0.take() {{
    Some((start, Token::LeftParen, _)) => {{ self.advance(); /* ... */ }}
    t0 => {{ self.token0 = t0; /* put it back */ }}
}}
```

`take()` empties the slot of the first token, and each arm of the `match` either consumes the
token or puts it back. Mostly. Where an arm leaves early with `?` *before* putting it back, the
slot stays empty, and if that error is one of those caught further up, the parser carries on
with a hole where a token was. That is visible in the final result. So the port does not tidy
this: it takes, and puts back, exactly where the Rust does.

### Printing a tree like Rust

To compare two trees, both sides print them. Rust has this built in: `{{:#?}}` prints any value
whose type derives `Debug`, which is how the trees in this post look. Nim has nothing with
that exact format, so the port has `rust_debug.nim`: one generic procedure, `debugRepr`, which
walks any Nim value at compile time and prints it as Rust would print the type it was ported
from. It works because of the rule of [decision 0010](../../decisions/#0010-the-syntax-tree-is-generic-like-upstream-s-and-every-enum-with-data-has-one-shape):
every Rust enum is written in Nim in one fixed shape, so the printer can tell a variant from a
struct from a tuple without being told.
"""

nbCode:
  echo debugRepr(parseConstValue("#(\"caffè\\n\", 0.1, [])").value)

nbText: &"""
Two details of that format were ports in themselves:

- **Strings.** Rust escapes a character in a debug string if it is a control character, or one
  of a long list of code points that would not print (and that list is a table inside Rust's
  standard library). The table was generated from Rust itself and is checked in.
- **Floats.** Rust prints the shortest digits that read back to the same number. So does Nim,
  but when two candidates are equally short and equally near, they pick differently:
  for the float nearest to 2⁻²⁵, Rust prints `2.9802322387695313e-8` and Nim `...312e-8`. The
  printer now carries a port of the algorithm Rust uses (Steele and White's, known as Dragon4),
  on big integers.
"""

nbNote("""
Neither detail matters to a person reading a tree. Both matter here because the check is
"identical or not", with no judgement. One byte that is allowed to differ would become a
rule about which bytes are allowed to differ, and the next difference would hide behind it.
""", nkNim, "Why go this far for a debug format")

nbText: &"""
## Checking it: the oracle

Same recipe as for the lexer.

- `tests/differential/parse` is a small Rust program that links the real parser at the pinned
  commit and prints, for each source, `ok` and the tree, or `error` and the error. For a
  module it adds the warnings (deprecated syntax, doc comments attached to nothing).
- `tools/parsedump.nim` prints the same from the Nim parser.
- `tools/parsecheck.sh` runs both and compares.

### Upstream's tests

Upstream tests its parser with {upstream.sources} inputs (found in the Rust test file by
`tools/harvest.nim`, not retyped). Most are small programs with one mistake: only
{upstream.parsed} parse. The Nim parser gives the same tree or the same error for each. These
inputs, with the output of the Rust parser, are now in the repository, and CI replays them.

### Real programs
"""

block:
  let t = tabella(repos, rownameCol = "repo"):
    tabHeader "The files the two parsers were compared on", &"{corpus.sources} files, {corpus.lines.thousands} lines of tree, identical output"
    colsLabel {"commit": "at commit", "files": ".gleam files"}
    optCssTheme()
  nbTable t

nbText: &"""
{corpus.parsed} of the {corpus.sources} parse; the other {corpus.sources - corpus.parsed} are
files of the compiler's own tests that are wrong on purpose.

### A million wrong programs

Real programs are almost always right, and a parser's corners are in the wrong ones.
`tools/parsefuzz.nim` makes them in two ways:

- **From a grammar.** It writes random Gleam from a description of the language, and then
  often breaks it a little, changing a few tokens. So about half
  of the sources parse, and the others fail somewhere deep inside, not at the first character.
- **From real code.** It takes a piece of a real file and changes a few tokens.

Each source goes to all three entry points of the parser.
"""

block:
  type Row = object
    what: string
    sources, parse, errors, lines: int
  proc row(what: string, c: Checked): Row =
    Row(what: what, sources: c.sources, parse: c.parsed, errors: c.sources - c.parsed, lines: c.lines)
  let rows = @[
    row("upstream's tests", upstream),
    row("real files", corpus),
    row("from the grammar", grammar),
    row("mutated real code", mutated),
    row("all", everything),
  ]
  let t = tabella(rows, rownameCol = "what"):
    tabHeader "Nim parser against Rust parser", "every line of output identical"
    colsLabel {"sources": "sources", "parse": "parse", "errors": "are errors", "lines": "lines compared"}
    fmtNumber(columns = ["sources", "parse", "errors", "lines"], decimals = 0)
    optCssTheme()
  nbTable t

nbFold &"The {errorsSeen.len} kinds of error seen in one run, and how many times":
  nbCode:
    for (name, count) in errorsSeen:
      echo name.alignLeft(44), align(count.thousands, 10)

nbNote(&"""
- Tree, error and warnings identical to the Rust parser on {everything.sources.thousands}
  sources ({everything.lines.thousands} lines), through the three entry points. The log of the
  run is in the repository, and the numbers of this page are read from it.
- All {errorKinds} kinds of parse error were produced. One of them, `LexError`, is the lexer
  failing first, and has the lexer's own kinds inside.
- An independent check, from the formatter step: the Nim formatter, fed by this parser, was
  compared with `gleam format` on 14,107 sources and printed the same text every time. A
  formatter that prints the right text from the wrong tree is hard to imagine.
- **Not checked**: the sentences of the error messages (`details()` in `parse/error.rs`), which
  are not ported yet. Speed: nobody measured it. The fuzzer's grammar was written by reading
  the parser, so a construct both of us forgot is in neither: the real files and upstream's
  tests are the guard against that.
- The file is marked `verified`, not `conformant`: upstream's snapshot tests of the parser
  print error messages, so they wait for `parse-errors`.
""", nkDone, "What was verified, and what was not")

nbText: """
## What this changes for the port

- Phase two has its centre: text to tokens to tree works, for every Gleam program we could
  find or invent. The formatter and the type checker both start from this tree.
- The [porting guide](../../porting/) has a section on errors (`Result`, `?`, what to keep to
  the letter) and a line on `debugRepr`. Later stages that return `Result` everywhere, the type
  checker above all, can follow the same rule or record why not.
- `rust_debug.nim` is a tool for every later stage: upstream's snapshot tests print typed trees
  and other values with `{:#?}`, and the port can now print the same.
- `tools/parsecheck.sh` stays. A change to the parser is checked in half a minute:
  `tools/parsecheck.sh gen 20000 1`.
- Next for the parser: `parse-errors`, the wording of the messages, through the
  [error renderer](../the-error-renderer/). Then upstream's snapshots can be replayed as they
  are, and the file can be called `conformant`.

## Sources

- `compiler-core/src/parse.rs`, `parse/error.rs` and `warning.rs` in
  [gleam-lang/gleam v1.19.2](https://github.com/gleam-lang/gleam/tree/v1.19.2/compiler-core/src),
  by Louis Pilfold and the Gleam contributors. A comment in the parser names its way of
  handling precedence "the simple operator parser algorithm".
- Rust's float printing: `core::num::flt2dec::strategy::dragon` in the
  [Rust standard library](https://github.com/rust-lang/rust/tree/master/library/core/src/num/flt2dec),
  after Steele and White, *How to print floating-point numbers accurately* (1990). The paper
  itself was not read for this step, only the Rust.
- On this site: [What a parser is](../what-a-parser-is/), [The syntax tree](../the-syntax-tree/),
  [The lexer](../lexer/), the [roadmap](../../roadmap/) and the [coverage map](../../coverage/).
"""

nbSave
