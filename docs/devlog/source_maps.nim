## devlog: 2 Dec 2026 H | Source maps | How a line of JavaScript remembers the line of Gleam it came from: the map Gleam writes beside each module, how it is encoded, and how the pretty printer fills it in without knowing it.
## kind: port
import std/[options, os, strformat, strutils]
import nimib
import ../blocks
import gleam_in_nim/[sourcemap, src_span, pretty]
import gleam_in_nim/javascript/source_map
import ../../tests/javascript_tests

nbInit
nb.usePost()

const repo = currentSourcePath.parentDir.parentDir.parentDir
const goldDir = repo / "tests" / "golden" / "source_maps"

var cases: seq[string]
var tokens = 0
for kind, path in walkDir(goldDir):
  if kind == pcDir:
    cases.add path.extractFilename
    tokens += parseSourceMap(readFile(path / "mod.mjs.map")).tokens.len

proc nimLines(path: string): int = readFile(repo / path).strip.countLines

let pipeDir = goldDir / "sourcemap_pipe"
let pipeSource = readFile(pipeDir / "mod.gleam")
let pipeJs = readFile(pipeDir / "mod.mjs")
let pipeJson = readFile(pipeDir / "mod.mjs.map")

nbText: fmt"""
## The short version

- **What**: when Gleam compiles to JavaScript it can write, next to each `.mjs` file, a
  `.mjs.map` file. It tells a debugger or a browser which place of the Gleam source each place
  of the JavaScript comes from, so an error in the JavaScript can point at your Gleam. That
  map, and everything Gleam does to make it, is now in Nim.
- **Three pieces**: a small library that builds, writes and reads maps (upstream uses the
  Rust crate `sourcemap`; this is a port of the part Gleam uses), a "cursor observer" that the
  JavaScript generator hides in its output and that the pretty printer wakes up as it prints,
  and the printer upstream's tests use to show a map to a person.
- **Checked how**: upstream has {cases.len} snapshot tests of source maps. The JavaScript
  generator is not ported yet, so the JavaScript and the maps come from the reference `gleam`.
  On all {cases.len} cases (and their {tokens} tokens) the Nim reads the map, writes it back
  byte for byte, rebuilds it through the observer byte for byte, and prints the snapshot byte
  for byte.
- **Licence**: the crate is BSD 3-clause, not Apache-2.0. Its port keeps its licence and
  notice, in a file of its own ([decision 0014](../../decisions/#0014-a-port-of-a-permissively-licensed-crate-keeps-the-crate-s-licence-and-notice)).

## What a source map is

A compiler that writes another language loses track of where things came from. Here is a
small Gleam module from upstream's tests, and the JavaScript Gleam writes for it:

```gleam
{pipeSource}
```

```js
{pipeJs}
```

The pipe `x |> add_2` became two lines, `let _pipe = x;` and `return add_2(_pipe);`. If
`add_2` threw, Node would blame line 8 of `mod.mjs`. A source map lets it say line 7 of
`mod.gleam` instead (the module starts with an empty line, as in upstream's test). The map is a small JSON file, in a format browsers agreed on years ago
(revision 3 of the Source Map format):

```json
{pipeJson}
```

The first line of the JavaScript, `//# sourceMappingURL=mod.mjs.map`, is how a tool finds it.
Everything interesting is in `mappings`.
"""

nbText: """
## Reading `mappings`

A map is a list of *tokens*. A token says: line L, column C of the output comes from line L',
column C' of source number S. All numbers count from zero. To make that short:

- the string has one group per line of output, separated by `;` (an empty group is a line
  with no token: the empty lines above are the `;;`);
- inside a line, tokens are separated by `,`;
- each token is four numbers (or one, or five with a name, which Gleam never uses), and each
  number is the *difference* from the same number in the token before;
- each number is written in base 64, five bits per character, with a sixth bit that says
  "more characters follow". This is called VLQ (variable length quantity). The lowest bit of
  the first group is the sign.

So `AACA` is four small numbers. Here is the decoder at work:
"""

nbCode:
  echo parseVlqSegment("AACA")   # column +0, source +0, line +1, column +0
  echo parseVlqSegment("EACE")   # column +2, source +0, line +1, column +2
  var s = ""
  encodeVlq(s, 1000)
  echo s, " is ", parseVlqSegment(s)

nbText: """
Add the differences up and every token of the pipe module comes out. Lines and columns
count from zero here, so the pipe, line 7 of the file, is line 6:
"""

nbCode:
  let map = parseSourceMap(pipeJson)
  for t in map.tokens:
    echo &"output {t.dstLine}:{t.dstCol}  <-  {map.sources[t.srcId]} {t.srcLine}:{t.srcCol}"

nbText: """
The first tokens say that `function add_2(x)` (output line 1) comes from source line 1, that
`return` and `x + 2` come from the body, and the closing `}` from the closing `}`. In `go`,
`let _pipe = ` and `x;` both come from the `x` of the pipe, `add_2(` from the `add_2` on its
right, and `_pipe` from the `x` again.

## How Gleam fills the map without knowing where anything goes

The JavaScript generator never knows on which line or column its output lands. It builds a
*document*, and the [pretty printer](../the-pretty-printer/) decides later where to break
lines and how much to indent. So the generator cannot write tokens itself.

What it does instead is plant, in the document, nodes that print nothing: *cursor position
observers*. Each one is made with a place of the Gleam source (a byte index, turned into a
line and a column). The pretty printer, when it walks past one, tells it where it is now. The
observer then writes the token: here, in the output, is that place of the source. The pretty
printer had this hook all along (we ported it with the printer); this step gives it its only
user.
"""

