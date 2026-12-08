## devlog: 8 Dec 2026 N | The cache of a module | The second part of the package compiler: the `.cache` file that keeps what a module offers to the others, written in a format whose shape Rust derives from the types, ported with one walker that checks every Nim type against the Rust one; and the package loader, which decides which modules to compile again.
## kind: port
import std/[json, os, sequtils, sets, strutils, tables, times]
import nimib
import ../blocks
import ../../src/gleam_in_nim/[bitcode, build, error, metadata, src_span, typ, uid, warning]
import ../../src/gleam_in_nim/hexpm/version
import ../../src/gleam_in_nim/io/memory
import ../../src/gleam_in_nim/typ/module_interface
import ../../src/gleam_in_nim/build/package_loader
import ../../src/gleam_in_nim/build/package_loader/erlang_modules
import ../../src/gleam_in_nim/build/package_compiler/inputs

nbInit
nb.usePost()

const root = currentSourcePath().parentDir.parentDir.parentDir
const data = currentSourcePath().parentDir / "data" / "the_cache_of_a_module"
const fixtures = root / "tests" / "data" / "metadata"

proc numbers(line: string): seq[int] =
  for word in line.replace(",", " ").replace("(", " ").replace(")", " ").splitWhitespace:
    if word.allCharsInSet(Digits): result.add parseInt(word)

proc thousands(n: int): string = insertSep($n, ',')

# The output of tools/metadatacheck.nim (see regenerate.sh): the shapes line,
# the packages line, the warnings line and the summary.
var checkOut: Table[string, string]
for line in readFile(data / "metadatacheck.out.txt").strip.splitLines:
  if line.startsWith("serde shapes"): checkOut["shapes"] = line
  elif line.startsWith("packages compiled"): checkOut["packages"] = line
  elif line.startsWith("warnings kept"): checkOut["warnings"] = line
  elif ".cache files" in line: checkOut["summary"] = line
let rustTypes = numbers(checkOut["shapes"])[0]
let packages = numbers(checkOut["packages"])[0]
let summary = numbers(checkOut["summary"])
let (files, fixtureCount, readBack, identical, errors) =
  (summary[0], summary[1], summary[2], summary[3], summary[4])
let warningKinds = checkOut["warnings"].split(": ", 1)[1].split(", ").mapIt(it.replace(" wa", " "))
let shapes = parseJson(readFile(root / "src/gleam_in_nim/metadata/serde_shapes.json"))
let warningVariants = shapes["Warning"]["ENUM"].len
# The tests of tests/test_package_loader.nim: one `test` each, and one per
# path of the six tests of invalid module names.
let loaderTests = block:
  let src = readFile(root / "tests" / "test_package_loader.nim")
  src.count("  test \"") + src.count("(\"invalid_")

nbText: """
## The short version

- When `gleam` compiles a module it keeps, next to the generated code, a `.cache` file: the
  module's **interface**, everything another module needs to type check against it (its
  types, functions, constants, record fields), plus its warnings and where each name is used.
  The next build reads it instead of compiling the module again.
- The file is written by **bitcode**'s serde serializer. In Rust nobody writes that code: a
  `#[derive(Serialize, Deserialize)]` on each of the """ & $rustTypes & """ types involved
  writes it. Nim has no derive, so the port has **one generic walker**, and a map of the
  **shape** of every Rust type, traced from the reference compiler itself. Walking a Nim value
  next to the shape of its Rust type checks the Nim type too: every field, in order, every
  variant, every integer width.
- Checked: all """ & $fixtureCount & """ of upstream's tests of `metadata.rs`, replayed from
  the bytes upstream writes, and every `.cache` file the reference `gleam` writes for """ &
  $packages & """ packages of the corpus and one of ours: """ & thousands(files - fixtureCount) &
  """ files. Each one read by the port, written again, and read back **equal by the
  reference**, with """ & $errors & """ errors.
- The **package loader** reads the sources and the caches of a package, puts the modules in
  order, and decides which to compile again. All """ & $loaderTests & """ of upstream's tests
  pass.

## What a module leaves behind

The interface of a module is a `ModuleInterface`. Here is one of the files upstream's own tests
write, `module_fn_value`, read by the port:
"""

