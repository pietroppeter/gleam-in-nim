## devlog: 8 Dec 2026 ZM | The compiler in the browser | The port, built with Nim's JavaScript backend, compiles and runs Gleam in this page. Getting there took seven small changes, one of them around a bug of the backend, and a trick to make it quick.
## kind: port
import std/[json, os, osproc, strutils]
import nimib
import ../blocks
import ../../tools/playground
import ../../src/gleam_in_nim/build

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "compiler_in_the_browser"

# The data of this post: regenerate.sh rebuilds every file.
var speed: seq[JsonNode]  # one line per backend: c, then javascript
for line in readFile(data / "speed.jsonl").strip.splitLines: speed.add parseJson(line)
let (c, js) = (speed[0], speed[1])
let check = readFile(data / "browsercheck.txt").strip.splitLines
let summary = check[^1]
proc numbersOf(line: string): seq[float] =
  for w in line.multiReplace(("/", " "), ("(", " "), (",", " ")).splitWhitespace:
    try: result.add parseFloat(w) except ValueError: discard
let counts = numbersOf(summary)  # identical, total, compiled, with an error, bytes
let (identical, total) = (int(counts[0]), int(counts[1]))
let packages = numbersOf(readFile(data / "browsercheck.txt").strip.splitLines[0])
let library = parseLibrary(readFile(data / "library.json"))

func s(x: float, digits = 1): string = formatFloat(x, ffDecimal, digits)
func ms(x: float): string = $int(x * 1000 + 0.5) & " ms"

# The compiler, built for the page. The HTML is not committed and neither is this file: CI
# builds both. `-d:danger` drops Nim's checks, which the JavaScript engine would otherwise run
# at every array access.
let page = nb.doc.filename.parentDir
createDir(page)
let built = execCmdEx("nim js -d:danger --hints:off --warnings:off -d:libraryJson=" &
  (data / "library.json").quoteShell & " -o:" & (page / "app.js").quoteShell & " " &
  (data / "app.nim").quoteShell)
doAssert built.exitCode == 0, built.output
let appSize = getFileSize(page / "app.js")

nbText: """
## The short version

- The box below is the Gleam compiler, ported to Nim, built with Nim's **JavaScript backend**
  and running in this page. Edit the program, press **Run**: it is typed, compiled to
  JavaScript and run here, with no server. **JavaScript** and **Erlang** show what it writes.
- Upstream's compiler in the browser is a small crate, *compiler-wasm*: thirteen functions that
  the Gleam language tour calls. They are ported, and upstream's nine tests pass on both of
  Nim's backends, C and JavaScript.
- Seven things in the port did not survive the trip to JavaScript. One of them is a bug of
  Nim's JavaScript backend: a field named `constructor`.
- The same code on both backends, through both entry points, on """ & $int(packages[0]) &
  """ packages of the corpus: **""" & $identical & " of " & $total & """ compilations
  identical**, byte for byte.
- Upstream's way, typing all of gleam_stdlib with each program, takes """ &
  s(js["wasm_javascript"].getFloat) & " s on JavaScript (" &
  s(c["wasm_javascript"].getFloat, 2) & """ s on C). So the page does what `gleam build`
  does for a dependency: gleam_stdlib is compiled once, ahead of time, and a program is
  typed against its interfaces in **""" & ms(js["playground_javascript"].getFloat) & """**.
"""

nbText: """
## Try it

The first press loads the standard library's interfaces; after that, a compile takes a
fraction of a second. `echo` and `io.println` print under the buttons.
"""

const example = """import gleam/int
import gleam/io
import gleam/list
import gleam/string

pub type Language {
  Language(name: String, year: Int)
}

pub fn main() {
  let languages = [Language("Gleam", 2016), Language("Nim", 2008)]
  languages
  |> list.map(fn(l) { l.name <> " (" <> int.to_string(l.year) <> ")" })
  |> string.join(" in ")
  |> io.println

  [1, 2, 3, 4, 5]
  |> list.map(fn(x) { x * x })
  |> echo
}
"""

# The example compiles: checked with the C build when the page is built.
let exampleCompiled = newPlayground(library).compile([("main", example)], tgJavaScript)
doAssert exampleCompiled.ok and exampleCompiled.warnings.len == 0, exampleCompiled.error

nbPlayground(example, "app.js")

nbText: """
## What upstream ships

The Gleam compiler is a Rust workspace, and one of its crates, `compiler-wasm`, builds to
WebAssembly with `wasm-bindgen`. It keeps projects in memory by number, each a file system and
a list of warnings, and exposes what a playground needs:
"""