nbCode:
  let lineNumbers = initLineNumbers("pub fn go(x) {\n  x\n}\n")
  let builder = moduleSourceMapBuilder("my/mod")
  let document = docvec(
    sourcemapReference(some(builder), "my/mod"),
    createCursorPositionObserver(some(builder), lineNumbers, 0), "export function go(x) {",
    docvec(lineDocument, createCursorPositionObserver(some(builder), lineNumbers, 17),
      "return x;").nest(2),
    lineDocument, "}")
  echo document.toPrettyString(80)
  echo builder.intoSourcemap.toJson

nbNote("""
`javascript.rs` creates one `SourceMapBuilder` per module, shared by every observer as an
`Rc<RefCell<...>>`, and plants observers with `source_map_tracker` at the start of each
function, statement, constant and custom type, and at some ends. When source maps are off it
plants observers that do nothing, so the generator's code is the same either way. After
printing, it takes the builder back and turns it into the map.
""", nkGleam, "How the original does it")

nbNote("""
The builder is a `ref object`, which gives the sharing for free. The free functions of
`javascript.rs` that make the observer and the builder are in
`src/gleam_in_nim/javascript/source_map.nim`, waiting for the generator; the generator's own
methods (`sourcemap_reference`, `source_map_tracker`) are procs that take the builder and the
line numbers it would have read from `self`.

The crate sorts the tokens with an unstable sort; the Nim sorts with a stable one. That can
only matter for two tokens at the same place of the output, and the pretty printer meets
observers in the order of the output, so the tokens arrive already sorted and both sorts leave
them as they are. A test checks the order of two tokens at one place against the crate.
""", nkNim, "How the port does it")

nbText: """
## How upstream's tests show a map

A map is unreadable, so upstream's tests print it as pieces: the Gleam from one token to the
next, an arrow, and the JavaScript those tokens cover. This printer is part of upstream's
tests (`source_map_to_string` in `javascript/tests.rs`), and it is ported too, because it is
what the snapshots hold. For the pipe module:
"""

nbFold "The snapshot of the pipe module, as the Nim prints it":
  nbCode:
    let compiled = pipeJs.replace("src/my/mod.gleam", "src/module.gleam")
    echo sourceMapToString(pipeSource, compiled, parseSourceMap(pipeJson))

nbNote(fmt"""
For each of upstream's {cases.len} source map snapshots, `tools/sourcemapgold.nim` builds the
Gleam source with the reference `gleam` (in a package with `source_maps = true`) and keeps the
JavaScript, the map and the snapshot in `tests/golden/source_maps/`. Then
`tests/test_source_maps.nim`, which runs in CI:

- reads each map and writes it again: the same bytes;
- turns each token back into a byte index of the Gleam source, plants an observer for it and
  wakes it at the token's place of the output: the builder writes the same bytes;
- prints each case as upstream's test does: the snapshot, byte for byte, all {cases.len};
- encodes and decodes every number from -5000 to 5000.

One small map was also checked against the crate itself, compiled from crates.io with cargo.

**Not checked**: the maps are the reference compiler's, not ours, because there is no
JavaScript generator yet. Where the generator plants its observers, and the Gleam-to-JavaScript
path as a whole, are checked when it is ported: the JavaScript steps of the roadmap carry that
on. The one place where a test compiles differently from a build (`FILEPATH` is
`src/module.gleam` in the test) is put back by hand.
""", nkDone, "What was verified, and what was not")

nbText: fmt"""
## Licence

The [sourcemap](https://github.com/getsentry/rust-sourcemap) crate, by Armin Ronacher and
contributors, is under the BSD 3-clause licence. It allows a translation inside an Apache-2.0
project, and asks that its copyright notice and conditions travel with it. So
`src/gleam_in_nim/sourcemap.nim` says `SPDX-License-Identifier: BSD-3-Clause`, the licence is
in `LICENSES/BSD-3-Clause-sourcemap.txt`, and `NOTICE` names the file. The file holds the
crate's port and nothing else ({nimLines("src/gleam_in_nim/sourcemap.nim")} lines): the
builder, the writer, the reader and the VLQ code, without what Gleam never uses (names,
embedded sources, index maps, range mappings, debug ids).

## What this changes for the port

- The step `source-maps` of the [roadmap](../../roadmap/) is done as far as it can be without
  a JavaScript generator: the library, the observer and the test printer are ported, and the
  {cases.len} snapshots reproduce from the reference's output. The snapshots will be checked
  again from Gleam source when the generator lands.
- [Decision 0014](../../decisions/#0014-a-port-of-a-permissively-licensed-crate-keeps-the-crate-s-licence-and-notice):
  a crate under a permissive licence is ported into a file of its own, which keeps the
  crate's licence, with the text in `LICENSES/`.
- A new kind of golden data: the reference compiler's output, kept in the repository, so CI
  can check without the reference binary. `tools/sourcemapgold.nim` writes it again.

## Sources

- `compiler-core/src/javascript.rs` (the observer, the builder per module),
  `compiler-core/src/javascript/tests.rs` (`assert_source_map!`, `source_map_to_string`),
  `compiler-core/src/javascript/tests/sourcemaps.rs` and its snapshots, in
  [gleam-lang/gleam v1.19.2](https://github.com/gleam-lang/gleam/tree/v1.19.2/compiler-core/src).
- The crate [sourcemap 9.3.2](https://github.com/getsentry/rust-sourcemap) (`builder.rs`,
  `types.rs`, `encoder.rs`, `decoder.rs`, `vlq.rs`), read from crates.io.
- The [Source Map format](https://tc39.es/source-map/), now a standard of TC39 (ECMA-426).
  That page could not be opened from here; what this post says about the format was checked
  against the crate's code.
- [The pretty printer](../the-pretty-printer/), where the observer hook comes from.
"""

nbSave
