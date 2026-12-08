## devlog: 8 Dec 2026 ZP | The documentation pages | `gleam docs build` turns doc comments into a small website. The port now writes the same website, byte for byte: a Markdown renderer translated from Rust, a tiny interpreter for Gleam's page templates, and a printer that links every type to its page.
## kind: port
import std/[json, os, sequtils, strformat, strutils, tables]
import nimib
import ../blocks
import ../../src/gleam_in_nim/docs
import ../../src/gleam_in_nim/docs/askama

nbInit
nb.usePost()

let
  root = docsDir.parentDir
  data = docsDir / "devlog" / "data" / "the_documentation_pages"
  markdown = parseFile(data / "markdown.json")["sets"]
  check = parseFile(data / "docscheck.json")
  golden = root / "tests" / "golden" / "docs"

proc thousands(n: int): string = insertSep($n, ',')

proc codeLines(path: string): int =
  for line in readFile(path).splitLines:
    let t = line.strip
    if t.len > 0 and not t.startsWith("#"): inc result

var snapshots = 0
for _ in walkFiles(golden / "*.snap"): inc snapshots

var markdownDocs, markdownPanics = 0
for name, set in markdown:
  markdownDocs += set["documents"].getInt
  markdownPanics += set["panics"].getInt
let
  realDocs = markdownDocs - markdown["mutated"]["documents"].getInt
  mutated = markdown["mutated"]["documents"].getInt
  mutatedPanics = markdown["mutated"]["panics"].getInt
  askamaLines = codeLines(root / "src" / "gleam_in_nim" / "docs" / "askama.nim")
  identicalBuilds = check["identical"].getInt
  totalBuilds = check["packages"].getInt
  checkedFiles = check["files"].getInt
  checkedPages = check["pages"].getInt
  failedInBoth = check["failedInBoth"].getInt
  matchedOnRetry = check["matchedOnRetry"].getInt

nbText: fmt"""
## The short version

- **What**: the HTML documentation generator, `compiler-core/src/docs.rs` and the two files
  under it. Give it a compiled package and it writes what `gleam docs build` writes, and what
  [HexDocs](https://hexdocs.pm/) serves for every Gleam package: a page per public module, a
  page per Markdown file (the README, and the pages listed in `gleam.toml`), a search index,
  and the styles, scripts and fonts the pages need.
- **Three pieces**: Markdown to HTML, a translation of the Rust crate
  [pulldown-cmark](https://github.com/pulldown-cmark/pulldown-cmark) 0.13.4; Gleam's three
  page templates, copied unchanged and run by an interpreter of {askamaLines} lines; and the
  printer of definitions, `pub fn wibble(list: List(Int)) -> Int`, with colours and links.
- **Checked**: the {snapshots} snapshots of upstream's tests reproduce, byte for byte. The
  Markdown renderer and the crate give the same HTML on {thousands(realDocs)} real documents
  and {thousands(mutated)} mangled ones. And `gleamc docs build` against `gleam docs build`
  on the corpus: **{identicalBuilds} of {totalBuilds}** packages give identical documentation
  ({thousands(checkedFiles)} files, {thousands(checkedPages)} of them pages).
- **Found on the way**: a four-line doc comment that crashes `gleam docs build`. It is the
  Markdown crate's bug, and the port has it too, on purpose.

## What `gleam docs build` writes

A doc comment is Markdown after `///` (for a definition) or `////` (for the module). Gleam
takes the space after the slashes off every line, renders the rest with pulldown-cmark and
every option it has, and puts the HTML in a template. Here is the port doing the first part:
"""

nbCode:
  let comment = " Returns the first value if it is `Some`.\n\n | a | b |\n |---|---|\n | 1 | 2 |"
  echo renderMarkdown(comment, msComment)

nbText: """
Taking that space off is what makes the table a table: upstream's code says the space "can
confuse the markdown parser and prevent tables from rendering correctly" (its test points to
[issue 2347](https://github.com/gleam-lang/gleam/issues/2347)). A README is rendered as it
is.

Around the Markdown, a module page shows each public type and value: its signature, printed
by a pretty printer 65 columns wide, its documentation, a link to its lines in the
repository, and a deprecation notice when there is one. Then there are the files every
documentation has: three style sheets, eight scripts (highlight.js and its Gleam, Erlang,
Elixir, JavaScript and TypeScript grammars, lunr.js for the search, and Gleam's own), eleven
fonts, and `search-data.json`, every type, value, module and page with its text, for the
search box.
"""

nbNote("""`generate_html` in [docs.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/docs.rs)
renders with [askama](https://github.com/askama-rs/askama), which reads the templates when
the compiler is built and turns them into Rust functions. The assets are bytes inside the
binary (`include_str!`, `include_bytes!`).""", nkGleam, "Upstream")