nbCode:
  let bytes = cast[seq[uint8]](readFile(fixtures / "module_fn_value.cache"))
  let module = metadata.decode(bytes, newUniqueIdGenerator()).get
  echo bytes.len, " bytes: module ", module.name, " of package ", module.package
  for name, value in module.values:
    echo "  value ", name, ": ", value.variant.kind, " of type ", value.typ.kind

nbText: """
A real one is bigger: the `.cache` of `gleam/list`, from the standard library, holds every
function of the module with its type, its documentation, its location, which targets it can run
on, and every place in the module where a name is used (the language server needs those to
find references without reading the source again).

## How bitcode writes a value

bitcode does not write a value field after field, the way JSON does. It writes it in
**columns**. Every place in the type (a field of a struct, the elements of a list, the content
of a variant) gets its own buffer, the walk of the value drops each piece in the buffer of its
place, and at the end the buffers are written one after the other, each packed on its own: all
the names together, then all the ages together. Similar values side by side pack well. Here is
a list of two people, written with the port's serializer:
"""

nbCode:
  var s = initSerializer()
  let people = @[("ada", 36'u64), ("bo", 7'u64)]
  let element = s.encSeq(s.root, people.len)
  for (name, age) in people:
    let fields = s.encTuple(element, 2)
    s.encStr(fields[0], name)
    s.encInt(fields[1], ikU8, age)
  echo s.finish()

nbText: """
`2` is the length of the list. `3, 2` are the lengths of the names, and `97, 100, 97, 98, 111`
are "ada" and "bo" one after the other. `36, 7` are the ages. A struct has no buffer of its
own, only its fields have.

The subtle part is the **order of the buffers**. A buffer gets its place in the file the first
time the walk reaches it, not where its field is declared. The reader must find the buffers in
the same order, and it learns the types as it reads: the content of an empty list is never
seen, so its buffer does not exist. In this value the booleans are met after the second
number, so their buffer comes last:
"""

nbCode:
  var s2 = initSerializer()
  let pairs = s2.encSeq(s2.root, 2)
  for (flags, n) in [(newSeq[bool](), 0'u64), (@[true], 1'u64)]:
    let f = s2.encTuple(pairs, 2)
    let inner = s2.encSeq(f[0], flags.len)
    for b in flags: s2.encBool(inner, b)
    s2.encInt(f[1], ikU8, n)
  echo s2.finish()

nbText: """
`2` is the length of the outer list, `0, 1` the lengths of the two inner ones, `0, 1` the two
numbers, and the last `1` is the one boolean, `true`, in a byte of its own at the end.

The lazy tree that does this (`LazyEncoder` and `SerdeDecoder` in the crate's `serde/ser.rs`
and `serde/de.rs`) is now in `bitcode.nim`, next to the packings ported for the `.cache_meta`
files in [the first part](../loading-a-module/). An enum writes the index of each variant into
a buffer of its own, and gives each variant one place for its content; an `Option` is an enum
of two.
"""

nbNote("""
`#[derive(Serialize, Deserialize)]` on a type generates, at compile time, the code that walks
it: a struct is a tuple of its fields in declaration order, an enum is its variant index
followed by the variant's content. The interface holds """ & $rustTypes & """ types this way,
from `Type` to the """ & $warningVariants & """ variants of `Warning`. `bitcode::serialize(module)` is all
`metadata.rs` has to say to write one.
""", nkGleam, "What Rust derives")

nbText: """
## A walker and a map

The Nim types of the port already follow the Rust ones (decision 0010): a struct is an object
with the same fields in the same order, an enum with data is an object with a `kind` and one
field per variant. So one generic walker in `metadata.nim` can do what derive does, with
`fieldPairs` over the fields of any object. Two things are missing from the Nim types:

- **Widths.** A Rust `u16`, `u32` and `usize` are all `int` here, and bitcode packs each width
  differently.
- **Strings in disguise.** A `Version` is written as its text, a big integer as its sign and
  its digits in base 2³².

Both are in the shapes of the Rust types. Those come from
[serde-reflection](https://github.com/zefchain/serde-reflection), a crate that learns the shape
of a type by deserializing it from nothing and watching what it asks for. A small Rust program
(`tests/differential/metadata`) runs it on gleam-core of the pinned snapshot, and writes the
shapes as JSON, `metadata/serde_shapes.json`. Two of them:
"""

nbCode:
  echo "SrcSpan: ", shapes["SrcSpan"]
  echo "Deprecation: ", shapes["Deprecation"]