nbText: """
```rust
#[wasm_bindgen]
pub fn write_module(project_id: usize, module_name: &str, code: &str) {
    let fs = get_filesystem(project_id);
    let path = format!("/src/{module_name}.gleam");
    fs.write(&Utf8PathBuf::from(path), code)
        .expect("writing file")
}

#[wasm_bindgen]
pub fn compile_package(project_id: usize, target: &str) -> Result<(), String> {
    // "erlang" or "javascript"; then the package compiler, on the in-memory files
}
```
"""

nbNote("""The thirteen functions write and read files, compile the package (to Erlang as text, to
JavaScript without TypeScript declarations or source maps), pop the warnings, and format a
source. The file system is the in-memory one of the tests, where running a command,
compiling Erlang to BEAM, copying and linking all succeed and do nothing. The [language
tour](https://tour.gleam.run/) runs on it.""", nkGleam, "compiler-wasm")

nbNote("""`src/gleam_in_nim/wasm.nim` is the crate, function for function, in plain Nim, so its
tests run on both backends; `wasm/wasm_filesystem.nim` the file system. Where wasm-bindgen
turns Rust into JavaScript functions, `wasm/js_api.nim` exports the same functions, under
their Rust names, on a global object `gleamInNim`: a `None` is `undefined`, an `Err` is
thrown, as wasm-bindgen does. The build is not WebAssembly but JavaScript: """ &
  s(appSize.float / 1e6) & """ MB for the page's file (compressed by the server to a tenth
of that).""", nkNim, "The port")

nbText: """
## Seven things that did not survive the trip

The port had never been built with `nim js`. The first try stopped at the first of these, and
each fix uncovered the next. The tests of compiler-wasm found five; the comparison of the two
backends on the corpus found the other two, in code those tests never reach: the Erlang
generator, and float literals.

| What | On C | On JavaScript | Now |
|---|---|---|---|
| `import std/re` (unused) | PCRE | no PCRE | removed |
| `stdout.writeLine` | a file | no files | `echo` |
| `ref seq[byte]` | fine | the backend fails to dereference it | a `ref object` holding the `seq` |
| `int(high(uint32))` | 64-bit `int` | 32-bit when checking a constant | `high(int)`, a sentinel |
| a field named `constructor` | a field | every object's, shared | another name in JavaScript |
| the address of a parameter, kept | a pointer | no address to take | `Borrowed[T]`: a copy behind a `ref` |
| `cast[float](bits)` | the same 64 bits | a conversion of the number | `fromBits`, through a `DataView` |

The last row is the one the corpus found: every float literal in a program came out as `0.0`
or as a tiny subnormal, because a `cast` between a float and its bits is a no-op in C and a
number conversion in JavaScript. `src/gleam_in_nim/reinterpret.nim` now holds the four
reinterpretations the port needs (a float's bits and back, bytes as a string and back) and
the borrow, written once per backend. Integer casts, between signed and unsigned of one size,
behave the same on both backends; that was checked too.
"""

nbText: """
## A field named `constructor`

The typed tree of a module select, `two.x`, keeps what `x` is in a field named after
upstream's: `constructor`. On JavaScript, every compile of `import one/two pub fn go() {
two.x }` crashed in the code generator, reading the type of a record that was a constant.

A Nim object becomes a JavaScript object, and a copy of it starts from `{}`, then copies
each field into what the new object already holds there. An empty JavaScript object already
holds a `constructor`: the one it inherits from `Object.prototype`, the function `Object`
itself. So the copy of the field went into `Object`, shared by every object of the page, and
the last copy won. Here it is, built on both backends (the program is in the post's data):
"""

nbCode:
  echo readFile(data / "constructor.nim").splitLines[5 .. ^1].join("\n")
  echo ""
  echo readFile(data / "constructor.txt")

nbText: """
The fix keeps the Rust name in Nim and gives the field another one in JavaScript,
`constructor* {.exportc: "constructor_".}`, on the nine fields of that name. It is a bug of
Nim's JavaScript backend (the names of `Object.prototype` are not kept apart from fields);
the porting guide now lists it with the other traps.
"""

nbNote("""Whether to report it to Nim is Pietro's call, as for the `parseFloat` one: the
three-line program above is the whole report.""", nkQuestion, "For Pietro")

nbText: """
## Slow, then quick

Compiled from source, all of gleam_stdlib, the first JavaScript build took three and a half
minutes where the C build takes half a second. A profile of Node said where:

- Three quarters of the time went into `runeLenAt`, which the table of line numbers calls once
  for each byte of a module. On JavaScript, std/unicode's `runeLenAt` on a `string` passes it
  to its `openArray` twin through `toOpenArray`, which there is a `slice`: the whole module,
  copied, for each byte. Reading the first byte instead brought it to under a minute.
- Most of what is left is `nimCopy`: Nim's copy of an object, field by field. On C, Nim moves a
  value when it is not used again, and lends it when it is only read. The JavaScript backend
  has none of that: every assignment of an object, every element taken out of a `seq`, is a
  deep copy. The port is written in objects, as the Rust is in structs, and it copies.

Rewriting the type checker in `ref`s would be another port. The page does what `gleam build`
does with a dependency instead: gleam_stdlib is compiled once, ahead of time, by the C build of
the port, and the page carries its interfaces (the `.cache` files of """ &
  $library.caches.len & """ modules) and its JavaScript. In the page, `tools/playground.nim`
decodes the interfaces and types the program alone against them, as `gleam compile-package
--lib` does.
"""

