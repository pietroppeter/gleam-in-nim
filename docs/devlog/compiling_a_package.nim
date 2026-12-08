## devlog: 8 Dec 2026 P | Compiling a package | The third and last part of the package compiler: the conductor that loads a package's modules, types them in order and skips those whose imports failed, has the Erlang or JavaScript generator write them, writes the .app file and the caches; checked on all 41 of upstream's package compiler tests.
## kind: port
import std/[algorithm, os, sequtils, strutils, tables]
import nimib
import tabelline, tabelline/nimib
import ../blocks
import ../../tests/package_compiler_harness

nbInit
nb.usePost()

const root = currentSourcePath().parentDir.parentDir.parentDir

# Every case of upstream's package compiler tests, compiled by the port and
# compared with upstream's snapshot (tests/test_package_compiler.nim does the
# same, as tests).
proc portOutput(name: string): string =
  case name
  of "src_only":
    var harness = newTestHarness()
    discard harness.compile(forPackage("src_only"))
    var arguments = forPackage("src_only")
    arguments.noDev = true
    discard harness.compile(arguments)
    harness.intoSnapshot
  of "otp_app_override":
    var harness = newTestHarness()
    var arguments = forPackage("otp_app_override")
    arguments.otpAppOverrides["hpack_erl"] = "hpack"
    arguments.otpAppOverrides["uuid_erl"] = "uuid"
    discard harness.compile(arguments)
    harness.intoSnapshot
  else: runPackageCompiler(name)

var caseNames: seq[string]
for kind, path in walkDir(cases):
  if kind == pcDir: caseNames.add path.extractFilename
caseNames.sort()
var identical: Table[string, bool]
for name in caseNames:
  identical[name] = portOutput(name).strip(leading = false) == snapshot(name)
let identicalCount = toSeq(identical.values).countIt(it)

proc portedLines(path: string): int =
  for line in readFile(root / path).splitLines:
    let l = line.strip
    if l.len > 0 and not l.startsWith("#"): inc result

let compilerLines = portedLines("src/gleam_in_nim/build/package_compiler.nim")
let codegenLines = portedLines("src/gleam_in_nim/codegen.nim")

nbText: """
## The short version

- The package compiler is the **conductor** of a build. It does not know how to lex, parse,
  type or generate anything; it knows the order. It asks the package loader which modules
  need compiling, types them one by one in import order, hands the typed trees to the
  Erlang or JavaScript generator, writes the Erlang `.app` file, and writes a `.cache` for
  every module so the next build can skip it.
- It is also where a broken module stops harming the others: a module that imports a broken
  one is **skipped**, not typed, so you only read the errors you caused.
- Upstream tests it with **""" & $caseNames.len & """ small packages** and a snapshot of
  everything each compilation writes, byte counts of the binary files included. The port
  passes **""" & $identicalCount & " of " & $caseNames.len & """**, unchanged.
- With this, the step *package compiler* is done: the port can compile a package from its
  sources to `.abstr` or `.mjs` files with one call, `newPackageCompiler(...).compile(...)`.
  One piece is a stand-in: reading `gleam.toml` into a `PackageConfig`, which the thread
  porting `config.rs` is finishing.
"""

nbText: """
## What a build does with a package

Gleam's `gleam build` works in two layers. The *project compiler* (later in the
[roadmap](../../roadmap/)) handles many packages: it downloads dependencies, compiles them in
order, then your package. For each package it calls the *package compiler*, which does
four things in order:
"""

nbPipeline [("load", stDone), ("type", stDone), ("generate", stDone), ("cache", stDone)]

nbText: """
1. **Load.** The package loader of [the previous post](../the-cache-of-a-module/) reads the
   sources and caches and says which modules are new or changed, in an order where every
   module comes after the modules it imports.
2. **Type.** Each new module goes through the module analyser of
   [Typing a whole module](../typing-a-module/), with the interfaces of the modules
   already typed, cached ones included.
3. **Generate.** If every module typed cleanly, the generator for the target writes the
   code: on Erlang an `.abstr` (the abstract format, see
   [Gleam, written in Erlang](../the-erlang-generator/)) and record headers, then the `.app` file; on JavaScript an `.mjs` per module, maybe a
   TypeScript declaration and a source map (see
   [the JavaScript generator](../the-javascript-generator/)), and `gleam.mjs`, which re-exports the prelude.
4. **Cache.** Each module's interface goes into its `.cache`, and its fingerprint, mtime and
   imports into its `.cache_meta`.

Here is the smallest case of upstream's tests, a package with one module, compiled by the
port in a file system that lives in memory. What it prints is what the compilation wrote:
"""

