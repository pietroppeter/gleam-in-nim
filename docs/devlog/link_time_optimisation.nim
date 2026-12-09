## devlog: 9 Dec 2026 J | Link time optimisation, and a gcc bug | The port crashed when gcc optimised it as one program. The crash is gcc's: it merged two functions that copy structs of the same size, then copied the merged struct without the bytes it thought were padding, and those were most of a pointer. With that folding turned off, the whole program optimisation is safe and saves about a ninth of the work.
## kind: port
import std/[json, strutils]
import nimib
import tabelline, tabelline/nimib
import ../blocks

nbInit
nb.usePost()

const data = currentSourcePath().parentDir / "data" / "link_time_optimisation"

# bench.json: tools/bench.sh on main after perf-allocator, -d:release and -d:release -d:lto,
# both without gcc's identical code folding (nim.cfg). bench-before-allocator.json: the first
# run, before perf-allocator merged, which also had a build with the folding on.
# findings.json: what the hunt for the crash tried, and callgrind counts of a gleam_stdlib compile.
let bench = parseJson(readFile(data / "bench.json"))
let found = parseJson(readFile(data / "findings.json"))

proc secs(x: float): string = formatFloat(x, ffDecimal, 2)
proc percent(x: float): string = formatFloat(x * 100, ffDecimal, 1) & "%"
proc percent2(x: float): string = formatFloat(x * 100, ffDecimal, 2) & "%"
proc ins(build: string): float = found["instructions"][build].getBiggestInt.float
proc insBefore(build: string): float = found["instructions"]["before_allocator"][build].getBiggestInt.float
proc b(build, what: string): float = bench[build][what].getFloat
proc billions(x: float): string = formatFloat(x / 1e9, ffDecimal, 2)
let corpusE = found["corpus"]["erlang"]
let corpusJ = found["corpus"]["javascript"]

nbText: """
## The short version

- [The benchmark and the plan](../the-benchmark/) tried a build of the port with link time
  optimisation (`-d:lto`): it crashed on the first bit array pattern it parsed. This step
  (*perf-lto* on the [roadmap](../../roadmap/)) found why.
- The crash is a gcc bug, not the port's and not Nim's. gcc's *identical code folding* noticed
  that two small functions, one for each of two different structs of 72 bytes, did the same
  thing, and kept one of them. Then it copied the struct of the other one field by field,
  skipping what it took for padding. Seven of those bytes were the top of a string's pointer:
  `0x7ffff7bebbe0` came out as `0xe0`.
- Turning the folding off (`-fno-ipa-icf`) fixes it, and costs nothing measurable:
  """ & percent2(insBefore("noicf") / insBefore("port") - 1) & """ more instructions on a standard library
  compile. With it, the optimised build compiles the corpus exactly as the reference does:
  """ & $corpusE[0].getInt & """ of """ & $corpusE[1].getInt & """ packages to Erlang, """ &
  $corpusJ[0].getInt & """ of """ & $corpusJ[1].getInt & """ to JavaScript.
- Link time optimisation is worth """ & percent(1 - ins("lto") / ins("port")) & """ of the
  instructions of that compile, and on the benchmark """ &
  percent(1 - b("lto", "stdlib") / b("port", "stdlib")) & """ of the standard library's time and """ &
  percent(1 - b("lto", "corpus") / b("port", "corpus")) & """ of the corpus's. `nim.cfg` now
  turns the folding off for every build, and the benchmark builds the port with `-d:lto`
  ([decision 0023](../../decisions/#0023-gcc-builds-without-identical-code-folding-timing-builds-use-link-time-optimisation)).

## What link time optimisation is

A C compiler normally sees one file at a time. Nim writes one C file per module of the port
(`parse.nim` becomes one, `ast.nim` another), gcc turns each into an object file of machine
code, and the linker glues the object files into one program. While compiling `parse.nim`'s C,
gcc knows nothing about what is inside `ast.nim`'s: a call from one to the other stays a call.

With link time optimisation (gcc's `-flto`, which Nim's `-d:lto` passes) the object files hold
gcc's own description of the code instead of machine code, and the real compiling waits until
the link, where gcc sees the whole program at once. It can then copy a small function of one
module into its callers in another (*inlining*), drop what nobody calls, and compare functions
across modules. That last part is where this story happens.
"""

nbNote("""
Upstream does not ask for link time optimisation: its `Cargo.toml` has no `[profile.release]`
and its release workflow sets no `lto` (checked at the pinned commit). Cargo's default release
build still optimises across the code of one crate, which is more than gcc sees of one C file
of the port, but not the whole program.
""", nkGleam, "What gleam does")