proc row(label: string, key: string): string =
  "| " & label & " | " & s(c[key].getFloat, 3) & " s | " & s(js[key].getFloat, 3) & " s |\n"

nbText: """
| Time, on this program and gleam_stdlib | C | JavaScript (Node) |
|---|---|---|
""" & row("upstream's way, to JavaScript: all of gleam_stdlib, then the program", "wasm_javascript") &
  row("upstream's way, to Erlang", "wasm_erlang") &
  row("the playground: loading gleam_stdlib's interfaces, once", "playground_load") &
  row("the playground: the program alone, to JavaScript", "playground_javascript") &
  row("the playground: the program alone, to Erlang", "playground_erlang") & """

The times come from `speed.nim` in the post's data, the same source built with each backend,
on the machine that wrote this post. In a browser the numbers are of the same order.
"""

nbText: """
## Running it

Compiled to JavaScript, the program imports gleam_stdlib's modules and the prelude by
relative paths (`../gleam_stdlib/gleam/io.mjs`). A page has no such files, so the playground
turns each module of gleam_stdlib into a blob (a URL for a string the page holds) and adds an
*import map* that sends each path to its blob. The program itself becomes a fresh blob at
each run, is imported, and its `main` called, with `console.log` caught for the box. This part
is ours: the language tour does the same job its own way.
"""

nbText: """
## What was checked
"""

nbNote("""- Upstream's nine tests of compiler-wasm, translated in `tests/test_wasm.nim`, pass on
  C (with the other tests) and on JavaScript (`nim js -d:nodejs -r tests/test_wasm.nim`, now a
  step of CI).
- `tools/browsercheck.nim` builds one driver with each backend and compiles the corpus
  packages that need nothing or gleam_stdlib alone: gleam_stdlib and the packages that need
  nothing through upstream's API, the others through the playground, each to Erlang and to
  JavaScript. """ & summary.replace("summary: ", "Its summary: ") & """.
- The C backend is what the other checks compare with the reference `gleam`, byte for byte; so
  this says the JavaScript build writes what the reference writes, for these packages.
- The page, in headless Chromium: the program above compiles and runs and prints.""",
  nkDone, "Verified")

nbNote("""Not checked: browsers other than Chromium, and phones, by hand. The language tour's
own JavaScript glue was not read; the playground here is written from compiler-wasm's API.""",
  nkWarning, "Not checked")

nbText: """
## What this changes for the port

- The roadmap step *The compiler in the browser* is done; the coverage map has
  compiler-wasm.
- The porting guide has a new list of traps, *On Nim's JavaScript backend*: the field names of
  `Object.prototype`, reinterpreting casts, addresses of parameters, constants above 32 bits,
  `ref seq`, `stdout`, and `toOpenArray`. A port step that adds code should keep it building
  with `nim js`; CI runs the browser's tests there, and `tools/browsercheck.nim` (in
  AGENTS.md) compares the backends on the corpus.
- The copies that make JavaScript slow are the same copies the C build makes where Nim cannot
  move: making the port faster on C will make the page faster too. The final audit will
  measure both.
"""

nbText: """
## Sources

- Gleam v1.19.2, [compiler-wasm/src/lib.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-wasm/src/lib.rs),
  [wasm_filesystem.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-wasm/src/wasm_filesystem.rs)
  and [tests.rs](https://github.com/gleam-lang/gleam/blob/v1.19.2/compiler-wasm/src/tests.rs),
  by the Gleam contributors, Apache-2.0.
- [wasm-bindgen](https://rustwasm.github.io/docs/wasm-bindgen/), the Rust tool that writes
  the JavaScript side of upstream's build.
- Nim's manual, [backends](https://nim-lang.org/docs/backends.html), on the JavaScript
  target.
- MDN, [Object.prototype.constructor](https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Global_Objects/Object/constructor)
  and [import maps](https://developer.mozilla.org/en-US/docs/Web/HTML/Reference/Elements/script/type/importmap).
- The code of this step: `src/gleam_in_nim/wasm.nim`, `src/gleam_in_nim/wasm/`,
  `src/gleam_in_nim/reinterpret.nim`, `tools/playground.nim`, `tools/browsercheck.nim`, and
  the post's data, `docs/devlog/data/compiler_in_the_browser/`.
"""

nbSave