nbCode:
  echo runPackageCompiler("hello_joe")

nbText: """
The binary files are shown by size, as upstream's snapshot does, so a size that matches says
the port wrote the same number of bytes. For the `.abstr` file it is the whole Erlang module
in the external term format; for the `.cache_meta` it is the fingerprint, the times and the
line table. A wrong field anywhere would change the count.
"""

nbText: """
## When a module breaks

The analysis loop has one idea worth stealing. Say `one` has a type error, `two` imports
`one`, and `three` imports `two` and has an error of its own:

```gleam
// one.gleam
pub fn one_error() {
  1 + True
}

// two.gleam
import one
pub fn two_ok() {
  False
}

// three.gleam
import two
pub fn three_error() {
  1 + False
}
```

Typing `two` against a broken `one` could only produce confusing errors, so before typing a
module the compiler looks at its imports. If one of them failed, or was itself skipped, the
module is **skipped** and remembered with the reason. `three` is skipped because `two` was
skipped because `one` failed, so the error inside `three` is not reported yet: you fix
`one`, build again, and then see it. The port gives the same answer:
"""

nbCode:
  echo runPackageCompiler("errors_from_related_skipped_modules")

nbNote("""
The outcome has three shapes: everything typed (`Ok`), nothing typed (`TotalFailure`), or
some modules typed and some not (`PartialFailure`). The partial case keeps the typed
modules, so the language server can still answer questions about them while the error is
on screen.
""", nkGleam, "How Gleam does it")

nbText: """
## The Erlang application file

On the BEAM, a package is an *application*, described by a small Erlang term in a `.app`
file: its version, what it needs started first, and its modules. Gleam writes it from
`gleam.toml`. One detail: the modules are read from the `ebin` directory after compiling,
not from the list of modules just compiled, because a warm rebuild compiles nothing and the
file must still list everything (that was
[gleam#5834](https://github.com/gleam-lang/gleam/issues/5834)). In the tests the in-memory
file system "compiles" by writing empty `.beam` files, which is enough for that scan:
"""

nbCode:
  let output = runPackageCompiler("erlang_app_generation")
  echo output[output.find("//// erlang_app_generation/ebin/my_erlang") .. ^1]

nbText: """
## Doc comments, attached last

The parser keeps `///` doc comments aside, as spans in the module's *extra* data, and the
package compiler attaches them to the typed definitions once typing is done. It sorts every
definition by position (the analyser may have reordered them) and walks the doc comments in
step, giving each definition the comments that come before it, and the constructors and
fields of a custom type theirs. A doc comment followed by an ordinary `//` comment belongs
to nothing. The module's `////` comments become its documentation.

The language server thread had written a stand-in for this in its checker; it can now use
`attachDocAndModuleComments` from `build/module.nim`.
"""

nbText: """
## Checked against upstream's tests

Upstream's crate `test-package-compiler` compiles each of its cases, takes everything
written to the in-memory file system, sorts it by path, prints text files whole and binary
files by size, adds the warnings, and compares with a snapshot. On an error it compares the
error message instead. The port translates the harness (`tests/package_compiler_harness.nim`)
and the tests, and copies the cases and the snapshots unchanged. This page runs them all
again while it is built:
"""

