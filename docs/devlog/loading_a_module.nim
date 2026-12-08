## devlog: 8 Dec 2026 F | Loading a module | The first part of the package compiler: the file system it works through, the small file that tells whether a module's cache can be trusted (a hash and a compact binary format, both ported and identical to the Rust crates), and the loader that decides, module by module, whether to parse or to reuse.
## kind: port
import std/[os, sets, strutils, times]
import nimib
import ../blocks
import ../../src/gleam_in_nim/[ast, bitcode, build, parse, src_span, warning]
import ../../src/gleam_in_nim/io/memory
import ../../src/gleam_in_nim/build/module_loader
import ../../src/gleam_in_nim/build/package_compiler/inputs
import ../../src/gleam_in_nim/build/package_loader/gleam_file

nbInit
nb.usePost()

const root = currentSourcePath().parentDir.parentDir.parentDir
const data = currentSourcePath().parentDir / "data" / "loading_a_module"

proc numbers(line: string): seq[int] =
  for word in line.replace(",", " ").replace("(", " ").replace(")", " ").splitWhitespace:
    if word.allCharsInSet(Digits): result.add parseInt(word)

proc thousands(n: int): string = insertSep($n, ',')

var metaCases, metaIdentical, metaSameLength, metaDifferent = 0
for line in readFile(data / "cachemeta.out.txt").strip.splitLines:
  let n = numbers(line)
  # cases, files, random, identical, same length, different
  metaCases += n[0]
  metaIdentical += n[3]
  metaSameLength += n[4]
  metaDifferent += n[5]
let tree = numbers(readFile(data / "deptree.out.txt"))
let (graphs, cyclic, graphsSame) = (tree[0], tree[1], tree[2])

nbText: """
## The short version

- A Gleam **package** is a folder of modules. The **package compiler** finds them, puts them in
  an order where each module comes after the modules it imports, type checks each one,
  generates Erlang or JavaScript, and writes caches so that the next build can skip what did
  not change. Upstream it is `build/package_compiler.rs` and the files beside it. This post is
  the first of three on it: **loading**.
- The compiler never touches the disk directly. It goes through a **file system interface**,
  and upstream's tests use an **in-memory** file system. Both are ported, with upstream's tests.
- Every compiled module leaves a small `.cache_meta` file. It holds a **fingerprint** of the
  source (a hash, XXH3) and is written in **bitcode**, a compact binary format from a Rust
  crate. Both are ported, and on """ & thousands(metaCases) & """ cases the bytes are the
  ones the Rust crates write.
- The **module loader** reads that file and decides: parse the source again, or trust the
  cache. Upstream's nine tests of it pass.

## Where loading sits

Before a module is type checked, the compiler must know which modules exist and in what order
to check them, because a module can only be checked after the modules it imports. Upstream
splits this in two. The *package loader* walks `src/` (and `test/` and `dev/` when building
for development), asks the *module loader* about each `.gleam` file, and sorts the result. The
module loader looks at one file and returns either a **new** module (its source, parsed) or a
**cached** one (just its name and the names it imports, read from the cache).

A module's name comes from its path: `src/my/module.gleam` is the module `my/module`. A path
that cannot be a module name (an uppercase letter, a dash) is skipped with a warning:
"""

nbCode:
  let fs = newInMemoryFileSystem()
  fs.write("/project/src/my/module.gleam", "pub fn main() { 1 }")
  fs.write("/project/src/Wrong-Name.gleam", "")
  for found in fs.iterateFilesInDirectory("/project/src"):
    if found.ok: echo "module ", found.file.moduleName, "  (", found.file.path, ")"
    else: echo "warning: invalid source ", found.warning.vInvalidSource.path

nbText: """
That code ran on an `InMemoryFileSystem`, a port of upstream's `io/memory.rs`. The compiler
reads and writes through a `FileSystem` object; in Rust it is a set of traits
(`FileSystemReader`, `FileSystemWriter`, `CommandExecutor`), here a `ref object` with methods,
as the porting guide says for a trait used with more than one type. The real file system comes
later, with the command line. The in-memory one gives every file the same modification time
unless a test sets one, which is how upstream's tests make a cache look fresh or stale.

## The fingerprint and the cache file

Each module that compiles leaves three files in the build folder: the generated code, a
`.cache` with everything other modules need to know about it (its types and public values),
and a `.cache_meta`. The `.cache_meta` is small, and it is the only one the loader reads first:
"""