nbNote("""`src/gleam_in_nim/docs.nim`, with `docs/printer.nim` and `docs/source_links.nim`, file
for file. The templates and assets are the same files, copied unchanged into
`src/gleam_in_nim/templates/` and read with `staticRead`, so they are inside the binary too.
The types the printer fills live in `docs/model.nim`: in Rust, `printer.rs` reaches them in
its parent module, and Nim modules cannot import each other in a circle.""", nkNim, "The port")

nbText: fmt"""
## Markdown, the same down to the quirks

Nim has Markdown libraries, but "renders Markdown" is not the bar: the port must write the
same bytes as Gleam, and Gleam turns on every extension pulldown-cmark has (tables,
footnotes in their old style, strikethrough, task lists, smart punctuation, heading
attributes, maths, definition lists, wikilinks...). Every one of those has corners where two
good renderers disagree. So the crate is translated, file by file: the scanners, the first
pass that finds the blocks, the second that finds emphasis and links, the HTML writer, the
table of HTML entities, and the Unicode case folding its link labels use. It is not a port
of a Gleam file, and it keeps its MIT licence (`LICENSES/MIT-pulldown-cmark.txt`).

To check it, a small Rust program renders documents with the crate and a Nim one with the
port, and `tests/differential/markdown/run.sh` compares them:
"""

var rows: seq[seq[string]]
for name, set in markdown:
  rows.add @[name, thousands(set["documents"].getInt), thousands(set["identical"].getInt),
             $set["panics"].getInt, thousands(set["bytes"].getInt)]

nbText: "| documents | how many | identical | crash in both | bytes |\n|---|--:|--:|--:|--:|\n" &
  rows.mapIt("| " & it.join(" | ") & " |").join("\n")

nbText: fmt"""
The suite is the crate's own test inputs; the Markdown files and doc comments are every one
of the corpus; the mutated ones are the suite's inputs with bytes inserted, deleted and
swapped at random. {mutatedPanics} of those make the crate panic, and the port fails on the
same ones. Shrunk by hand, one of them is four lines:
"""

nbCode:
  try:
    discard renderMarkdown(">=\no\n> {}\n>=", msStandalone)
    echo "rendered"
  except IndexDefect as defect:
    echo "the port fails as the crate does: ", defect.msg

nbText: """
In a doc comment, that is:

```gleam
/// >=
/// o
/// > {}
/// >=
pub fn wibble() { 1 }
```

and Gleam 1.19.2 stops with `Panic: ... pulldown-cmark-0.13.4/src/parse.rs:2256 byte range
starts at 7 but ends at 6`, asking for the crash to be reported. Checked with the reference
binary in the sandbox. The heading attributes (`{}`) of a setext heading inside a block
quote seem to be what trips it.
"""

nbNote("""The crash is pulldown-cmark's, so a report would go to that project, not to Gleam (whose
[CONTRIBUTING](https://github.com/gleam-lang/gleam/blob/main/CONTRIBUTING.md) we respect by
not filing anything there ourselves). Whether to report it, and where, is Pietro's call. The
port keeps the bug: the Rust is the specification, and a fix belongs upstream first.""",
  nkQuestion, "For Pietro")

nbText: fmt"""
## Templates, interpreted

askama is a Rust take on Jinja: `{{{{ name }}}}` writes a value, `{{% if %}}` and `{{% for %}}`
do what they say, and a page `extends` a layout, filling its `block`s. Since the port cannot
compile templates into Nim at build time the way askama does into Rust (it could, with a
macro, but an interpreter is smaller and easier to check), `docs/askama.nim` reads the three
templates and walks them. It knows exactly what they use and fails on anything else:
"""

nbCode:
  let page = parseTemplate("""<h2>{{ title }}</h2>
{% if !items.is_empty() -%}
<ul>{% for item in items %}<li>{{ item.name }}</li>{% endfor %}</ul>
{%- endif %}
""")
  echo page.render(initTable[string, Template](), {
    "title": str("Fish & <chips>"),
    "items": list(@[obj({"name": str("pike")}), obj({"name": str("perch's")})]),
  }.toTable)

nbText: """
Three details matter for identical bytes. askama escapes `&`, `<`, `>`, `"` and `'` as
numeric references (`&#38;`, not `&amp;`), and does not escape `/` any more (older versions
did). It keeps whitespace as written unless a tag asks with `-`, so the pages have their
blank lines where the templates have them. And it drops one newline at the end of a
template file. The snapshots caught each of these.

## Signatures that link

The printer is a small pretty printer of types with opinions about links. A type from the
prelude (`Int`, `List`) is not linked: it has no page. An internal type gets an `@internal`
in comment colour and no link. A type of the same module links to `#Name`; of another
module of the package, to a relative path, worked out segment by segment so it works from a
folder on disk as well as on HexDocs; of a Hex dependency, to that package's HexDocs at the
version in the manifest. A git or path dependency has no HexDocs, so its types get a
tooltip and no link. From upstream's snapshots, a module `gleam/dynamic/decode` using
`gleam/dict`'s `Dict`:
"""