nbCode:
  type Row = object
    group: string
    cases: int
    identical: int
  proc groupOf(name: string): string =
    if name.startsWith("javascript"): "JavaScript output"
    elif name.startsWith("erlang") or name.startsWith("otp_app") or
        name.contains("erlang_module"): "Erlang output and the .app file"
    elif name.startsWith("errors_from") or name.startsWith("unknown_module") or
        name.startsWith("import_cycle") or name.startsWith("duplicate"): "Errors across modules"
    elif name.contains("importing") or name == "src_only": "src, dev and test code"
    else: "Imports, constants, records, warnings"
  var groups: OrderedTable[string, Row]
  for name in caseNames:
    let g = groupOf(name)
    if g notin groups: groups[g] = Row(group: g)
    inc groups[g].cases
    if identical[name]: inc groups[g].identical
  let t = tabella(toSeq(groups.values), rownameCol = "group"):
    tabHeader "Upstream's package compiler tests", "cases, and cases whose output is identical to the snapshot"
    fmtInteger()
    tabSourceNote "Identical means the whole overview text: every file written, by path, with text in full and binaries by size, then the warnings; or the whole error message."
    optCssTheme()
  nbTable t

nbNote("""
What these tests do not check: the bytes of the `.cache` files (shown only as a marker), and
real packages. The caches were checked byte for byte, or by Rust's own equality, on the
corpus in [the previous post](../the-cache-of-a-module/). Running the whole package compiler
over `gleam_stdlib` and the corpus against the reference binary is the milestone *M3* of the
[roadmap](../../roadmap/); it needs the real file system, which comes with the command line.
""", nkWarning, "Not checked yet")

nbText: """
## Notes from the port

- **Three files, three jobs.** `build/package_compiler.nim` (""" & $compilerLines & """ lines)
  is the conductor, `codegen.nim` (""" & $codegenLines & """ lines) the three writers, and
  `build/module.nim` the compiled module with its doc comments. Upstream's `build::Module`
  is `BuildModule` here, since `Module` is already the generic syntax tree and Nim does not
  tell two types of one name apart.
- **Two errors named `Error`.** The crate's error and the type checker's error are both
  `Error` in modules both named `error`; the package compiler is the first file that needs
  both, so it imports the crate's as `crateerror`.
- **`gleam.toml` is a stand-in.** `build/package_config_standin.nim` reads the ten fields the
  package compiler uses, with upstream's names, and nothing else. The thread porting
  `config.rs` is writing the real `PackageConfig`, errors included; the swap is an import.
- **Interfaces are copied.** Upstream hands each module analysis a persistent map of the
  interfaces typed so far, which costs nothing to share. The port's analyser takes a Nim
  `Table` by value, so each module gets a copy. On these tests it does not matter; on a big
  project it will (the side quest [Types in the wild](../types-in-the-wild/) found it), so
  the roadmap gives the fix to the project compiler.
- **Not ported yet**: copying a package's native `.erl`, `.ex` and `.mjs` files, and finding
  Elixir. Both belong to the project compiler; the tests turn the copy off, as upstream's do.
"""

nbNote("""
The template of the Erlang entry module (`gleam@@main.erl`, used by `gleam run`) is copied
from upstream and filled in by a `replace`. Upstream renders it with askama, which I believe
drops the template's final newline; the port does the same, but no test looks at that file,
so this is unverified until the command line runs it.
""", nkQuestion, "Open")

nbText: """
## What this changes for the port

- The step *package compiler* is **done**: load, type, generate and cache a package, in
  Erlang or JavaScript, identical to upstream on its tests. The
  [roadmap](../../roadmap/) and [coverage map](../../coverage/) say so.
- The milestone *M2* (types of the corpus against the reference) and the language server can
  now call the real entry point instead of their own loops.
- Next for the build: the project compiler (many packages, native files, the real file
  system), then *M3*, the port compiling `gleam_stdlib` and the corpus to Erlang next to the
  reference.

## Sources

- Upstream, at the pin: `compiler-core/src/build/package_compiler.rs`,
  `compiler-core/src/codegen.rs`, `compiler-core/src/build.rs` (`Module`,
  `attach_doc_and_module_comments`), `test-package-compiler/` (the harness, the cases and the
  snapshots), `test-helpers-rs/src/lib.rs`.
- In this repository: `src/gleam_in_nim/build/package_compiler.nim`,
  `src/gleam_in_nim/codegen.nim`, `src/gleam_in_nim/build/module.nim`,
  `tests/package_compiler_harness.nim`, `tests/test_package_compiler.nim`.
- The issue about cached modules in the `.app` file:
  [gleam-lang/gleam#5834](https://github.com/gleam-lang/gleam/issues/5834).
"""

nbSave