nbCode:
  let source = "import gleam/io\n\npub fn main() {\n  io.println(\"ciao\")\n}\n"
  var parserWarnings: ParserWarnings
  let parsed = parseModule(source, parserWarnings)
  let meta = CacheMetadata(
    mtime: fromUnix(663112800),
    codegenPerformed: true,
    dependencies: parsed.value.module.dependencies(tgErlang),
    fingerprint: newSourceFingerprint(source),
    lineNumbers: initLineNumbers(source))
  echo "imports:          ", meta.dependencies
  echo "fingerprint:      ", meta.fingerprint.value
  echo "line starts:      ", meta.lineNumbers.lineStarts
  echo "bytes on disk:    ", meta.toBinary.len

nbText: """
The **fingerprint** is a 64-bit hash of the source text: XXH3, from the Rust crate
`xxhash-rust`. A hash is a function that turns any text into a number, the same number for the
same text and, almost always, different numbers for different texts. The loader compares the
modification time of the source with the time in the cache; when the source looks newer it
hashes the source and compares fingerprints, so that touching a file without changing it does
not cause a rebuild. XXH3 is ported in `xxh3.nim`; it keeps the crate's licence, the Boost
Software License, in its own file
([decision 0014](../../decisions/#0014-a-port-of-a-permissively-licensed-crate-keeps-the-crate-s-licence-and-notice)).

The **line numbers** are there for the language server: the byte where each line starts, and
which characters take more than one byte, to convert positions without reading the source.

## Bitcode, a format that packs

The cache file is written with **bitcode**, a Rust crate that turns a value into bytes. Gleam
uses it through `serde`, Rust's usual way to describe how a value is serialised. Bitcode does
not write a struct field after field. It gives each place in the type its own **buffer**: one
for the seconds of the time, one for the nanoseconds, one for the boolean, one for the lengths
of the list of imports, one for the import names, one for the start of their spans, and so on.
It walks the value filling the buffers, then writes the buffers one after the other, in the
order it met them. Then each buffer is **packed**: a list of integers is written in the fewest
bytes its range needs, small bytes share a byte, eight booleans fill a byte.

Here are the buffers of that metadata, in order:
"""