nbText: """
The walker goes over a Nim value and the shape of its Rust type together. It takes widths and
disguises from the shape, and it **checks** as it goes: a field whose name is not the Rust
field at that position, a field too many or too few, a variant out of place, a list where Rust
has a map, all stop the walk with the name of what differs. `checkShapes` walks every Nim type
of the interface once, every variant of every enum included, without any value. It passes.
"""

nbNote("""
Tracing went wrong twice before it went right, both times usefully.

- `Type::Named`, the first variant of `Type`, holds a list of `Type`s, and serde-reflection
  explores a list by pretending it has one element, so it explored `Named` inside `Named`
  inside `Named` until the stack ran out. The program patches its copy of the crate to stop
  after eight nested lists (`patch_reflection.py`).
- Three small enums live in private modules of gleam-core, where the tracer meets them only
  inside other types and learns only their first variant. Their shapes are written by hand in
  the program. The first try gave `Purity` three variants. `checkShapes` refused: the Nim
  `Purity` had four, and the Rust source agreed with the Nim. The check caught its author on
  its first run.
""", nkNim, "Two snags")

nbText: """
## Fresh names for type variables

A type variable has a number, unique within one compilation: `List(a)` is a `List` of the
variable 12, say. A cache was written by another compilation, whose numbers mean nothing now.
So `decode` gives each variable of the file a fresh number from the current compilation, the
same one wherever the same variable appears (upstream's `RemapIds`), and drops the links that
inference left behind. Upstream's test `type_variable_ids_in_constructors_are_shared` writes a
custom type whose parameters are the variables 4, 5 and 6:
"""

nbCode:
  let shared = cast[seq[uint8]](readFile(fixtures /
    "type_variable_ids_in_constructors_are_shared.cache"))
  echo "as written:  ", decodeWithoutRemap(shared).typesValueConstructors["SomeType"].typeParametersIds
  echo "as decoded:  ", metadata.decode(shared, newUniqueIdGenerator()).get.typesValueConstructors["SomeType"].typeParametersIds

nbText: """
## Checked against the reference

Upstream's tests of `metadata.rs` build an interface, encode it, decode it, and compare. To
replay them without retyping a long file of Rust values, `dump_upstream_tests.sh` runs them in
a copy of the reference checkout whose `roundtrip` also saves the bytes it encodes:
""" & $fixtureCount & """ files in `tests/data/metadata/`, one per test. `test_metadata.nim`
reads each with the port, writes it again, and reads that back the same.

Then `tools/metadatacheck.nim` asks the reference itself. It compiles the packages of the corpus
with the reference `gleam` (plus a small package of ours, `tests/data/metadata_warnings`, that
makes it warn in """ & $warningKinds.len & """ different ways, since warnings are kept in the
cache and the corpus has hardly any), reads every `.cache` file with the port, writes it again,
and the Rust program decodes the original and the port's copy with gleam-core's own types and
compares them with Rust's `==`.
"""

nbText: """
| | files |
|---|---:|
| `.cache` files read and written again by the port | """ & thousands(files) & """ |
| read back by the reference, equal to the original | """ & thousands(readBack) & """ |
| of which byte for byte the same | """ & thousands(identical) & """ |
| errors | """ & $errors & """ |
"""

nbNote("""
Most files are not the same bytes, and that is not a difference of the port. An interface is
full of Rust `HashMap`s, and Rust writes a `HashMap` in an order that changes from one run to
the next: two runs of `gleam` on the same module write different `.cache` files. The port
writes every map sorted by its keys
([decision 0012](../../decisions/#0012-where-upstream-s-answer-depends-on-the-order-of-a-hash-map-the-port-picks-an-order)),
so its bytes are the same every time, and the check compares what both sides read.
""", nkGleam, "Why the bytes differ")

nbText: """
## The package loader

With caches readable, `package_loader.rs` comes almost line for line. It walks `src/` (and
`test/` and `dev/` in development builds), asks the module loader of the first part about each
file, refuses two modules of the same name, and refuses a module named like one of the
""" & thousands(standardErlangModules.len) & """ modules of Erlang's own distribution (a Gleam module `code` would replace
Erlang's `code`). Then it sorts the modules so that each comes after its imports, and decides:
a module whose cache is stale is compiled again, and so is every module that imports one
compiled again, because its own cache may no longer agree. Upstream's test
`module_is_stale_if_deps_are_stale`, on the in-memory file system:
"""