nbText: """
## Finding the crash

The benchmark's report was all there was to start from: a segmentation fault in
`parse.expectBitArraySize`, inside the copy of a `BitArraySize` (the size in `<<a:size(8)>>`),
in Nim's string assignment `nimAsgnStrV2`. A package of one function with that pattern
crashes every time; without `-d:lto` it never does, and valgrind finds nothing wrong.

The first suspect was the port: a copy reading a branch of a case object that is not the
active one, or a pointer to something already gone. The second was Nim's C: two functions with
the same name and different bodies in two C files, which a normal link might tolerate and a
whole program link would merge. A script compared every function defined in the 240 C files
of the build: no name is defined twice, and no name is declared with two different signatures.
The struct layouts were the same in every file, and gcc's own checks for mismatched types
across files (`-Wlto-type-mismatch`, `-Wodr`) said nothing.

So the search went to the build itself. Every C file was compiled twice, once for link time
optimisation and once without, and the program linked from a mix of the two. That splits the
problem in halves cheaply: a link takes a minute, the compiling is done once.
"""

block:
  type Row = object
    objects, result: string
  var rows: seq[Row]
  for r in found["bisect"]:
    rows.add Row(objects: r["lto_objects"].getStr, result: r["result"].getStr)
  let t = tabella(rows, rownameCol = "objects"):
    tabHeader "Which object files need link time optimisation for the crash", "the rest compiled without it"
    tabSourceNote "One package with one bit array pattern; 'crash' is a segmentation fault."
    optCssTheme()
  nbTable t

nbText: """
Two modules are enough: `parse` and `ast`, together. Then their two files were compiled again
with one gcc option changed at a time. (Options given only at the link change nothing: gcc
records them per function when it compiles.)
"""

block:
  type Row = object
    flags, result: string
  var rows: seq[Row]
  for r in found["flags"]:
    rows.add Row(flags: r["flags"].getStr, result: r["result"].getStr)
  let t = tabella(rows, rownameCol = "flags"):
    tabHeader "Compiling parse and ast for link time optimisation", "one option at a time"
    tabSourceNote "gcc 13.3; every other object file without link time optimisation."
    optCssTheme()
  nbTable t

nbText: """
Every pass but one could stay on. The one is `-fipa-icf`, identical code folding: when two
functions compile to the same thing, keep one and point the other's callers at it. It is on
from `-O2`, and it is one of the passes that gets to compare functions of different modules
only when the whole program is seen at once.

## The two functions

gcc writes down what it folded (`-fdump-ipa-icf-details`). Among the 573 merges of this build
was this pair:

- `options.some` for `BitArraySize[Unit]`, from `parse.nim`: the `some(fin)` that hands the
  parsed size out of the operator parser;
- `options.some` for `BitArraySegmentTruncation`, from `ast.nim`: a struct of the warning for
  a value too large for its segment.

Both take a 72-byte struct and wrap it in an `Option` of 80 bytes: zero the result, set `has`,
copy the 72 bytes. As machine code they are the same function, and folding them would be
harmless if the copy stayed a copy of 72 bytes. But gcc also replaces a struct copy by copies
of its fields (scalar replacement of aggregates, SRA), and for the merged function it used the
fields of `BitArraySegmentTruncation`. That struct starts with two big integers, each a
sequence and a `bool`, and after each `bool` come seven bytes of padding, which a copy of that
struct may leave out. In a `BitArraySize` the same bytes are not padding at all.
"""

nbFold("Both layouts, from gdb"):
  nbText: "```\n" & readFile(data / "layout.txt") & "```\n"

nbText: """
Bytes 41 to 47 are padding for one struct and the upper seven bytes of the string pointer of
the literal `8` for the other. The copy kept byte 40, as the `bool`, and left the rest as the
zeroed result had them: the pointer `""" & found["merge"]["pointer_in"].getStr & """` arrived as `""" &
found["merge"]["pointer_out"].getStr & """`, and the next copy of the string read from address
`0xe0`. That is the whole crash.
"""

nbNote("""
Whose bug is it? Not the port's: nothing reads an inactive branch or a freed value, and the
same code is correct when the two functions are not merged. Not Nim's: copying a struct by
assignment is valid C, and a copy must keep every byte a reader of that type can see. It is
gcc's: two functions are only interchangeable if they copy the same bytes. gcc knows this case:
its bug 113359, fixed for gcc 14 by "ICF&SRA: Make ICF and SRA agree on padding", describes
exactly this, "at least with `-fno-strict-aliasing`", which Nim always passes. But gcc 14.2
crashes on the port in the same place, so that fix does not cover this pair. A Nim issue,
nim-lang/Nim#26698, reports hooks miscompiled by the same folding and proposes `-fno-ipa-icf`
by default; this sandbox could not open it or gcc's bug tracker, so its details are not
checked here.
""", nkWarning, "Not the port, not Nim")