let nested = readFile(golden / "gleam_core__docs__tests__link_to_type_in_different_module_from_nested_module.snap")
nbCode:
  echo nested.split("---- VALUES")[1].strip

nbText: """
Unannotated arguments get type variables named `a`, `b`, ... skipping the names the
signature already uses, so the printer reads every annotation before it prints anything:
`pub fn wibble(_a, _b, _c: b, _d: a)` shows as `pub fn wibble(a: c, b: d, c: b, d: a) -> e`.
Discarded arguments lose their underscore (`_a` shows as `a`), and a bare `_` is called
`arg`.
"""

nbText: fmt"""
## How it was checked

- **Upstream's tests.** `tests/test_docs.nim` replays all {snapshots} snapshots of
  `docs/tests.rs`, and its other tests (source links on GitHub and Forgejo, doc comments of
  commented-out code staying out, `page_unnest`). The Rust test file is copied next to its
  snapshots, and the inputs are read from it, not retyped: `tools/harvest.nim` finds the
  `assert_documentation!` calls, and a new helper of it, `stringLiterals`, reads the strings
  of the tests that build their inputs in `let` statements.
- **The corpus.** `gleamc docs build` is new: the port's command line can now build the
  documentation of a project whose dependencies are on disk.
  `tools/docscheck.nim` copies each corpus package, runs `gleam docs build` and `gleamc docs
  build` in the copy, and compares the two `build/dev/docs` folders file by file, once the
  render time (a cache-busting `?v=` with the current second) is taken out of the pages:
"""

nbNote(fmt"""{identicalBuilds} of {totalBuilds} packages: identical documentation, {thousands(checkedFiles)}
files, {thousands(checkedPages)} of them HTML pages, including `search-data.json` and
`package-interface.json`.""" &
  (if failedInBoth > 0: fmt" {failedInBoth} more fail to build in both, with the same error." else: ""),
  nkDone, "docscheck")

nbText: fmt"""
On the first run, three packages differed, and in each the difference was one link: a
signature that uses `Fragment` in [cake](https://hexdocs.pm/cake/) showed it as
`select.Fragment` in the port and as `fragment.Fragment` in the reference. Running the
reference again on the same copy settled it: in one run out of a few, it says
`select.Fragment` too. When two public modules alias the same internal type, Gleam picks the
alias to show from a hash map whose order changes from run to run, and the last one written
wins. The port's map has one order, so it always gives one of Gleam's answers
([divergences](../../decisions/#divergences)). docscheck now asks the reference up to eight more times
when the pages differ; {matchedOnRetry} of the {identicalBuilds} identical packages needed
that.
"""

nbNote("""Not checked: the HexDocs flavour of the pages (`DocContext::HexPublish`, with the canonical
link and the Hex link) outside upstream's snapshots, since publishing is a later step; and
`--open`, which starts a browser.""", nkWarning, "Not checked")

nbText: """
## What this changes for the port

- The step *docs-generator* is done ([Roadmap](../../roadmap/)), and the coverage map has
  `compiler-core/docs`.
- `gleamc docs build` exists (`src/gleam_in_nim/cli/docs.nim`). Like `gleamc build`, it reads
  the manifest instead of downloading: `download_dependencies` is the Hex client's step. So do
  `gleam docs publish` and `gleam docs remove`, which talk to Hex.
- The crate `Error` has its variant for a documentation page outside the package.
- To run the checks: `nim r tests/test_docs.nim`, `bash tests/differential/markdown/run.sh`,
  and `nim r -d:release tools/docscheck.nim` after `tools/golden.nim run`.

## Sources

- Gleam v1.19.2, [compiler-core/src/docs.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/docs.rs),
  [docs/printer.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/docs/printer.rs),
  [docs/source_links.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/docs/source_links.rs),
  [docs/tests.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-core/src/docs/tests.rs),
  the [templates](https://github.com/gleam-lang/gleam/tree/v1.19.2/compiler-core/templates)
  and [compiler-cli/src/docs.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-cli/src/docs.rs),
  by the Gleam contributors, Apache-2.0.
- [pulldown-cmark](https://github.com/pulldown-cmark/pulldown-cmark) 0.13.4 and
  pulldown-cmark-escape 0.11.0, MIT; [unicase](https://github.com/seanmonstar/unicase) 2.9.0
  for the case folding, MIT.
- [askama](https://github.com/askama-rs/askama) 0.16, whose
  [template syntax](https://askama.readthedocs.io/en/stable/template_syntax.html) the
  interpreter follows.
- The [CommonMark spec](https://spec.commonmark.org/0.31.2/), which pulldown-cmark implements.
- The code of this step: `src/gleam_in_nim/docs.nim`, `src/gleam_in_nim/docs/`,
  `src/gleam_in_nim/pulldown_cmark/`, `src/gleam_in_nim/cli/docs.nim`,
  `tests/test_docs.nim`, `tests/differential/markdown/`, `tools/docscheck.nim`, and the
  post's data, `docs/devlog/data/the_documentation_pages/`.
"""

nbSave