nbCode:
  let fs = newInMemoryFileSystem()
  proc source(path, code: string, seconds: int64) =
    fs.write(path, code)
    fs.setModificationTime(path, fromUnix(seconds))
  proc cache(name, code: string, seconds: int64, deps: seq[string]) =
    let lines = initLineNumbers(code)
    fs.writeBytes("/artefact/" & name & ".cache_meta", CacheMetadata(
      mtime: fromUnix(seconds), codegenPerformed: true,
      dependencies: deps.mapIt((it, SrcSpan())),
      fingerprint: newSourceFingerprint(code), lineNumbers: lines).toBinary)
    fs.writeBytes("/artefact/" & name & ".cache", metadata.encode(ModuleInterface(
      name: name, package: "my_package", lineNumbers: lines,
      srcPath: "/src/" & name & ".gleam", minimumRequiredVersion: Version.new(0, 1, 0))))

  source("/src/one.gleam", "const x = 2", 1)    # changed since its cache
  cache("one", "const x = 1", 0, @[])
  source("/src/two.gleam", "import one", 1)     # fresh, but imports one
  cache("two", "import one", 2, @["one"])
  source("/src/three.gleam", "const x = 1", 1)  # fresh
  cache("three", "const x = 1", 2, @[])

  let loaded = newPackageLoader(fs, newUniqueIdGenerator(), mdDev, "/", cwIgnore,
    nullWarningEmitter(), crYes, "/artefact", tgJavaScript, "my_package",
    newStaleTracker(), newTable[string, DefinedModuleOrigin](), initHashSet[string]()).run()
  echo "to compile: ", loaded.toCompile.mapIt(it.name)
  echo "from cache: ", loaded.cached.mapIt(it.name)

nbNote("""
- Every Nim type of a `ModuleInterface` has the shape of its Rust type (""" & $rustTypes &
""" types, all variants).
- """ & $fixtureCount & """ upstream tests of `metadata.rs`, replayed from upstream's bytes.
- """ & thousands(files - fixtureCount) & """ `.cache` files from the reference `gleam`, read back equal by
  the reference after the port wrote them again; warnings of """ & $warningKinds.len & """
  kinds among them.
- The """ & $loaderTests & """ tests of `package_loader.rs`.
""", nkDone, "Checked")

nbNote("""
- Writing a cache the reference reads is checked; the port does not write one of its own
  compilations yet. That comes with the package compiler, the third part, which turns parsed
  modules into interfaces.
- Warnings whose kind none of the packages makes (""" & $(40 - warningKinds.len) & """ of
  the 40) are checked only by their shapes.
""", nkQuestion, "Not yet")

nbFold "The warnings found in the checked caches":
  nbText: warningKinds.mapIt("- " & it).join("\n")

nbText: """
## What this changes for the port

- `metadata.rs` is ported and verified, and the coverage map says so. The package compiler's
  second part is done: the third compiles, with code generation and upstream's 41 package
  snapshots.
- A Rust derive becomes a walker and a map: when a Rust format is derived from the types,
  the port traces the shapes from the reference and walks next to them, instead of writing a
  walker per type. The trace is a file in `src/`, regenerated by
  `tests/differential/metadata/regenerate.sh` when the pin moves, and `metadatacheck` fails
  when it is out of date.
- The first part said the `.cache` files were Cap'n Proto. They were, in older versions of
  Gleam; at the pinned commit they are bitcode. That post now says so.

## Sources

- Upstream, at the pinned commit: `compiler-core/src/metadata.rs` and `metadata/tests.rs`,
  `build/package_loader.rs` and its tests, `type_.rs` (`ModuleInterface` and the types it
  holds).
- The crates, at the versions of the reference lock file: bitcode 0.6.9
  ([SoftbearStudios/bitcode](https://github.com/SoftbearStudios/bitcode)): `serde/ser.rs`,
  `serde/de.rs`, `serde/variant.rs`; serde-reflection 0.5.2
  ([zefchain/serde-reflection](https://github.com/zefchain/serde-reflection)), used by the
  check only; num-bigint 0.5.1 for the shape of a big integer.
- The data of this page: `docs/devlog/data/the_cache_of_a_module/`, made by `regenerate.sh`
  there.
"""

nbSave