nbCode:
  proc hex(w: Writer): string =
    for b in w.bytes: result.add b.toHex(2).toLowerAscii & " "

  proc show(label: string, fill: proc (w: var Writer)) =
    var w: Writer
    fill(w)
    echo label.alignLeft(28), hex(w)

  show("seconds (u64)", proc (w: var Writer) = w.packInts([663112800'u64], 64))
  show("nanoseconds (u32)", proc (w: var Writer) = w.packInts([0'u64], 32))
  show("codegen performed (bool)", proc (w: var Writer) = w.packBools([true]))
  show("number of imports", proc (w: var Writer) = w.packLengths([1]))
  show("import names (str)", proc (w: var Writer) = w.packStrs(["gleam/io"]))
  show("import starts (u32)", proc (w: var Writer) = w.packInts([0'u64], 32))
  show("import ends (u32)", proc (w: var Writer) = w.packInts([15'u64], 32))
  show("fingerprint (u64)", proc (w: var Writer) = w.packInts([meta.fingerprint.value], 64))
  show("number of lines", proc (w: var Writer) = w.packLengths([6]))
  show("line starts (u32)", proc (w: var Writer) =
    var starts: seq[uint64]
    for s in meta.lineNumbers.lineStarts: starts.add uint64(s)
    w.packInts(starts, 32))
  show("source length (u32)", proc (w: var Writer) = w.packInts([uint64(source.len)], 32))
  show("number of wide characters", proc (w: var Writer) = w.packLengths([0]))

nbText: """
Each integer buffer starts with a **header byte** that says how wide its integers are. The
seconds fit in 32 bits, so the header `02` says "32 bits" and four bytes follow. The fingerprint
needs all 64: header `00`, eight bytes. The nanoseconds are 0: header `04`, "8 bits". Integers
of 8 bits then go to the byte packer, which may squeeze several into one byte. For a single
value it does nothing, since its own header would cost more than it saves; for the six line
starts it writes its header `00`, "no packing", because 56 is too large to share a byte, and
the six bytes follow. Lengths are one byte each below 255. The list of wide characters is
empty, so its elements never got a buffer at all. The total, 43 bytes, is the size of the file.

When the values are small, packing pays. The lengths of five short names share bytes, two to a
byte (header `02`, "16 states"):
"""

nbCode:
  show("five name lengths", proc (w: var Writer) = w.packLengths([3, 5, 2, 7, 4]))

nbText: """
These rules are in `bitcode.nim`, a port of the parts of bitcode 0.6.9 that Gleam's struct
uses: `pack.rs`, `pack_ints.rs`, `length.rs`, `str.rs`, the order of `serde/ser.rs`, and the
reverse, to read the file back. The crate is under "MIT OR Apache-2.0", so the port takes
Apache-2.0 like the rest of the repository.
"""

nbNote("""
Upstream's test of the package compiler prints the size of each binary file it writes. For the
two modules of its case `erlang_import`, the snapshot says `<42 byte binary>` and
`<31 byte binary>` for `one.cache_meta` and `two.cache_meta`. The port, from the same sources
and the in-memory file system's time, writes """ & (block:
  var sizes: seq[string]
  for name in ["one", "two"]:
    # Copied from upstream's test-package-compiler/cases/erlang_import/src/.
    let src = readFile(data / "erlang_import" / (name & ".gleam"))
    var w: ParserWarnings
    let m = CacheMetadata(mtime: fromUnix(663112800), codegenPerformed: true,
      dependencies: parseModule(src, w).value.module.dependencies(tgErlang),
      fingerprint: newSourceFingerprint(src), lineNumbers: initLineNumbers(src))
    sizes.add $m.toBinary.len
  sizes.join(" and ")) & """ bytes.""", nkDone, "Two numbers from upstream's snapshots")

nbText: """
## Checked against the crates themselves

Upstream's tests only check that a cache written can be read back. To check the bytes, a small
Rust program (`tests/differential/cachemeta`) declares the same struct with the same crates, at
the versions of the reference compiler's lock file, and writes the metadata of each case;
`tools/cachemetacheck.nim` compares. The cases are every `.gleam` file of the reference
checkout and of the corpus, each with random times and imports around it, and thousands of
random ones: times of every size, hundreds of imports, names longer than 255 bytes (which bitcode
stores differently), sources with emoji and many lines.
"""

nbText: """
| | cases |
|---|---:|
| identical, byte for byte | """ & thousands(metaIdentical) & """ |
| same length, same metadata read back | """ & thousands(metaSameLength) & """ |
| different | """ & $metaDifferent & """ |
"""

nbNote("""
The second row is not a compromise of the port. When a source has more than one character
outside ASCII, the line numbers hold a Rust `HashMap` of them, and Rust writes a `HashMap` in
an order that changes from one run to the next. The same source gives different cache bytes
in two runs of `gleam`. The port writes the map sorted by position
([decision 0012](../../decisions/#0012-where-upstream-s-answer-depends-on-the-order-of-a-hash-map-the-port-picks-an-order)), and the check
compares the length and that both sides read each other's bytes back to the same metadata.
""", nkGleam, "Where upstream has no single answer")

nbText: """
## The module loader's decision

With the metadata read, `ModuleLoader.load` is a short decision, ported line for line:

1. No `.cache_meta`: the module is **new**, read and parse the source.
2. This build must generate code, and the cache was written by a build that did not (`gleam
   check` writes caches without code): **new**.
3. The source is newer than the cache, and its fingerprint differs: **new**. If the fingerprint
   is the same, the cache stands, except in the language server for a module whose last
   compilation failed.
4. Otherwise: **cached**.

Here is rule 3 at work, on the in-memory file system:
"""

nbCode:
  let disk = newInMemoryFileSystem()
  let code = "const x = 1"
  disk.write("/src/main.gleam", code)
  disk.setModificationTime("/src/main.gleam", fromUnix(2))
  disk.writeBytes("/artefact/main.cache_meta", CacheMetadata(
    mtime: fromUnix(1), codegenPerformed: false,
    fingerprint: newSourceFingerprint(code), lineNumbers: initLineNumbers(code)).toBinary)
  let loader = ModuleLoader(io: disk, warnings: nullWarningEmitter(), mode: mdDev,
    target: tgErlang, codegen: crNo, packageName: "package", artefactDirectory: "/artefact",
    origin: orSrc, incompleteModules: initHashSet[string]())
  proc verdict(input: Input): string = (if input.kind == inNew: "new" else: "cached")
  echo "same text, newer file:    ", verdict(loader.load(newGleamFile("/src", "/src/main.gleam")))
  disk.write("/src/main.gleam", "const x = 2")
  disk.setModificationTime("/src/main.gleam", fromUnix(2))
  echo "changed text, newer file: ", verdict(loader.load(newGleamFile("/src", "/src/main.gleam")))

nbText: """
A new module is parsed on the spot: the loader calls the parser, and the warnings the parser
has (deprecated syntax, a doc comment that documents nothing) go to a **warning emitter**,
with the path and the source. The emitters of `warning.rs` are ported here too, the ones the
build needs: one that drops warnings, one that collects them in a list (the tests use it), and
the one the type checker gets, which wraps its warnings with the module they are about.

A failure is a value of the compiler's `Error` type, upstream an enum with a hundred variants.
The variants the package compiler raises are ported with their messages: a syntax error, type
errors, a module defined twice, a file that cannot be read, an import cycle, and a module that
would overwrite one of Erlang's own: a Gleam module called `code` or `lists` cannot be
compiled for the BEAM, because Erlang already has a module of that name.

## The order of modules

Once every module is loaded, the package loader sorts them so that each comes after the modules
it imports, a **topological sort**. Upstream builds a graph with the Rust crate `petgraph` and
calls its `toposort`. The plan thread ported that file (`dep_tree.rs`) with the type checker's
module analysis, translating petgraph's walk exactly: the order of modules that do not depend
on each other, and which cycle is reported when there is one, both come from the order petgraph
visits edges in (newest first). A Rust program compiles upstream's `dep_tree.rs` with petgraph
0.8.3 and `tools/deptreecheck.nim` compares it with the port on random graphs: """ &
thousands(graphs) & """ graphs, """ & thousands(cyclic) & """ of them with a cycle,
""" & thousands(graphsSame) & """ identical.

## What was checked, and what was not
"""

nbNote("""
- Upstream's tests of `io/memory.rs` (the in-memory file system) and of
  `build/module_loader.rs` (the nine cache decisions) pass.
- The XXH3 fingerprint and the bitcode of the metadata: """ & thousands(metaCases) &
  """ cases against the Rust crates, none different.
- The sizes of the two `.cache_meta` files of upstream's snapshot `erlang_import`.
- Module order: """ & thousands(graphs) & """ random graphs against upstream's `dep_tree.rs`
  and petgraph.
""", nkDone, "Checked")

nbNote("""
- The **package loader** (`package_loader.rs`), which needs the `.cache` files to load a cached
  module. Those are written in bitcode too (the whole interface, through serde) by
  `metadata.rs`, the next part.
- The error messages are ported but are only checked through the type errors and syntax
  errors already compared with `gleam`; the others will be compared when upstream's
  package-compiler snapshots run, in the third part.
- The real file system (`io.rs` writes through `std::fs`) comes with the command line.
""", nkQuestion, "Not yet")

nbText: """
## What this changes for the port

- The package compiler is split in three pull requests: **loading** (this one), the **`.cache`
  files and the package loader** (`metadata.rs`, which the corpus thread handed over), and
  **compiling** (`package_compiler.rs`, code generation, and upstream's 41 package snapshots).
- Two Rust crates join the ported ones: `xxhash-rust` (XXH3 only, Boost licence, its own file)
  and `bitcode` (the parts Gleam's struct uses). The Rust programs that check them live in
  `tests/differential/`, like the earlier oracles.
- `build/` in `.gitignore` now means only the folder at the root, so `src/gleam_in_nim/build/`
  (the port of `compiler-core/src/build/`) is tracked.

## Sources

- Upstream, at the pinned commit: `compiler-core/src/build/module_loader.rs` and its tests,
  `build/package_loader.rs`, `build/package_compiler.rs` (`CacheMetadata`), `build.rs`
  (`SourceFingerprint`, `Mode`), `io.rs`, `io/memory.rs`, `paths.rs`, `warning.rs`, `error.rs`,
  `dep_tree.rs`; the snapshots of `test-package-compiler`.
- The crates, at the versions of the reference lock file: bitcode 0.6.9
  ([SoftbearStudios/bitcode](https://github.com/SoftbearStudios/bitcode)), xxhash-rust 0.8.18
  ([DoumanAsh/xxhash-rust](https://github.com/DoumanAsh/xxhash-rust)), petgraph 0.8.3
  ([petgraph/petgraph](https://github.com/petgraph/petgraph)).
- The data of this page: `docs/devlog/data/loading_a_module/`, made by `regenerate.sh` there.
"""

nbSave