nbText: """
## The fix, and what it is worth

The fix is one option: `-fno-ipa-icf`, compiling and linking. It goes in `nim.cfg` for every
gcc build, not only for `-d:lto`: inside one C file the same merge can happen without link
time optimisation, and there it might not crash to tell us. Its cost is
""" & percent2(insBefore("noicf") / insBefore("port") - 1) & """ more instructions on the standard library.

With it, the `-d:lto` build compiled the corpus identically to the reference (`tools/difftest.nim`,
both targets). The benchmark (`tools/bench.sh`) ran twice: first with three builds of the port
(as before, without the folding, and with link time optimisation), which showed that the
folding is not worth anything; then, because the step that cut the port's allocations merged
in the meantime and made every build faster, once more on top of it, with and without link
time optimisation, both without the folding. The table is the second run.
"""

block:
  type Row = object
    build, instructions, stdlib, corpus, arc, website, betamine: string
  var rows: seq[Row]
  for (build, name) in [("reference", "the reference gleam"), ("port", "-d:release"),
                        ("lto", "-d:release -d:lto")]:
    let lsp = bench[build]["lsp"]
    rows.add Row(build: name,
      instructions: (if build == "reference": "" else: billions(ins(build))),
      stdlib: secs(b(build, "stdlib")), corpus: secs(b(build, "corpus")),
      arc: secs(lsp["alii__arc"].getFloat), website: secs(lsp["gleam-lang__website"].getFloat),
      betamine: secs(lsp["zwubs__betamine"].getFloat))
  let t = tabella(rows, rownameCol = "build"):
    tabHeader "The benchmark, with and without link time optimisation", "seconds; instructions in billions"
    tabSourceNote "tools/bench.sh on main after perf-allocator, both builds without identical code folding (stdlib median of 9, corpus median of 3 per package, summed; language server sessions median of 3). Instructions: callgrind, compile-package of gleam_stdlib."
    optCssTheme()
  nbTable t

nbText: """
Link time optimisation does """ & percent(1 - ins("lto") / ins("port")) & """ less work on
the standard library, and the clock agrees for the compiles: """ &
percent(1 - b("lto", "stdlib") / b("port", "stdlib")) & """ less on the standard library, """ &
percent(1 - b("lto", "corpus") / b("port", "corpus")) & """ less on the corpus. The language
server sessions moved little and not all the same way (one by a tenth, two by about 1%), which
on this machine is within the noise. It is not the
step that closes the gap with the reference, and it was never going to be: what is left is in
how the port does its work, which the other steps of the phase are about. But it is free once
it is safe, and a release of the port can have it.

The price is the build: with `-d:lto` every change relinks the whole program, about two
minutes here, where a normal build recompiles only the files that changed. So everyday builds
and the tools' instructions stay `-d:release`, and the benchmark, which stands for a release,
builds with `-d:lto`.

## What this changes for the port

- [Decision 0023](../../decisions/#0023-gcc-builds-without-identical-code-folding-timing-builds-use-link-time-optimisation): `nim.cfg` passes `-fno-ipa-icf` to gcc for every
  build, and `tools/bench.sh` builds the port with `-d:release -d:lto`. `AGENTS.md` says so.
- `docs/data/perf.json` has this step's entry, the `-d:lto` build. An earlier entry measured a
  build without link time optimisation: comparing across this line, say so.
- If a later gcc folds this pair correctly, the option can go, in a record that supersedes
  0023, once a `-d:lto` build of that gcc compiles the corpus identically without it.
- Whether to tell gcc about this case is Pietro's call. The reproduction is
  [`repro.sh`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/link_time_optimisation/repro.sh)
  (it needs the port; a small C file showing the same merge was tried and did not reproduce it).

## Sources

- The data: [`bench.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/link_time_optimisation/bench.json),
  [`bench-before-allocator.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/link_time_optimisation/bench-before-allocator.json),
  [`findings.json`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/link_time_optimisation/findings.json)
  and [`layout.txt`](https://github.com/pietroppeter/gleam-in-nim/blob/main/docs/devlog/data/link_time_optimisation/layout.txt).
- gcc's commit for bug 113359, [r14-9841, "ICF&SRA: Make ICF and SRA agree on padding"](https://inbox.sourceware.org/gcc-cvs/20240408165701.42E513858404@sourceware.org/T/),
  by Martin Jambor (April 2024).
- [nim-lang/Nim#26698](https://github.com/nim-lang/Nim/issues/26698), on the same folding and
  Nim's hooks (not read: the page could not be opened from here).
- gcc's manual, [optimize options](https://gcc.gnu.org/onlinedocs/gcc/Optimize-Options.html)
  (`-fipa-icf`, `-flto`).
- [The benchmark and the plan](../the-benchmark/), where the crash was found.
"""

nbSave
